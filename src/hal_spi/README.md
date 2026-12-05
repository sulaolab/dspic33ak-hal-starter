# Blocking 8-bit SPI Host

The board prepares the input clock and PPS. The device driver owns CS/reset.
The SPI HAL selects the module clock and owns transfer/error recovery.

For dsPIC33AK, select `NORA_SPI_CLOCK_GENERATOR` (or `NORA_SPI_CLOCK_DEFAULT`,
which means the generator on this backend) and supply the CLKGEN9 frequency
in `peripheralClockHz`. Host operation from the peripheral bus is rejected:
DS80001162E erratum 27 affects A1/A2 regardless of mode or pin routing.
Zero-initialized configs select the generator; callers assigning individual
fields must also initialize `clockSource`. This is a source-level API extension.

`targetSckHz` is an upper limit. BRG is rounded up so the resulting SCK does not
exceed it. A limit below the BRG range is rejected. Clock-tree changes require
the board to update the supplied input frequency and reinitialize the SPI.

`timeoutCount` bounds each status wait, renewed for each byte, and is not a
time duration or whole-buffer deadline. Zero retains the legacy unbounded wait.
TIMEOUT/OVERFLOW stop the module and latch `recoveryRequired`. After raising CS,
call `nora_spi_recover()` to reinitialize the stopped SPI using its retained
configuration. This does not reset the external device. `clear_error()` cannot
clear the recovery latch. Successful transfer plus `wait_done_ex()` establishes
the normal safe-to-release-CS boundary.

Zero-initialize each handle before its first use (`nora_spi_handle_t handle = {0};`
or static storage). Recompile callers when upgrading: the handle and config
structures have grown, so objects compiled against the old header are incompatible.
Host contract and fault-path checks do not model electrical timing, silicon
errata, peripheral side effects, or external-device recovery; those require
target builds and hardware checks.
