<#
.SYNOPSIS
    Offline + online-staged implementation of every Ultra Performance optimization
    from Stasix for Windows 10 22H2 ISO customization.

.DESCRIPTION
    Dot-sourced by Build-Win10Iso.ps1 when -ApplyStasixUltraPerformance is specified.
    Mirrors every Ultra Performance and Optimizer setting from Stasix:
      - src/services.rs : Ultra Performance service allowlist (KEEP + LOCKED),
                          Windows Firewall off (keeping mpssvc), Defender off,
                          Launch Prefetch on (EnablePrefetcher=3 + SysMain kept)
      - src/system.rs   : Ultimate Performance power plan (Stasix GUID + ASPM=0),
                          Fast Startup (reduced hiberfile), WPAD proxy auto-detect off,
                          MPO off (OverlayTestMode=5), Startup delay off, Lock screen off,
                          Fast shutdown/restart, Quiet boot, NVIDIA RTD3 off & nView/NVWMI off
      - src/hdd.rs      : All 8 recommended NTFS/storage tweaks + WSearch off + Storage Sense on
      - src/bcd.rs      : Legacy boot menu, IgnoreAllFailures, Hypervisor/VBS off,
                          UEFI fwbootmgr timeout 0s, quiet bootux, 0s single-OS timeout
      - src/guide.rs    : Game Bar / GameDVR / Nexus Guide hook disabled
      - src/nvidia.rs   : All 18 NVIDIA DRS Global Ultra Performance settings (when nvapi64.dll exists)
      - src/bios.rs     : All 23 Lenovo ThinkPad WMI BIOS Ultra Performance settings (when present)
#>

Set-StrictMode -Version Latest

# Exact service lists synced from Stasix (src/services.rs)
$script:StasixLockedServices = @(
    "Appinfo", "AppXSvc", "AudioEndpointBuilder", "Audiosrv", "BFE", "BrokerInfrastructure", "ClipSVC", "CoreMessagingRegistrar",
    "CryptSvc", "DcomLaunch", "Dhcp", "Dnscache", "EventLog", "EventSystem", "gpsvc", "KeyIso", "LicenseManager", "LSM", "mpssvc",
    "nsi", "PlugPlay", "Power", "ProfSvc", "RpcEptMapper", "RpcSs", "SamSs", "Schedule", "SecurityHealthService", "SgrmBroker",
    "sppsvc", "StateRepository", "SystemEventsBroker", "TimeBrokerSvc", "UserManager", "WaaSMedicSvc", "Winmgmt", "wscsvc"
)

$script:StasixKeepServices = @(
    # Shell, input, display, sign-in, webcams, auto-rotate on handhelds
    "DispBrokerDesktopSvc", "FontCache", "FrameServer", "FrameServerMonitor", "hidserv", "NgcCtnrSvc", "NgcSvc", "SENS",
    "SensorDataService", "SensorService", "SensrSvc", "TabletInputService", "TextInputManagementService", "Themes", "VaultSvc",
    "WbioSrvc", "WpnService", "WpnUserService",
    # Network (SSDP for Xbox open NAT; NetSetupSvc required for PnP NIC driver install)
    "DusmSvc", "iphlpsvc", "NcbService", "Netman", "netprofm", "NetSetupSvc", "NlaSvc", "RmSvc", "SSDPSRV", "W32Time", "Wcmsvc",
    "WinHttpAutoProxySvc", "WlanSvc",
    # Bluetooth and devices (controllers, docks, eGPUs)
    "BluetoothUserService", "BTAGService", "BthAvctpSvc", "bthserv", "DeviceAssociationService", "DeviceInstall",
    "DevQueryBroker", "DsmSvc", "ThunderboltService",
    # Drivers' own services (audio, thermals, NVIDIA DCH container)
    "DolbyDAXAPI", "esifsvc", "FMAPOService", "LITSSVC", "NVDisplay.ContainerLocalSystem", "NVWMI", "RtkAudioUniversalService",
    # Disks: BitLocker, SSD TRIM, restore points, SysMain launch prefetch
    "BDESVC", "defragsvc", "swprv", "SysMain", "VSS",
    # Store, Game Pass, installs, updates
    "AppReadiness", "BITS", "camsvc", "dmwappushservice", "DoSvc", "InstallService", "msiserver", "PushToInstall", "StorSvc", "TokenBroker",
    "TrustedInstaller", "UsoSvc", "wlidsvc", "wuauserv",
    # Xbox
    "GameInputRedistService", "GameInputSvc", "GamingServices", "GamingServicesNet", "xbgm", "XblAuthManager", "XblGameSave",
    "XboxGipSvc", "XboxNetApiSvc", "XboxService",
    # Windows Mixed Reality & spatial audio
    "MixedRealityOpenXRSvc", "SharedRealitySvc", "spectrum", "VacSvc",
    # Anti-cheat and launchers
    "BEService", "EABackgroundService", "EasyAntiCheat", "EasyAntiCheat_EOS", "EpicOnlineServices", "FACEIT", "Rockstar Service",
    "Steam Client Service", "vgc",
    # Chromium browser app-bound cookie elevation services
    "GoogleChromeElevationService", "GoogleChromeBetaElevationService", "GoogleChromeDevElevationService",
    "MicrosoftEdgeElevationService", "BraveElevationService"
)

