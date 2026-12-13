<#
.SYNOPSIS
    Deep offline + online-staged debloat module for Windows 10 22H2 ISOs.

.DESCRIPTION
    Dot-sourced by Build-Win10Iso.ps1 when -UltraDebloat is specified.
    Removes OneDrive, Microsoft Defender (services, drivers, policies, binaries, UI),
    Microsoft Edge browser & updater, bloated Windows capabilities & optional features,
    telemetry/autologgers, ads, Cortana, News & Interests, Meet Now, background apps,
    and telemetry/Defender scheduled tasks — while keeping Microsoft Store, Xbox/Game Pass,
    Media Foundation codecs, and Windows Update servicing healthy.
#>

Set-StrictMode -Version Latest

function Remove-OfflinePathForce {
    param([Parameter(Mandatory)][string]$TargetPath)
    if (-not (Test-Path -LiteralPath $TargetPath)) {
        return $false
    }
    try {
        if ((Get-Item -LiteralPath $TargetPath -Force).PSIsContainer) {
            & takeown.exe /F $TargetPath /A /R /D Y 2>&1 | Out-Null
            & icacls.exe $TargetPath /grant "*S-1-5-32-544:(OI)(CI)F" /T /C /Q 2>&1 | Out-Null
        } else {
            & takeown.exe /F $TargetPath /A 2>&1 | Out-Null
            & icacls.exe $TargetPath /grant "*S-1-5-32-544:F" /C /Q 2>&1 | Out-Null
        }
        Remove-Item -LiteralPath $TargetPath -Recurse -Force -ErrorAction Stop
        return $true
    } catch {
        Write-Warn "  Could not completely remove '$TargetPath': $($_.Exception.Message)"
        return $false
    }
}

