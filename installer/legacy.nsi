Unicode True
Name "MICS Legacy"
OutFile "..\dist\MICS-legacy-${VERSION}-windows7-${ARCH}-setup.exe"
InstallDir "$PROGRAMFILES\MICS Legacy"
RequestExecutionLevel admin
Page directory
Page instfiles
Section
 SetOutPath "$INSTDIR"
 File /r "${STAGE}\*.*"
 CreateShortcut "$DESKTOP\MICS Legacy.lnk" "$INSTDIR\MICS-Legacy.exe"
 WriteUninstaller "$INSTDIR\uninstall.exe"
SectionEnd
Section "Uninstall"
 Delete "$DESKTOP\MICS Legacy.lnk"
 RMDir /r "$INSTDIR"
SectionEnd