# Exact Defender services & drivers from Stasix (src/system.rs + src/services.rs)
$script:StasixDefenderServices = @(
    "WinDefend", "WdNisSvc", "WdFilter", "WdNisDrv", "WdBoot", "Sense", "MDCoreSvc",
    "webthreatdefsvc", "webthreatdefusersvc"
)

function Invoke-OfflineStasixUltraPerformance {
    param(
        [Parameter(Mandatory)][string]$MountDir,
        [Parameter(Mandatory)][string]$HiveSystem,
        [Parameter(Mandatory)][string]$HiveSoftware,
        [Parameter(Mandatory)][string]$HiveDefault,
        [Parameter()][bool]$DisableDefender = $true
    )

    Write-Info "Applying Stasix Ultra Performance offline tweaks to mounted image..."

    $svcRoot = "Registry::$HiveSystem\ControlSet001\Services"

    # 1. Services Ultra Performance (mirror src/services.rs ultra_keeps)
    $keepSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($s in $script:StasixLockedServices) { [void]$keepSet.Add($s) }
    foreach ($s in $script:StasixKeepServices)   { [void]$keepSet.Add($s) }

    $disabledSvcCount = 0
    $keptSvcCount = 0
    $skippedDrivers = 0

    $allSvcKeys = Get-ChildItem -LiteralPath $svcRoot -ErrorAction SilentlyContinue
    foreach ($svcKey in $allSvcKeys) {
        $svcName = $svcKey.PSChildName
        try {
            $props = Get-ItemProperty -LiteralPath $svcKey.PSPath -ErrorAction Stop
        } catch {
            continue
        }

        if ($null -eq $props.PSObject.Properties["Type"] -or $null -eq $props.PSObject.Properties["Start"]) {
            continue
        }

        $svcType = [int]$props.Type
        $svcStart = [int]$props.Start

        # Only touch Win32 services (SERVICE_WIN32_OWN_PROCESS=0x10, SERVICE_WIN32_SHARE_PROCESS=0x20,
        # including per-user templates 0x50/0x60). Skip kernel drivers (1) & file system drivers (2).
        if (($svcType -band 0x30) -eq 0) {
            $skippedDrivers++
            continue
        }

        # Strip any per-user instance suffix if present
        $baseName = ($svcName -replace '_[0-9A-Fa-f]{4,}$', '')

        # Preserve any non-Microsoft OEM hardware driver service injected into the image (e.g. ASUS/AMD)
        $isOemHw = ($baseName -match '^(ASUS|ArmouryCrate|AMD|Rtk|Dolby|Intel|MediaTek|NVDisplay)')

        if ($keepSet.Contains($svcName) -or $keepSet.Contains($baseName) -or $isOemHw) {
            $keptSvcCount++
            continue
        }

        # Skip Defender services here if DisableDefender is false (user explicitly opted out)
        if (-not $DisableDefender -and ($script:StasixDefenderServices -contains $baseName)) {
            $keptSvcCount++
            continue
        }

        if ($svcStart -ne 4) {
            Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\$svcName" `
                -Name "Start" -Value 4 -Kind DWord | Out-Null
            $disabledSvcCount++
        }
    }
    Write-Ok "Stasix Services Ultra Performance: disabled $disabledSvcCount Win32 service(s) offline (kept $keptSvcCount essential/locked; untouched $skippedDrivers kernel drivers)."

    # 2. Windows Firewall OFF for all profiles (keeps mpssvc running so Store & Game Pass still work)
    foreach ($profile in @("DomainProfile", "StandardProfile", "PublicProfile")) {
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\SharedAccess\Parameters\FirewallPolicy\$profile" `
            -Name "EnableFirewall" -Value 0 -Kind DWord | Out-Null
    }
    Write-Info "  [OK] Windows Firewall disabled across Domain/Private/Public profiles (mpssvc kept active)."

    # 3. Microsoft Defender OFF (policies + all 7 DEF_SVCS including WdFilter/WdBoot/WdNisDrv)
    if ($DisableDefender) {
        $defPol = "$HiveSoftware\Policies\Microsoft\Windows Defender"
        $defRtp = "$defPol\Real-Time Protection"
        Set-OfflineRegistryValue -HiveRelativePath $defPol -Name "DisableAntiSpyware" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defRtp -Name "DisableRealtimeMonitoring" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defRtp -Name "DisableBehaviorMonitoring" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defRtp -Name "DisableOnAccessProtection" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defRtp -Name "DisableScanOnRealtimeEnable" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defRtp -Name "DisableIOAVProtection" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows Defender\Features" -Name "TamperProtection" -Value 0 -Kind DWord | Out-Null

        foreach ($defSvc in $script:StasixDefenderServices) {
            $defKeyPath = "Registry::$HiveSystem\ControlSet001\Services\$defSvc"
            if (Test-Path -LiteralPath $defKeyPath) {
                Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\$defSvc" `
                    -Name "Start" -Value 4 -Kind DWord | Out-Null
            }
        }
        Write-Info "  [OK] Microsoft Defender policies, Tamper Protection, and kernel drivers disabled offline."
    }

    # 4. Launch Prefetch ON (matches Stasix *prefetch + SysMain)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\Session Manager\Memory Management\PrefetchParameters" `
        -Name "EnablePrefetcher" -Value 3 -Kind DWord | Out-Null

    # 5. Fast Startup ON (reduced hiberfile completed online by powercfg)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\Session Manager\Power" `
        -Name "HiberbootEnabled" -Value 1 -Kind DWord | Out-Null

    # 6. Multiplane Overlay (MPO) OFF (OverlayTestMode = 5)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows\Dwm" `
        -Name "OverlayTestMode" -Value 5 -Kind DWord | Out-Null

    # 7. Skip Lock Screen (NoLockScreen = 1)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\Personalization" `
        -Name "NoLockScreen" -Value 1 -Kind DWord | Out-Null

    # 8. Fast Shutdown & Restart (2s service/app timeout, AutoEndTasks=1)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control" `
        -Name "WaitToKillServiceTimeout" -Value "2000" -Kind String | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Control Panel\Desktop" `
        -Name "WaitToKillAppTimeout" -Value "2000" -Kind String | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Control Panel\Desktop" `
        -Name "HungAppTimeout" -Value "1000" -Kind String | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Control Panel\Desktop" `
        -Name "AutoEndTasks" -Value "1" -Kind String | Out-Null

    # 9. Quiet Boot (hide status messages & first logon animation)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows\CurrentVersion\Policies\System" `
        -Name "DisableStatusMessages" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows\CurrentVersion\Policies\System" `
        -Name "EnableFirstLogonAnimation" -Value 0 -Kind DWord | Out-Null

    # 10. Skip Startup App Delay (~10s Explorer wait removed)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize" `
        -Name "StartupDelayInMSec" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize" `
        -Name "WaitForIdleState" -Value 0 -Kind DWord | Out-Null

    # 11. Disable WPAD Proxy Auto-Detection (Default UserConnections binary blob matching src/system.rs)
    $proxyBytes = New-Object byte[] 56
    $proxyBytes[0] = 0x46
    $proxyBytes[4] = 0x01
    $proxyBytes[8] = 0x01 # Direct connection, AUTO_DETECT (0x08) cleared
    foreach ($connVal in @("DefaultConnectionSettings", "SavedLegacySettings")) {
        Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections" `
            -Name $connVal -Value $proxyBytes -Kind Binary | Out-Null
    }

    # 12. Xbox Game Bar / GameDVR / Nexus Guide hook disabled (src/guide.rs)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\GameDVR" `
        -Name "AllowGameDVR" -Value 0 -Kind DWord | Out-Null
    foreach ($gbVal in @(
        "UseNexusForGameBarEnabled",
        "GamepadNexusChordEnabled",
        "TaskSwitcherNexusInjectionEnabled",
        "LegacyGamepadXboxGuideButtonEnabled",
        "NexusOpensTaskSwitcher",
        "ShowStartupPanel",
        "OpenOnGamepadConnect"
    )) {
        Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\GameBar" `
            -Name $gbVal -Value 0 -Kind DWord | Out-Null
    }
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\GameDVR" `
        -Name "AppCaptureEnabled" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\System\GameConfigStore" `
        -Name "GameDVR_Enabled" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications\Microsoft.XboxGamingOverlay_8wekyb3d8bbwe" `
        -Name "Disabled" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications\Microsoft.XboxGamingOverlay_8wekyb3d8bbwe" `
        -Name "DisabledByUser" -Value 1 -Kind DWord | Out-Null

    # 13. HDD / NTFS Recommended Performance Tweaks (src/hdd.rs)
    $fsKey = "$HiveSystem\ControlSet001\Control\FileSystem"
    Set-OfflineRegistryValue -HiveRelativePath $fsKey -Name "NtfsDisableLastAccessUpdate" -Value 0x80000001 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $fsKey -Name "NtfsDisable8dot3NameCreation" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $fsKey -Name "NtfsMemoryUsage" -Value 2 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $fsKey -Name "NtfsMftZoneReservation" -Value 2 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $fsKey -Name "DisableDeleteNotification" -Value 0 -Kind DWord | Out-Null

    # Delivery Optimization P2P off
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\DeliveryOptimization" `
        -Name "DODownloadMode" -Value 0 -Kind DWord | Out-Null

    # Windows Search indexing off
    if (Test-Path -LiteralPath "Registry::$HiveSystem\ControlSet001\Services\WSearch") {
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\WSearch" `
            -Name "Start" -Value 4 -Kind DWord | Out-Null
    }

    # Storage Sense auto temp-file cleanup ON (Default User)
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy" `
        -Name "01" -Value 1 -Kind DWord | Out-Null

    # 14. VBS / HVCI disabled offline so Hypervisor & Core Isolation stay off
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\DeviceGuard" `
        -Name "EnableVirtualizationBasedSecurity" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\DeviceGuard" `
        -Name "RequirePlatformSecurityFeatures" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity" `
        -Name "Enabled" -Value 0 -Kind DWord | Out-Null

    Write-Ok "All offline Stasix Ultra Performance registry settings applied."
}

