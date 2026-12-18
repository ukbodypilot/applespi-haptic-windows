# Used by Setup.exe: reports what is missing before installing.
# Exit codes: 0 ready, 10 not a supported Mac, 11 Test Mode off, 12 Smart App Control on.
. "$PSScriptRoot\lib.ps1"
if (-not (Get-Dev $HwActuator) -or -not (Get-Dev $HwTrackpad)) { exit 10 }
if (-not (Test-TestSigning)) { exit 11 }
$sac = Get-SacState
if ($sac -eq 1 -or $sac -eq 2) { exit 12 }
exit 0
