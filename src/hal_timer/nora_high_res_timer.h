#ifndef NORA_HIGH_RES_TIMER_H
#define NORA_HIGH_RES_TIMER_H

/*
 * nora_high_res_timer.h
 * --------------------------
 * Minimal free-running 32-bit high-resolution counter for profiling and short
 * interval measurement.
 *
 * The counter itself is whichever peripheral the part actually offers -- Timer2
 * where there is one, an SCCP instance on the parts that have no Timer2 -- and
 * which one it is does not reach this interface: the caller states the input
 * clock, and every count is one period of it either way.
 */

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    NORA_HIGH_RES_TIMER_OK = 0,
    NORA_HIGH_RES_TIMER_ERR_INVALID_ARG,
    NORA_HIGH_RES_TIMER_ERR_NOT_PRESENT,
    NORA_HIGH_RES_TIMER_ERR_NOT_INITIALIZED
} nora_high_res_timer_status_t;

typedef struct {
    /* Actual input clock supplied to the counter, in Hz. */
    uint32_t timer_clk_hz;
    bool run_in_idle;
} nora_high_res_timer_config_t;

/* Configure and start the counter free-running. On success, this HAL owns the
 * underlying timer peripheral until nora_high_res_timer_deinit() is called. */
nora_high_res_timer_status_t nora_high_res_timer_init(
    const nora_high_res_timer_config_t *config);

nora_high_res_timer_status_t nora_high_res_timer_deinit(void);

bool nora_high_res_timer_is_present(void);

bool nora_high_res_timer_is_initialized(void);

/* Return the raw counter value. One count is one input-clock period. Returns 0
 * when the part has no usable timer or the HAL is not initialized. */
uint32_t nora_high_res_timer_get_count(void);

/* Wraparound-safe when the measured interval is shorter than one full 32-bit
 * counter cycle. At 100 MHz, one cycle is about 42.95 seconds. */
uint32_t nora_high_res_timer_elapsed_count(uint32_t start_count);

/* Convert raw counts to integer microseconds. The result is truncated and
 * saturates to UINT32_MAX if the converted value does not fit in uint32_t. */
uint32_t nora_high_res_timer_count_to_us(uint32_t count);

/* Convert raw counts to 0.1 us units. For example, 1234 means 123.4 us.
 * The result is truncated and saturates to UINT32_MAX if the converted value
 * does not fit in uint32_t. This uses 64-bit division; prefer storing raw
 * counts in ISRs and converting them later in foreground/status code. */
uint32_t nora_high_res_timer_count_to_us_x10(uint32_t count);

/* Return elapsed time from a saved count in integer microseconds. */
uint32_t nora_high_res_timer_elapsed_us(uint32_t start_count);

/* Return elapsed time from a saved count in 0.1 us units. */
uint32_t nora_high_res_timer_elapsed_us_x10(uint32_t start_count);

/*
 * The divisor every count_to_*() uses, and a way to CORRECT it against a better
 * reference than the one init() was handed.
 *
 * init() is told the clock the caller BELIEVES is feeding the timer -- typically
 * Fcy computed from a nominal oscillator frequency. When that oscillator is not
 * an accurate reference, every absolute microsecond figure is off by the same
 * ratio (ratios of two timings are unaffected). A caller that has a genuine
 * frequency reference, such as an audio crystal, can hand back a measured clock.
 * The counter itself is NOT touched: only the divisor changes, so intervals
 * already timed stay comparable and nothing is discontinuous except the scale.
 *
 * nora_high_res_timer_clk_hz() returns the current divisor, 0 before init().
 * set_clk_hz() refuses 0 (the "unknown clock" sentinel) with ERR_INVALID_ARG and
 * refuses to run before init() with ERR_NOT_INITIALIZED. Deliberately no band
 * check: this HAL cannot know what is plausible; the caller that owns the
 * reference can. Same contract and names as the dsPIC33CK NORA HAL.
 */
uint32_t nora_high_res_timer_clk_hz(void);
nora_high_res_timer_status_t nora_high_res_timer_set_clk_hz(uint32_t clk_hz);

#ifdef __cplusplus
}
#endif

#endif /* NORA_HIGH_RES_TIMER_H */