function Invoke-OfflineUltraDebloatPackages {
    param(
        [Parameter(Mandatory)][string]$MountDir,
        [Parameter()][bool]$RemoveDefender = $true,
        [Parameter()][bool]$RemoveOneDrive = $true,
        [Parameter()][bool]$RemoveEdge = $true
    )

    Write-Info "Running Ultra Debloat offline package, capability, feature, and file removal..."

    # 1. Remove bloated Windows Capabilities (Features on Demand)
    $capPatterns = @(
        '^App\.Support\.QuickAssist',
        '^App\.StepsRecorder',
        '^Browser\.InternetExplorer',
        '^MathRecognizer',
        '^Microsoft\.Windows\.WordPad',
        '^OneCoreUAP\.OneSync',
        '^Print\.Fax\.Scan'
    )
    if ($RemoveDefender) {
        $capPatterns += '^Windows\.Defender'
    }

    try {
        $installedCaps = @(Get-WindowsCapability -Path $MountDir -ErrorAction Stop | Where-Object { $_.State -eq 'Installed' })
        $removedCaps = 0
        foreach ($cap in $installedCaps) {
            $matched = $false
            foreach ($pat in $capPatterns) {
                if ($cap.Name -match $pat) { $matched = $true; break }
            }
            if ($matched) {
                Write-Info "  [REMOVE CAP] $($cap.Name)"
                try {
                    Remove-WindowsCapability -Path $MountDir -Name $cap.Name -ErrorAction Stop | Out-Null
                    $removedCaps++
                } catch {
                    Write-Warn "  Skipped capability '$($cap.Name)': $($_.Exception.Message)"
                }
            }
        }
        Write-Ok "Removed $removedCaps bloated Windows capability package(s)."
    } catch {
        Write-Warn "Capability enumeration warning: $($_.Exception.Message)"
    }

    # 2. Disable bloated Optional Features (keeping MediaPlayback / codecs intact for games)
    $featuresToDisable = @(
        "WorkFolders-Client",
        "Printing-XPSServices-Features",
        "MSRDC-Infrastructure",
        "SMB1Protocol",
        "Internet-Explorer-Optional-amd64"
    )
    if ($RemoveDefender) {
        $featuresToDisable += @(
            "Windows-Defender-Default-Definitions",
            "Windows-Defender-ApplicationGuard"
        )
    }

    try {
        $enabledFeatures = @(Get-WindowsOptionalFeature -Path $MountDir -ErrorAction Stop | Where-Object { $_.State -eq 'Enabled' })
        $disabledFeatCount = 0
        foreach ($feat in $enabledFeatures) {
            if ($featuresToDisable -contains $feat.FeatureName) {
                Write-Info "  [DISABLE FEATURE] $($feat.FeatureName)"
                try {
                    Disable-WindowsOptionalFeature -Path $MountDir -FeatureName $feat.FeatureName -Remove -ErrorAction Stop | Out-Null
                    $disabledFeatCount++
                } catch {
                    try {
                        Disable-WindowsOptionalFeature -Path $MountDir -FeatureName $feat.FeatureName -ErrorAction Stop | Out-Null
                        $disabledFeatCount++
                    } catch {
                        Write-Warn "  Skipped optional feature '$($feat.FeatureName)': $($_.Exception.Message)"
                    }
                }
            }
        }
        Write-Ok "Disabled $disabledFeatCount optional Windows feature(s)."
    } catch {
        Write-Warn "Optional feature enumeration warning: $($_.Exception.Message)"
    }

    # 3. Full OneDrive File Removal
    if ($RemoveOneDrive) {
        Write-Info "Removing OneDrive installers and shortcuts from mounted image..."
        $odPaths = @(
            (Join-Path $MountDir "Windows\SysWOW64\OneDriveSetup.exe"),
            (Join-Path $MountDir "Windows\System32\OneDriveSetup.exe"),
            (Join-Path $MountDir "Windows\SysWOW64\OneDrive.ico"),
            (Join-Path $MountDir "ProgramData\Microsoft OneDrive"),
            (Join-Path $MountDir "Users\Default\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\OneDrive.lnk"),
            (Join-Path $MountDir "Users\Default\AppData\Local\Microsoft\OneDrive")
        )
        $odRemoved = 0
        foreach ($p in $odPaths) {
            if (Remove-OfflinePathForce -TargetPath $p) { $odRemoved++ }
        }
        Write-Ok "Removed $odRemoved OneDrive file/folder path(s)."
    }

    # 4. Full Microsoft Defender File & SystemApp Removal (WinSxS untouched to preserve servicing health)
    if ($RemoveDefender) {
        Write-Info "Removing Microsoft Defender executables, ProgramData, and SecHealthUI SystemApp..."
        $defPaths = @(
            (Join-Path $MountDir "Program Files\Windows Defender\MsMpEng.exe"),
            (Join-Path $MountDir "Program Files\Windows Defender\MpCmdRun.exe"),
            (Join-Path $MountDir "Program Files\Windows Defender\NisSrv.exe"),
            (Join-Path $MountDir "Program Files\Windows Defender\ConfigSecurityPolicy.exe"),
            (Join-Path $MountDir "Program Files\Windows Defender\MSASCui.exe"),
            (Join-Path $MountDir "Program Files\Windows Defender\MSASCuiL.exe"),
            (Join-Path $MountDir "Program Files\Windows Defender Advanced Threat Protection"),
            (Join-Path $MountDir "ProgramData\Microsoft\Windows Defender"),
            (Join-Path $MountDir "ProgramData\Microsoft\Windows Defender Advanced Threat Protection"),
            (Join-Path $MountDir "Windows\System32\SecurityHealthSystray.exe"),
            (Join-Path $MountDir "Windows\System32\SecurityHealthService.exe")
        )
        # Also remove SecHealthUI SystemApp directory if present
        $sysAppsDir = Join-Path $MountDir "Windows\SystemApps"
        if (Test-Path -LiteralPath $sysAppsDir) {
            Get-ChildItem -LiteralPath $sysAppsDir -Directory -Filter "Microsoft.Windows.SecHealthUI*" -ErrorAction SilentlyContinue | ForEach-Object {
                $defPaths += $_.FullName
            }
        }
        $defRemoved = 0
        foreach ($p in $defPaths) {
            if (Remove-OfflinePathForce -TargetPath $p) { $defRemoved++ }
        }
        Write-Ok "Removed $defRemoved Microsoft Defender binary/UI path(s)."
    }

    # 5. Microsoft Edge Browser & Updater Removal (keeps EdgeWebView if present for app compatibility)
    if ($RemoveEdge) {
        Write-Info "Removing Microsoft Edge browser & updater (preserving EdgeWebView if present)..."
        $edgePaths = @(
            (Join-Path $MountDir "Program Files (x86)\Microsoft\Edge"),
            (Join-Path $MountDir "Program Files (x86)\Microsoft\EdgeCore"),
            (Join-Path $MountDir "Program Files (x86)\Microsoft\EdgeUpdate"),
            (Join-Path $MountDir "Program Files\Microsoft\Edge"),
            (Join-Path $MountDir "Program Files\Microsoft\EdgeCore"),
            (Join-Path $MountDir "Program Files\Microsoft\EdgeUpdate"),
            (Join-Path $MountDir "ProgramData\Microsoft\EdgeUpdate"),
            (Join-Path $MountDir "Users\Public\Desktop\Microsoft Edge.lnk"),
            (Join-Path $MountDir "ProgramData\Microsoft\Windows\Start Menu\Programs\Microsoft Edge.lnk")
        )
        $edgeRemoved = 0
        foreach ($p in $edgePaths) {
            if (Remove-OfflinePathForce -TargetPath $p) { $edgeRemoved++ }
        }
        Write-Ok "Removed $edgeRemoved Microsoft Edge path(s)."
    }

    # 6. Remove RetailDemo offline content
    $retailPath = Join-Path $MountDir "ProgramData\Microsoft\Windows\RetailDemo"
    if (Remove-OfflinePathForce -TargetPath $retailPath) {
        Write-Info "  [OK] Removed RetailDemo offline content."
    }
}

