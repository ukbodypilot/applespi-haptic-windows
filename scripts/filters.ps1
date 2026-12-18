param([ValidateSet('add','remove','show')][string]$Action='show')
Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class SDI {
  [StructLayout(LayoutKind.Sequential)] public struct SP_DEVINFO_DATA { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr SetupDiGetClassDevs(IntPtr g, string e, IntPtr h, int f);
  [DllImport("setupapi.dll", SetLastError=true)] public static extern bool SetupDiEnumDeviceInfo(IntPtr s, int i, ref SP_DEVINFO_DATA d);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiGetDeviceInstanceId(IntPtr s, ref SP_DEVINFO_DATA d, StringBuilder b, int n, out int r);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiGetDeviceRegistryProperty(IntPtr s, ref SP_DEVINFO_DATA d, int p, out int t, byte[] b, int n, out int r);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool SetupDiSetDeviceRegistryProperty(IntPtr s, ref SP_DEVINFO_DATA d, int p, byte[] b, int n);
  [DllImport("setupapi.dll")] public static extern bool SetupDiDestroyDeviceInfoList(IntPtr s);
}
"@
$SPDRP_LOWERFILTERS = 0x12
$set = [SDI]::SetupDiGetClassDevs([IntPtr]::Zero, 'SPI', [IntPtr]::Zero, 0x6)  # PRESENT|ALLCLASSES
$d = New-Object SDI+SP_DEVINFO_DATA; $d.cbSize = [Runtime.InteropServices.Marshal]::SizeOf($d)
for ($i = 0; [SDI]::SetupDiEnumDeviceInfo($set, $i, [ref]$d); $i++) {
  $sb = New-Object Text.StringBuilder 512; $r = 0
  [void][SDI]::SetupDiGetDeviceInstanceId($set, [ref]$d, $sb, 512, [ref]$r)
  $id = $sb.ToString()
  if ($id -notlike 'SPI\VID_05AC&PID_0272&MI_02*') { continue }
  $buf = New-Object byte[] 1024; $t = 0
  $cur = @()
  if ([SDI]::SetupDiGetDeviceRegistryProperty($set, [ref]$d, $SPDRP_LOWERFILTERS, [ref]$t, $buf, 1024, [ref]$r)) {
    $cur = ([Text.Encoding]::Unicode.GetString($buf, 0, $r)).Split([char]0) | ? { $_ }
  }
  "device $id"; "before: $($cur -join ', ')"
  $new = $cur | ? { $_ -ne 'MbHaptic' }
  if ($Action -eq 'add') { $new = @('MbHaptic') + $new }
  if ($Action -ne 'show') {
    $bytes = [Text.Encoding]::Unicode.GetBytes((($new -join "`0") + "`0`0"))
    $ok = [SDI]::SetupDiSetDeviceRegistryProperty($set, [ref]$d, $SPDRP_LOWERFILTERS, $bytes, $bytes.Length)
    "set ok=$ok err=$([Runtime.InteropServices.Marshal]::GetLastWin32Error())"
    "after:  $($new -join ', ')"
    pnputil /restart-device "$id" 2>&1 | Select-Object -Last 1
    Start-Sleep 3
    $p = Get-PnpDevice -InstanceId $id; "trackpad: $($p.Status) problem $((Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_ProblemCode).Data)"
  }
}
[void][SDI]::SetupDiDestroyDeviceInfoList($set)
