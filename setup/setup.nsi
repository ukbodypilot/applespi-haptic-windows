; Setup.exe for applespi-haptic-windows. Build: makensis -DVERSION=x.y.z.w -DSRC=<unzipped release folder> setup.nsi
Unicode true
ManifestDPIAware true
RequestExecutionLevel admin
SetCompressor /SOLID lzma

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "x64.nsh"

!define NAME "applespi-haptic"
!define FULLNAME "Force Touch click for the 12-inch MacBook"
!define UNKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\applespi-haptic-windows"
!define PS '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File'

Name "${FULLNAME}"
OutFile "${OUTFILE}"
InstallDir "$PROGRAMFILES64\applespi-haptic"
BrandingText "applespi-haptic-windows ${VERSION}"
ShowInstDetails show
ShowUninstDetails show

VIProductVersion "${VERSION}"
VIAddVersionKey "ProductName" "applespi-haptic-windows"
VIAddVersionKey "FileDescription" "${FULLNAME} - Setup"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "GPL-2.0"

!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "${FULLNAME}"
!define MUI_WELCOMEPAGE_TEXT "This installs the haptic click for the Force Touch trackpad of the 12-inch MacBook (MacBook8,1) under Boot Camp: a click when you press, a lighter tick when you let go, and a settings app for how hard to press.$\r$\n$\r$\nIt also installs mac-precision-touchpad, an open-source Precision Touchpad driver, which makes click-and-drag, scrolling and gestures work.$\r$\n$\r$\nThe driver is signed on this PC, not by Microsoft, so Windows must be in Test Mode and Smart App Control must be off. Setup checks both and asks before changing anything.$\r$\n$\r$\nThe trackpad stops for a few seconds while it installs."
!define MUI_FINISHPAGE_RUN "$INSTDIR\TouchpadForceSettings.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Open Touchpad force settings"
!define MUI_FINISHPAGE_TEXT "Done. Press the trackpad: you should feel a click.$\r$\n$\r$\nTouchpad force settings is in the Start menu."

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "${SRC}\LICENSE.txt"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
	${IfNot} ${RunningX64}
		MessageBox MB_ICONSTOP "This needs 64-bit Windows."
		Abort
	${EndIf}
	SetRegView 64
FunctionEnd

Section "Install"
	SetRegView 64
	SetOutPath "$INSTDIR\setup"
	File "${SRC}\install.ps1"
	File "${SRC}\uninstall.ps1"
	File "${SRC}\lib.ps1"
	File "${SRC}\check.ps1"
	File "${SRC}\README.md"
	File "${SRC}\LICENSE.txt"
	SetOutPath "$INSTDIR\setup\driver"
	File "${SRC}\driver\*.*"
	SetOutPath "$INSTDIR\setup\touchpad"
	File "${SRC}\touchpad\*.*"
	SetOutPath "$INSTDIR\setup\app"
	File "${SRC}\app\*.*"
	SetOutPath "$INSTDIR"

	DetailPrint "Checking this PC..."
	nsExec::Exec '${PS} "$INSTDIR\setup\check.ps1"'
	Pop $0
	${If} $0 == 10
		MessageBox MB_ICONSTOP "No 12-inch MacBook trackpad was found (Apple SPI, PID 0272).$\r$\n$\r$\nThis only works on the MacBook8,1 for now. Nothing was changed."
		RMDir /r "$INSTDIR\setup"
		RMDir "$INSTDIR"
		Abort
	${ElseIf} $0 == 11
		MessageBox MB_YESNO|MB_ICONQUESTION "Windows only loads this driver in Test Mode, because it is not signed by Microsoft. Test Mode shows a small $\"Test Mode$\" note in the corner of the desktop.$\r$\n$\r$\nTurn Test Mode on? Windows then needs a restart, and you run Setup again." IDYES tm
		RMDir /r "$INSTDIR\setup"
		RMDir "$INSTDIR"
		Abort
	tm:
		nsExec::Exec '"$SYSDIR\bcdedit.exe" /set testsigning on'
		Pop $1
		${If} $1 != 0
			MessageBox MB_ICONSTOP "Windows refused to turn on Test Mode. If Secure Boot is on, turn it off first."
			Abort
		${EndIf}
		MessageBox MB_YESNO|MB_ICONQUESTION "Test Mode is on from the next start.$\r$\n$\r$\nRestart now? Run Setup again afterwards." IDNO +2
		Reboot
		Abort
	${ElseIf} $0 == 12
		MessageBox MB_YESNO|MB_ICONEXCLAMATION "Smart App Control blocks drivers like this one, so it has to be turned off.$\r$\n$\r$\nOnce it is off, Windows cannot turn it back on without a reinstall of Windows.$\r$\n$\r$\nTurn Smart App Control off?" IDYES sac
		RMDir /r "$INSTDIR\setup"
		RMDir "$INSTDIR"
		Abort
	sac:
	${ElseIf} $0 != 0
		MessageBox MB_ICONSTOP "The check failed (code $0). Nothing was changed."
		Abort
	${EndIf}

	DetailPrint "Installing (the trackpad stops for a few seconds)..."
	nsExec::ExecToLog '${PS} "$INSTDIR\setup\install.ps1" -Yes'
	Pop $0
	${If} $0 != 0
		MessageBox MB_ICONSTOP "The install did not finish (code $0). The log is in %TEMP%\applespi-haptic-install.log."
		Abort
	${EndIf}

	WriteUninstaller "$INSTDIR\Uninstall.exe"
	WriteRegStr HKLM "${UNKEY}" "DisplayName" "${FULLNAME} (applespi-haptic)"
	WriteRegStr HKLM "${UNKEY}" "DisplayVersion" "${VERSION}"
	WriteRegStr HKLM "${UNKEY}" "Publisher" "applespi-haptic"
	WriteRegStr HKLM "${UNKEY}" "URLInfoAbout" "https://github.com/ukbodypilot/applespi-haptic-windows"
	WriteRegStr HKLM "${UNKEY}" "InstallLocation" "$INSTDIR"
	WriteRegStr HKLM "${UNKEY}" "DisplayIcon" "$INSTDIR\TouchpadForceSettings.exe"
	WriteRegStr HKLM "${UNKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
	WriteRegStr HKLM "${UNKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
	WriteRegDWORD HKLM "${UNKEY}" "NoModify" 1
	WriteRegDWORD HKLM "${UNKEY}" "NoRepair" 1
	WriteRegDWORD HKLM "${UNKEY}" "EstimatedSize" 400
SectionEnd

Function un.onInit
	SetRegView 64
FunctionEnd

Section "Uninstall"
	SetRegView 64
	DetailPrint "Removing the click and putting Apple's trackpad driver back..."
	nsExec::ExecToLog '${PS} "$INSTDIR\setup\uninstall.ps1" -Yes'
	Pop $0
	DeleteRegKey HKLM "${UNKEY}"
	Delete "$INSTDIR\Uninstall.exe"
	RMDir /r "$INSTDIR\setup"
	RMDir /r "$INSTDIR"
	DetailPrint "Test Mode is still on. To turn it off: bcdedit /set testsigning off, then restart."
SectionEnd
