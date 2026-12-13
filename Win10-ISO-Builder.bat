@echo off
setlocal EnableExtensions EnableDelayedExpansion

:: ============================================================================
::  Windows 10 22H2 ISO & Bootable USB Builder - Interactive Launcher
::  Covers all options for Build-Win10Iso.ps1, Write-BootableUsb.ps1,
::  and Download-RogXboxAllyDrivers.ps1.
:: ============================================================================

title Win10 22H2 ISO ^& Bootable USB Builder

:: Auto-elevate to Administrator if not already elevated
net session >nul 2>&1
if errorlevel 1 (
    echo [INFO] Requesting Administrator privileges...
    powershell.exe -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b %ERRORLEVEL%
)

cd /d "%~dp0"
set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"

:: Prefer PowerShell 7 (pwsh) if installed, otherwise fall back to Windows PowerShell 5.1
set "PS_EXE=powershell.exe"
where pwsh.exe >nul 2>&1
if not errorlevel 1 (
    set "PS_EXE=pwsh.exe"
) else if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" (
    set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
) else if exist "%ProgramFiles%\PowerShell\7-preview\pwsh.exe" (
    set "PS_EXE=%ProgramFiles%\PowerShell\7-preview\pwsh.exe"
)

:: ---- Default Option Values ----
set "OPT_SOURCE_MODE=UUP"
set "OPT_BASE_ISO="
set "OPT_EXISTING_FOLDER="
set "OPT_BUILD_NUMBER="
set "OPT_EDITION=professional"
set "OPT_ARCH=amd64"
set "OPT_LANG=en-us"
set "OPT_DRIVERS_DIR="
if exist "%SCRIPT_DIR%\Drivers\RC73YA" set "OPT_DRIVERS_DIR=%SCRIPT_DIR%\Drivers\RC73YA"
set "OPT_WIFI_FIX=0"
set "OPT_ULTRA_DEBLOAT=1"
set "OPT_KEEP_DEFENDER=0"
set "OPT_KEEP_ONEDRIVE=0"
set "OPT_KEEP_EDGE=0"
set "OPT_STASIX_PERF=1"
set "OPT_TERM_CANARY=0"
set "OPT_PWSH_PREVIEW=0"
set "OPT_CHROME=0"
set "OPT_NETFX3=0"
set "OPT_CONVERT_ESD=0"
set "OPT_OUTPUT_TAG="
set "OPT_SKIP_CLEANUP=0"
set "OPT_CREATE_USB=0"
set "OPT_USB_DISK=-1"
set "OPT_USB_SCHEME=MBR"
set "OPT_USB_DUAL=0"
set "OPT_USB_LABEL=WIN10_22H2"
set "OPT_USB_FORCE=0"

