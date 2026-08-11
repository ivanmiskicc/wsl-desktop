' autostart-super-router.vbs — starts super-router.ps1 hidden (no console
' window), from whatever folder this .vbs itself lives in.
'
' This file being copied somewhere is NOT the opt-in step: pointing an
' HKCU Run entry (or a Startup-folder shortcut) at it is a separate,
' manual, explicit step the user takes themselves. See README.md — nothing
' in this repo registers that automatically.
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
Set objShell = CreateObject("WScript.Shell")
objShell.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File """ & scriptDir & "\super-router.ps1""", 0, False
