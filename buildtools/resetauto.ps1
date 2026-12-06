# resetauto.ps1 - reset-only shortcut. Equivalent to:  .\buildtools\flashauto.ps1 -Reset
#
# Just type this to reset the connected board (serial + device auto-detected) and
# see the compact [reset] heartbeat log. All flashauto.ps1 parameters pass through,
# e.g.:
#   .\buildtools\resetauto.ps1                       # auto-detect the single board
#   .\buildtools\resetauto.ps1 -Serial 020085204RYN000057
#   .\buildtools\resetauto.ps1 -Verbose              # pass --verbose through to the reset tool
#
# An argument flashauto.ps1 does not declare is refused there (exit 2, nothing reset) --
# including the removed -CleanJava -- and so is an abbreviated name (-Dry for -DryRun);
# the exit code is passed on so a caller sees the refusal.
& (Join-Path $PSScriptRoot 'flashauto.ps1') -Reset @args
exit $LASTEXITCODE