function Install-StasixUltraPerfOnlineScripts {
    param(
        [Parameter(Mandatory)][string]$MountDir
    )

    Write-Info "Staging Stasix Ultra Performance online setup scripts into install.wim..."
    $setupDir = Join-Path $MountDir "Windows\Setup\Scripts\Stasix-UltraPerf"
    $progDataDir = Join-Path $MountDir "ProgramData\Stasix-UltraPerf"
    New-Item -ItemType Directory -Path $setupDir -Force | Out-Null
    New-Item -ItemType Directory -Path $progDataDir -Force | Out-Null

    $onlinePs1 = @'
<#
.SYNOPSIS
    Applies online-only Stasix Ultra Performance settings during Windows Setup
    (specialize and FirstLogonCommands), or manually at any time as Administrator.
#>
param(
    [ValidateSet("specialize", "firstlogon", "manual")]
    [string]$Stage = "manual"
)

$ErrorActionPreference = "Continue"
$logFile = Join-Path $env:SystemRoot "Temp\Stasix-UltraPerf.log"

function Write-Log {
    param([string]$Msg)
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$Stage] $Msg"
    Add-Content -LiteralPath $logFile -Value $line -ErrorAction SilentlyContinue
}

function Invoke-Quiet {
    param([string]$Exe, [string[]]$Args)
    Write-Log "RUN: $Exe $($Args -join ' ')"
    try {
        $out = & $Exe @Args 2>&1
        $code = $LASTEXITCODE
        if ($out) {
            $summary = ($out | Out-String).Trim()
            if ($summary.Length -gt 400) { $summary = $summary.Substring(0, 400) + "..." }
            Write-Log "  exit=$code | $summary"
        } else {
            Write-Log "  exit=$code"
        }
        return ($code -eq 0)
    } catch {
        Write-Log "  EXCEPTION: $_"
        return $false
    }
}

