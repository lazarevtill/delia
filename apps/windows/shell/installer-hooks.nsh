; Delia's NSIS hooks (docs/operations/build.md, The installer). Tauri's uninstaller removes only a Run value named
; after the product, and Delia's launch at login is named after the identifier (docs/specs/setup.md R18): this removes
; it, unless the uninstaller runs for an update, and marks the data folder, unless that goes too, so a Delia installed
; again, as by an upgrade that uninstalls first, registers again at its next launch.
!macro NSIS_HOOK_POSTUNINSTALL
  ${If} $UpdateMode <> 1
    ClearErrors
    ReadRegStr $0 HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${BUNDLEID}"
    ${IfNot} ${Errors}
      DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${BUNDLEID}"
      SetShellVarContext current
      ${If} ${FileExists} "$LOCALAPPDATA\${BUNDLEID}\settings.json"
        FileOpen $0 "$LOCALAPPDATA\${BUNDLEID}\launch-at-login.removed" w
        FileClose $0
      ${EndIf}
    ${EndIf}
  ${EndIf}
!macroend

; delia-mcp.exe, the local MCP server (docs/specs/mcp.md), runs while an AI app keeps it connected, apart from Delia: it
; is closed as Delia is, with the same question, before its file is replaced or removed. It keeps no state, and the app
; starts it again. The name is the second binary's file name in shell/src/bin.
!macro NSIS_HOOK_PREINSTALL
  !insertmacro CheckIfAppIsRunning "$INSTDIR\delia-mcp.exe" "${PRODUCTNAME}"
  ; The engine On this PC ends with Delia; an update that starts as Delia exits may come first (docs/specs/updates.md R4).
  !insertmacro CheckIfAppIsRunning "$INSTDIR\llama\llama-server.exe" "${PRODUCTNAME}"
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  !insertmacro CheckIfAppIsRunning "$INSTDIR\delia-mcp.exe" "${PRODUCTNAME}"
!macroend