:MAIN_MENU
cls
echo ============================================================================
echo   Windows 10 22H2 ISO ^& Bootable USB Builder   [Shell: %PS_EXE%]
echo ============================================================================
echo.
echo  QUICK PRESETS:
echo   [P1] Ultimate Gaming (Latest ESU + ROG Ally Drivers + WiFi Fix + UltraDebloat + StasixPerf)
echo   [P2] Fast Rebuild from Local ISO (UltraDebloat + StasixPerf, pick ISO in output\)
echo   [P3] Clean Minimal ESU ISO (No Store Apps only, keep Defender/OneDrive/Edge)
echo.
echo  SOURCE ^& BASE IMAGE:
echo   [1] Source Mode         : !OPT_SOURCE_MODE!
if /I "!OPT_SOURCE_MODE!"=="ISO"    echo       Base ISO            : !OPT_BASE_ISO!
if /I "!OPT_SOURCE_MODE!"=="FOLDER" echo       Existing Folder     : !OPT_EXISTING_FOLDER!
if /I "!OPT_SOURCE_MODE!"=="UUP"    echo   [2] Pin Build Number    : !OPT_BUILD_NUMBER! (blank = latest ESU)
echo   [3] Edition / Arch/Lang : !OPT_EDITION! / !OPT_ARCH! / !OPT_LANG!
echo.
echo  DRIVERS ^& HARDWARE:
echo   [4] Drivers Folder      : !OPT_DRIVERS_DIR! (blank = none)
call :SHOW_FLAG "5" "ROG Xbox Ally Wi-Fi Fix  " "!OPT_WIFI_FIX!"
echo.
echo  DEBLOAT ^& PERFORMANCE:
call :SHOW_FLAG "6" "Ultra Debloat            " "!OPT_ULTRA_DEBLOAT!"
if "!OPT_ULTRA_DEBLOAT!"=="1" (
    call :SHOW_INV_FLAG "6a" "  Remove Defender      " "!OPT_KEEP_DEFENDER!"
    call :SHOW_INV_FLAG "6b" "  Remove OneDrive      " "!OPT_KEEP_ONEDRIVE!"
    call :SHOW_INV_FLAG "6c" "  Remove Edge Browser  " "!OPT_KEEP_EDGE!"
)
call :SHOW_FLAG "7" "Stasix Ultra Performance " "!OPT_STASIX_PERF!"
echo.
echo  OPTIONAL SOFTWARE:
call :SHOW_FLAG "13" "Windows Terminal Canary " "!OPT_TERM_CANARY!"
call :SHOW_FLAG "14" "PowerShell Preview      " "!OPT_PWSH_PREVIEW!"
call :SHOW_FLAG "15" "Google Chrome           " "!OPT_CHROME!"
echo.
echo  IMAGE OPTIONS:
call :SHOW_FLAG "8" "Include .NET 3.5 (NetFx3)" "!OPT_NETFX3!"
call :SHOW_FLAG "9" "Compress to install.esd  " "!OPT_CONVERT_ESD!"
echo   [10] Output Tag         : !OPT_OUTPUT_TAG! (blank = auto)
call :SHOW_FLAG "11" "Keep WorkDir after build" "!OPT_SKIP_CLEANUP!"
echo.
echo  BOOTABLE USB STICK (NO RUFUS NEEDED):
call :SHOW_FLAG "12" "Create Bootable USB     " "!OPT_CREATE_USB!"
if "!OPT_CREATE_USB!"=="1" (
    echo   [12a] USB Disk Number   : !OPT_USB_DISK! ^(-1 = interactive picker^)
    echo   [12b] Partition Scheme  : !OPT_USB_SCHEME! ^(MBR = UEFI+BIOS, GPT = UEFI only^)
    call :SHOW_FLAG "12c" "Dual Partition FAT32+NTFS" "!OPT_USB_DUAL!"
    echo   [12d] USB Volume Label  : !OPT_USB_LABEL!
    call :SHOW_FLAG "12e" "Skip WIPE Confirm (-Force)" "!OPT_USB_FORCE!"
)
echo.
echo  ACTIONS ^& TOOLS:
echo   [R] RUN BUILD NOW       [U] Flash Existing ISO to USB Now
echo   [L] List USB Disks      [D] Download ROG Xbox Ally Drivers
echo   [Q] Quit
echo ============================================================================
set "CHOICE="
set /p "CHOICE=Select option: "

if /I "!CHOICE!"=="Q" exit /b 0
if /I "!CHOICE!"=="R" goto RUN_BUILD
if /I "!CHOICE!"=="U" goto FLASH_USB_ONLY
if /I "!CHOICE!"=="L" goto LIST_USB_DISKS
if /I "!CHOICE!"=="D" goto DOWNLOAD_DRIVERS

if /I "!CHOICE!"=="P1" goto PRESET_1
if /I "!CHOICE!"=="P2" goto PRESET_2
if /I "!CHOICE!"=="P3" goto PRESET_3

