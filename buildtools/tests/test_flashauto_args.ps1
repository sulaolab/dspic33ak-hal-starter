# test_flashauto_args.ps1 - flashauto.ps1 / resetauto.ps1 refuse an undeclared argument
# or an abbreviated parameter name (exit 2) and call no flash/reset tool. No board, no USB, no serial monitor is touched.
#
#   pwsh -NoProfile -File buildtools\tests\test_flashauto_args.ps1      # exit 0 = PASS
#
# How "no tool was called" is shown: every run gets -ToolsDir pointing at a scratch
# directory of fake flash_pkob4 / reset_pkob4 / read_udid_pkob4 .cmd files that only
# append their name and arguments to calls.log. If a guard ever let an argument
# through, the script would call one of the fakes (never a real PKOB4 tool) and the
# log would no longer be empty. -DryRun and a fake -Serial keep the real path harmless
# as well. The positive control (-List) proves the fakes are actually being called.

$ErrorActionPreference = 'Stop'
$bt = Split-Path -Parent $PSScriptRoot
$flashauto = Join-Path $bt 'flashauto.ps1'
$resetauto = Join-Path $bt 'resetauto.ps1'

$fake = Join-Path ([IO.Path]::GetTempPath()) ("flashauto_args_" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fake | Out-Null
$log = Join-Path $fake 'calls.log'
foreach ($tool in 'flash_pkob4', 'reset_pkob4', 'read_udid_pkob4') {
    Set-Content -LiteralPath (Join-Path $fake "$tool.cmd") -Encoding ascii -Value @(
        '@echo off',
        ">>""%~dp0calls.log"" echo %~n0 %*",
        'exit /b 0')
}

$failures = 0
function Invoke-Case {
    param([string]$Name, [string]$Script, [string[]]$CaseArgs, [int]$WantExit, [bool]$WantCalls,
        [string]$WantText = 'unknown argument', [switch]$InProcess,
        [string]$Command,                 # in-process script text instead of CaseArgs: {0} = script, {1} = fake tools dir
        [string]$WantOut, [string]$RefuseOut)  # output must / must not match (checked on every case)
    if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log }
    # The harmless defaults are added only when the case does not name that parameter
    # itself (in full or abbreviated): naming one twice is a binding error (exit 1), which
    # would hide what the guard does.
    $rest = @($CaseArgs)
    $defaults = [ordered]@{ '-ToolsDir' = @($fake); '-Serial' = @('FAKE000000'); '-DryRun' = @() }
    foreach ($d in $defaults.Keys) {
        if (-not @($CaseArgs | Where-Object { $_ -like '-?*' -and $d.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count) {
            $rest += @($d) + $defaults[$d]
        }
    }
    # -File: the names are read from the process command line. In process (& script ...):
    # from the calling statement, which is the other path of the abbreviation guard.
    $all = if ($Command) {
        @('-NoProfile', '-Command', ($Command -f $Script, $fake))
    } elseif ($InProcess) {
        @('-NoProfile', '-Command', ("& '{0}' {1}; exit `$LASTEXITCODE" -f $Script, (($rest | ForEach-Object { if ($_ -like '-*') { $_ } else { "'$_'" } }) -join ' ')))
    } else { @('-NoProfile', '-File', $Script) + $rest }
    $out = & pwsh @all 2>&1 | Out-String
    $rc = $LASTEXITCODE
    $calls = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log) -join ' | ' } else { '' }
    $ok = ($rc -eq $WantExit) -and ([bool]$calls -eq $WantCalls)
    if (-not $WantCalls) { $ok = $ok -and ($out -match $WantText) }
    if ($WantOut) { $ok = $ok -and ($out -match $WantOut) }
    if ($RefuseOut) { $ok = $ok -and ($out -notmatch $RefuseOut) }
    $tag = if ($ok) { 'PASS' } else { 'FAIL' }
    "{0}  {1,-40} rc={2} calls=[{3}]" -f $tag, $Name, $rc, $calls
    if (-not $ok) {
        $script:failures++
        $out.TrimEnd() -split "`n" | Select-Object -Last 8 | ForEach-Object { "      $_" }
    }
}

