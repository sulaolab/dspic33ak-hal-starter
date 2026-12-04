#include "nora_i2c.h"
#include "nora_i2c_master.h"
#include "nora_i2c_dspic33ak_device.h"
#include "nora_i2c_dspic33ak_reg.h"
#include "nora_i2c_dspic33ak_internal.h"

/* --------------------------------------------------------------------------
 * Shared helpers used by both the master and slave engines.
 *
 * The resolution helpers (inst_is_valid / get_regs / calc_brg / is_present) are
 * pure. The only module state here is the per-instance role (set by the master
 * and slave engines on init/deinit) behind nora_i2c_is_initialized(); the
 * engines' own per-instance state (timeout config, pending tracking, slave
 * callbacks) still lives in their respective translation units.
 * -------------------------------------------------------------------------- */

/* --------------------------------------------------------------------------
 * Status -> short name
 * -------------------------------------------------------------------------- */
const char *nora_i2c_status_str(nora_i2c_status_t status)
{
    switch (status) {
    case NORA_I2C_OK:                  return "OK";
    case NORA_I2C_ERR_INVALID_ARG:     return "ERR_INVALID_ARG";
    case NORA_I2C_ERR_NOT_PRESENT:     return "ERR_NOT_PRESENT";
    case NORA_I2C_ERR_NOT_INITIALIZED: return "ERR_NOT_INITIALIZED";
    case NORA_I2C_ERR_BUSY:            return "ERR_BUSY";
    case NORA_I2C_ERR_TIMEOUT:         return "ERR_TIMEOUT";
    case NORA_I2C_ERR_NACK:            return "ERR_NACK";
    case NORA_I2C_ERR_BUS:             return "ERR_BUS";
    case NORA_I2C_ERR_COLLISION:       return "ERR_COLLISION";
    case NORA_I2C_ERR_UNSUPPORTED:     return "ERR_UNSUPPORTED";
    case NORA_I2C_ERR_SEQUENCE:        return "ERR_SEQUENCE";
    default:                                return "?";
    }
}

/* --------------------------------------------------------------------------
 * Validate instance number
 * -------------------------------------------------------------------------- */
bool nora_i2c_inst_is_valid(nora_i2c_instance_t inst)
{
    /* NORA_I2C_INST_SUPPORTED_COUNT: every per-instance array is that wide and
     * every access passes through here -- see nora_i2c.h. */
    return ((unsigned)inst < (unsigned)NORA_I2C_INST_SUPPORTED_COUNT);
}

/* --------------------------------------------------------------------------
 * Resolve instance to register table
 * -------------------------------------------------------------------------- */
nora_i2c_status_t nora_i2c_get_regs(
    nora_i2c_instance_t inst,
    const nora_i2c_regs_t **regs)
{
    const nora_i2c_device_t *dev;

    if (regs == 0) {
        return NORA_I2C_ERR_INVALID_ARG;
    }

    if (!nora_i2c_inst_is_valid(inst)) {
        return NORA_I2C_ERR_INVALID_ARG;
    }

    dev = nora_i2c_get_device(inst);
    if (dev == 0) {
        return NORA_I2C_ERR_NOT_PRESENT;
    }

    *regs = &dev->regs;
    return NORA_I2C_OK;
}

/* --------------------------------------------------------------------------
 * Calculate BRG value
 * -------------------------------------------------------------------------- */
uint32_t nora_i2c_calc_brg(uint32_t peripheral_clock_hz, uint32_t bus_hz)
{
    uint64_t half_period_counts;
    uint64_t delay_counts;
    uint64_t brg;

    if (peripheral_clock_hz == 0u || bus_hz == 0u) {
        return 0u;
    }

    /*
     * dsPIC33AK host-mode BRG equation (for example DS70005591D 22-1):
     *   BRG = Fperipheral / (2 * Fscl) - 200 ns * Fperipheral - 3
     *
     * Round both terms to the nearest peripheral-clock count. At 100 MHz this
     * gives the data-sheet table value 102 for 400 kHz; the old Fcy/(2*Fscl)-1
     * approximation produced 124 and a measured SCL near 350 kHz on AK512.
     * 64-bit arithmetic also avoids overflow on future faster devices.
     */
    half_period_counts = ((uint64_t)peripheral_clock_hz + (uint64_t)bus_hz) /
                         (2ull * (uint64_t)bus_hz);
    delay_counts = ((uint64_t)peripheral_clock_hz + 2500000ull) / 5000000ull;

    if (half_period_counts <= delay_counts + 3ull) {
        return 4u; /* Register values below four are unsupported. */
    }

    brg = half_period_counts - delay_counts - 3ull;
    if (brg < 4ull) {
        brg = 4ull;
    } else if (brg > 0xFFFFFFull) {
        brg = 0xFFFFFFull; /* I2CxLBRG/HBRG are 24-bit registers. */
    }
    return (uint32_t)brg;
}

uint32_t nora_i2c_apply_brg_adjust(
    uint32_t brg,
    uint32_t brg_adjust_counts)
{
    if (brg >= 0xFFFFFFu || brg_adjust_counts >= (0xFFFFFFu - brg)) {
        return 0xFFFFFFu;
    }
    return brg + brg_adjust_counts;
}

/* --------------------------------------------------------------------------
 * Calculate host input delay compensation
 * -------------------------------------------------------------------------- */