if "!CHOICE!"=="1"  goto TOGGLE_SOURCE
if "!CHOICE!"=="2"  goto EDIT_BUILD_NUMBER
if "!CHOICE!"=="3"  goto EDIT_EDITION
if "!CHOICE!"=="4"  goto EDIT_DRIVERS
if "!CHOICE!"=="5"  call :FLIP OPT_WIFI_FIX & goto MAIN_MENU
if "!CHOICE!"=="6"  call :FLIP OPT_ULTRA_DEBLOAT & goto MAIN_MENU
if /I "!CHOICE!"=="6a" call :FLIP OPT_KEEP_DEFENDER & goto MAIN_MENU
if /I "!CHOICE!"=="6b" call :FLIP OPT_KEEP_ONEDRIVE & goto MAIN_MENU
if /I "!CHOICE!"=="6c" call :FLIP OPT_KEEP_EDGE & goto MAIN_MENU
if "!CHOICE!"=="7"  call :FLIP OPT_STASIX_PERF & goto MAIN_MENU
if "!CHOICE!"=="8"  call :FLIP OPT_NETFX3 & goto MAIN_MENU
if "!CHOICE!"=="9"  call :FLIP OPT_CONVERT_ESD & goto MAIN_MENU
if "!CHOICE!"=="10" goto EDIT_OUTPUT_TAG
if "!CHOICE!"=="11" call :FLIP OPT_SKIP_CLEANUP & goto MAIN_MENU
if "!CHOICE!"=="12" call :FLIP OPT_CREATE_USB & goto MAIN_MENU
if "!CHOICE!"=="13" call :FLIP OPT_TERM_CANARY & goto MAIN_MENU
if "!CHOICE!"=="14" call :FLIP OPT_PWSH_PREVIEW & goto MAIN_MENU
if "!CHOICE!"=="15" call :FLIP OPT_CHROME & goto MAIN_MENU
if /I "!CHOICE!"=="12a" goto EDIT_USB_DISK
if /I "!CHOICE!"=="12b" goto TOGGLE_USB_SCHEME
if /I "!CHOICE!"=="12c" call :FLIP OPT_USB_DUAL & goto MAIN_MENU
if /I "!CHOICE!"=="12d" goto EDIT_USB_LABEL
if /I "!CHOICE!"=="12e" call :FLIP OPT_USB_FORCE & goto MAIN_MENU

goto MAIN_MENU

:: ---- Presets ----
:PRESET_1
set "OPT_SOURCE_MODE=UUP"
set "OPT_BASE_ISO="
set "OPT_EXISTING_FOLDER="
if exist "%SCRIPT_DIR%\Drivers\RC73YA" set "OPT_DRIVERS_DIR=%SCRIPT_DIR%\Drivers\RC73YA"
set "OPT_WIFI_FIX=1"
set "OPT_ULTRA_DEBLOAT=1"
set "OPT_KEEP_DEFENDER=0"
set "OPT_KEEP_ONEDRIVE=0"
set "OPT_KEEP_EDGE=0"
set "OPT_STASIX_PERF=1"
set "OPT_CONVERT_ESD=0"
goto MAIN_MENU

:PRESET_2
set "OPT_SOURCE_MODE=ISO"
set "OPT_DRIVERS_DIR="
set "OPT_WIFI_FIX=0"
set "OPT_ULTRA_DEBLOAT=1"
set "OPT_KEEP_DEFENDER=0"
set "OPT_KEEP_ONEDRIVE=0"
set "OPT_KEEP_EDGE=0"
set "OPT_STASIX_PERF=1"
call :PICK_LOCAL_ISO OPT_BASE_ISO
goto MAIN_MENU

:PRESET_3
set "OPT_SOURCE_MODE=UUP"
set "OPT_BASE_ISO="
set "OPT_EXISTING_FOLDER="
set "OPT_DRIVERS_DIR="
set "OPT_WIFI_FIX=0"
set "OPT_ULTRA_DEBLOAT=0"
set "OPT_KEEP_DEFENDER=1"
set "OPT_KEEP_ONEDRIVE=1"
set "OPT_KEEP_EDGE=1"
set "OPT_STASIX_PERF=0"
goto MAIN_MENU

