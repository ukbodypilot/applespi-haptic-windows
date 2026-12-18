# Shared helpers for install.ps1 and uninstall.ps1.
$ErrorActionPreference = 'Stop'
$HwActuator  = 'SPI\VID_05AC&PID_0272&MI_03'   # Force Touch actuator
$HwTrackpad  = 'SPI\VID_05AC&PID_0272&MI_02'   # trackpad
$CertSubject = 'CN=applespi-haptic test signing'
$SvcKey      = 'HKLM:\SYSTEM\CurrentControlSet\Services\MbHaptic'
$AppDir      = Join-Path $env:ProgramFiles 'applespi-haptic'
$AppLink     = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Touchpad force settings.lnk'

if (-not ('MbhSetup' -as [type])) {
	Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class MbhSetup {
  [StructLayout(LayoutKind.Sequential)] public struct DEVINFO { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr SetupDiGetClassDevs(IntPtr g, string e, IntPtr h, int f);
  [DllImport("setupapi.dll", SetLastError=true)] public static extern bool SetupDiEnumDeviceInfo(IntPtr s, int i, ref DEVINFO d);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiGetDeviceInstanceId(IntPtr s, ref DEVINFO d, StringBuilder b, int n, out int r);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiGetDeviceRegistryProperty(IntPtr s, ref DEVINFO d, int p, out int t, byte[] b, int n, out int r);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiSetDeviceRegistryProperty(IntPtr s, ref DEVINFO d, int p, byte[] b, int n);
  [DllImport("setupapi.dll")] public static extern bool SetupDiDestroyDeviceInfoList(IntPtr s);
  [DllImport("newdev.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool UpdateDriverForPlugAndPlayDevices(IntPtr h, string id, string inf, uint f, out bool reboot);
}
"@
}

function Step($text) { Write-Host ''; Write-Host "== $text" -ForegroundColor Cyan }
function Say($text) { Write-Host "   $text" }
function Fail($text) { Write-Host "   $text" -ForegroundColor Red; exit 1 }
function Ask($question) {
	if ($script:Yes) { return $true }
	return ((Read-Host "   $question [y/N]") -match '^[yY]')
}

function Assert-Admin {
	$p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
	if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
		Fail 'Run this as Administrator (right-click, Run as administrator).'
	}
}

function Get-Dev($hw) {
	Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like "$hw\*" } | Select-Object -First 1
}

# Read or write the LowerFilters of the SPI device whose instance ID is $id.
function Use-LowerFilters([string]$id, [scriptblock]$change) {
	$SPDRP_LOWERFILTERS = 0x12
	$set = [MbhSetup]::SetupDiGetClassDevs([IntPtr]::Zero, 'SPI', [IntPtr]::Zero, 0x6)
	try {
		$d = New-Object MbhSetup+DEVINFO
		$d.cbSize = [Runtime.InteropServices.Marshal]::SizeOf($d)
		for ($i = 0; [MbhSetup]::SetupDiEnumDeviceInfo($set, $i, [ref]$d); $i++) {
			$sb = New-Object Text.StringBuilder 512; $n = 0
			[void][MbhSetup]::SetupDiGetDeviceInstanceId($set, [ref]$d, $sb, 512, [ref]$n)
			if ($sb.ToString() -ne $id) { continue }
			$buf = New-Object byte[] 2048; $t = 0; $cur = @()
			if ([MbhSetup]::SetupDiGetDeviceRegistryProperty($set, [ref]$d, $SPDRP_LOWERFILTERS, [ref]$t, $buf, 2048, [ref]$n)) {
				$cur = @(([Text.Encoding]::Unicode.GetString($buf, 0, $n)).Split([char]0) | Where-Object { $_ })
			}
			if (-not $change) { return $cur }
			$new = @(& $change $cur)
			if ($new.Count) {
				$bytes = [Text.Encoding]::Unicode.GetBytes(($new -join "`0") + "`0`0")
				$ok = [MbhSetup]::SetupDiSetDeviceRegistryProperty($set, [ref]$d, $SPDRP_LOWERFILTERS, $bytes, $bytes.Length)
			} else {
				$ok = [MbhSetup]::SetupDiSetDeviceRegistryProperty($set, [ref]$d, $SPDRP_LOWERFILTERS, $null, 0)
			}
			if (-not $ok) { throw "setting the trackpad filters failed (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))" }
			return $new
		}
		throw "device $id not found"
	} finally {
		[void][MbhSetup]::SetupDiDestroyDeviceInfoList($set)
	}
}

function Install-DriverOn($hw, $inf) {
	$reboot = $false
	if (-not [MbhSetup]::UpdateDriverForPlugAndPlayDevices([IntPtr]::Zero, $hw, $inf, 1, [ref]$reboot)) {
		throw "installing $(Split-Path $inf -Leaf) on $hw failed (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
	}
	return $reboot
}

# Both devices share mbhaptic.sys: a new copy only loads once both are stopped together.
function Restart-Devices([string[]]$ids) {
	foreach ($id in $ids) { pnputil /disable-device "$id" | Out-Null }
	[array]::Reverse($ids)
	foreach ($id in $ids) { pnputil /enable-device "$id" | Out-Null }
}

# Driver packages in the store (oemNN.inf) whose text matches $pattern.
function Find-OemInf($pattern) {
	Get-ChildItem "$env:windir\INF\oem*.inf" | Where-Object {
		(Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue) -match $pattern
	} | ForEach-Object { $_.Name }
}

function Test-TestSigning { ((bcdedit /enum '{current}') -join "`n") -match 'testsigning\s+Yes' }

function Get-SacState {
	(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
}
