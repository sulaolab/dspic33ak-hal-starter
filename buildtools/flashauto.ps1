# flashauto.ps1 - build-adjacent flash (+reset) helper, board selected by PKOB4 serial.
#
# Output: by default the flash/reset tools now print the compact [flash]/[reset]
# progress log with a 5s heartbeat (proof-of-life during long waits). Pass -Verbose to
# pass --verbose through to the tools (more detail), or -Quiet to suppress this wrapper's
# own status lines. See resetauto.ps1 for a reset-only shortcut.
#
# AN ARGUMENT THIS SCRIPT DOES NOT DECLARE IS AN ERROR, AND NOTHING IS FLASHED OR RESET.
# The param block carries no [CmdletBinding()] (it cannot: it declares its own
# -Verbose, which an advanced script already owns as a common parameter), so
# PowerShell does not refuse an unknown name itself -- it puts it into $args. The
# script used to ignore $args and run the normal flash path, so `flashauto.ps1 -Help`
# programmed the board. The guard right after the param block now stops on any $args
# entry (exit 2) before anything touches a board -- this also covers the removed
# -CleanJava switch (2026-12-05). There is still no -Help: read this header, or use
# -DryRun / -List, which are declared and safe.
#
# A PARAMETER NAME MUST BE SPELLED OUT IN FULL. PowerShell itself expands a unique
# prefix (-Ser -> -Serial, -Dry -> -DryRun), so a prefix used to run as the full
# name. A second guard (2026-12-06) reads the names as they were typed -- the process
# command line for `pwsh -File`, otherwise the calling statement, and one call frame
# up for resetauto.ps1 -- and refuses a prefix with exit 2 before anything touches a
# board. It is best effort: the keys of a hashtable splat (@h) cannot be seen, so a
# warning says the check was partial and only the names typed beside it are checked.

param(
    [switch]$Reset,
    [switch]$List,
    [switch]$DryRun,
    [switch]$Verbose,
    [switch]$Quiet,
    [string]$Serial = $env:PKOB4_SERIAL,
    [string]$Device = '',
    [string]$ResetDevice,
    [string]$Hex,
    [string]$Configuration,
    [string]$Root = (Get-Location).Path,
    [string]$ProjectDir,
    [string]$ToolsDir = $env:FLASH_RESET_TOOLS,
    [int]$ResetTimeoutSec = 120
)