:: ---- Option Editors ----
:TOGGLE_SOURCE
echo.
echo Choose Source Mode:
echo   [1] UUP dump (download latest Windows 10 22H2 + ESU from Microsoft)
echo   [2] Existing Local ISO (-BaseIsoPath)
echo   [3] Existing Unpacked ISO Folder (-ExistingIsoFolder)
set "SM="
set /p "SM=Choice (1-3): "
if "!SM!"=="1" (
    set "OPT_SOURCE_MODE=UUP"
    set "OPT_BASE_ISO="
    set "OPT_EXISTING_FOLDER="
)
if "!SM!"=="2" (
    set "OPT_SOURCE_MODE=ISO"
    set "OPT_EXISTING_FOLDER="
    call :PICK_LOCAL_ISO OPT_BASE_ISO
)
if "!SM!"=="3" (
    set "OPT_SOURCE_MODE=FOLDER"
    set "OPT_BASE_ISO="
    set /p "OPT_EXISTING_FOLDER=Enter full path to unpacked ISO folder (containing sources\install.wim): "
    set "OPT_EXISTING_FOLDER=!OPT_EXISTING_FOLDER:"=!"
)
goto MAIN_MENU

:EDIT_BUILD_NUMBER
echo.
echo Leave blank for the latest Windows 10 22H2 ESU build on UUP dump,
echo or enter a specific build (e.g. 19045.7940).
set "OPT_BUILD_NUMBER="
set /p "OPT_BUILD_NUMBER=BuildNumber: "
goto MAIN_MENU

:EDIT_EDITION
echo.
echo Edition options: professional, core, professionaln, coren
set "NEW_ED="
set /p "NEW_ED=Edition [!OPT_EDITION!]: "
if not "!NEW_ED!"=="" set "OPT_EDITION=!NEW_ED!"

echo Arch options: amd64, x86, arm64
set "NEW_AR="
set /p "NEW_AR=Arch [!OPT_ARCH!]: "
if not "!NEW_AR!"=="" set "OPT_ARCH=!NEW_AR!"

set "NEW_LG="
set /p "NEW_LG=Language [!OPT_LANG!]: "
if not "!NEW_LG!"=="" set "OPT_LANG=!NEW_LG!"
goto MAIN_MENU

:EDIT_DRIVERS
echo.
echo   [1] None (no offline drivers)
echo   [2] ROG Xbox Ally Drivers (%SCRIPT_DIR%\Drivers\RC73YA)
echo   [3] Custom folder path
set "DC="
set /p "DC=Choice (1-3): "
if "!DC!"=="1" set "OPT_DRIVERS_DIR="
if "!DC!"=="2" set "OPT_DRIVERS_DIR=%SCRIPT_DIR%\Drivers\RC73YA"
if "!DC!"=="3" (
    set /p "OPT_DRIVERS_DIR=Enter full path to drivers folder: "
    set "OPT_DRIVERS_DIR=!OPT_DRIVERS_DIR:"=!"
)
goto MAIN_MENU

:EDIT_OUTPUT_TAG
echo.
echo Leave blank for automatic naming, or enter a custom suffix (e.g. _ROGAllyUltimate).
set "OPT_OUTPUT_TAG="
set /p "OPT_OUTPUT_TAG=OutputTag: "
goto MAIN_MENU

:EDIT_USB_DISK
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Write-BootableUsb.ps1" -ListDisks
echo.
echo Enter USB DiskNumber, or -1 to prompt interactively when flashing.
set "NEW_DISK="
set /p "NEW_DISK=UsbDiskNumber [!OPT_USB_DISK!]: "
if not "!NEW_DISK!"=="" set "OPT_USB_DISK=!NEW_DISK!"
goto MAIN_MENU

:TOGGLE_USB_SCHEME
if /I "!OPT_USB_SCHEME!"=="MBR" (
    set "OPT_USB_SCHEME=GPT"
) else (
    set "OPT_USB_SCHEME=MBR"
)
goto MAIN_MENU

:EDIT_USB_LABEL
echo.
set "NEW_LBL="
set /p "NEW_LBL=USB Volume Label (max 11 chars for FAT32) [!OPT_USB_LABEL!]: "
if not "!NEW_LBL!"=="" set "OPT_USB_LABEL=!NEW_LBL!"
goto MAIN_MENU