uint32_t nora_i2c_calc_hdlyc(
    uint32_t peripheral_clock_hz,
    uint32_t bus_hz,
    uint32_t brg)
{
    uint64_t half_period_counts;
    uint64_t hdlyc;

    if (peripheral_clock_hz == 0u || bus_hz == 0u) {
        return 0u;
    }

    /*
     * dsPIC33AK host input-delay equation (for example DS70005591D 22-2):
     *   HIDLYC = Fperipheral / (2 * Fscl) - BRG + 2
     *
     * The reset value is 18 counts, specified for a 50 MHz peripheral clock.
     * Leaving it unchanged at 100 MHz shortened the observed AK512 SCL period:
     * BRG 102 measured 416.884 kHz. Equation 22-2 gives 25 counts for the
     * 100 MHz / 400 kHz / BRG 102 operating point. Round the requested half
     * period upward so integer quantization cannot request a faster SCL.
     */
    half_period_counts = ((uint64_t)peripheral_clock_hz +
                          (2ull * (uint64_t)bus_hz) - 1ull) /
                         (2ull * (uint64_t)bus_hz);
    hdlyc = (half_period_counts > (uint64_t)brg) ?
            (half_period_counts - (uint64_t)brg + 2ull) : 2ull;

    if (hdlyc > NORA_I2C_HDLYC_VALUE_MASK) {
        hdlyc = NORA_I2C_HDLYC_VALUE_MASK;
    }
    return (uint32_t)hdlyc;
}

/* --------------------------------------------------------------------------
 * Generic board-adapted bus clear
 * -------------------------------------------------------------------------- */
nora_i2c_status_t nora_i2c_bus_clear(
    const nora_i2c_bus_clear_io_t *io,
    unsigned *pulse_count)
{
    unsigned pulses = 0u;
    int scl;
    int sda;

    if (pulse_count != 0) {
        *pulse_count = 0u;
    }
    if (io == 0 || io->drive == 0 || io->read == 0 || io->delay == 0 ||
        io->half_period_us == 0u) {
        return NORA_I2C_ERR_INVALID_ARG;
    }

    if (!io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL, false) ||
        !io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SDA, false)) {
        return NORA_I2C_ERR_BUS;
    }
    io->delay(io->context, io->half_period_us);

    scl = io->read(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL);
    sda = io->read(io->context, NORA_I2C_BUS_CLEAR_LINE_SDA);
    if (scl < 0 || sda < 0 || scl == 0) {
        return NORA_I2C_ERR_BUS;
    }
    if (sda != 0) {
        return NORA_I2C_OK;
    }

    /* UM10204 bus clear sends nine clocks when SDA starts Low. Do not stop at
     * the first sampled High: a client stalled in a read may legitimately put
     * a High data bit between Low bits. */
    for (pulses = 0u; pulses < 9u; ++pulses) {
        if (!io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL, true)) {
            goto bus_error;
        }
        io->delay(io->context, io->half_period_us);
        if (!io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL, false)) {
            goto bus_error;
        }
        io->delay(io->context, io->half_period_us);
        if (io->read(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL) != 1) {
            goto bus_error;
        }
    }

    /* STOP: SDA Low, release SCL, then release SDA. */
    if (!io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL, true) ||
        !io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SDA, true)) {
        goto bus_error;
    }
    io->delay(io->context, io->half_period_us);
    if (!io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL, false)) {
        goto bus_error;
    }
    io->delay(io->context, io->half_period_us);
    if (io->read(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL) != 1 ||
        !io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SDA, false)) {
        goto bus_error;
    }
    io->delay(io->context, io->half_period_us);

    if (pulse_count != 0) {
        *pulse_count = pulses;
    }
    if (io->read(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL) != 1 ||
        io->read(io->context, NORA_I2C_BUS_CLEAR_LINE_SDA) != 1) {
        return NORA_I2C_ERR_BUS;
    }
    return NORA_I2C_OK;

bus_error:
    (void)io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SCL, false);
    (void)io->drive(io->context, NORA_I2C_BUS_CLEAR_LINE_SDA, false);
    if (pulse_count != 0) {
        *pulse_count = pulses;
    }
    return NORA_I2C_ERR_BUS;
}

/* --------------------------------------------------------------------------
 * Check whether I2C instance exists on the selected device
 * -------------------------------------------------------------------------- */
bool nora_i2c_is_present(nora_i2c_instance_t inst)
{
    return nora_i2c_instance_is_present(inst);
}

/* --------------------------------------------------------------------------
 * Shared role / lifecycle state
 *
 * The master and slave engines record their role here on init/deinit so the
 * public nora_i2c_is_initialized() reflects either role. This is the only
 * module state in the common layer.
 * -------------------------------------------------------------------------- */
static nora_i2c_role_t g_role[NORA_I2C_INST_SUPPORTED_COUNT];

void nora_i2c_set_role(nora_i2c_instance_t inst,
                            nora_i2c_role_t role)
{
    if (nora_i2c_inst_is_valid(inst)) {
        g_role[inst] = role;
    }
}

nora_i2c_role_t nora_i2c_get_role(nora_i2c_instance_t inst)
{
    if (!nora_i2c_inst_is_valid(inst)) {
        return NORA_I2C_ROLE_NONE;
    }
    return g_role[inst];
}

/* --------------------------------------------------------------------------
 * Initialized query (true once init'd as either master or slave)
 * -------------------------------------------------------------------------- */
bool nora_i2c_is_initialized(nora_i2c_instance_t inst)
{
    return (nora_i2c_get_role(inst) != NORA_I2C_ROLE_NONE);
}
