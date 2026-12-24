; MICS Legacy - Windows 7/8/8.1/10/11 installer (NSIS 3.x).
;
; The legacy counterpart of installer/mics.nsi: same product, WinForms UI
; and a win7-target engine instead of Flutter. It installs per-machine
; (one UAC prompt), registers in Apps & features, and installs the
; privileged helper through the shipped engine's own `install-helper` -
; but only when no helper exists yet or the existing one already points
; at this folder. A modern MICS install owns the same MICSHelper service
; name, and silently repointing it at the legacy engine (or deleting it
; on legacy uninstall) would break that install. The ownership question
; is scripts/check-helper-ownership.ps1, embedded like the modern
; installer embeds it; -DistinguishOther separates "no helper" (0) from
; "another copy's helper" (3).
;
; Uninstall removes exactly what this installer wrote: the helper when it
; is this copy's, the shortcuts, the Apps & features entry and the known
; package files. It never RMDir /r's $INSTDIR blind - the old script did,
; which deletes whatever folder the user pointed the directory page at.
; State under %PROGRAMDATA%\MICS is kept, like the modern uninstaller.
;
; Defines (scripts/make-legacy.ps1 passes them):
;   /DARCH=x86|x64 /DVERSION=0.2.0 /DSTAGE=<stage folder> /DSCRIPTDIR=<scripts>
Unicode True
SetCompressor /SOLID lzma
!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "x64.nsh"

!ifndef ARCH
  !define ARCH "x86"
!endif
!ifndef VERSION
  !define VERSION "0.5.0"
!endif
!ifndef STAGE
  !error "STAGE must point at the assembled legacy package (pass /DSTAGE=...)"
!endif
!ifndef SCRIPTDIR
  !error "SCRIPTDIR must point at the repo's scripts folder (pass /DSCRIPTDIR=...)"
!endif

Name "MICS Legacy ${VERSION}"
OutFile "..\dist\MICS-legacy-${VERSION}-windows7-${ARCH}-setup.exe"
RequestExecutionLevel admin
ShowInstDetails show
ShowUninstDetails show
VIProductVersion "${VERSION}.0"
VIAddVersionKey "CompanyName" "KullWorks"
VIAddVersionKey "FileDescription" "MICS Legacy Setup - Machine Intel Cyber Security"
VIAddVersionKey "ProductName" "Machine Intel Cyber Security (Legacy)"
VIAddVersionKey "LegalCopyright" "(c) 2026 KullWorks"
VIAddVersionKey "FileVersion" "${VERSION}.0"

!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\MICS Legacy"
!define POWERSHELL "$SYSDIR\WindowsPowerShell\v1.0\powershell.exe"

!if "${ARCH}" == "x64"
  InstallDir "$PROGRAMFILES64\MICS Legacy"
!else
  InstallDir "$PROGRAMFILES32\MICS Legacy"
!endif

!define MUI_ICON "${__FILEDIR__}\..\assets\icons\mics.ico"
!define MUI_UNICON "${__FILEDIR__}\..\assets\icons\mics.ico"
!define MUI_BGCOLOR F2FAF7
!define MUI_TEXTCOLOR 0A2540
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  SetShellVarContext all
  ; The x64 package cannot run on 32-bit Windows, and the x86 package is
  ; the one for it. Refuse before writing anything.
  !if "${ARCH}" == "x64"
    ${IfNot} ${RunningX64}
      IfSilent +2 0
      MessageBox MB_ICONSTOP "This is the 64-bit MICS Legacy package. This PC runs 32-bit Windows, so the x86 package is the one to run."
      SetErrorLevel 2
      Abort
    ${EndIf}
  !endif
FunctionEnd

; The helper service runs as LocalSystem from $INSTDIR, so the folder
; must not be user-writable: only Program Files (the modern installer
; enforces the same rule for the same reason).
Function .onVerifyInstDir
  StrLen $0 "$PROGRAMFILES64\"
  StrCpy $1 $INSTDIR $0
  ${If} $1 == "$PROGRAMFILES64\"
    Return
  ${EndIf}
  StrLen $0 "$PROGRAMFILES32\"
  StrCpy $1 $INSTDIR $0
  ${If} $1 == "$PROGRAMFILES32\"
    Return
  ${EndIf}
  Abort
FunctionEnd

Function un.onInit
  SetShellVarContext all
FunctionEnd