:: ---- Standalone Tools ----
:LIST_USB_DISKS
cls
echo ============================================================================
echo   Eligible USB Flash Drives
echo ============================================================================
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Write-BootableUsb.ps1" -ListDisks
echo.
pause
goto MAIN_MENU

:DOWNLOAD_DRIVERS
cls
echo ============================================================================
echo   Download ROG Xbox Ally (RC73YA) Drivers
echo ============================================================================
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Download-RogXboxAllyDrivers.ps1"
echo.
pause
goto MAIN_MENU

:FLASH_USB_ONLY
cls
echo ============================================================================
echo   Flash Existing ISO to Bootable USB Stick (No Rufus Needed)
echo ============================================================================
set "FLASH_ISO="
call :PICK_LOCAL_ISO FLASH_ISO
if "!FLASH_ISO!"=="" (
    echo [WARN] No ISO selected.
    pause
    goto MAIN_MENU
)

echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Write-BootableUsb.ps1" -ListDisks
echo.

set "USB_ARGS=-IsoPath "!FLASH_ISO!" -PartitionScheme !OPT_USB_SCHEME! -VolumeLabel "!OPT_USB_LABEL!""
if not "!OPT_USB_DISK!"=="-1" set "USB_ARGS=!USB_ARGS! -DiskNumber !OPT_USB_DISK!"
if "!OPT_USB_DUAL!"=="1" set "USB_ARGS=!USB_ARGS! -UseDualPartition"
if "!OPT_USB_FORCE!"=="1" set "USB_ARGS=!USB_ARGS! -Force"

echo Running:
echo   "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Write-BootableUsb.ps1" !USB_ARGS!
echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Write-BootableUsb.ps1" !USB_ARGS!
echo.
echo [INFO] USB writer exited with code %ERRORLEVEL%.
pause
goto MAIN_MENU

:: ---- Run ISO Build ----
:RUN_BUILD
cls
if /I "!OPT_SOURCE_MODE!"=="ISO" if "!OPT_BASE_ISO!"=="" (
    echo [ERROR] Source Mode is ISO, but no Base ISO is selected!
    pause
    goto MAIN_MENU
)
if /I "!OPT_SOURCE_MODE!"=="FOLDER" if "!OPT_EXISTING_FOLDER!"=="" (
    echo [ERROR] Source Mode is FOLDER, but no ExistingIsoFolder is set!
    pause
    goto MAIN_MENU
)

set "PS_ARGS=-Edition !OPT_EDITION! -Arch !OPT_ARCH! -Language !OPT_LANG!"

if /I "!OPT_SOURCE_MODE!"=="ISO" (
    set "PS_ARGS=!PS_ARGS! -BaseIsoPath "!OPT_BASE_ISO!""
) else if /I "!OPT_SOURCE_MODE!"=="FOLDER" (
    set "PS_ARGS=!PS_ARGS! -ExistingIsoFolder "!OPT_EXISTING_FOLDER!""
) else (
    if not "!OPT_BUILD_NUMBER!"=="" set "PS_ARGS=!PS_ARGS! -BuildNumber "!OPT_BUILD_NUMBER!""
)

if not "!OPT_DRIVERS_DIR!"=="" set "PS_ARGS=!PS_ARGS! -DriversDir "!OPT_DRIVERS_DIR!""
if "!OPT_WIFI_FIX!"=="1"       set "PS_ARGS=!PS_ARGS! -IncludeRogXboxAllyWifiFix"
if "!OPT_ULTRA_DEBLOAT!"=="1"  set "PS_ARGS=!PS_ARGS! -UltraDebloat"
if "!OPT_KEEP_DEFENDER!"=="1"  set "PS_ARGS=!PS_ARGS! -KeepDefender"
if "!OPT_KEEP_ONEDRIVE!"=="1"  set "PS_ARGS=!PS_ARGS! -KeepOneDrive"
if "!OPT_KEEP_EDGE!"=="1"      set "PS_ARGS=!PS_ARGS! -KeepEdge"
if "!OPT_STASIX_PERF!"=="1"    set "PS_ARGS=!PS_ARGS! -ApplyStasixUltraPerformance"
if "!OPT_TERM_CANARY!"=="1"    set "PS_ARGS=!PS_ARGS! -IncludeTerminalCanary"
if "!OPT_PWSH_PREVIEW!"=="1"   set "PS_ARGS=!PS_ARGS! -IncludePowerShellPreview"
if "!OPT_CHROME!"=="1"         set "PS_ARGS=!PS_ARGS! -IncludeChrome"
if "!OPT_NETFX3!"=="1"         set "PS_ARGS=!PS_ARGS! -IncludeNetFx3"
if "!OPT_CONVERT_ESD!"=="1"    set "PS_ARGS=!PS_ARGS! -ConvertToEsd"
if not "!OPT_OUTPUT_TAG!"==""  set "PS_ARGS=!PS_ARGS! -OutputTag "!OPT_OUTPUT_TAG!""
if "!OPT_SKIP_CLEANUP!"=="1"   set "PS_ARGS=!PS_ARGS! -SkipCleanupWorkDir"

