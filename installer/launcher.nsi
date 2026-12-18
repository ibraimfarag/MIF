; MICS launcher - Machine Intel Cyber Security, by KullWorks.
; Copyright (c) 2026 KullWorks. GPL-3.0-or-later.
; A small branded front door: install, update or repair by running the
; MICS-setup-*.exe that sits beside this launcher. It never downloads
; anything and never fakes an update: with no setup beside it, it says so.
Unicode True
!include "MUI2.nsh"
!include "nsDialogs.nsh"
!include "LogicLib.nsh"

!ifndef VERSION
  !define VERSION "0.2.0"
!endif
!ifndef OUTFILE
  !define OUTFILE "..\dist\MICS-launcher-${VERSION}-x64.exe"
!endif

Name "MICS - Machine Intel Cyber Security"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\MICS"
RequestExecutionLevel user
!define MUI_ICON "${__FILEDIR__}\..\assets\icons\mics.ico"
VIProductVersion "${VERSION}.0"
VIAddVersionKey "CompanyName" "KullWorks"
VIAddVersionKey "FileDescription" "MICS Launcher - Machine Intel Cyber Security"
VIAddVersionKey "ProductName" "Machine Intel Cyber Security"
VIAddVersionKey "LegalCopyright" "(c) 2026 KullWorks"
VIAddVersionKey "FileVersion" "${VERSION}.0"

Var SetupExe
Var InstalledExe
Var Dialog

Page custom LauncherPage
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  StrCpy $SetupExe ""
  FindFirst $0 $1 "$EXEDIR\MICS-setup-*-x64.exe"
  ${If} $1 != ""
    StrCpy $SetupExe "$EXEDIR\$1"
  ${EndIf}
  FindClose $0
  StrCpy $InstalledExe ""
  ${If} ${FileExists} "$LOCALAPPDATA\MICS\mics_app.exe"
    StrCpy $InstalledExe "$LOCALAPPDATA\MICS\mics_app.exe"
  ${ElseIf} ${FileExists} "$PROGRAMFILES64\MICS\mics_app.exe"
    StrCpy $InstalledExe "$PROGRAMFILES64\MICS\mics_app.exe"
  ${EndIf}
FunctionEnd

Function RunSetup
  ${If} $SetupExe == ""
    MessageBox MB_OK|MB_ICONINFORMATION "No MICS-setup file was found beside this launcher.$\n$\nDownload MICS-setup-${VERSION}-x64.exe from the official release, put it in the same folder, and run the launcher again."
  ${Else}
    ExecWait '"$SetupExe"'
  ${EndIf}
FunctionEnd

Function OnInstall
  Call RunSetup
FunctionEnd

Function OnRepair
  ; Repair is a clean re-run of the same signed installer over the
  ; existing copy; settings and data are kept by the installer.
  Call RunSetup
FunctionEnd

Function OnOpen
  ${If} $InstalledExe == ""
    MessageBox MB_OK|MB_ICONINFORMATION "MICS is not installed yet. Use Install / Update first."
  ${Else}
    Exec '"$InstalledExe"'
  ${EndIf}
FunctionEnd

Function LauncherPage
  nsDialogs::Create 1018
  Pop $Dialog
  ${NSD_CreateLabel} 0 0 100% 24u "MICS - Machine Intel Cyber Security"
  Pop $0
  ${NSD_CreateLabel} 0 26u 100% 24u "Install, update or repair MICS. (c) 2026 KullWorks"
  Pop $0
  ${If} $InstalledExe != ""
    ${NSD_CreateLabel} 0 52u 100% 16u "MICS is installed on this machine."
  ${Else}
    ${NSD_CreateLabel} 0 52u 100% 16u "MICS is not installed yet."
  ${EndIf}
  Pop $0
  ${NSD_CreateButton} 0 78u 100% 22u "Install / Update"
  Pop $0
  ${NSD_OnClick} $0 OnInstall
  ${NSD_CreateButton} 0 106u 100% 22u "Repair"
  Pop $0
  ${NSD_OnClick} $0 OnRepair
  ${NSD_CreateButton} 0 134u 100% 22u "Open MICS"
  Pop $0
  ${NSD_OnClick} $0 OnOpen
  nsDialogs::Show
FunctionEnd

Section
SectionEnd
