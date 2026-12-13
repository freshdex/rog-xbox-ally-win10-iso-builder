@echo off
setlocal EnableExtensions

:: Auto-elevate and launch the WPF GUI cleanly (no lingering console window)
set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"

set "PS_EXE=powershell.exe"
where pwsh.exe >nul 2>&1
if not errorlevel 1 (
    set "PS_EXE=pwsh.exe"
) else if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" (
    set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
) else if exist "%ProgramFiles%\PowerShell\7-preview\pwsh.exe" (
    set "PS_EXE=%ProgramFiles%\PowerShell\7-preview\pwsh.exe"
)

net session >nul 2>&1
if errorlevel 1 (
    powershell.exe -NoProfile -WindowStyle Hidden -Command "Start-Process -FilePath '%PS_EXE%' -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-STA','-WindowStyle','Hidden','-File','\"%SCRIPT_DIR%\Win10-ISO-Builder-GUI.ps1\"' -Verb RunAs"
    exit /b 0
)

start "" /B "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%SCRIPT_DIR%\Win10-ISO-Builder-GUI.ps1"
exit /b 0