if "!OPT_CREATE_USB!"=="1" (
    set "PS_ARGS=!PS_ARGS! -CreateUsb -UsbPartitionScheme !OPT_USB_SCHEME! -UsbVolumeLabel "!OPT_USB_LABEL!""
    if not "!OPT_USB_DISK!"=="-1" set "PS_ARGS=!PS_ARGS! -UsbDiskNumber !OPT_USB_DISK!"
    if "!OPT_USB_DUAL!"=="1"      set "PS_ARGS=!PS_ARGS! -UsbUseDualPartition"
    if "!OPT_USB_FORCE!"=="1"     set "PS_ARGS=!PS_ARGS! -ForceUsbFormat"
)

echo ============================================================================
echo   Command to Execute
echo ============================================================================
echo.
echo   "%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Build-Win10Iso.ps1" !PS_ARGS!
echo.
set "GO="
set /p "GO=Start build now? [Y/N]: "
if /I not "!GO!"=="Y" goto MAIN_MENU

echo.
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%\Build-Win10Iso.ps1" !PS_ARGS!
set "BUILD_EC=%ERRORLEVEL%"
echo.
if "!BUILD_EC!"=="0" (
    echo [ OK ] Finished successfully!
) else (
    echo [ERROR] Build exited with error code !BUILD_EC!.
)
echo.
pause
goto MAIN_MENU

:: ---- Helper Subroutines ----
:FLIP
if "!%~1!"=="1" (
    set "%~1=0"
) else (
    set "%~1=1"
)
exit /b 0

:SHOW_FLAG
if "%~3"=="1" (set "_STATE=[ON]") else (set "_STATE=[OFF]")
echo   [%~1] %~2 : !_STATE!
exit /b 0

:SHOW_INV_FLAG
if "%~3"=="1" (set "_STATE=[NO - KEEP]") else (set "_STATE=[YES - REMOVE]")
echo   [%~1] %~2 : !_STATE!
exit /b 0

:PICK_LOCAL_ISO
echo.
echo Available ISOs in "%SCRIPT_DIR%\output\":
set "ISO_COUNT=0"
if exist "%SCRIPT_DIR%\output\*.iso" (
    for %%F in ("%SCRIPT_DIR%\output\*.iso") do (
        set /a ISO_COUNT+=1
        set "ISO_ITEM_!ISO_COUNT!=%%~fF"
        echo   [!ISO_COUNT!] %%~nxF
    )
)
if "!ISO_COUNT!"=="0" echo   ^(No .iso files found in output\^)
echo   [C] Enter custom ISO path manually
echo.
set "IPICK="
set /p "IPICK=Select ISO number or C: "
if /I "!IPICK!"=="C" (
    set "CUSTOM_ISO="
    set /p "CUSTOM_ISO=Enter full path to .iso file: "
    set "CUSTOM_ISO=!CUSTOM_ISO:"=!"
    set "%~1=!CUSTOM_ISO!"
    exit /b 0
)
if defined ISO_ITEM_!IPICK! (
    for %%N in (!IPICK!) do set "%~1=!ISO_ITEM_%%N!"
)
exit /b 0