function Invoke-OfflineUltraDebloatRegistry {
    param(
        [Parameter(Mandatory)][string]$HiveSystem,
        [Parameter(Mandatory)][string]$HiveSoftware,
        [Parameter(Mandatory)][string]$HiveDefault,
        [Parameter()][bool]$RemoveDefender = $true,
        [Parameter()][bool]$RemoveOneDrive = $true,
        [Parameter()][bool]$RemoveEdge = $true
    )

    Write-Info "Applying Ultra Debloat offline registry policies (OneDrive, Defender, Telemetry, Ads, Bloat)..."

    # ---- 1. OneDrive Policies, Run Removal, Explorer Pin Removal ----
    if ($RemoveOneDrive) {
        Remove-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Run" -Name "OneDriveSetup" | Out-Null

        $odPol = "$HiveSoftware\Policies\Microsoft\Windows\OneDrive"
        Set-OfflineRegistryValue -HiveRelativePath $odPol -Name "DisableFileSyncNGSC" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $odPol -Name "DisableFileSync" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $odPol -Name "DisableLibrariesDefaultSaveToOneDrive" -Value 1 -Kind DWord | Out-Null

        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}" `
            -Name "System.IsPinnedToNameSpaceTree" -Value 0 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Classes\WOW6432Node\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}" `
            -Name "System.IsPinnedToNameSpaceTree" -Value 0 -Kind DWord | Out-Null
        Write-Info "  [OK] OneDrive disabled via GPO, Default User Run entry removed, Explorer pin hidden."
    }

    # ---- 2. Microsoft Defender & Security Center Complete Offline Neutralization ----
    if ($RemoveDefender) {
        # Remove SecurityHealthSystray Run key
        Remove-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows\CurrentVersion\Run" -Name "SecurityHealth" | Out-Null

        # Disable all Defender, ELAM, Minifilter, Security Center & System Guard services/drivers
        $allDefenderSvcs = @(
            "WinDefend", "WdNisSvc", "WdFilter", "WdNisDrv", "WdBoot",
            "Sense", "MDCoreSvc", "SecurityHealthService", "wscsvc",
            "webthreatdefsvc", "webthreatdefusersvc", "SgrmBroker", "SgrmAgent"
        )
        $defDisabledCount = 0
        foreach ($svc in $allDefenderSvcs) {
            if (Test-Path -LiteralPath "Registry::$HiveSystem\ControlSet001\Services\$svc") {
                if (Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\$svc" -Name "Start" -Value 4 -Kind DWord) {
                    $defDisabledCount++
                }
            }
        }

        # Defender GPO Policies
        $defPol = "$HiveSoftware\Policies\Microsoft\Windows Defender"
        Set-OfflineRegistryValue -HiveRelativePath $defPol -Name "DisableAntiSpyware" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defPol -Name "DisableAntiVirus" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defPol -Name "ServiceKeepAlive" -Value 0 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defPol -Name "AllowFastServiceStartup" -Value 0 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defPol -Name "DisableRoutinelyTakingAction" -Value 1 -Kind DWord | Out-Null

        $defRtp = "$defPol\Real-Time Protection"
        foreach ($rtpVal in @(
            "DisableRealtimeMonitoring",
            "DisableBehaviorMonitoring",
            "DisableOnAccessProtection",
            "DisableScanOnRealtimeEnable",
            "DisableIOAVProtection",
            "DisableRawWriteNotification"
        )) {
            Set-OfflineRegistryValue -HiveRelativePath $defRtp -Name $rtpVal -Value 1 -Kind DWord | Out-Null
        }

        $defSpynet = "$defPol\Spynet"
        Set-OfflineRegistryValue -HiveRelativePath $defSpynet -Name "SpyNetReporting" -Value 0 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defSpynet -Name "SubmitSamplesConsent" -Value 2 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath $defSpynet -Name "DisableBlockAtFirstSeen" -Value 1 -Kind DWord | Out-Null

        # Tamper Protection off
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows Defender\Features" -Name "TamperProtection" -Value 0 -Kind DWord | Out-Null

        # Hide Security Center notifications & tray icon
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows Defender Security Center\Notifications" `
            -Name "DisableNotifications" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows Defender Security Center\Notifications" `
            -Name "DisableEnhancedNotifications" -Value 1 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows Defender Security Center\Systray" `
            -Name "HideSystray" -Value 1 -Kind DWord | Out-Null

        # Disable SmartScreen
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\System" -Name "EnableSmartScreen" -Value 0 -Kind DWord | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\System" -Name "ShellSmartScreenLevel" -Value "Off" -Kind String | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows\CurrentVersion\Explorer" -Name "SmartScreenEnabled" -Value "Off" -Kind String | Out-Null
        Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\AppHost" -Name "EnableWebContentEvaluation" -Value 0 -Kind DWord | Out-Null

        Write-Info "  [OK] Microsoft Defender & Security Center neutralized ($defDisabledCount services/drivers disabled + GPO + SmartScreen off)."
    }

    # ---- 3. Microsoft Edge Updater & Auto-Reinstall Block ----
    if ($RemoveEdge) {
        Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\EdgeUpdate" `
            -Name "DoNotUpdateToEdgeWithChromium" -Value 1 -Kind DWord | Out-Null
        foreach ($edgeSvc in @("edgeupdate", "edgeupdatem", "MicrosoftEdgeElevationService")) {
            if (Test-Path -LiteralPath "Registry::$HiveSystem\ControlSet001\Services\$edgeSvc") {
                Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\$edgeSvc" -Name "Start" -Value 4 -Kind DWord | Out-Null
            }
        }
        Write-Info "  [OK] Microsoft Edge auto-reinstall & updater services blocked."
    }

    # ---- 4. Deep Telemetry, Diagnostics, Error Reporting & WMI Autologgers OFF ----
    $dcPol = "$HiveSoftware\Policies\Microsoft\Windows\DataCollection"
    Set-OfflineRegistryValue -HiveRelativePath $dcPol -Name "AllowTelemetry" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $dcPol -Name "DoNotShowFeedbackNotifications" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $dcPol -Name "DisableOneSettingsDownloads" -Value 1 -Kind DWord | Out-Null

    $dcCur = "$HiveSoftware\Microsoft\Windows\CurrentVersion\Policies\DataCollection"
    Set-OfflineRegistryValue -HiveRelativePath $dcCur -Name "AllowTelemetry" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $dcCur -Name "MaxTelemetryAllowed" -Value 0 -Kind DWord | Out-Null

    $appCompat = "$HiveSoftware\Policies\Microsoft\Windows\AppCompat"
    Set-OfflineRegistryValue -HiveRelativePath $appCompat -Name "AITEnable" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $appCompat -Name "DisableInventory" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $appCompat -Name "DisablePCA" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $appCompat -Name "DisableUAR" -Value 1 -Kind DWord | Out-Null

    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\AdvertisingInfo" -Name "DisabledByGroupPolicy" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\SQMClient\Windows" -Name "CEIPEnable" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\Windows Error Reporting" -Name "Disabled" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\Windows Error Reporting" -Name "DontSendAdditionalData" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\OOBE" -Name "DisablePrivacyExperience" -Value 1 -Kind DWord | Out-Null

    # Disable DiagTrack & SQM WMI Autologgers
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\WMI\Autologger\AutoLogger-Diagtrack-Listener" -Name "Start" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Control\WMI\Autologger\SQMLogger" -Name "Start" -Value 0 -Kind DWord | Out-Null

    # ---- 5. News & Interests, Meet Now, Cortana, Bing Search, People, Background Apps OFF ----
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\Windows Feeds" -Name "EnableFeeds" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\Explorer" -Name "HidePeopleBar" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Policies\Microsoft\Windows\Explorer" -Name "DisableSearchBoxSuggestions" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveSoftware\Microsoft\Windows\CurrentVersion\Policies\Explorer" -Name "HideSCAMeetNow" -Value 1 -Kind DWord | Out-Null

    $winSearchPol = "$HiveSoftware\Policies\Microsoft\Windows\Windows Search"
    Set-OfflineRegistryValue -HiveRelativePath $winSearchPol -Name "AllowCortana" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $winSearchPol -Name "AllowSearchToUseLocation" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $winSearchPol -Name "DisableWebSearch" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $winSearchPol -Name "ConnectedSearchUseWeb" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $winSearchPol -Name "EnableDynamicContentInWSB" -Value 0 -Kind DWord | Out-Null

    # Default User clean UI & privacy defaults
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Search" -Name "BingSearchEnabled" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Search" -Name "CortanaConsent" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Search" -Name "SearchboxTaskbarMode" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\SearchSettings" -Name "IsDynamicSearchBoxEnabled" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Feeds" -Name "ShellFeedsTaskbarViewMode" -Value 2 -Kind DWord | Out-Null

    $advDef = "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
    Set-OfflineRegistryValue -HiveRelativePath $advDef -Name "ShowCortanaButton" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $advDef -Name "ShowTaskViewButton" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $advDef -Name "TaskbarMn" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $advDef -Name "Start_TrackProgs" -Value 0 -Kind DWord | Out-Null

    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications" -Name "GlobalUserDisabled" -Value 1 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\Privacy" -Name "TailoredExperiencesWithDiagnosticDataEnabled" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" -Name "Enabled" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Siuf\Rules" -Name "NumberOfSIUFInPeriod" -Value 0 -Kind DWord | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath "$HiveDefault\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement" -Name "ScoobeSystemSettingEnabled" -Value 0 -Kind DWord | Out-Null

    # ---- 6. Disable Pure Bloat/Telemetry Services (safe even without -ApplyStasixUltraPerformance) ----
    $bloatServices = @(
        "DiagTrack", "WerSvc", "RetailDemo", "MapsBroker", "lfsvc", "PcaSvc",
        "DPS", "WdiServiceHost", "WdiSystemHost", "diagnosticshub.standardcollector.service",
        "RemoteRegistry", "TrkWks", "Fax", "WMPNetworkSvc", "icssvc", "PhoneSvc",
        "SEMgrSvc", "WSearch", "OneSyncSvc", "MessagingService", "PimIndexMaintenanceSvc",
        "UnistoreSvc", "UserDataSvc"
    )
    $bloatSvcCount = 0
    foreach ($svc in $bloatServices) {
        if (Test-Path -LiteralPath "Registry::$HiveSystem\ControlSet001\Services\$svc") {
            if (Set-OfflineRegistryValue -HiveRelativePath "$HiveSystem\ControlSet001\Services\$svc" -Name "Start" -Value 4 -Kind DWord) {
                $bloatSvcCount++
            }
        }
    }
    Write-Ok "Ultra Debloat registry policies applied ($bloatSvcCount bloat/telemetry services disabled)."
}

