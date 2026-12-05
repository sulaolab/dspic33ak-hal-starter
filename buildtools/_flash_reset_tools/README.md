# PKOB4 Flash / Reset Tools (Python, Java-free)

Command-line tools for flashing, resetting and reading the UDID of a dsPIC33AK
Curiosity board through its on-board PKOB4 debugger, **without opening MPLAB X
IDE**. The board is **selected by PKOB4 serial number**, so you can operate on
exactly one target even with several boards connected at once. Well suited to
driving a build -> flash -> reset -> observe loop from a script or an AI agent.

This version talks to the PKOB4 directly over USB (GEN4 protocol, WinUSB via
libusb). It replaces the three 35 MB Java-driving executables that used to be
vendored here (`flash_pkob4.exe`, `reset_pkob4.exe`, `read_udid_pkob4.exe`,
which drove MPLAB X `mdb` / `ipecmdboost`). The options and exit codes are
unchanged, so existing command lines keep working.

The **source of truth** is <https://github.com/sulaolab/pkob4-flash-reset>
(MIT-0). The copy in this folder is vendored so that a fresh clone can use it
as-is; it is not needed to build the firmware.

| Tool (Windows `.cmd`; POSIX shim has no extension) | Role |
| --- | --- |
| `flash_pkob4.cmd` / `flash_pkob4` | **Flash** (programs a HEX). `--reset-after-flash` releases the target from reset after a successful flash. |
| `reset_pkob4.cmd` / `reset_pkob4` | **Reset only** (release-from-reset). Does not flash. |
| `read_udid_pkob4.cmd` / `read_udid_pkob4` | **UDID read only** (the die's 128-bit Unique Device ID). Does not program flash, but the target is reset, so the CDC console drops briefly. |

The `.cmd` files are for PowerShell / cmd. The extension-less files are POSIX
`sh` shims for bash / git-bash (kept LF via `.gitattributes`). All of them run
`pkob4_cli.py` (package `pkob4/`). Set `PKOB4_PYTHON` to use a Python other than
the `python` on `PATH`.

## Requirements

- Windows, Python 3.10+, and the three packages in `requirements.txt`
  (pyusb, libusb-package, intelhex):

  ```powershell
  python -m pip install -r buildtools\_flash_reset_tools\requirements.txt
  ```

- MPLAB X installed as before. The GEN4 scripts are read **at run time** from
  the installed PKOB4 tool pack (`PKOB4_TP/<ver>/firmware/scripts.xml`) and the
  memory map from the installed dsPIC33AK DFPs. The first run extracts them
  (about 12 s) into `%LOCALAPPDATA%\pkob4tool`. Nothing Microchip-authored is
  shipped in this repository. **Java is not used.**

## Board serial numbers

Known boards of this project (PKOB4 serial):

| Board | PKOB4 serial |
| --- | --- |
| Board A | `020085204RYN000318` |
| Board B | `020085204RYN001164` |
| Board C | `020085204RYN000057` |

> Operate only on your own connected board. Do not run this against a board
> someone else is using. Do not select a board by index (it depends on
> connection order): **always specify `--serial`**.

When you do not know the serial, `--list` shows the connected PKOB4 serials
(USB enumeration only -- **instant and harmless**, it never touches a target):

```powershell
.\buildtools\_flash_reset_tools\reset_pkob4.cmd --list      # flash_pkob4.cmd --list also works
# Connected PKOB4 serial(s): 1
#   <PKOB4_SERIAL>
```

`--list --probe --serial <SN>[,<SN>]` additionally connects to the named boards
and shows each one's device name and Device Id. **This resets those boards** and
drops their CDC console briefly, so use it only on a board that is yours.
`--probe` now **requires `--serial`**; `--probe-all` is the explicit opt-in for
probing every connected board (which resets all of them, including boards other
people may be using).

## Usage

Run from the repository root (PowerShell):

```powershell
.\buildtools\_flash_reset_tools\flash_pkob4.cmd --serial <PKOB4_SERIAL> --hex C:\path\to\your.production.hex [--reset-after-flash] [--fast] [--backup-before OUT.hex]
.\buildtools\_flash_reset_tools\reset_pkob4.cmd --serial <PKOB4_SERIAL>
.\buildtools\_flash_reset_tools\read_udid_pkob4.cmd --serial <PKOB4_SERIAL>
```

From bash use the extension-less names:

```sh
buildtools/_flash_reset_tools/flash_pkob4 --serial <PKOB4_SERIAL> --hex path/to/your.production.hex --reset-after-flash
buildtools/_flash_reset_tools/reset_pkob4 --serial <PKOB4_SERIAL>
```

Main options:

```text
--list            List the connected PKOB4 serials and exit (instant, harmless)
--probe           With --list: also connect and show device name + Device Id
                  (requires --serial SN[,SN]; this RESETS those boards)
--serial  <sn>    PKOB4 serial (required for every operation on a board)
--hex     <path>  HEX file to program (flash only)
--device  <dev>   Optional everywhere; the chip is always identified from its Device
                  ID (see "Device type" below). flash / UDID: an optional guard.
                  reset: accepted and NOT checked (a plain MCLR pulse).
--reset-after-flash
                  Release the target from reset after a successful flash
--fast            Flash only: erase just the pages the HEX touches (faster).
                  Refuses if the configuration words on the chip differ from the HEX.
--backup-before <OUT.hex>
                  Flash only: read the whole chip into OUT.hex first
--retry   <n>     Retry count on failure (default: flash 0, reset 1, udid 1)
--verbose         More detail
--dry-run         Show what would happen, without touching the target
-h, --help        Usage
```

Accepted for command-line compatibility and **ignored**: `--timeout`,
`--warm-timeout`, `--cold-timeout`, `--reset-device`.
Any other option is **refused** (exit 1, no PKOB4 is opened) -- including the
removed Java options `--check-java`, `--shutdown-boost`, `--clean-java`.

### Device type (`--device`)

The PKOB4 does not know which chip is on the DIM (it only knows the base board), so the
tool reads the **Device ID over ICSP** (about 0.3 s, resets the target) and looks the
name up in the installed DFPs. `--device` is therefore never needed:

- `flash_pkob4`: omit it and the detected device is printed (`auto-detected from the
  Device ID`). Give it (`dsPIC33AK512MPS512` or `33AK512MPS512`, any case) as a
  **guard**: if the Device ID names another chip, the flash is refused (exit 3) before
  anything is erased, and the target is released so the old image keeps running. Use it
  to stop an image built for one chip from going onto a swapped DIM.
- `read_udid_pkob4`: the same optional guard.
- `reset_pkob4`: **`--device` is accepted and not checked.** A reset is an MCLR pulse
  that needs no device (the old exe needed a token only because the Java IPECMDBoost it
  drove did), so a wrong device name after a DIM swap can no longer fail a reset.

### UDID read

The UDID is a die-unique 128-bit ID. It is distinct from the **PKOB4 serial**
(the debugger's ID) and from **DEVID** (the part-number ID), and identifies an
individual board.

```powershell
.\buildtools\_flash_reset_tools\read_udid_pkob4.cmd --serial <PKOB4_SERIAL>
# UDID1=<UDID1>
# UDID2=<UDID2>
# UDID3=<UDID3>
# UDID4=FFFFFFFF
# UDID128=<UDID128>
# Serial: <PKOB4_SERIAL>
# Device: dsPIC33AK512MPS512
```

`UDID128` is UDID4..UDID1 concatenated from the high word down (the same form
the firmware's boot banner prints). Two boards from the same lot often share
UDID1/UDID2 (lot/wafer) and differ only in UDID3 (the die's X/Y position), so
distinguish boards by the full 128 bits, not a prefix.

### Typical flow

```powershell
.\buildtools\_flash_reset_tools\flash_pkob4.cmd --serial <PKOB4_SERIAL> --hex C:\path\to\your.production.hex --reset-after-flash
```

## Output and exit codes

The tools print compact progress lines (`[flash] ...`, `[reset] ...`) and a final
summary such as `[flash] done: ... exit=0`. A script should rely on the **exit
code**, not on the text.

| exit | meaning |
|---|---|
| 0 | ok |
| 1 | invalid arguments (including `--probe` without `--serial`, and a negative or non-numeric `--retry`) |
| 2 | not found: PKOB4 serial, HEX file, MPLAB packs (`scripts.xml` / DFP), Python package |
| 3 | operation failed: no PKOB4 connected for `--list`, device mismatch, HEX outside the chip's memory map or empty (checked before anything is erased), erase/verify failure, script error, every probe failed |
| 5 | unexpected exception |
| 6 | the target may have been left held in reset: ExitTMOD / MCLR release failed, either after the operation succeeded or while another error was being handled (the message then quotes that original error). Not retried; replug or power-cycle the board. For `read_udid_pkob4` the UDID is still printed. For `--probe`, one board that could not be released gives exit 6 even if the others read fine |

Default `--retry`: flash 0, reset 1, udid 1 (as before). A failed attempt after ICSP
entry always leaves ICSP and releases the target, and a failed data transfer ends the
GEN4 session, before the error is reported. This includes a lost `EnterTMOD_LV` or
`HoldMCLR` reply (the PKOB4 may have executed the command although the answer never
arrived, so the target may already be in ICSP or held in reset): `ExitTMOD` and the MCLR
release are still attempted, and reset's MCLR pulse releases MCLR even if the `HoldMCLR`
reply is lost. If that cleanup fails too, the exit is 6 (not retried) and the message
quotes the original error. The old exit code 4 (still timed out
after retries) is no longer returned: there is no per-attempt timeout and no Java
server.

## Behaviour

- Every operation that touches the target **resets it** (ICSP entry holds
  MCLR). An open CDC console drops briefly and must be reconnected -- this is
  expected.
- `flash` default = chip erase + program memory + configuration words + full
  verify (what `mdb program` did). The target is left **held in reset** unless
  `--reset-after-flash` is given.
- Before anything is erased, **every HEX segment is checked against the chip's memory
  map** from the installed DFP (reset + vector + code sectors, or one configuration
  sector). A HEX with an address outside it (address 0, the OTP / unique-ID zones, a gap
  between sectors) is refused with exit 3 and nothing is erased or written. A HEX with no
  data at all is refused the same way, before the board is even opened. The device
  list is cached per DFP version and cache-layout version (`devices_v2_*.json` under
  `%LOCALAPPDATA%\pkob4tool`).
- Writing to stdout / stderr never aborts an operation (a closed pipe is tolerated), so
  a caller that stops reading the output cannot turn a good flash into a failure.
- No power command is ever sent (Curiosity boards are self-powered; the target
  Vdd must read >= 2.7 V).
- Stale replies are drained on open and close (a left-over zero-length packet
  would make a later mdb/ipecmd run fail).
- Measured on a dsPIC33AK512MPS512 (2026-11-30): UDID 1.3 s, reset 0.9 s, flash
  11.7 s (chip erase) / 7.7 s (`--fast`), against 45 s / 15-30 s / 40 s with the
  old Java path.

## Troubleshooting

- **Fails while MPLAB X IDE / IPE has the same PKOB4 open**: the IDE holds the
  debugger. Close it first.
- **Python or a package is missing (exit 2)**: run the `pip install` command in
  *Requirements*; check that `python` is on `PATH`, or set `PKOB4_PYTHON`.
- **Target Vdd below 2.7 V / no target**: check the board's power and that the
  right PKOB4 serial was given (`--list`).
- **Operating on the wrong board with more than one connected**: you forgot
  `--serial`. Always pass it.

## Notes

- This folder replaces the retired `flash_pkob4.exe`, `reset_pkob4.exe` and
  `read_udid_pkob4.exe` (35 MB each, Java-driving). They are no longer tracked
  here; git history still contains them.
- A normal firmware build does not need these tools.