Write-Log "=== Starting Stasix Ultra Performance ($Stage) ==="

# ---- 1. Machine-wide tweaks (specialize / manual) ----
if ($Stage -in @("specialize", "manual")) {
    # 1A. Ultimate Performance Power Plan (Stasix fixed GUID + ASPM=0 + DiskIdle=0)
    $ultimateTemplate = "e9a42b02-d5df-448d-aa00-03f14749eb61"
    $stasixPlan       = "57a51700-0b00-4c00-8000-000000000001"
    $schemesReg       = "HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes"

    if (-not (Test-Path -LiteralPath "$schemesReg\$stasixPlan")) {
        Invoke-Quiet "powercfg.exe" @("/duplicatescheme", $ultimateTemplate, $stasixPlan) | Out-Null
    }
    Invoke-Quiet "powercfg.exe" @("/setacvalueindex", $stasixPlan, "SUB_PCIEXPRESS", "ASPM", "0") | Out-Null
    Invoke-Quiet "powercfg.exe" @("/setdcvalueindex", $stasixPlan, "SUB_PCIEXPRESS", "ASPM", "0") | Out-Null
    Invoke-Quiet "powercfg.exe" @("/setacvalueindex", $stasixPlan, "SUB_DISK", "DISKIDLE", "0") | Out-Null
    Invoke-Quiet "powercfg.exe" @("/setdcvalueindex", $stasixPlan, "SUB_DISK", "DISKIDLE", "0") | Out-Null
    Invoke-Quiet "powercfg.exe" @("/setactive", $stasixPlan) | Out-Null

    # 1B. Fast Startup with reduced hiberfile (src/system.rs)
    Invoke-Quiet "powercfg.exe" @("/hibernate", "on") | Out-Null
    Invoke-Quiet "powercfg.exe" @("/hibernate", "/type", "reduced") | Out-Null
    New-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" `
        -Name "HiberbootEnabled" -Value 1 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null

    # 1C. NTFS / Storage Recommended Performance Tweaks (src/hdd.rs)
    Invoke-Quiet "fsutil.exe" @("behavior", "set", "disablelastaccess", "1") | Out-Null
    Invoke-Quiet "fsutil.exe" @("behavior", "set", "disable8dot3", "1") | Out-Null
    Invoke-Quiet "fsutil.exe" @("behavior", "set", "memoryusage", "2") | Out-Null
    Invoke-Quiet "fsutil.exe" @("behavior", "set", "mftzone", "2") | Out-Null
    Invoke-Quiet "fsutil.exe" @("behavior", "set", "DisableDeleteNotify", "0") | Out-Null

    # Keep kernel & drivers in RAM if total physical RAM >= 8 GB (src/hdd.rs)
    try {
        $ramBytes = (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory
        $ramGB = [math]::Round($ramBytes / 1GB, 1)
        if ($ramGB -ge 7.5) {
            New-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management" `
                -Name "DisablePagingExecutive" -Value 1 -PropertyType DWord -Force | Out-Null
            Write-Log "Enabled DisablePagingExecutive=1 (detected $ramGB GB RAM)."
        } else {
            Write-Log "Skipped DisablePagingExecutive ($ramGB GB RAM < 8 GB)."
        }
    } catch {
        Write-Log "Could not query RAM size for DisablePagingExecutive: $_"
    }

    # 1D. BCD Boot Speedups (src/bcd.rs + src/system.rs quiet boot)
    Invoke-Quiet "bcdedit.exe" @("/set", "{current}", "bootmenupolicy", "legacy") | Out-Null
    Invoke-Quiet "bcdedit.exe" @("/set", "{current}", "bootstatuspolicy", "IgnoreAllFailures") | Out-Null
    Invoke-Quiet "bcdedit.exe" @("/set", "{current}", "hypervisorlaunchtype", "off") | Out-Null
    Invoke-Quiet "bcdedit.exe" @("/set", "{globalsettings}", "bootuxdisabled", "on") | Out-Null
    Invoke-Quiet "bcdedit.exe" @("/set", "{fwbootmgr}", "timeout", "0") | Out-Null

    # Set 0s boot menu timeout only if there is a single OS entry (avoids hiding dual-boot menu)
    try {
        $osLoaders = (& bcdedit.exe /enum osloader 2>&1 | Select-String -Pattern '^\s*identifier\s+').Count
        if ($osLoaders -le 1) {
            Invoke-Quiet "bcdedit.exe" @("/timeout", "0") | Out-Null
            Invoke-Quiet "bcdedit.exe" @("/deletevalue", "{bootmgr}", "displaybootmenu") | Out-Null
        } else {
            Write-Log "Detected $osLoaders OS loader entries; leaving boot menu timeout unchanged for dual-boot."
        }
    } catch {
        Write-Log "BCD OS count check failed: $_"
    }

    # 1E. Windows Firewall OFF across all profiles (keeps mpssvc running)
    Invoke-Quiet "netsh.exe" @("advfirewall", "set", "allprofiles", "state", "off") | Out-Null
}

# ---- 2. First-logon per-user + hardware-dependent tweaks (firstlogon / manual) ----
if ($Stage -in @("firstlogon", "manual")) {
    # Re-assert Ultimate Performance plan in case OOBE reset power scheme
    $stasixPlan = "57a51700-0b00-4c00-8000-000000000001"
    Invoke-Quiet "powercfg.exe" @("/setactive", $stasixPlan) | Out-Null

    # 2A. Per-user HKCU tweaks (WPAD proxy off, startup delay off, fast shutdown, Game Bar off, Storage Sense on)
    try {
        $connPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections"
        if (-not (Test-Path -LiteralPath $connPath)) { New-Item -Path $connPath -Force | Out-Null }
        foreach ($valName in @("DefaultConnectionSettings", "SavedLegacySettings")) {
            $cur = (Get-ItemProperty -LiteralPath $connPath -Name $valName -ErrorAction SilentlyContinue).$valName
            if ($cur -is [byte[]] -and $cur.Length -ge 12) {
                $bytes = [byte[]]$cur.Clone()
            } else {
                $bytes = New-Object byte[] 56
                $bytes[0] = 0x46
                $bytes[8] = 0x09
            }
            $bytes[8] = $bytes[8] -band (-bnot 0x08)
            $counter = [BitConverter]::ToUInt32($bytes, 4) + 1
            [Array]::Copy([BitConverter]::GetBytes([uint32]$counter), 0, $bytes, 4, 4)
            New-ItemProperty -LiteralPath $connPath -Name $valName -Value $bytes -PropertyType Binary -Force | Out-Null
        }

        $serPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize"
        if (-not (Test-Path -LiteralPath $serPath)) { New-Item -Path $serPath -Force | Out-Null }
        New-ItemProperty -LiteralPath $serPath -Name "StartupDelayInMSec" -Value 0 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -LiteralPath $serPath -Name "WaitForIdleState" -Value 0 -PropertyType DWord -Force | Out-Null

        $deskPath = "HKCU:\Control Panel\Desktop"
        New-ItemProperty -LiteralPath $deskPath -Name "WaitToKillAppTimeout" -Value "2000" -PropertyType String -Force | Out-Null
        New-ItemProperty -LiteralPath $deskPath -Name "HungAppTimeout" -Value "1000" -PropertyType String -Force | Out-Null
        New-ItemProperty -LiteralPath $deskPath -Name "AutoEndTasks" -Value "1" -PropertyType String -Force | Out-Null

        $gbPath = "HKCU:\Software\Microsoft\GameBar"
        if (-not (Test-Path -LiteralPath $gbPath)) { New-Item -Path $gbPath -Force | Out-Null }
        foreach ($v in @("UseNexusForGameBarEnabled","GamepadNexusChordEnabled","TaskSwitcherNexusInjectionEnabled","LegacyGamepadXboxGuideButtonEnabled","NexusOpensTaskSwitcher","ShowStartupPanel","OpenOnGamepadConnect")) {
            New-ItemProperty -LiteralPath $gbPath -Name $v -Value 0 -PropertyType DWord -Force | Out-Null
        }

        $ssPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy"
        if (-not (Test-Path -LiteralPath $ssPath)) { New-Item -Path $ssPath -Force | Out-Null }
        New-ItemProperty -LiteralPath $ssPath -Name "01" -Value 1 -PropertyType DWord -Force | Out-Null

        Write-Log "Applied HKCU Stasix Ultra Performance tweaks."
    } catch {
        Write-Log "HKCU tweaks warning: $_"
    }

    # 2B. NVIDIA GPU Ultra Performance (only runs if NVIDIA adapter / nvapi64.dll is detected)
    try {
        $displayClass = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        $nvAdapters = Get-ChildItem -LiteralPath $displayClass -ErrorAction SilentlyContinue | Where-Object {
            $_.PSChildName -match '^\d{4}$'
        } | Where-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            ($p.ProviderName -eq "NVIDIA") -or ($p.MatchingDeviceId -like "*VEN_10DE*")
        }

        foreach ($adapter in $nvAdapters) {
            New-ItemProperty -LiteralPath $adapter.PSPath -Name "EnableRuntimePowerManagement" -Value 0 -PropertyType DWord -Force | Out-Null
            Write-Log "Disabled NVIDIA RTD3 on $($adapter.PSChildName)."
        }

        # Disable NVIDIA nView logon tasks (nWizard_*) and set NVWMI to Manual (src/system.rs)
        $taskTree = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree"
        Get-ChildItem -LiteralPath $taskTree -ErrorAction SilentlyContinue | Where-Object {
            $_.PSChildName -like "nWizard_*"
        } | ForEach-Object {
            Invoke-Quiet "schtasks.exe" @("/change", "/tn", $_.PSChildName, "/disable") | Out-Null
        }
        if (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\NVWMI") {
            Invoke-Quiet "sc.exe" @("config", "NVWMI", "start=", "demand") | Out-Null
            Invoke-Quiet "sc.exe" @("stop", "NVWMI") | Out-Null
        }

        # Apply all 18 NVIDIA DRS Global Ultra Performance settings via nvapi64.dll (src/nvidia.rs)
        $nvapiPath = Join-Path $env:SystemRoot "System32\nvapi64.dll"
        if (Test-Path -LiteralPath $nvapiPath) {
            Write-Log "Detected nvapi64.dll; applying all 18 Stasix NVIDIA DRS Ultra Performance settings..."
            $nvCSharp = @"
using System;
using System.Runtime.InteropServices;

public static class StasixNvDrs {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr LoadLibraryW(string name);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Ansi)]
    private static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr NvQueryInterface(uint id);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvInit();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvCreateSession(out IntPtr session);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvLoadSettings(IntPtr session);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvGetBaseProfile(IntPtr session, out IntPtr profile);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvSetSetting(IntPtr session, IntPtr profile, IntPtr setting);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvSaveSettings(IntPtr session);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int NvDestroySession(IntPtr session);

    public static int ApplyUltra() {
        IntPtr lib = LoadLibraryW("nvapi64.dll");
        if (lib == IntPtr.Zero) return -1;
        IntPtr qiPtr = GetProcAddress(lib, "nvapi_QueryInterface");
        if (qiPtr == IntPtr.Zero) return -2;
        var qi = (NvQueryInterface)Marshal.GetDelegateForFunctionPointer(qiPtr, typeof(NvQueryInterface));

        var init = (NvInit)Marshal.GetDelegateForFunctionPointer(qi(0x0150E828u), typeof(NvInit));
        var createSession = (NvCreateSession)Marshal.GetDelegateForFunctionPointer(qi(0x0694D52Eu), typeof(NvCreateSession));
        var loadSettings = (NvLoadSettings)Marshal.GetDelegateForFunctionPointer(qi(0x375DBD6Bu), typeof(NvLoadSettings));
        var getBaseProfile = (NvGetBaseProfile)Marshal.GetDelegateForFunctionPointer(qi(0x617BFF9Fu), typeof(NvGetBaseProfile));
        var setSetting = (NvSetSetting)Marshal.GetDelegateForFunctionPointer(qi(0x577DD202u), typeof(NvSetSetting));
        var saveSettings = (NvSaveSettings)Marshal.GetDelegateForFunctionPointer(qi(0xFCBC7E14u), typeof(NvSaveSettings));
        var destroySession = (NvDestroySession)Marshal.GetDelegateForFunctionPointer(qi(0xDAD9CFF8u), typeof(NvDestroySession));

        if (init() != 0) return -3;
        IntPtr session;
        if (createSession(out session) != 0 || session == IntPtr.Zero) return -4;

        try {
            if (loadSettings(session) != 0) return -5;
            IntPtr globalProfile;
            if (getBaseProfile(session, out globalProfile) != 0 || globalProfile == IntPtr.Zero) return -6;

            // Exact 18 Ultra Performance DRS settings from Stasix (src/nvidia.rs)
            uint[][] pairs = new uint[][] {
                new uint[] { 0x1057EB71u, 1u },          // Power management: Prefer maximum performance
                new uint[] { 0x007BA09Eu, 1u },          // Low latency mode: On
                new uint[] { 0x10835002u, 0u },          // Max frame rate: Off
                new uint[] { 0x0064B541u, 1u },          // Preferred refresh rate: Highest available
                new uint[] { 0x00AC8497u, 0xFFFFFFFFu }, // Shader cache size: Unlimited
                new uint[] { 0x20C1221Eu, 1u },          // Threaded optimization: On
                new uint[] { 0x00CE2691u, 20u },         // Texture filtering - Quality: High performance
                new uint[] { 0x00E73211u, 1u },          // Texture filtering - Anisotropic sample opt: On
                new uint[] { 0x002ECAF2u, 0u },          // Texture filtering - Trilinear opt: On
                new uint[] { 0x0019BB68u, 0u },          // Texture filtering - Negative LOD bias: Allow
                new uint[] { 0x10D2BB16u, 0u },          // Anisotropic filtering: Application-controlled
                new uint[] { 0x107EFC5Bu, 0u },          // Antialiasing - Mode: Application-controlled
                new uint[] { 0x1074C972u, 0u },          // Antialiasing - FXAA: Off
                new uint[] { 0x10FC2D9Cu, 0u },          // Antialiasing - Transparency MS: Off
                new uint[] { 0x10D48A85u, 0u },          // Antialiasing - Transparency SS: Off
                new uint[] { 0x0098C1ACu, 0u },          // MFAA: Off
                new uint[] { 0x00667329u, 0u },          // Ambient occlusion: Off
                new uint[] { 0x20D690F8u, 1u },          // Vulkan/OpenGL present: Layered on DXGI swapchain
                new uint[] { 0x20FDD1F9u, 0u }           // Triple buffering: Off
            };

            const int structSize = 12320;
            uint version = (uint)structSize | (1u << 16);
            IntPtr buf = Marshal.AllocHGlobal(structSize);
            try {
                byte[] zeros = new byte[structSize];
                foreach (var pair in pairs) {
                    Marshal.Copy(zeros, 0, buf, structSize);
                    Marshal.WriteInt32(buf, 0, unchecked((int)version));
                    Marshal.WriteInt32(buf, 4100, unchecked((int)pair[0])); // id
                    Marshal.WriteInt32(buf, 4104, 0);                       // ty = DWORD
                    Marshal.WriteInt32(buf, 8220, unchecked((int)pair[1])); // current[0]
                    setSetting(session, globalProfile, buf);
                }
            } finally {
                Marshal.FreeHGlobal(buf);
            }

            return saveSettings(session);
        } finally {
            destroySession(session);
        }
    }
}
"@
            Add-Type -TypeDefinition $nvCSharp -Language CSharp -ErrorAction Stop
            $nvRes = [StasixNvDrs]::ApplyUltra()
            Write-Log "NVIDIA DRS Ultra Performance ApplyUltra() returned $nvRes."
        } else {
            Write-Log "nvapi64.dll not present; skipping NVIDIA DRS Ultra Performance."
        }
    } catch {
        Write-Log "NVIDIA optimization skipped/warning: $_"
    }

    # 2C. Lenovo ThinkPad BIOS Ultra Performance (only runs if Lenovo WMI classes exist & unlocked; src/bios.rs)
    try {
        $biosSettings = Get-CimInstance -Namespace "root\WMI" -ClassName "Lenovo_BiosSetting" -ErrorAction SilentlyContinue
        if ($biosSettings) {
            Write-Log "Detected Lenovo WMI BIOS interface; checking Ultra Performance BIOS settings..."
            $getSel = Get-CimInstance -Namespace "root\WMI" -ClassName "Lenovo_GetBiosSelections" -ErrorAction SilentlyContinue
            $setInst = Get-CimInstance -Namespace "root\WMI" -ClassName "Lenovo_SetBiosSetting" -ErrorAction SilentlyContinue
            $saveInst = Get-CimInstance -Namespace "root\WMI" -ClassName "Lenovo_SaveBiosSettings" -ErrorAction SilentlyContinue

            if ($getSel -and $setInst -and $saveInst) {
                $ultraBios = [ordered]@{
                    "AdaptiveThermalManagementAC"      = "MaximizePerformance"
                    "AdaptiveThermalManagementBattery" = "MaximizePerformance"
                    "CPUPowerManagement"               = "Disable"
                    "SpeedStep"                        = "Enable"
                    "CoreMultiProcessing"              = "Enable"
                    "HyperThreadingTechnology"         = "Enable"
                    "TotalGraphicsMemory"              = "*max"
                    "GraphicsDevice"                   = "DiscreteGfx"
                    "BootMode"                         = "Quick"
                    "BootTimeExtension"                = "Disable"
                    "DeviceGuard"                      = "Disable"
                    "TXTFeature"                       = "Disable"
                    "KernelDmaProtection"              = "Disable"
                    "VTdFeature"                       = "Disable"
                    "VirtualizationTechnology"         = "Disable"
                    "SGXControl"                       = "*sgx-off"
                    "WakeOnLAN"                        = "Disable"
                    "BootOrder"                        = "*nvme-first"
                    "IPv4NetworkStack"                 = "Disable"
                    "IPv6NetworkStack"                 = "Disable"
                    "FingerprintReaderAccess"          = "Disable"
                    "AMTControl"                       = "Disable"
                    "EthernetLANOptionROM"             = "Disable"
                }

                $currentMap = @{}
                foreach ($row in $biosSettings) {
                    if ($row.CurrentSetting -and $row.CurrentSetting.Contains(",")) {
                        $parts = $row.CurrentSetting.Split(",", 2)
                        $currentMap[$parts[0]] = $parts[1]
                    }
                }

                $changedAny = $false
                foreach ($name in $ultraBios.Keys) {
                    if (-not $currentMap.ContainsKey($name)) { continue }
                    $curVal = $currentMap[$name]
                    $wantSpec = $ultraBios[$name]
                    $targetVal = $null

                    if ($wantSpec -eq "*nvme-first") {
                        $devs = $curVal.Split(":")
                        $nvme = @($devs | Where-Object { $_ -like "NVMe*" })
                        $rest = @($devs | Where-Object { $_ -notlike "NVMe*" })
                        if ($nvme.Count -gt 0) {
                            $targetVal = ($nvme + $rest) -join ":"
                        }
                    } else {
                        $selOut = Invoke-CimMethod -InputObject $getSel -MethodName "GetBiosSelections" -Arguments @{ Item = $name } -ErrorAction SilentlyContinue
                        $choices = @()
                        if ($selOut -and $selOut.Selections) {
                            $choices = $selOut.Selections.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ }
                        }
                        if ($wantSpec -eq "*sgx-off") {
                            if ($curVal -eq "Enable" -and ($choices -contains "Disable")) { $targetVal = "Disable" }
                        } elseif ($wantSpec -eq "*max") {
                            if ($choices.Count -gt 0) { $targetVal = $choices[-1] }
                        } else {
                            if ($choices -contains $wantSpec) { $targetVal = $wantSpec }
                        }
                    }

                    if ($targetVal -and $targetVal -ne $curVal) {
                        $res = Invoke-CimMethod -InputObject $setInst -MethodName "SetBiosSetting" -Arguments @{ Parameter = "$name,$targetVal" } -ErrorAction SilentlyContinue
                        Write-Log "BIOS $name : $curVal -> $targetVal (return=$($res.return))"
                        if ($res -and $res.return -eq "Success") { $changedAny = $true }
                    }
                }

                if ($changedAny) {
                    $saveRes = Invoke-CimMethod -InputObject $saveInst -MethodName "SaveBiosSettings" -Arguments @{ Parameter = "" } -ErrorAction SilentlyContinue
                    Write-Log "Lenovo SaveBiosSettings return=$($saveRes.return)"
                }
            }
        }
    } catch {
        Write-Log "Lenovo WMI BIOS check skipped/warning: $_"
    }
}

Write-Log "=== Finished Stasix Ultra Performance ($Stage) ==="
exit 0
'@

    $runCmd = @'
@echo off
setlocal
set "STAGE=%~1"
if "%STAGE%"=="" set "STAGE=firstlogon"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemRoot%\Setup\Scripts\Stasix-UltraPerf\Apply-StasixUltraPerformance.ps1" -Stage %STAGE%
exit /b 0
'@

    Set-Content -LiteralPath (Join-Path $setupDir "Apply-StasixUltraPerformance.ps1") -Value $onlinePs1 -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $setupDir "Run-OnSetup.cmd") -Value $runCmd -Encoding ASCII
    Copy-Item -Path (Join-Path $setupDir "*") -Destination $progDataDir -Force

    Write-Ok "Staged Stasix Ultra Performance online scripts (log: C:\Windows\Temp\Stasix-UltraPerf.log)."
}
