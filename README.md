# applespi-haptic for Windows: the Force Touch click under Boot Camp

Under Windows (Boot Camp), the Force Touch trackpad of the 12-inch MacBook
registers a press but never clicks back: Apple's Boot Camp drivers leave the
trackpad's actuator without a driver. This driver gives it one. When you press,
the actuator plays a click; when you let go, a lighter tick, the way macOS does.
You can also choose how hard you have to press.

This is the Windows sibling of
[applespi-haptic](https://github.com/ukbodypilot/applespi-haptic), which does
the same on Linux.

**Tested on:** MacBook8,1 (12-inch, Early 2015), Windows 11 25H2, with
[mac-precision-touchpad](https://github.com/imbushuo/mac-precision-touchpad)
2105-3979 as the trackpad driver.

## Which Macs

| Mac | Model ID | Status |
|---|---|---|
| MacBook 12-inch, Early 2015 | MacBook8,1 | **Works** (tested) |
| MacBook 12-inch, 2016 and 2017 | MacBook9,1, MacBook10,1 | Unknown: the installer checks and stops if the trackpad is not supported |
| MacBook Pro, 2016 to 2019 | MacBookPro13,x to 15,x | Not yet: different trackpad IDs. Testers wanted, please open an issue |

To see your model ID in Windows, run this in PowerShell:
`(Get-CimInstance Win32_ComputerSystem).Model`

The installer looks for the trackpad itself (Apple SPI `VID_05AC&PID_0272`)
and changes nothing on a Mac without it.

## How it works

One small kernel driver (`mbhaptic.sys`, plain WDM) with two roles:

- **Actuator driver** for Apple SPI interface 3 (`SPI\VID_05AC&PID_0272&MI_03`).
  It puts the actuator in host-controlled mode (feature report `0x21` = 1) and
  plays the click waveform (output report `0x53`), sent to Apple's SPI bus
  driver with `IOCTL_HID_WRITE_REPORT`.
- **Lower filter** on the trackpad, interface 2 (`MI_02`), directly above
  Apple's SPI bus driver. It watches the raw trackpad frames. Byte 1 is the
  "clicked" bit, and each finger reports a pressure. On every press and release
  it asks the actuator side to play the click.

With `click_pressure` set, the filter decides "clicked" itself from the total
finger pressure, and rewrites the clicked bits in the frame. The touchpad
driver above it, and so Windows, then clicks at that pressure too.

The trackpad stack:

```
mshidkmdf
AmtPtpDeviceSpiKm   mac-precision-touchpad (Precision Touchpad, click-drag, gestures)
MbHaptic            this driver: reads (and optionally rewrites) the click bit
Apple SPI bus driver
```

## Settings

Open **Touchpad force settings** from the Start menu (it asks for
Administrator). It has a slider for how hard to press, with Light / Medium /
Firm presets and a readout of how hard your last press was, plus strength,
softness and the release tick. Changes apply from your next click.

The settings live in
`HKLM\SYSTEM\CurrentControlSet\Services\MbHaptic\Config`, all DWORDs, and
can also be set there directly. The driver re-reads them after every click.

| Value | Default | Meaning |
|---|---|---|
| `enabled` | 1 | 0 turns the click off |
| `strength` | 150 | click strength, 0 to 255 |
| `softness` | 32 | 0 to 255; higher is softer |
| `release` | 1 | play a lighter tick on release |
| `click_pressure` | 0 | 0: the trackpad decides when it clicks (at about 128). Otherwise the pressure that makes a click: about 90 light, 128 medium, 200 firm |
| `release_percent` | 50 | with `click_pressure`, the click lets go below this share of it |

Counters for troubleshooting are in `...\MbHaptic\Parameters`.

## Requirements and the catch

Windows only loads kernel drivers signed by Microsoft, unless **Test Mode** is
on. This driver is signed with a test certificate made on your own machine, so
it needs:

- Test Mode (`bcdedit /set testsigning on`, then reboot; Secure Boot must be
  off, which it is on a Boot Camp Mac). Windows shows a "Test Mode" watermark.
- **Smart App Control off** (Windows 11). It blocks test-signed drivers, and it
  can't be turned back on without reinstalling Windows.

## Install

1. Download `applespi-haptic-windows-setup-1.2.0.0.exe` from
   [Releases](https://github.com/ukbodypilot/applespi-haptic-windows/releases/latest)
   and run it.
2. If Test Mode is off, Setup offers to turn it on; restart and run it again.
   If Smart App Control is on, it explains and asks before turning it off.
3. Press the trackpad. **Touchpad force settings** is in the Start menu.

Setup signs the driver with a certificate it makes on your PC, installs it,
installs mac-precision-touchpad 2105-3979 (bundled unchanged, Microsoft-signed)
as the trackpad driver, and puts the click listener under it. To remove it all,
uninstall **Force Touch click for the 12-inch MacBook** in Settings → Apps:
that also puts Apple's trackpad driver back. Test Mode stays on; turn it off
with `bcdedit /set testsigning off` and a restart.

**Without Setup:** the zip from the same release has the same files. Unzip it
and double-click `install.cmd` (`uninstall.cmd` to remove). From an
Administrator PowerShell, `.\install.ps1 -ClickPressure 200` sets a firm
click, and `-NoTouchpadDriver` keeps Apple's trackpad driver.

## Building

On Linux with mingw-w64, Mono, NSIS and bsdtar: `./build.sh` builds the
driver, `./make-release.sh` makes the zip and Setup.exe in `dist/`.

## Credits

- The click waveform comes from Asahi Linux
  ([AsahiLinux/linux#573](https://github.com/AsahiLinux/linux/pull/573)).
- The SPI frame layout and the Precision Touchpad driver are from
  [imbushuo/mac-precision-touchpad](https://github.com/imbushuo/mac-precision-touchpad).
- The actuator protocol was worked out for
  [applespi-haptic](https://github.com/ukbodypilot/applespi-haptic) on Linux.

## Licence

GPL-2.0, like the Linux driver.