function Install-UltraDebloatOnlineScripts {
    param(
        [Parameter(Mandatory)][string]$MountDir,
        [Parameter()][bool]$RemoveDefender = $true,
        [Parameter()][bool]$RemoveOneDrive = $true,
        [Parameter()][bool]$RemoveEdge = $true
    )

    Write-Info "Staging Ultra Debloat online cleanup scripts into install.wim..."
    $setupDir = Join-Path $MountDir "Windows\Setup\Scripts\UltraDebloat"
    New-Item -ItemType Directory -Path $setupDir -Force | Out-Null

    $defFlag  = if ($RemoveDefender) { '$true' } else { '$false' }
    $odFlag   = if ($RemoveOneDrive) { '$true' } else { '$false' }
    $edgeFlag = if ($RemoveEdge)     { '$true' } else { '$false' }

    $onlinePs1 = @"
param(
    [ValidateSet("specialize", "firstlogon", "manual")]
    [string]`$Stage = "manual"
)

`$ErrorActionPreference = "Continue"
`$RemoveDefender = $defFlag
`$RemoveOneDrive = $odFlag
`$RemoveEdge     = $edgeFlag
`$logFile = Join-Path `$env:SystemRoot "Temp\UltraDebloat.log"

function Write-Log {
    param([string]`$Msg)
    Add-Content -LiteralPath `$logFile -Value "[`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [`$Stage] `$Msg" -ErrorAction SilentlyContinue
}

Write-Log "=== Starting UltraDebloat (`$Stage) ==="

if (`$Stage -in @("specialize", "manual")) {
    `$tasksToDisable = @(
        "\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser",
        "\Microsoft\Windows\Application Experience\ProgramDataUpdater",
        "\Microsoft\Windows\Application Experience\StartupAppTask",
        "\Microsoft\Windows\Autochk\Proxy",
        "\Microsoft\Windows\CloudExperienceHost\CreateObjectTask",
        "\Microsoft\Windows\Customer Experience Improvement Program\Consolidator",
        "\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip",
        "\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector",
        "\Microsoft\Windows\Feedback\Siuf\DmClient",
        "\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload",
        "\Microsoft\Windows\Maps\MapsToastTask",
        "\Microsoft\Windows\Maps\MapsUpdateTask",
        "\Microsoft\Windows\Power Efficiency Diagnostics\AnalyzeSystem",
        "\Microsoft\Windows\RetailDemo\CleanupOfflineContent",
        "\Microsoft\Windows\Windows Error Reporting\QueueReporting"
    )
    if (`$RemoveDefender) {
        `$tasksToDisable += @(
            "\Microsoft\Windows\Windows Defender\Windows Defender Cache Maintenance",
            "\Microsoft\Windows\Windows Defender\Windows Defender Cleanup",
            "\Microsoft\Windows\Windows Defender\Windows Defender Scheduled Scan",
            "\Microsoft\Windows\Windows Defender\Windows Defender Verification",
            "\Microsoft\Windows\ExploitGuard\ExploitGuard MDM policy Refresh"
        )
    }

    foreach (`$task in `$tasksToDisable) {
        & schtasks.exe /Change /TN `$task /DISABLE 2>&1 | Out-Null
        if (`$LASTEXITCODE -eq 0) {
            Write-Log "Disabled task: `$task"
        }
    }

    if (`$RemoveEdge) {
        Get-ScheduledTask -TaskName "MicrosoftEdgeUpdate*" -ErrorAction SilentlyContinue | ForEach-Object {
            Disable-ScheduledTask -InputObject `$_ -ErrorAction SilentlyContinue | Out-Null
            Write-Log "Disabled Edge task: `$(`$_.TaskName)"
        }
    }
}