# Unknown arguments: refuse before anything else runs (see the header).  Everything a
# caller passes that matches no declared parameter -- a misspelt, invented or removed
# switch such as -Help or -CleanJava, or a positional value left over once every
# declared parameter is bound -- lands in $args here.  (A bare positional value still
# binds to the first unbound declared string parameter, as before; pass every value by name.)
if ($args.Count -gt 0) {
    $declared = ($MyInvocation.MyCommand.Parameters.Keys | Sort-Object | ForEach-Object { "-$_" }) -join ' '
    [Console]::Error.WriteLine("flashauto.ps1: unknown argument(s): $($args -join ' ')")
    [Console]::Error.WriteLine("flashauto.ps1: nothing was flashed or reset. There is no -Help: read the header of this script, or use -DryRun / -List.")
    [Console]::Error.WriteLine("flashauto.ps1: declared parameters: $declared")
    exit 2
}
# PowerShell expands a unique prefix of a parameter name by itself (-Res -> -ResetOnly,
# -Ser -> -Serial) before this script runs, so the $args guard above never sees it. Read
# the names as they were typed and refuse a prefix: every parameter must be spelled out in
# full (a declared name or alias).
#   pwsh -File flashauto.ps1 ...      -> the process command line
#   .\flashauto.ps1 ... / & ... ...   -> the calling statement, parsed
#   resetauto.ps1 (@args)             -> the same, one call frame up
# This is a BEST-EFFORT guard. The keys of a hashtable splat (@h) cannot be seen, and an
# unusual call form may hide the statement. Then every name that WAS read is still checked,
# a warning says the check was partial, and the run goes on: a caller that spells its
# parameters out is never refused for the way it calls the script. "No names typed" and
# "names could not be read" are told apart by $script:FlashautoNamesPartial.
$script:FlashautoNamesPartial = $false
function Get-FlashautoTypedNames([int]$At, $Frames) {
    $inv = if ($At -lt $Frames.Count) { $Frames[$At].InvocationInfo } else { $null }
    if (-not $inv) { $script:FlashautoNamesPartial = $true; return }
    $stmt = if ($inv.PSObject.Properties['Statement']) { $inv.Statement } else { $null }
    if (-not $stmt -and $inv.Line) { $stmt = $inv.Line.Substring([Math]::Max(0, $inv.OffsetInLine - 1)) }
    if (-not $stmt) {
        $cl = [string[]]@([Environment]::GetCommandLineArgs())
        $i = [Array]::FindIndex($cl, [Predicate[string]] { param($x) $x -match '^-(?i:f|file)$' })
        if ($i -lt 0) { $script:FlashautoNamesPartial = $true; return }
        if (($i + 2) -ge $cl.Count) { return }   # -File <script> and nothing after it: no names typed
        $cl[($i + 2)..($cl.Count - 1)] | Where-Object { $_ -match '^-[A-Za-z]' } |
            ForEach-Object { ($_.Substring(1) -split ':', 2)[0] }
        return
    }
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($stmt, [ref]$null, [ref]$null)
    $cmd = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | Where-Object {
            ($inv.InvocationName -eq '&' -and $_.InvocationOperator -eq 'Ampersand') -or
            ($_.GetCommandName() -and $_.GetCommandName() -eq $inv.InvocationName) }) | Select-Object -First 1
    if (-not $cmd) { $script:FlashautoNamesPartial = $true; return }
    $cmd.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
        ForEach-Object { $_.ParameterName }
    $splat = @($cmd.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted })
    if (@($splat | Where-Object { $_.VariablePath.UserPath -ne 'args' }).Count) { $script:FlashautoNamesPartial = $true }
    if (@($splat | Where-Object { $_.VariablePath.UserPath -eq 'args' }).Count) { Get-FlashautoTypedNames ($At + 1) $Frames }
}
$typedNames = @(Get-FlashautoTypedNames 0 @(Get-PSCallStack))
if ($typedNames.Count) {
    $spelled = @{}
    foreach ($p in $MyInvocation.MyCommand.Parameters.Values) {
        $spelled[$p.Name.ToLowerInvariant()] = $p.Name
        foreach ($a in $p.Aliases) { $spelled[$a.ToLowerInvariant()] = $p.Name }
    }
    $short = @(foreach ($n in $typedNames) {
            $l = $n.ToLowerInvariant()
            if ($spelled.ContainsKey($l)) { continue }
            $full = @($spelled.Keys | Where-Object { $_.StartsWith($l) } | ForEach-Object { $spelled[$_] } | Sort-Object -Unique)
            if ($full.Count) { "-$n (= -$($full -join ' / -'))" }
        })
    if ($short.Count) {
        [Console]::Error.WriteLine("flashauto.ps1: abbreviated parameter(s): $($short -join ', ')")
        [Console]::Error.WriteLine("flashauto.ps1: nothing was flashed or reset. Spell every parameter out in full.")
        exit 2
    }
}
if ($script:FlashautoNamesPartial) {
    Write-Warning ("flashauto.ps1: the abbreviated-parameter check is partial (best effort): a hashtable splat or the call form " +
        "hides some parameter names. The names that could be read were checked; spell the rest out in full.")
}

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'hal_starter_build_state.ps1')

if ($Verbose -and $Quiet) {
    throw "Use either -Verbose or -Quiet, not both."
}

function Write-Status {
    param(
        [string]$Message
    )

    if (-not $Quiet) {
        Write-Host $Message
    }
}

function Resolve-FlashResetToolsDir {
    param(
        [string]$RequestedToolsDir,
        [string]$Root
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedToolsDir)) {
        return (Resolve-Path -LiteralPath $RequestedToolsDir).Path
    }

    $scriptToolsDir = Join-Path $PSScriptRoot '_flash_reset_tools'
    if (Test-Path -LiteralPath $scriptToolsDir) {
        return (Resolve-Path -LiteralPath $scriptToolsDir).Path
    }

    $repoToolsDir = Join-Path $Root '_flash_reset_tools'
    if (Test-Path -LiteralPath $repoToolsDir) {
        return (Resolve-Path -LiteralPath $repoToolsDir).Path
    }

    $siblingToolsDir = Join-Path (Split-Path -Parent $Root) '_flash_reset_tools'
    if (Test-Path -LiteralPath $siblingToolsDir) {
        return (Resolve-Path -LiteralPath $siblingToolsDir).Path
    }

    throw "Flash/reset tools directory not found. Expected .\buildtools\_flash_reset_tools, or set FLASH_RESET_TOOLS / pass -ToolsDir."
}

