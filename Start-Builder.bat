@echo off
setlocal
cd /d "%~dp0"

if NOT "%cd%"=="%cd: =%" (
    echo ======================================================================
    echo  ERROR: Folder path contains spaces:
    echo    %cd%
    echo  Please move this folder to a path with no spaces ^(e.g., C:\Win10Builder^)
    echo  and run Start-Builder.bat again.
    echo ======================================================================
    pause
    exit /b 1
)

:: Check for Administrator privileges
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b 0
)

:: Prefer PowerShell 7 (pwsh) if available, otherwise use Windows PowerShell 5.1
where pwsh.exe >nul 2>&1
if %errorlevel% equ 0 (
    pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Build-Win10Iso.ps1" %*
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Build-Win10Iso.ps1" %*
)

echo.
pause
endlocal