if (`$Stage -in @("firstlogon", "manual")) {
    if (`$RemoveOneDrive) {
        Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "OneDriveSetup" -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" -Name "OneDrive" -ErrorAction SilentlyContinue
        `$odShortcut = Join-Path `$env:APPDATA "Microsoft\Windows\Start Menu\Programs\OneDrive.lnk"
        if (Test-Path -LiteralPath `$odShortcut) { Remove-Item -LiteralPath `$odShortcut -Force -ErrorAction SilentlyContinue }
        Write-Log "Swept HKCU OneDrive startup entries."
    }

    if (`$RemoveDefender) {
        Remove-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -Name "SecurityHealth" -ErrorAction SilentlyContinue
        Write-Log "Swept SecurityHealth Run entry."
    }

    if (`$RemoveEdge) {
        foreach (`$lnk in @(
            (Join-Path `$env:USERPROFILE "Desktop\Microsoft Edge.lnk"),
            (Join-Path `$env:PUBLIC "Desktop\Microsoft Edge.lnk")
        )) {
            if (Test-Path -LiteralPath `$lnk) { Remove-Item -LiteralPath `$lnk -Force -ErrorAction SilentlyContinue }
        }
        Write-Log "Swept Microsoft Edge desktop shortcuts."
    }
}

Write-Log "=== Finished UltraDebloat (`$Stage) ==="
exit 0
"@

    $runCmd = @'
@echo off
setlocal
set "STAGE=%~1"
if "%STAGE%"=="" set "STAGE=firstlogon"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemRoot%\Setup\Scripts\UltraDebloat\Apply-UltraDebloat.ps1" -Stage %STAGE%
exit /b 0
'@

    Set-Content -LiteralPath (Join-Path $setupDir "Apply-UltraDebloat.ps1") -Value $onlinePs1 -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $setupDir "Run-OnSetup.cmd") -Value $runCmd -Encoding ASCII
    Write-Ok "Staged Ultra Debloat online cleanup scripts (log: C:\Windows\Temp\UltraDebloat.log)."
}