function Get-ConnectedPkob4Serials {
    param(
        [string]$FlashTool
    )

    Write-Status "Checking connected PKOB4 serials..."
    $output = & $FlashTool --list 2>&1
    if ($LASTEXITCODE -ne 0) {
        $output | Write-Host
        throw "PKOB4 list failed with exit code $LASTEXITCODE"
    }

    return @($output | ForEach-Object {
        if ($_ -match '^\s*([0-9A-Z]{10,})\s*$') {
            $matches[1]
        }
    })
}

function Resolve-Pkob4Serial {
    param(
        [string]$RequestedSerial,
        [string]$FlashTool
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedSerial)) {
        return $RequestedSerial
    }

    $serials = @(Get-ConnectedPkob4Serials -FlashTool $FlashTool)
    if ($serials.Count -eq 1) {
        Write-Status "Serial: $($serials[0]) (auto-detected)"
        return $serials[0]
    }
    if ($serials.Count -eq 0) {
        Write-Host "No connected PKOB4 serial found."
        Write-Host "Connect one target, or pass -Serial if the tool list is not available."
        exit 2
    }

    Write-Host "Multiple PKOB4 serials found. Refusing to choose a target automatically."
    Write-Host "Connected serials:"
    foreach ($serial in $serials) {
        Write-Host "  $serial"
    }
    Write-Host ""
    Write-Host "Run again with an explicit serial, for example:"
    Write-Host "  .\buildtools\flashauto.ps1 -Serial $($serials[0])"
    Write-Host "  .\buildtools\flashauto.ps1 -Reset -Serial $($serials[0])"
    exit 2
}

function Resolve-ProductionHex {
    param(
        [string]$RequestedHex,
        [string]$ProjectDir,
        [string]$Configuration
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedHex)) {
        return (Resolve-Path -LiteralPath $RequestedHex).Path
    }

    $projectName = Split-Path -Leaf $ProjectDir
    $prodDir = Join-Path $ProjectDir "dist\$Configuration\production"
    $hexPath = Join-Path $prodDir "$projectName.production.bundle.hex"
    $verifyReport = Join-Path $prodDir "$projectName.production.bundle.verify_report.txt"

    if (-not (Test-Path -LiteralPath $hexPath)) {
        Write-Status "Expected verified bundle: $hexPath"
        throw "Dual-partition bundle not found. Run buildtools\build.ps1 first."
    }
    if (-not (Test-Path -LiteralPath $verifyReport)) {
        throw "Bundle verification report not found: $verifyReport"
    }
    $reportText = [System.IO.File]::ReadAllText($verifyReport)
    if ($reportText -notmatch '(?m)^\s*PASS') {
        throw "Bundle verification is not PASS: $verifyReport. Refusing to flash."
    }
    $hashMatch = [regex]::Match($reportText, '(?im)^\s*\[INFO\]\s+bundle_sha256=([0-9a-f]{64})\s*$')
    if (-not $hashMatch.Success) {
        throw "Bundle verification report has no SHA-256 attestation: $verifyReport. Rebuild before flashing."
    }
    $actualHash = (Get-FileHash -LiteralPath $hexPath -Algorithm SHA256).Hash
    if (-not $actualHash.Equals($hashMatch.Groups[1].Value,
                                [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Bundle SHA-256 does not match its PASS report. Rebuild before flashing."
    }

    return (Resolve-Path -LiteralPath $hexPath).Path
}

function Convert-ToResetDevice {
    param(
        [string]$Device
    )

    if ($Device.StartsWith('dsPIC', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Device.Substring(5)
    }

    return $Device
}

function Invoke-CheckedExe {
    param(
        [string]$Exe,
        [string[]]$Arguments
    )

    Write-Status "==> $Exe $($Arguments -join ' ')"
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path -Leaf $Exe) failed with exit code $LASTEXITCODE"
    }
}