Push-Location (Split-Path -Parent $bt)  # some flashauto.ps1 default -Root to the current directory
try {
    # Positive control: a declared switch reaches the (fake) tool.
    Invoke-Case 'flashauto -List calls the fake tool' $flashauto @('-List') 0 $true -RefuseOut 'abbreviated|partial'

    # Removed, invented or misspelt switches: refused before any tool runs.
    foreach ($bad in '-CleanJava', '-clean-java', '-Help', '-NoSuchSwitch') {
        Invoke-Case "flashauto $bad" $flashauto @($bad) 2 $false
        Invoke-Case "resetauto $bad" $resetauto @($bad) 2 $false
    }
    # A value left over after every declared parameter is bound.
    Invoke-Case 'flashauto -NoSuchOption value' $flashauto @('-NoSuchOption', 'value') 2 $false

    # An abbreviated name: PowerShell would expand it (-Li -> -List), the guard refuses it.
    Invoke-Case 'flashauto -List (in process) calls the fake' $flashauto @('-List') 0 $true -InProcess
    Invoke-Case 'flashauto -Li' $flashauto @('-Li') 2 $false 'abbreviated parameter'
    Invoke-Case 'flashauto -Li (in process)' $flashauto @('-Li') 2 $false 'abbreviated parameter' -InProcess
    Invoke-Case 'resetauto -Li' $resetauto @('-Li') 2 $false 'abbreviated parameter'
    Invoke-Case 'resetauto -Li (in process)' $resetauto @('-Li') 2 $false 'abbreviated parameter' -InProcess
    Invoke-Case 'flashauto -list (other letter case) is accepted' $flashauto @('-list') 0 $true

    # Spelled out, resetauto still runs (it passes -ResetOnly / -Reset and @args on).
    Invoke-Case 'resetauto -List calls the fake' $resetauto @('-List') 0 $true -RefuseOut 'abbreviated|partial'
    Invoke-Case 'resetauto -List (in process) calls the fake' $resetauto @('-List') 0 $true -InProcess -RefuseOut 'abbreviated|partial'

    # Abbreviations of other parameters, and every Reset* parameter of this repo one letter
    # short. A parameter that takes a value gets one. A prefix that is absent or ambiguous in
    # this repo is skipped: PowerShell itself refuses an ambiguous one before the script runs.
    $declared = (Get-Command $flashauto).Parameters
    $value = @{ Serial = 'FAKE000000'; ToolsDir = $fake; Hex = (Join-Path $fake 'none.hex'); UartTimeoutSec = '20'; ResetTimeoutSec = '120' }
    $abbr = @('Ser', 'Dry', 'Qui', 'He') + @($declared.Keys | Where-Object { $_ -like 'Reset?*' } | ForEach-Object { $_.Substring(0, $_.Length - 1) })
    foreach ($a in $abbr) {
        $full = @($declared.Keys | Where-Object { $_.StartsWith($a, [StringComparison]::OrdinalIgnoreCase) })
        if ($full.Count -ne 1) { continue }
        $p = $declared[$full[0]]
        $caseArgs = @("-$a")
        if ($p.ParameterType -ne [switch]) { $caseArgs += $(if ($value.ContainsKey($p.Name)) { $value[$p.Name] } else { 'x' }) }
        Invoke-Case "flashauto -$a (= -$($p.Name))" $flashauto $caseArgs 2 $false 'abbreviated parameter'
        if ($p.Name -ne 'ResetOnly') {  # resetauto passes -ResetOnly itself; a second one is a binding error
            Invoke-Case "resetauto -$a (in process)" $resetauto $caseArgs 2 $false 'abbreviated parameter' -InProcess
        }
    }

    # A hashtable splat: its keys cannot be seen, but a name typed beside it still is.
    $h = "`$h = @{{ ToolsDir = '{1}'; Serial = 'FAKE000000'; DryRun = `$true }}; "
    Invoke-Case 'flashauto -Li @h (hashtable splat)' $flashauto @() 2 $false 'abbreviated parameter' -Command ($h + "& '{0}' -Li @h; exit `$LASTEXITCODE")
    Invoke-Case 'flashauto -List @h runs, warns partial' $flashauto @() 0 $true -WantOut 'partial \(best effort\)' -Command ($h + "& '{0}' -List @h; exit `$LASTEXITCODE")
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $fake -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures) { "FAILED: $failures case(s)"; exit 1 }
'PASS: all cases'
exit 0
