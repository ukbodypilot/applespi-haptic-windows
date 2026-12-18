# Installs the Force Touch haptic click for the 12-inch MacBook under Windows.
#   -Yes                answer yes to every question
#   -ClickPressure N    how hard to press for a click (0 = the trackpad decides;
#                       about 90 light, 128 medium, 200 firm)
#   -NoTouchpadDriver   keep the current trackpad driver (drag will not work with Apple's)
param([switch]$Yes, [int]$ClickPressure = -1, [switch]$NoTouchpadDriver)
. "$PSScriptRoot\lib.ps1"
Start-Transcript -Path "$env:TEMP\applespi-haptic-install.log" | Out-Null
try {
Assert-Admin

Step 'Checking the hardware'
$act = Get-Dev $HwActuator
$tp = Get-Dev $HwTrackpad
if (-not $act -or -not $tp) {
	Fail 'No 12-inch MacBook trackpad found (SPI\VID_05AC&PID_0272). Is Apple''s Boot Camp driver set installed?'
}
Say "trackpad: $($tp.FriendlyName)"

Step 'Test Mode'
if (Test-TestSigning) {
	Say 'on'
} else {
	Say 'Windows only loads this driver in Test Mode, because it is not signed by Microsoft.'
	Say 'Test Mode shows a small "Test Mode" note in the corner of the desktop.'
	if (-not (Ask 'Turn Test Mode on now?')) { Fail 'Nothing was changed.' }
	bcdedit /set testsigning on | Out-Null
	if ($LASTEXITCODE -ne 0) { Fail 'bcdedit refused. If Secure Boot is on, turn it off first.' }
	Say 'Test Mode is on from the next start. Restart Windows, then run the installer again.' 
	exit 2
}

Step 'Smart App Control'
$sac = Get-SacState
if ($sac -eq 1 -or $sac -eq 2) {
	Say 'Smart App Control blocks drivers like this one.'
	Say 'Once it is off, Windows cannot turn it back on without a reinstall.'
	if (-not (Ask 'Turn Smart App Control off?')) { Fail 'Nothing was changed.' }
	Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' VerifiedAndReputablePolicyState 0
	CiTool.exe --refresh --json | Out-Null
	Say 'off'
} else {
	Say 'off'
}

Step 'Signing the driver with a certificate made on this PC'
$cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq $CertSubject | Select-Object -First 1
if (-not $cert) {
	$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $CertSubject -CertStoreLocation Cert:\LocalMachine\My `
		-KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(20)
	Say 'made a new certificate'
}
$cer = Join-Path $env:TEMP 'applespi-haptic-test.cer'
Export-Certificate -Cert $cert -FilePath $cer | Out-Null
foreach ($store in 'Root', 'TrustedPublisher') { Import-Certificate -FilePath $cer -CertStoreLocation "Cert:\LocalMachine\$store" | Out-Null }
Remove-Item $cer
$stage = Join-Path $env:TEMP "applespi-haptic-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
New-Item -ItemType Directory $stage | Out-Null
Copy-Item "$PSScriptRoot\driver\mbhaptic.sys", "$PSScriptRoot\driver\mbhaptic.inf" $stage
if ((Set-AuthenticodeSignature "$stage\mbhaptic.sys" -Certificate $cert -HashAlgorithm SHA256).Status -ne 'Valid') { Fail 'signing the driver failed' }
$cat = Join-Path $env:TEMP 'mbhaptic.cat'
New-FileCatalog -Path $stage -CatalogFilePath $cat -CatalogVersion 2 | Out-Null
Move-Item $cat "$stage\mbhaptic.cat" -Force
if ((Set-AuthenticodeSignature "$stage\mbhaptic.cat" -Certificate $cert -HashAlgorithm SHA256).Status -ne 'Valid') { Fail 'signing the catalog failed' }
Say 'signed'

Step 'Installing the haptic driver'
[void](Install-DriverOn $HwActuator "$stage\mbhaptic.inf")
Say 'done'

if (-not $NoTouchpadDriver) {
	Step 'Installing the Precision Touchpad driver (mac-precision-touchpad)'
	[void](Install-DriverOn $HwTrackpad "$PSScriptRoot\touchpad\AmtPtpDevice.inf")
	Say 'done'
}

Step 'Adding the click listener under the trackpad driver'
$filters = Use-LowerFilters $tp.InstanceId { param($cur) @('MbHaptic') + @($cur | Where-Object { $_ -ne 'MbHaptic' }) }
Say "trackpad filters: $($filters -join ', ')"

if (-not (Test-Path "$SvcKey\Config")) { New-Item "$SvcKey\Config" | Out-Null }
if ($ClickPressure -ge 0) {
	Set-ItemProperty "$SvcKey\Config" click_pressure $ClickPressure -Type DWord
	Say "click pressure: $ClickPressure"
}

Step 'Installing the Touchpad force settings app'
New-Item -ItemType Directory $AppDir -Force | Out-Null
Get-Process TouchpadForceSettings, ForceTouchSettings -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 500
# Earlier name of the app (1.1 test builds)
Remove-Item "$AppDir\ForceTouchSettings.exe", "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Force Touch settings.lnk" -ErrorAction SilentlyContinue
Copy-Item "$PSScriptRoot\app\TouchpadForceSettings.exe" $AppDir -Force
$sh = (New-Object -ComObject WScript.Shell).CreateShortcut($AppLink)
$sh.TargetPath = "$AppDir\TouchpadForceSettings.exe"
$sh.Description = 'Touchpad force and click settings'
$sh.Save()
# The app asks for Administrator itself. Undo the extra write access that the
# 1.1 test build gave to Users.
$acl = Get-Acl "$SvcKey\Config"
$users = New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-545'
$acl.PurgeAccessRules($users)
Set-Acl "$SvcKey\Config" $acl
Say 'Start menu: Touchpad force settings'

Step 'Restarting the trackpad (it stops for a few seconds)'
Remove-Item "$SvcKey\Parameters" -Recurse -ErrorAction SilentlyContinue
Restart-Devices @($tp.InstanceId, $act.InstanceId)
$ok = $false
for ($i = 0; $i -lt 20 -and -not $ok; $i++) {
	Start-Sleep -Milliseconds 500
	$p = Get-ItemProperty "$SvcKey\Parameters" -ErrorAction SilentlyContinue
	$ok = $p.actuator_started -eq 1 -and $p.added_trackpad -eq 1
}
$devs = Get-PnpDevice -InstanceId $tp.InstanceId, $act.InstanceId
$devs | ForEach-Object { Say "$($_.Status)  $($_.FriendlyName)" }
Remove-Item $stage -Recurse -ErrorAction SilentlyContinue

if ($ok -and -not ($devs | Where-Object Status -ne 'OK')) {
	Write-Host ''
	Write-Host '   Installed. Press the trackpad: you should feel a click.' -ForegroundColor Green
	Write-Host '   Settings: HKLM\SYSTEM\CurrentControlSet\Services\MbHaptic\Config (see README)'
} else {
	Fail "Something did not start. A restart of Windows may finish it. Log: $env:TEMP\applespi-haptic-install.log"
}
} finally { Stop-Transcript | Out-Null }