$repoRoot = Resolve-HalStarterRepoRoot -RequestedRoot $Root
$projectDir = Resolve-HalStarterProjectDir -RepoRoot $repoRoot -RequestedProjectDir $ProjectDir
$configurations = Get-HalStarterConfigurations -ProjectDir $projectDir
if ([string]::IsNullOrWhiteSpace($Configuration)) {
    $Configuration = Get-HalStarterActiveConfiguration -ProjectDir $projectDir -Configurations $configurations
}
$toolsDir = Resolve-FlashResetToolsDir -RequestedToolsDir $ToolsDir -Root $repoRoot
$flashTool = Join-Path $toolsDir 'flash_pkob4.cmd'
$resetTool = Join-Path $toolsDir 'reset_pkob4.cmd'

if (-not (Test-Path -LiteralPath $flashTool)) {
    throw "flash_pkob4.cmd not found: $flashTool"
}
if (-not (Test-Path -LiteralPath $resetTool)) {
    throw "reset_pkob4.cmd not found: $resetTool"
}

if ($List) {
    Write-Status "flashauto: list connected PKOB4 targets"
    Invoke-CheckedExe -Exe $flashTool -Arguments @('--list')
    return
}

if ($Reset) {
    Write-Status "flashauto: reset only"
} else {
    Write-Status "flashauto: flash + reset"
}

$serialNumber = Resolve-Pkob4Serial -RequestedSerial $Serial -FlashTool $flashTool
# A reset is an MCLR pulse and needs no device, so reset_pkob4 never checks one (it only accepts
# --device). -ResetDevice is therefore kept for existing callers but IGNORED: it is not passed on and
# nothing is checked, so a different DIM does not stop the reset. Use -Device to guard the FLASH.
if (-not [string]::IsNullOrWhiteSpace($ResetDevice)) {
    Write-Warning ("-ResetDevice $ResetDevice is ignored: a reset needs no device, so nothing is checked and " +
        "a different DIM will NOT stop the reset. Use -Device to guard the flash.")
}

Write-Status "Root: $repoRoot"
Write-Status "Project: $projectDir"
Write-Status "Tools: $toolsDir"
Write-Status "Serial: $serialNumber"

if ($Reset) {
    $resetArgs = @('--serial', $serialNumber, '--timeout', $ResetTimeoutSec)
    if ($Verbose) { $resetArgs += '--verbose' }
    if ($DryRun) { $resetArgs += '--dry-run' }
    Write-Status "Reset device: not checked (a reset needs no device)"
    Write-Status "Reset timeout: ${ResetTimeoutSec}s"
    Invoke-CheckedExe -Exe $resetTool -Arguments $resetArgs
    Write-Status "flashauto: reset completed"
    return
}

$hexPath = Resolve-ProductionHex -RequestedHex $Hex -ProjectDir $projectDir -Configuration $Configuration
Write-Status "Configuration: $Configuration"
# APP_BUILD is not part of the HEX path, so say which variation the last build of
# this configuration produced (stamped by build.ps1; unknown after an IDE build).
$builtAppBuild = Get-HalStarterBuiltPreset -ProjectDir $projectDir -Configuration $Configuration
if ($builtAppBuild) {
    Write-Status "Last build of this configuration: $builtAppBuild"
} else {
    Write-Status "Last build of this configuration: unknown (not built by build.ps1)"
}
Write-Status ("Flash device: " + $(if ($Device) { "$Device (checked against the Device ID)" } else { 'auto-detect (Device ID)' }))
Write-Status "Reset device: not checked (a reset needs no device)"
Write-Status "HEX: $hexPath"

$flashArgs = @(
    '--serial', $serialNumber,
    '--hex', $hexPath
)
if ($Device) { $flashArgs += @('--device', $Device) }
if ($Verbose) { $flashArgs += '--verbose' }
if ($DryRun) { $flashArgs += '--dry-run' }

Invoke-CheckedExe -Exe $flashTool -Arguments $flashArgs

$resetArgs = @('--serial', $serialNumber, '--timeout', $ResetTimeoutSec)

if ($Verbose) { $resetArgs += '--verbose' }
if ($DryRun) { $resetArgs += '--dry-run' }

Write-Status "Running reset after successful flash..."
Write-Status "Reset timeout: ${ResetTimeoutSec}s"
$resetStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
Invoke-CheckedExe -Exe $resetTool -Arguments $resetArgs
$resetStopwatch.Stop()
Write-Status ("Reset elapsed: {0:N1}s" -f $resetStopwatch.Elapsed.TotalSeconds)
Write-Status "flashauto: flash + reset completed"