Section
  SetOutPath "$INSTDIR"
  File /r "${STAGE}\*.*"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  CreateDirectory "$SMPROGRAMS\MICS Legacy"
  CreateShortcut "$SMPROGRAMS\MICS Legacy\MICS Legacy.lnk" "$INSTDIR\MICS-Legacy.exe"
  CreateShortcut "$SMPROGRAMS\MICS Legacy\Uninstall MICS Legacy.lnk" "$INSTDIR\uninstall.exe"
  CreateShortcut "$DESKTOP\MICS Legacy.lnk" "$INSTDIR\MICS-Legacy.exe"

  WriteRegStr HKLM "${UNINST_KEY}" "DisplayName" "MICS Legacy ${VERSION}"
  WriteRegStr HKLM "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINST_KEY}" "Publisher" "KullWorks"
  WriteRegStr HKLM "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\MICS-Legacy.exe"
  WriteRegStr HKLM "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINST_KEY}" "Architecture" "${ARCH}"
  WriteRegStr HKLM "${UNINST_KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKLM "${UNINST_KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKLM "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINST_KEY}" "NoRepair" 1

  ; The privileged helper, when it is ours to create. Exit 0 = no helper
  ; yet, 2 = this folder's helper (an upgrade), 3 = another copy's
  ; helper (leave it alone and say so), anything else = unreadable.
  InitPluginsDir
  SetOutPath "$PLUGINSDIR"
  File "${SCRIPTDIR}\check-helper-ownership.ps1"
  SetOutPath "$INSTDIR"
  nsExec::ExecToLog '"${POWERSHELL}" -NoProfile -ExecutionPolicy Bypass -File "$PLUGINSDIR\check-helper-ownership.ps1" -InstallDir "$INSTDIR" -DistinguishOther'
  Pop $0
  ${If} $0 == "0"
  ${OrIf} $0 == "2"
    DetailPrint "Installing the privileged helper (this is the only prompt MICS needs)..."
    nsExec::ExecToLog '"$INSTDIR\mics-engine.exe" install-helper'
    Pop $1
    ${If} $1 == "0"
      DetailPrint "The privileged helper is installed and running."
    ${Else}
      DetailPrint "WARNING: the privileged helper was not installed (exit $1) - MICS Legacy can install it later from the Hardening screen."
    ${EndIf}
  ${ElseIf} $0 == "3"
    DetailPrint "Another MICS copy owns the privileged helper on this machine; leaving it untouched. Privileged actions in MICS Legacy will use that helper."
  ${Else}
    DetailPrint "WARNING: the existing helper could not be identified (exit $0); not touching it. MICS Legacy can install or repair the helper from the Hardening screen."
  ${EndIf}
SectionEnd

Section "Uninstall"
  ; Remove the helper only when it points at this folder; another copy's
  ; helper is not this uninstaller's to delete.
  InitPluginsDir
  SetOutPath "$PLUGINSDIR"
  File "${SCRIPTDIR}\check-helper-ownership.ps1"
  nsExec::ExecToLog '"${POWERSHELL}" -NoProfile -ExecutionPolicy Bypass -File "$PLUGINSDIR\check-helper-ownership.ps1" -InstallDir "$INSTDIR" -DistinguishOther'
  Pop $0
  ${If} $0 == "2"
    nsExec::ExecToLog '"${POWERSHELL}" -NoProfile -ExecutionPolicy Bypass -File "$PLUGINSDIR\check-helper-ownership.ps1" -InstallDir "$INSTDIR" -Remove'
    Pop $1
    ${If} $1 != "0"
      DetailPrint "uninstall refused: the privileged helper could not be removed (exit $1)"
      SetErrorLevel 5
      ${IfNot} ${Silent}
        MessageBox MB_OK|MB_ICONSTOP "MICS Legacy could not remove its privileged helper, so nothing has been removed.$\r$\n$\r$\nOpen MICS Legacy, remove the helper from the Hardening screen, then run this uninstaller again."
      ${EndIf}
      Abort
    ${EndIf}
  ${ElseIf} $0 == "1"
    DetailPrint "uninstall refused: the helper check did not answer definitively (exit $0)"
    SetErrorLevel 5
    ${IfNot} ${Silent}
      MessageBox MB_OK|MB_ICONSTOP "MICS Legacy could not confirm that no privileged helper points at this copy, so nothing has been removed."
    ${EndIf}
    Abort
  ${EndIf}

  Delete "$SMPROGRAMS\MICS Legacy\MICS Legacy.lnk"
  Delete "$SMPROGRAMS\MICS Legacy\Uninstall MICS Legacy.lnk"
  RMDir "$SMPROGRAMS\MICS Legacy"
  Delete "$DESKTOP\MICS Legacy.lnk"

  ; Exactly the package this installer wrote - never a recursive delete
  ; of whatever $INSTDIR happens to name.
  RMDir /r "$INSTDIR\rules"
  Delete "$INSTDIR\mics-engine.exe"
  Delete "$INSTDIR\MICS-Legacy.exe"
  Delete "$INSTDIR\MICS-Legacy.exe.config"
  Delete "$INSTDIR\LICENSE"
  Delete "$INSTDIR\THIRD-PARTY-NOTICES"
  Delete "$INSTDIR\sbom.cdx.json"
  Delete "$INSTDIR\VERSION"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"

  DeleteRegKey HKLM "${UNINST_KEY}"
  DetailPrint "Files, shortcuts and the Apps & features entry are gone. Your state folder (audit trail, quarantine, logs) is kept - delete it by hand if you want it gone."
SectionEnd
