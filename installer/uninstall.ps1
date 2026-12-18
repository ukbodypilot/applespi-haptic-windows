# Removes the haptic click and puts Apple's trackpad driver back.
#   -KeepTouchpadDriver  keep mac-precision-touchpad
#   -KeepCertificate     keep the local test certificate
# Test Mode stays on; turn it off with:  bcdedit /set testsigning off  (then restart)
param([switch]$Yes, [switch]$KeepTouchpadDriver, [switch]$KeepCertificate)
. "$PSScriptRoot\lib.ps1"
Start-Transcript -Path "$env:TEMP\applespi-haptic-uninstall.log" | Out-Null
try {
Assert-Admin
$tp = Get-Dev $HwTrackpad
$act = Get-Dev $HwActuator

Step 'Removing the click listener from the trackpad'
if ($tp) {
	$f = Use-LowerFilters $tp.InstanceId { param($cur) @($cur | Where-Object { $_ -ne 'MbHaptic' }) }
	Say "trackpad filters: $($f -join ', ')"
}

Step 'Removing the haptic driver'
foreach ($inf in @(Find-OemInf 'Prov\s*=\s*"applespi-haptic"')) {
	pnputil /delete-driver $inf /uninstall /force | Out-Null
	Say "removed $inf"
}

if (-not $KeepTouchpadDriver) {
	Step 'Putting Apple''s trackpad driver back'
	foreach ($inf in @(Find-OemInf 'AmtPtpDeviceSpiKm')) {
		pnputil /delete-driver $inf /uninstall /force | Out-Null
		Say "removed $inf (mac-precision-touchpad)"
	}
	Start-Sleep 3
	$tp = Get-Dev $HwTrackpad
	if ($tp -and (@(Use-LowerFilters $tp.InstanceId) -notcontains 'AppleSPITrackpad')) {
		$apple = @(Find-OemInf 'AppleSPITrackpad') | Select-Object -First 1
		if ($apple) {
			[void](Install-DriverOn $HwTrackpad "$env:windir\INF\$apple")
			Say "reinstalled Apple's driver ($apple)"
		} else {
			Say 'Apple''s trackpad driver was not found: reinstall the Boot Camp drivers.'
		}
	}
}

Step 'Removing the settings app'
Get-Process TouchpadForceSettings, ForceTouchSettings -ErrorAction SilentlyContinue | Stop-Process -Force
Remove-Item $AppLink, "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Force Touch settings.lnk" -ErrorAction SilentlyContinue
Remove-Item $AppDir -Recurse -Force -ErrorAction SilentlyContinue
Say 'done'

Step 'Removing the service and settings'
sc.exe delete MbHaptic 2>&1 | Out-Null
Remove-Item $SvcKey -Recurse -ErrorAction SilentlyContinue
Say 'done'

if (-not $KeepCertificate) {
	Step 'Removing the test certificate'
	foreach ($store in 'My', 'Root', 'TrustedPublisher') {
		Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object Subject -eq $CertSubject | Remove-Item
	}
	Say 'done'
}

Step 'Result'
$tp = Get-Dev $HwTrackpad
if ($tp) { Say "$($tp.Status)  $($tp.FriendlyName)  (filters: $((Use-LowerFilters $tp.InstanceId) -join ', '))" }
Say 'Test Mode is still on. To turn it off: bcdedit /set testsigning off, then restart.'
} finally { Stop-Transcript | Out-Null }
