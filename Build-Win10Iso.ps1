<#
.SYNOPSIS
    Customizable Windows 10 22H2 (ESU) + ASUS ROG Xbox Ally (2025 / RC73YA)
    Bootable ISO Builder.

.DESCRIPTION
    Builds a tailored, bootable Windows 10 22H2 ISO with:
      - Latest Windows 10 22H2 updates including Extended Security Updates (ESU)
        pulled directly from Microsoft servers via UUP dump (or from a local ISO)
      - Optional extra .msu / .cab packages from ExtraUpdates\
      - All official ASUS ROG Xbox Ally (2025 / RC73YA) drivers downloaded &
        unpacked directly from ASUS's CDN and injected offline into install.wim
      - Integrated ROG Xbox Ally Windows 10 MediaTek Wi-Fi drop fix
        (https://github.com/freshdex/rog-xbox-ally-win10-wifi-fix) triggered via
        minimal autounattend.xml (works even on OEM ACPI MSDM hardware)
      - Full privacy & debloat customization:
          * Microsoft Store app removal profiles (KeepStoreOnly,
            RemoveAllIncludingStore, KeepEssentialUtilities, None)
          * Disable Telemetry & Diagnostic services (DiagTrack / dmwappushservice)
          * Disable Cortana & Start Menu Bing/Web Search
          * Disable Consumer Experiences, Ads & Store app auto-reinstall
          * Disable News & Interests (Feeds) & Meet Now
          * Disable OneDrive setup & sync
          * Disable Windows Error Reporting
          * Optional Disable Xbox Game Bar / Game DVR
          * Optional UI polish (show file extensions, open Explorer to This PC)

.EXAMPLE
    .\Build-Win10Iso.ps1
    Launches the interactive customization wizard.

.EXAMPLE
    .\Build-Win10Iso.ps1 -ConfigFile .\presets\rog-xbox-ally-recommended.json -NonInteractive
    Runs a completely unattended build using the recommended ROG Xbox Ally preset.

.EXAMPLE
    .\Build-Win10Iso.ps1 -BaseIsoPath "D:\Win10.iso" -ConfigFile .\presets\rog-xbox-ally-recommended.json -NonInteractive
    Customizes an existing local Windows 10 ISO using the recommended preset.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$ConfigFile = "",

    [Parameter()]
    [switch]$NonInteractive,

    [Parameter()]
    [string]$WorkDir = (Join-Path $PSScriptRoot "work"),

    [Parameter()]
    [string]$OutputDir = (Join-Path $PSScriptRoot "output"),

    [Parameter()]
    [string]$ExtraUpdatesDir = (Join-Path $PSScriptRoot "ExtraUpdates"),

    [Parameter()]
    [string]$CustomDriversDir = (Join-Path $PSScriptRoot "CustomDrivers"),

    [Parameter()]
    [string]$BaseIsoPath = "",

    [Parameter()]
    [string]$ExistingIsoFolder = "",

    [Parameter()]
    [string]$BuildNumber = "",

    [Parameter()]
    [string]$BuildUuid = "",

    [Parameter()]
    [switch]$SkipCleanupWorkDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression.FileSystem

#region Logging & Core Helpers

function Write-Banner {
    param([string]$Message)
    Write-Output ""
    Write-Output "======================================================================"
    Write-Output "  $Message"
    Write-Output "======================================================================"
}

function Write-Info { param([string]$Message) Write-Output "[INFO] $Message" }
function Write-Ok   { param([string]$Message) Write-Output "[ OK ] $Message" }
function Write-Warn { param([string]$Message) Write-Output "[WARN] $Message" }

function Test-IsAdministrator {
    $identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-NativeChecked {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter()][string[]]$ArgumentList = @(),
        [Parameter()][string]$WorkingDirectory = "",
        [Parameter()][string]$Description = $FilePath
    )
    Write-Info "Running: $FilePath $($ArgumentList -join ' ')"
    $pushed = $false
    if ($WorkingDirectory) {
        Push-Location -LiteralPath $WorkingDirectory
        $pushed = $true
    }
    try {
        $global:LASTEXITCODE = 0
        & $FilePath @ArgumentList
        $code = $LASTEXITCODE
        if ($code -ne 0) {
            throw "$Description failed with exit code $code."
        }
    } finally {
        if ($pushed) { Pop-Location }
    }
}

function Expand-ZipFast {
    param(
        [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][string]$DestinationDir
    )
    New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $zip.Entries) {
            $destPath = Join-Path $DestinationDir $entry.FullName
            if ($entry.FullName.EndsWith("/") -or $entry.FullName.EndsWith("\")) {
                New-Item -ItemType Directory -Path $destPath -Force | Out-Null
            } else {
                $parent = Split-Path -Path $destPath -Parent
                if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destPath, $true)
            }
        }
    } finally {
        $zip.Dispose()
    }
}

function Set-IniValue {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Value
    )
    $content = Get-Content -LiteralPath $FilePath -Raw
    $pattern = "(?m)^(\s*" + [regex]::Escape($Key) + "\s*=).*$"
    if ($content -match $pattern) {
        $content = [regex]::Replace($content, $pattern, "`${1}$Value")
    } else {
        $content = $content.TrimEnd() + "`r`n$Key=$Value`r`n"
    }
    Set-Content -LiteralPath $FilePath -Value $content -Encoding ASCII -NoNewline
}

function Set-RegistryValue {
    param(
        [Parameter(Mandatory)][string]$KeyPath,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)]$Value,
        [Parameter()][ValidateSet("DWord", "String", "ExpandString")][string]$Type = "DWord"
    )
    if (-not (Test-Path -LiteralPath $KeyPath)) {
        New-Item -Path $KeyPath -Force | Out-Null
    }
    try {
        New-ItemProperty -Path $KeyPath -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
        Write-Warn "Skipped TrustedInstaller-protected registry value '$KeyPath\$Name' (access denied)."
    }
}

function Dismount-OfflineRegistryHive {
    param([Parameter(Mandatory)][string]$HiveMountKey)
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        Start-Sleep -Milliseconds 500
        $proc = Start-Process -FilePath "reg.exe" -ArgumentList @("unload", $HiveMountKey) -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -eq 0) { return }
        Write-Warn "reg unload $HiveMountKey attempt $attempt failed (exit $($proc.ExitCode)); retrying..."
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
    }
    throw "Failed to unload offline registry hive '$HiveMountKey'. Close tools inspecting registry and run: reg unload $HiveMountKey"
}

function Ensure-IsoMasteringTool {
    param([string]$UupDir)

    $toolsDir = Join-Path $PSScriptRoot "tools"
    if ($UupDir -and (Test-Path -LiteralPath $UupDir)) {
        $bundled = Get-ChildItem -LiteralPath $UupDir -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -in @("cdimage.exe", "oscdimg.exe") } |
            Select-Object -First 1
        if ($bundled) { return $bundled.FullName }
    }

    $candidates = @(
        (Join-Path $toolsDir "cdimage.exe"),
        (Join-Path $toolsDir "oscdimg.exe"),
        "C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe",
        "C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\x86\Oscdimg\oscdimg.exe"
    )
    foreach ($p in $candidates) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    foreach ($cmd in @("oscdimg.exe", "cdimage.exe")) {
        $found = Get-Command $cmd -ErrorAction SilentlyContinue
        if ($found) { return $found.Source }
    }

    # Bootstrap cdimage.exe from official UUP dump uup-converter-wimlib package (SHA-256 verified)
    $szCandidates = @("C:\Program Files\7-Zip\7z.exe", "C:\Program Files (x86)\7-Zip\7z.exe")
    $sz = $szCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $sz) {
        $c = Get-Command "7z.exe" -ErrorAction SilentlyContinue
        if ($c) { $sz = $c.Source }
    }

    if ($sz) {
        Write-Info "Downloading cdimage.exe from UUP dump converter archive..."
        New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null
        $conv7z = Join-Path $toolsDir "uup-converter-wimlib.7z"
        Invoke-WebRequest -Uri "https://uupdump.net/misc/uup-converter-wimlib-v128m.7z" -OutFile $conv7z -TimeoutSec 45
        $hash = (Get-FileHash -LiteralPath $conv7z -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne "1597f39d614529843dcadf630ed6dd4543c955ea703b6b0d1fdbe65aa078a5f1") {
            Remove-Item -LiteralPath $conv7z -Force -ErrorAction SilentlyContinue
            throw "SHA-256 verification failed for uup-converter-wimlib.7z ($hash)."
        }
        $null = & $sz e $conv7z "-o$toolsDir" "bin\cdimage.exe" -y 2>&1
        Remove-Item -LiteralPath $conv7z -Force -ErrorAction SilentlyContinue
        $cdimage = Join-Path $toolsDir "cdimage.exe"
        if (Test-Path -LiteralPath $cdimage) { return $cdimage }
    }

    throw @"
Could not locate cdimage.exe or oscdimg.exe.
Install Windows ADK (Deployment Tools) or 7-Zip so cdimage.exe can be bootstrapped automatically.
"@
}

function Get-KeepPatternsForProfile {
    param([string]$ProfileName, [string[]]$CustomPatterns)

    $frameworks = @(
        '^Microsoft\.SecHealthUI$',
        '^Microsoft\.VCLibs\.',
        '^Microsoft\.NET\.Native\.',
        '^Microsoft\.UI\.Xaml\.',
        '^Microsoft\.Services\.Store\.Engagement$'
    )

    $storeCore = @(
        '^Microsoft\.WindowsStore$',
        '^Microsoft\.StorePurchaseApp$',
        '^Microsoft\.DesktopAppInstaller$'
    )

    $utilities = @(
        '^Microsoft\.WindowsCalculator$',
        '^Microsoft\.Windows\.Photos$',
        '^Microsoft\.ScreenSketch$',
        '^Microsoft\.WindowsNotepad$',
        '^Microsoft\.Paint$'
    )

    $result = switch ($ProfileName) {
        "RemoveAllIncludingStore" { $frameworks }
        "KeepStoreOnly"           { $frameworks + $storeCore }
        "KeepEssentialUtilities"  { $frameworks + $storeCore + $utilities }
        "None"                    { @('.*') }
        default                   { $frameworks + $storeCore }
    }

    if ($CustomPatterns -and $CustomPatterns.Count -gt 0) {
        $result = @($result + $CustomPatterns | Select-Object -Unique)
    }
    return $result
}

function Test-ShouldKeepApp {
    param([string]$DisplayName, [string]$PackageName, [string[]]$Patterns)
    foreach ($pattern in $Patterns) {
        if (($DisplayName -match $pattern) -or ($PackageName -match $pattern)) {
            return $true
        }
    }
    return $false
}

#endregion

#region Configuration & Interactive Wizard

function Get-DefaultConfig {
    return [ordered]@{
        Edition                    = "professional"          # professional | core | professionaln | coren
        Language                   = "en-us"
        Arch                       = "amd64"
        IncludeEsuUpdates          = $true                   # Integrates latest 22H2 ESU updates via UUP dump
        IncludeNetFx3              = $false                  # Integrate .NET Framework 3.5
        ConvertToEsd               = $false                  # Compress install.wim -> install.esd (<4 GB for FAT32)
        IncludeRogXboxAllyDrivers  = $true                   # Auto-download & inject all ASUS RC73YA drivers
        RogDriverCategories        = @("All")                # All or subset of categories
        IncludeRogXboxAllyWifiFix  = $true                   # Integrate freshdex/rog-xbox-ally-win10-wifi-fix
        StoreAppsProfile           = "KeepStoreOnly"         # KeepStoreOnly | RemoveAllIncludingStore | KeepEssentialUtilities | None
        CustomKeepAppPatterns      = @()
        DisableTelemetry           = $true                   # AllowTelemetry=0, DiagTrack/dmwappushservice disabled, AdID/Timeline off
        DisableCortanaAndWebSearch = $true                   # Disable Cortana + Start Menu Bing/Web search
        DisableConsumerFeatures    = $true                   # Disable CloudContent + ContentDeliveryManager (no silent app re-install)
        DisableNewsAndMeetNow      = $true                   # Disable Taskbar News & Interests + Meet Now
        DisableOneDrive            = $true                   # Remove OneDriveSetup from Default User Run + disable FileSyncNGSC
        DisableErrorReporting      = $true                   # Disable Windows Error Reporting
        DisableGameDvr             = $false                  # Disable Xbox Game Bar / Game DVR (kept enabled by default for handhelds)
        UiShowFileExtensions       = $true                   # Show file extensions + open File Explorer to This PC
        OutputTag                  = ""                      # Optional custom suffix for output ISO name
    }
}

function Merge-ConfigFile {
    param([hashtable]$BaseConfig, [string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "ConfigFile not found: $Path"
    }
    $json = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    foreach ($prop in $json.PSObject.Properties) {
        if ($BaseConfig.Contains($prop.Name)) {
            $BaseConfig[$prop.Name] = $prop.Value
        }
    }
    return $BaseConfig
}

function Read-YesNo {
    param([string]$Prompt, [bool]$Default)
    $hint = if ($Default) { "[Y/n]" } else { "[y/N]" }
    while ($true) {
        $ans = (Read-Host "$Prompt $hint").Trim()
        if ($ans -eq "") { return $Default }
        if ($ans -match '^(y|yes)$') { return $true }
        if ($ans -match '^(n|no)$')  { return $false }
        Write-Host "  Please enter Y or N." -ForegroundColor Yellow
    }
}

function Read-Choice {
    param([string]$Title, [string[]]$Options, [int]$DefaultIndex = 0)
    Write-Host ""
    Write-Host $Title -ForegroundColor Cyan
    for ($i = 0; $i -lt $Options.Count; $i++) {
        $marker = if ($i -eq $DefaultIndex) { " (default)" } else { "" }
        Write-Host ("  [{0}] {1}{2}" -f ($i + 1), $Options[$i], $marker)
    }
    while ($true) {
        $ans = (Read-Host "Select [1-$($Options.Count)] (Enter = $($DefaultIndex + 1))").Trim()
        if ($ans -eq "") { return $DefaultIndex }
        $num = 0
        if ([int]::TryParse($ans, [ref]$num) -and $num -ge 1 -and $num -le $Options.Count) {
            return ($num - 1)
        }
        Write-Host "  Invalid choice." -ForegroundColor Yellow
    }
}

function Invoke-InteractiveWizard {
    param([hashtable]$Cfg)

    Clear-Host
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host "  Windows 10 22H2 (ESU) + ROG Xbox Ally (2025) Custom ISO Builder"      -ForegroundColor Cyan
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "Customize every option below. Press Enter to accept the default." -ForegroundColor Gray

    # 1. Preset quick-start
    $presetChoice = Read-Choice -Title "1. Starting Preset:" -Options @(
        "ROG Xbox Ally Recommended (Win10 Pro + ESU + All RC73YA Drivers + Wi-Fi Fix + Debloat, keep Store)",
        "ROG Xbox Ally Ultra-Minimal (Everything above + remove MS Store + disable Game DVR + ESD)",
        "Generic Clean Windows 10 PC (Win10 Pro + ESU + Debloat, no ROG Ally drivers/fix)",
        "Customize every option manually (start from current settings)"
    ) -DefaultIndex 0

    if ($presetChoice -eq 0) {
        $p = Join-Path $PSScriptRoot "presets\rog-xbox-ally-recommended.json"
        if (Test-Path $p) { $Cfg = Merge-ConfigFile -BaseConfig $Cfg -Path $p }
    } elseif ($presetChoice -eq 1) {
        $p = Join-Path $PSScriptRoot "presets\rog-xbox-ally-ultra-minimal.json"
        if (Test-Path $p) { $Cfg = Merge-ConfigFile -BaseConfig $Cfg -Path $p }
    } elseif ($presetChoice -eq 2) {
        $p = Join-Path $PSScriptRoot "presets\generic-win10-clean.json"
        if (Test-Path $p) { $Cfg = Merge-ConfigFile -BaseConfig $Cfg -Path $p }
    }

    $customizeDetails = ($presetChoice -eq 3) -or (Read-YesNo -Prompt "`nReview & customize individual options?" -Default ($presetChoice -eq 3))

    if ($customizeDetails) {
        # Edition
        $edValues = @("professional", "core", "professionaln", "coren")
        $edLabels = @("Windows 10 Pro", "Windows 10 Home", "Windows 10 Pro N", "Windows 10 Home N")
        $edDefault = [Math]::Max(0, [Array]::IndexOf($edValues, $Cfg.Edition))
        $Cfg.Edition = $edValues[(Read-Choice -Title "Windows 10 Edition:" -Options $edLabels -DefaultIndex $edDefault)]

        # Language
        $langAns = (Read-Host "`nLanguage code (e.g. en-us, en-gb) [default: $($Cfg.Language)]").Trim()
        if ($langAns) { $Cfg.Language = $langAns.ToLower() }

        # Updates & ISO format
        Write-Host "`n--- Updates & ISO Format ---" -ForegroundColor Cyan
        $Cfg.IncludeEsuUpdates = Read-YesNo -Prompt "Integrate all latest Windows 10 22H2 updates including ESU?" -Default $Cfg.IncludeEsuUpdates
        $Cfg.IncludeNetFx3     = Read-YesNo -Prompt "Integrate .NET Framework 3.5?"                                -Default $Cfg.IncludeNetFx3
        $Cfg.ConvertToEsd      = Read-YesNo -Prompt "Compress install.wim to install.esd (<4 GB for FAT32 USB)?"   -Default $Cfg.ConvertToEsd

        # ROG Xbox Ally Hardware
        Write-Host "`n--- ASUS ROG Xbox Ally (2025 / RC73YA) ---" -ForegroundColor Cyan
        $Cfg.IncludeRogXboxAllyDrivers = Read-YesNo -Prompt "Download & integrate ALL official ROG Xbox Ally (RC73YA) drivers?" -Default $Cfg.IncludeRogXboxAllyDrivers
        $Cfg.IncludeRogXboxAllyWifiFix = Read-YesNo -Prompt "Integrate ROG Xbox Ally Win10 MediaTek Wi-Fi drop fix?"            -Default $Cfg.IncludeRogXboxAllyWifiFix

        # Store Apps Profile
        $appValues = @("KeepStoreOnly", "RemoveAllIncludingStore", "KeepEssentialUtilities", "None")
        $appLabels = @(
            "Remove all consumer apps, KEEP Microsoft Store + App Installer + core frameworks",
            "Remove ALL Store apps INCLUDING Microsoft Store (keep only SecHealthUI + core frameworks)",
            "Remove bloat, KEEP Store + Calculator + Photos + Snip & Sketch + Notepad + Paint",
            "Keep all default Microsoft Store apps"
        )
        $appDefault = [Math]::Max(0, [Array]::IndexOf($appValues, $Cfg.StoreAppsProfile))
        $Cfg.StoreAppsProfile = $appValues[(Read-Choice -Title "Microsoft Store Apps Removal:" -Options $appLabels -DefaultIndex $appDefault)]

        # Privacy & Debloat Tweaks
        Write-Host "`n--- Privacy, Telemetry & Bloat Tweaks ---" -ForegroundColor Cyan
        $Cfg.DisableTelemetry           = Read-YesNo -Prompt "Disable Telemetry, DiagTrack, Advertising ID & Activity History?" -Default $Cfg.DisableTelemetry
        $Cfg.DisableCortanaAndWebSearch = Read-YesNo -Prompt "Disable Cortana & Start Menu Bing/Web Search?"                    -Default $Cfg.DisableCortanaAndWebSearch
        $Cfg.DisableConsumerFeatures    = Read-YesNo -Prompt "Disable Consumer Features, Ads & Store app auto-reinstall?"       -Default $Cfg.DisableConsumerFeatures
        $Cfg.DisableNewsAndMeetNow      = Read-YesNo -Prompt "Disable Taskbar News & Interests and Meet Now?"                   -Default $Cfg.DisableNewsAndMeetNow
        $Cfg.DisableOneDrive            = Read-YesNo -Prompt "Disable OneDrive auto-install & sync?"                            -Default $Cfg.DisableOneDrive
        $Cfg.DisableErrorReporting      = Read-YesNo -Prompt "Disable Windows Error Reporting?"                                 -Default $Cfg.DisableErrorReporting
        $Cfg.DisableGameDvr             = Read-YesNo -Prompt "Disable Xbox Game Bar / Game DVR?"                                -Default $Cfg.DisableGameDvr
        $Cfg.UiShowFileExtensions       = Read-YesNo -Prompt "Show file extensions & open File Explorer to 'This PC'?"          -Default $Cfg.UiShowFileExtensions
    }

    Write-Host ""
    Write-Host "==================== BUILD CONFIGURATION SUMMARY ====================" -ForegroundColor Green
    foreach ($k in $Cfg.Keys) {
        $val = if ($Cfg[$k] -is [array]) { ($Cfg[$k] -join ", ") } else { "$($Cfg[$k])" }
        Write-Host ("  {0,-28} : {1}" -f $k, $val)
    }
    Write-Host "=====================================================================" -ForegroundColor Green

    if (-not (Read-YesNo -Prompt "`nStart building the Windows 10 ISO now?" -Default $true)) {
        Write-Output "Build cancelled by user."
        exit 0
    }

    # Save chosen configuration for easy repeatable unattended builds
    $lastCfgPath = Join-Path $PSScriptRoot "last-config.json"
    ($Cfg | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $lastCfgPath -Encoding UTF8
    Write-Info "Saved configuration to $lastCfgPath"

    return $Cfg
}

#endregion

#region Preflight Checks

$cfg = Get-DefaultConfig
if ($ConfigFile) {
    $cfg = Merge-ConfigFile -BaseConfig $cfg -Path $ConfigFile
}
if (-not $NonInteractive) {
    $cfg = Invoke-InteractiveWizard -Cfg $cfg
}

Write-Banner "Preflight Checks"

if (-not (Test-IsAdministrator)) {
    throw "This script must be run as Administrator. Use Start-Builder.bat or open an elevated PowerShell prompt."
}

$WorkDir          = [System.IO.Path]::GetFullPath($WorkDir)
$OutputDir        = [System.IO.Path]::GetFullPath($OutputDir)
$ExtraUpdatesDir  = [System.IO.Path]::GetFullPath($ExtraUpdatesDir)
$CustomDriversDir = [System.IO.Path]::GetFullPath($CustomDriversDir)

if ($WorkDir -match '\s') {
    throw "WorkDir '$WorkDir' contains spaces. Move the folder to a path with no spaces (e.g., C:\Win10Builder)."
}

New-Item -ItemType Directory -Path $WorkDir          -Force | Out-Null
New-Item -ItemType Directory -Path $OutputDir        -Force | Out-Null
New-Item -ItemType Directory -Path $ExtraUpdatesDir  -Force | Out-Null
New-Item -ItemType Directory -Path $CustomDriversDir -Force | Out-Null

# Check free disk space via DriveInfo (avoids Get-PSDrive hanging on disconnected network drives)
$workRoot = [System.IO.Path]::GetPathRoot($WorkDir).TrimEnd('\').TrimEnd(':')
try {
    $driveInfo = [System.IO.DriveInfo]::new($workRoot)
    $freeGB = [math]::Round($driveInfo.AvailableFreeSpace / 1GB, 1)
    Write-Info "Free space on ${workRoot}:\ : $freeGB GB"
    if ($freeGB -lt 18) {
        throw "Insufficient disk space on ${workRoot}:\ ($freeGB GB free). At least 20-25 GB free is recommended."
    } elseif ($freeGB -lt 25) {
        Write-Warn "Less than 25 GB free ($freeGB GB). Build may run tight on disk space."
    }
} catch [System.IO.IOException] {
    Write-Warn "Could not determine free space on ${workRoot}:\ : $_"
}

$uupDir            = Join-Path $WorkDir "uup"
$mountDir          = Join-Path $WorkDir "mount"
$rogDriversDir     = Join-Path $WorkDir "drivers\RC73YA"
$rogDriverCache    = Join-Path $PSScriptRoot "driver-cache"
$wifiFixStagingDir = Join-Path $WorkDir "rog-xbox-ally-win10-wifi-fix"
$isoFolder         = ""
$detectedBuild     = "22H2"

# Clean up any stale mounts from previously aborted runs
$staleMounts = @(Get-WindowsImage -Mounted | Where-Object {
    ($_.Path -ieq $mountDir) -or ($_.ImagePath -like "$WorkDir*")
})
foreach ($m in $staleMounts) {
    Write-Warn "Cleaning up stale mounted image at $($m.Path)..."
    Dismount-WindowsImage -Path $m.Path -Discard -ErrorAction SilentlyContinue | Out-Null
}
if ($staleMounts.Count -gt 0) {
    $null = & dism.exe /Cleanup-Wim 2>&1
}
if (Test-Path -LiteralPath $mountDir) {
    Remove-Item -LiteralPath $mountDir -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Path $mountDir -Force | Out-Null

# Download ROG Xbox Ally Wi-Fi fix scripts if enabled
if ($cfg.IncludeRogXboxAllyWifiFix) {
    Write-Info "Downloading freshdex/rog-xbox-ally-win10-wifi-fix scripts from GitHub..."
    New-Item -ItemType Directory -Path $wifiFixStagingDir -Force | Out-Null
    $ghBase = "https://raw.githubusercontent.com/freshdex/rog-xbox-ally-win10-wifi-fix/main"
    foreach ($f in @("Apply-MediaTekWin10WifiFix.ps1", "Run-Fix.bat", "Check-Status.bat", "Rollback-Fix.bat", "README.md")) {
        Invoke-WebRequest -Uri "$ghBase/$f" -OutFile (Join-Path $wifiFixStagingDir $f) -TimeoutSec 30
    }
    Write-Ok "Downloaded ROG Xbox Ally Win10 Wi-Fi fix toolkit."
}

# Download & extract official ASUS ROG Xbox Ally (RC73YA) drivers if enabled
if ($cfg.IncludeRogXboxAllyDrivers) {
    Write-Banner "Preparing ASUS ROG Xbox Ally (2025 / RC73YA) Drivers"
    $driverScript = Join-Path $PSScriptRoot "scripts\Get-RogXboxAllyDrivers.ps1"
    if (-not (Test-Path -LiteralPath $driverScript)) {
        throw "Driver downloader script not found: $driverScript"
    }
    & $driverScript -OutRoot $rogDriversDir -DownloadCache $rogDriverCache -Categories $cfg.RogDriverCategories
}

#endregion

#region Phase 1: Acquire Windows 10 22H2 (+ ESU) Installation Files

if ($ExistingIsoFolder) {
    Write-Banner "Phase 1: Using Existing Unpacked ISO Folder"
    $isoFolder = [System.IO.Path]::GetFullPath($ExistingIsoFolder)
    if (-not (Test-Path -LiteralPath (Join-Path $isoFolder "sources\install.wim"))) {
        throw "ExistingIsoFolder does not contain sources\install.wim: $isoFolder"
    }
    Write-Ok "Using existing ISOFOLDER: $isoFolder"
} elseif (-not $BaseIsoPath) {
    Write-Banner "Phase 1: Fetching Windows 10 22H2 (ESU) via UUP dump"

    if (-not $BuildUuid) {
        Write-Info "Querying UUP dump API for Windows 10 22H2 (19045) $($cfg.Arch) builds..."
        $apiResp = Invoke-RestMethod -Uri "https://api.uupdump.net/listid.php?search=19045" -TimeoutSec 30
        if (-not $apiResp -or -not $apiResp.response -or -not $apiResp.response.builds) {
            throw "Unexpected response from UUP dump API."
        }

        $allBuilds = $apiResp.response.builds.PSObject.Properties | ForEach-Object { $_.Value }
        $candidates = $allBuilds | Where-Object {
            $_.arch -eq $cfg.Arch -and
            $_.title -like "Feature update to Windows 10, version 22H2*"
        }
        if ($BuildNumber) {
            $candidates = $candidates | Where-Object { $_.build -eq $BuildNumber }
        }
        $selectedBuild = $candidates | Sort-Object -Property created -Descending | Select-Object -First 1
        if (-not $selectedBuild) {
            throw "No matching Windows 10 22H2 ($($cfg.Arch)) Feature Update build found on UUP dump."
        }

        $BuildUuid     = $selectedBuild.uuid
        $detectedBuild = $selectedBuild.build
        Write-Ok "Selected build: $($selectedBuild.title) (UUID: $BuildUuid)"
    } else {
        $detectedBuild = if ($BuildNumber) { $BuildNumber } else { $BuildUuid.Substring(0, 8) }
        Write-Info "Using explicit BuildUuid: $BuildUuid"
    }

    if (Test-Path -LiteralPath $uupDir) {
        Remove-Item -LiteralPath $uupDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $uupDir -Force | Out-Null

    $uupZip   = Join-Path $WorkDir "uup_package_$detectedBuild.zip"
    $getUrl   = "https://uupdump.net/get.php?id=$BuildUuid&pack=$($cfg.Language)&edition=$($cfg.Edition)"
    $postBody = @{
        autodl  = 2
        updates = $(if ($cfg.IncludeEsuUpdates) { 1 } else { 0 })
        cleanup = 1
    }
    if ($cfg.IncludeNetFx3) { $postBody.netfx = 1 }

    Write-Info "Downloading UUP dump converter package..."
    Invoke-WebRequest -Uri $getUrl -Method Post -Body $postBody -OutFile $uupZip -TimeoutSec 60

    Write-Info "Extracting UUP dump package to $uupDir..."
    Expand-ZipFast -ZipPath $uupZip -DestinationDir $uupDir

    $configIni = Join-Path $uupDir "ConvertConfig.ini"
    if (-not (Test-Path -LiteralPath $configIni)) {
        throw "ConvertConfig.ini was not found inside the UUP dump package."
    }

    Set-IniValue -FilePath $configIni -Key "AutoStart"  -Value "1"
    Set-IniValue -FilePath $configIni -Key "AddUpdates" -Value $(if ($cfg.IncludeEsuUpdates) { "1" } else { "0" })
    Set-IniValue -FilePath $configIni -Key "Cleanup"    -Value "1"
    Set-IniValue -FilePath $configIni -Key "ResetBase"  -Value "0"
    Set-IniValue -FilePath $configIni -Key "NetFx3"     -Value $(if ($cfg.IncludeNetFx3) { "1" } else { "0" })
    Set-IniValue -FilePath $configIni -Key "wim2esd"    -Value "0"
    Set-IniValue -FilePath $configIni -Key "SkipISO"    -Value "1"
    Set-IniValue -FilePath $configIni -Key "AutoExit"   -Value "1"

    Write-Info "Running uup_download_windows.cmd (downloads ~3.5-5 GB from Microsoft and integrates ESU updates)..."
    Write-Info "This typically takes 20-60 minutes depending on internet speed and disk I/O."

    # Clear PSModulePath so child Windows PowerShell 5.1 initializes its native 5.1 modules cleanly
    $savedPsModulePath = $env:PSModulePath
    try {
        Remove-Item Env:PSModulePath -ErrorAction SilentlyContinue
        Invoke-NativeChecked -FilePath "cmd.exe" `
            -ArgumentList @("/c", "uup_download_windows.cmd < NUL") `
            -WorkingDirectory $uupDir `
            -Description "UUP dump download and conversion"
    } finally {
        if ($null -ne $savedPsModulePath) { $env:PSModulePath = $savedPsModulePath }
    }

    # convert-UUP.cmd renames ISOFOLDER to the build label when SkipISO=1
    $isoFolder = Join-Path $uupDir "ISOFOLDER"
    if (-not (Test-Path -LiteralPath (Join-Path $isoFolder "sources\install.wim"))) {
        $foundWim = Get-ChildItem -LiteralPath $uupDir -Filter "install.wim" -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Directory.Name -eq "sources" } |
            Select-Object -First 1
        if ($foundWim) {
            $isoFolder = $foundWim.Directory.Parent.FullName
        } else {
            throw "Expected 'sources\install.wim' was not produced under '$uupDir' by UUP dump conversion."
        }
    }
    Write-Ok "UUP dump conversion complete. Updated ISOFOLDER ready at: $isoFolder"
} else {
    Write-Banner "Phase 1: Extracting Existing Local Base ISO"

    $BaseIsoPath = [System.IO.Path]::GetFullPath($BaseIsoPath)
    if (-not (Test-Path -LiteralPath $BaseIsoPath)) {
        throw "BaseIsoPath not found: $BaseIsoPath"
    }

    $isoFolder = Join-Path $WorkDir "ISOFOLDER"
    if (Test-Path -LiteralPath $isoFolder) {
        Remove-Item -LiteralPath $isoFolder -Recurse -Force
    }
    New-Item -ItemType Directory -Path $isoFolder -Force | Out-Null

    Write-Info "Mounting ISO: $BaseIsoPath"
    $mountedIso = Mount-DiskImage -ImagePath $BaseIsoPath -PassThru
    try {
        $vol = $mountedIso | Get-Volume
        $driveLetter = "$($vol.DriveLetter):"
        Write-Info "Copying ISO contents from $driveLetter\ to $isoFolder..."
        $robocopy = Start-Process -FilePath "robocopy.exe" `
            -ArgumentList @("$driveLetter\", $isoFolder, "/E", "/NFL", "/NDL", "/NJH", "/NJS") `
            -Wait -NoNewWindow -PassThru
        if ($robocopy.ExitCode -ge 8) {
            throw "Robocopy failed with exit code $($robocopy.ExitCode)."
        }
    } finally {
        Dismount-DiskImage -ImagePath $BaseIsoPath | Out-Null
    }

    Get-ChildItem -LiteralPath $isoFolder -Recurse -Force | ForEach-Object {
        if ($_.Attributes -band [IO.FileAttributes]::ReadOnly) {
            $_.Attributes = $_.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
        }
    }

    $wimPathCheck = Join-Path $isoFolder "sources\install.wim"
    $esdPathCheck = Join-Path $isoFolder "sources\install.esd"
    if (-not (Test-Path -LiteralPath $wimPathCheck) -and (Test-Path -LiteralPath $esdPathCheck)) {
        Write-Info "Converting install.esd to install.wim..."
        $esdImages = Get-WindowsImage -ImagePath $esdPathCheck
        $nameMap = @{
            "professional"  = "Windows 10 Pro"
            "core"          = "Windows 10 Home"
            "professionaln" = "Windows 10 Pro N"
            "coren"         = "Windows 10 Home N"
        }
        $targetName = $nameMap[$cfg.Edition]
        $match = $esdImages | Where-Object { $_.ImageName -eq $targetName } | Select-Object -First 1
        if ($match) {
            Export-WindowsImage -SourceImagePath $esdPathCheck -SourceIndex $match.ImageIndex `
                -DestinationImagePath $wimPathCheck -CompressionType Max | Out-Null
        } else {
            foreach ($img in $esdImages) {
                Export-WindowsImage -SourceImagePath $esdPathCheck -SourceIndex $img.ImageIndex `
                    -DestinationImagePath $wimPathCheck -CompressionType Max | Out-Null
            }
        }
        Remove-Item -LiteralPath $esdPathCheck -Force
    }
    Write-Ok "Base ISO extracted to: $isoFolder"
}

$installWim = Join-Path $isoFolder "sources\install.wim"
if (-not (Test-Path -LiteralPath $installWim)) {
    throw "install.wim not found at $installWim"
}

#endregion

#region Phase 2: Customize install.wim (Updates, Drivers, Wi-Fi Fix, Store Apps, Privacy/Debloat)

Write-Banner "Phase 2: Customizing install.wim"

$extraPackages = @(Get-ChildItem -LiteralPath $ExtraUpdatesDir -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -in @(".cab", ".msu") } |
    Sort-Object Name)

$driverDirsToInject = [System.Collections.Generic.List[string]]::new()
if ($cfg.IncludeRogXboxAllyDrivers -and (Test-Path -LiteralPath $rogDriversDir)) {
    $driverDirsToInject.Add($rogDriversDir)
}
if ((Test-Path -LiteralPath $CustomDriversDir) -and (@(Get-ChildItem -LiteralPath $CustomDriversDir -Filter "*.inf" -Recurse -File -ErrorAction SilentlyContinue).Count -gt 0)) {
    $driverDirsToInject.Add($CustomDriversDir)
}

$keepPatterns = Get-KeepPatternsForProfile -ProfileName $cfg.StoreAppsProfile -CustomPatterns $cfg.CustomKeepAppPatterns
$wimImages    = @(Get-WindowsImage -ImagePath $installWim)
Write-Info "install.wim contains $($wimImages.Count) image index(es)."

$hiveSoftware = "HKLM\Win10Offline_SOFTWARE"
$hiveSystem   = "HKLM\Win10Offline_SYSTEM"
$hiveDefault  = "HKLM\Win10Offline_DEFAULT"

foreach ($img in $wimImages) {
    Write-Output ""
    Write-Info "Mounting index $($img.ImageIndex): $($img.ImageName)..."
    Mount-WindowsImage -ImagePath $installWim -Index $img.ImageIndex -Path $mountDir | Out-Null

    $commitChanges  = $false
    $softwareLoaded = $false
    $systemLoaded   = $false
    $defaultLoaded  = $false

    try {
        # 2A. Slipstream extra .cab / .msu updates from ExtraUpdates\
        foreach ($pkg in $extraPackages) {
            Write-Info "Integrating update package: $($pkg.Name)..."
            Add-WindowsPackage -Path $mountDir -PackagePath $pkg.FullName | Out-Null
            Write-Ok "Integrated: $($pkg.Name)"
        }

        # 2B. Inject offline drivers (ROG Xbox Ally RC73YA + CustomDrivers\)
        foreach ($drvDir in $driverDirsToInject) {
            $infFiles = @(Get-ChildItem -LiteralPath $drvDir -Filter "*.inf" -Recurse -File | Sort-Object FullName)
            Write-Info "Injecting $($infFiles.Count) driver INF(s) from $drvDir..."
            $injected = 0
            $skipped  = 0
            foreach ($inf in $infFiles) {
                try {
                    Add-WindowsDriver -Path $mountDir -Driver $inf.FullName | Out-Null
                    $injected++
                    Write-Ok "  Injected driver: $($inf.Name)"
                } catch {
                    if ($inf.Name -match '^mtkwl') {
                        throw "Critical MediaTek Wi-Fi driver '$($inf.FullName)' failed to integrate: $_"
                    }
                    $skipped++
                    Write-Warn "  Skipped '$($inf.Name)': $($_.Exception.Message)"
                }
            }
            Write-Ok "Driver injection finished for ${drvDir}: $injected added, $skipped skipped."
        }

        # 2C. Stage ROG Xbox Ally Win10 Wi-Fi Fix scripts
        if ($cfg.IncludeRogXboxAllyWifiFix) {
            Write-Info "Staging ROG Xbox Ally Win10 Wi-Fi fix scripts into image..."
            $setupFixDir = Join-Path $mountDir "Windows\Setup\Scripts\ROGXboxAlly-WiFi-Fix"
            $toolsFixDir = Join-Path $mountDir "ProgramData\ROGXboxAlly-Win10-WiFi-Fix\tools"
            New-Item -ItemType Directory -Path $setupFixDir -Force | Out-Null
            New-Item -ItemType Directory -Path $toolsFixDir -Force | Out-Null
            Copy-Item -Path (Join-Path $wifiFixStagingDir "*") -Destination $setupFixDir -Force
            Copy-Item -Path (Join-Path $wifiFixStagingDir "*") -Destination $toolsFixDir -Force

            $runOnSetupCmd = @"
@echo off
setlocal
set "LOG=%SystemRoot%\Temp\ROGXboxAlly-WiFi-Fix.log"
set "STAGE=%~1"
if "%STAGE%"=="" set "STAGE=firstlogon"

echo ============================================================ >> "%LOG%"
echo [%DATE% %TIME%] Stage=%STAGE% >> "%LOG%"

REM Disable CDSSync scheduled task unconditionally (prevents 121s Wi-Fi drop loop)
schtasks.exe /Change /TN "\Microsoft\Windows\WlanSvc\CDSSync" /DISABLE >> "%LOG%" 2>&1

if /I "%STAGE%"=="specialize" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemRoot%\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Apply-MediaTekWin10WifiFix.ps1" -ApplyToAllPowerPlans -NoRestart >> "%LOG%" 2>&1
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemRoot%\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Apply-MediaTekWin10WifiFix.ps1" -ApplyToAllPowerPlans >> "%LOG%" 2>&1
)
echo [%DATE% %TIME%] Stage=%STAGE% ExitCode=%ERRORLEVEL% >> "%LOG%"
exit /b 0
"@
            Set-Content -LiteralPath (Join-Path $setupFixDir "Run-OnSetup.cmd") -Value $runOnSetupCmd -Encoding ASCII
            Write-Ok "Staged ROG Xbox Ally Wi-Fi fix scripts (runtime log: C:\Windows\Temp\ROGXboxAlly-WiFi-Fix.log)."
        }

        # 2D. Remove Provisioned Microsoft Store Apps according to profile
        if ($cfg.StoreAppsProfile -ne "None") {
            Write-Info "Applying Store App removal profile '$($cfg.StoreAppsProfile)'..."
            $provisionedApps = @(Get-AppxProvisionedPackage -Path $mountDir)
            $removedCount = 0
            $keptCount    = 0
            foreach ($app in $provisionedApps) {
                if (Test-ShouldKeepApp -DisplayName $app.DisplayName -PackageName $app.PackageName -Patterns $keepPatterns) {
                    $keptCount++
                    Write-Info "  [KEEP]   $($app.DisplayName)"
                } else {
                    Write-Info "  [REMOVE] $($app.DisplayName)"
                    Remove-AppxProvisionedPackage -Path $mountDir -PackageName $app.PackageName | Out-Null
                    $removedCount++
                }
            }
            Write-Ok "Removed $removedCount provisioned Store app(s); kept $keptCount package(s)."
        } else {
            Write-Info "StoreAppsProfile = None; keeping all provisioned Store apps."
        }

        # 2E. Apply Offline Registry Policies (Privacy, Telemetry, Cortana, Ads, OneDrive, UI)
        Write-Info "Loading offline registry hives (SOFTWARE, SYSTEM, Default\NTUSER.DAT)..."
        Invoke-NativeChecked -FilePath "reg.exe" -ArgumentList @("load", $hiveSoftware, (Join-Path $mountDir "Windows\System32\config\SOFTWARE")) -Description "Load SOFTWARE hive"
        $softwareLoaded = $true
        Invoke-NativeChecked -FilePath "reg.exe" -ArgumentList @("load", $hiveSystem,   (Join-Path $mountDir "Windows\System32\config\SYSTEM"))   -Description "Load SYSTEM hive"
        $systemLoaded = $true
        Invoke-NativeChecked -FilePath "reg.exe" -ArgumentList @("load", $hiveDefault,  (Join-Path $mountDir "Users\Default\NTUSER.DAT"))          -Description "Load Default NTUSER.DAT hive"
        $defaultLoaded = $true

        # Consumer Features, Ads & Store App Auto-Reinstall Prevention
        if ($cfg.DisableConsumerFeatures) {
            Write-Info "Applying CloudContent & ContentDeliveryManager anti-bloat policies..."
            $cc = "Registry::$hiveSoftware\Policies\Microsoft\Windows\CloudContent"
            Set-RegistryValue -KeyPath $cc -Name "DisableWindowsConsumerFeatures" -Value 1
            Set-RegistryValue -KeyPath $cc -Name "DisableSoftLanding"             -Value 1
            Set-RegistryValue -KeyPath $cc -Name "DisableThirdPartySuggestions"   -Value 1
            Set-RegistryValue -KeyPath $cc -Name "DisableTailoredExperiencesWithDiagnosticData" -Value 1

            $cdmFlags = @(
                "ContentDeliveryAllowed", "FeatureManagementEnabled", "OemPreInstalledAppsEnabled",
                "PreInstalledAppsEnabled", "PreInstalledAppsEverEnabled", "RotatingLockScreenEnabled",
                "RotatingLockScreenOverlayEnabled", "SilentInstalledAppsEnabled", "SoftLandingEnabled",
                "SubscribedContentEnabled", "SystemPaneSuggestionsEnabled",
                "SubscribedContent-310093Enabled", "SubscribedContent-338387Enabled",
                "SubscribedContent-338388Enabled", "SubscribedContent-338389Enabled",
                "SubscribedContent-338393Enabled", "SubscribedContent-353694Enabled",
                "SubscribedContent-353696Enabled"
            )
            $cdmSw = "Registry::$hiveSoftware\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            $cdmDu = "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            foreach ($flag in $cdmFlags) {
                Set-RegistryValue -KeyPath $cdmSw -Name $flag -Value 0
                Set-RegistryValue -KeyPath $cdmDu -Name $flag -Value 0
            }
            # Disable Sync Provider Notifications (Explorer ads)
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "ShowSyncProviderNotifications" -Value 0
            Write-Ok "Consumer features & silent app re-install disabled."
        }

        # Telemetry & Diagnostics
        if ($cfg.DisableTelemetry) {
            Write-Info "Applying Telemetry & Diagnostics privacy policies..."
            $dc = "Registry::$hiveSoftware\Policies\Microsoft\Windows\DataCollection"
            Set-RegistryValue -KeyPath $dc -Name "AllowTelemetry"               -Value 0
            Set-RegistryValue -KeyPath $dc -Name "DoNotShowFeedbackNotifications" -Value 1
            Set-RegistryValue -KeyPath $dc -Name "MaxTelemetryAllowed"          -Value 0

            # App Compatibility Telemetry
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\AppCompat" -Name "AITEnable" -Value 0
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\AppCompat" -Name "DisableInventory" -Value 1

            # Activity History / Timeline
            $sysPol = "Registry::$hiveSoftware\Policies\Microsoft\Windows\System"
            Set-RegistryValue -KeyPath $sysPol -Name "EnableActivityFeed"    -Value 0
            Set-RegistryValue -KeyPath $sysPol -Name "PublishUserActivities" -Value 0
            Set-RegistryValue -KeyPath $sysPol -Name "UploadUserActivities"  -Value 0

            # Advertising ID & Feedback prompts (Default User + Machine)
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\AdvertisingInfo" -Name "DisabledByGroupPolicy" -Value 1
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" -Name "Enabled" -Value 0
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Privacy" -Name "TailoredExperiencesWithDiagnosticDataEnabled" -Value 0
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Siuf\Rules" -Name "NumberOfSIUFInPeriod" -Value 0

            # Disable DiagTrack & dmwappushservice in offline SYSTEM hive
            foreach ($svc in @("DiagTrack", "dmwappushservice")) {
                $svcKey = "Registry::$hiveSystem\ControlSet001\Services\$svc"
                if (Test-Path -LiteralPath $svcKey) {
                    Set-RegistryValue -KeyPath $svcKey -Name "Start" -Value 4
                }
            }
            Write-Ok "Telemetry, DiagTrack, Advertising ID & Activity History disabled."
        }

        # Cortana & Start Menu Web/Bing Search
        if ($cfg.DisableCortanaAndWebSearch) {
            Write-Info "Disabling Cortana and Start Menu Bing/Web search..."
            $searchPol = "Registry::$hiveSoftware\Policies\Microsoft\Windows\Windows Search"
            Set-RegistryValue -KeyPath $searchPol -Name "AllowCortana"             -Value 0
            Set-RegistryValue -KeyPath $searchPol -Name "DisableWebSearch"         -Value 1
            Set-RegistryValue -KeyPath $searchPol -Name "ConnectedSearchUseWeb"    -Value 0
            Set-RegistryValue -KeyPath $searchPol -Name "AllowSearchToUseLocation" -Value 0

            $duSearch = "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Search"
            Set-RegistryValue -KeyPath $duSearch -Name "BingSearchEnabled" -Value 0
            Set-RegistryValue -KeyPath $duSearch -Name "CortanaConsent"    -Value 0
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Policies\Microsoft\Windows\Explorer" -Name "DisableSearchBoxSuggestions" -Value 1
            Write-Ok "Cortana & Start Menu web search disabled."
        }

        # News & Interests (Taskbar Feeds) & Meet Now
        if ($cfg.DisableNewsAndMeetNow) {
            Write-Info "Disabling News & Interests (Feeds) and Meet Now..."
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\Windows Feeds" -Name "EnableFeeds" -Value 0
            # Use Default User Policies\Explorer (HKLM\SOFTWARE\...\Policies\Explorer is TrustedInstaller-owned offline)
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer" -Name "HideSCAMeetNow" -Value 1
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Feeds" -Name "ShellFeedsTaskbarViewMode" -Value 2
            Write-Ok "News & Interests and Meet Now disabled."
        }

        # OneDrive auto-install & sync
        if ($cfg.DisableOneDrive) {
            Write-Info "Disabling OneDrive auto-setup & sync..."
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\OneDrive" -Name "DisableFileSyncNGSC" -Value 1
            $duRun = "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Run"
            if (Test-Path -LiteralPath $duRun) {
                Remove-ItemProperty -Path $duRun -Name "OneDriveSetup" -ErrorAction SilentlyContinue
            }
            Write-Ok "OneDrive auto-setup disabled."
        }

        # Windows Error Reporting
        if ($cfg.DisableErrorReporting) {
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\Windows Error Reporting" -Name "Disabled" -Value 1
            Write-Ok "Windows Error Reporting disabled."
        }

        # Optional Xbox Game Bar / Game DVR
        if ($cfg.DisableGameDvr) {
            Set-RegistryValue -KeyPath "Registry::$hiveSoftware\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -Value 0
            Set-RegistryValue -KeyPath "Registry::$hiveDefault\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0
            Write-Ok "Xbox Game Bar / Game DVR disabled."
        }

        # UI Polish
        if ($cfg.UiShowFileExtensions) {
            $expAdv = "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
            Set-RegistryValue -KeyPath $expAdv -Name "HideFileExt" -Value 0
            Set-RegistryValue -KeyPath $expAdv -Name "LaunchTo"    -Value 1
            Write-Ok "UI polish applied (Show file extensions, Explorer opens to This PC)."
        }

        # Unload all hives cleanly before DISM cleanup/commit
        Dismount-OfflineRegistryHive -HiveMountKey $hiveDefault;  $defaultLoaded  = $false
        Dismount-OfflineRegistryHive -HiveMountKey $hiveSystem;   $systemLoaded   = $false
        Dismount-OfflineRegistryHive -HiveMountKey $hiveSoftware; $softwareLoaded = $false

        if ($extraPackages.Count -gt 0) {
            Write-Info "Running DISM StartComponentCleanup..."
            Invoke-NativeChecked -FilePath "dism.exe" `
                -ArgumentList @("/Image:$mountDir", "/Cleanup-Image", "/StartComponentCleanup") `
                -Description "DISM StartComponentCleanup"
        }

        $commitChanges = $true
    } finally {
        if ($defaultLoaded)  { try { Dismount-OfflineRegistryHive -HiveMountKey $hiveDefault }  catch { Write-Warn $_ } }
        if ($systemLoaded)   { try { Dismount-OfflineRegistryHive -HiveMountKey $hiveSystem }   catch { Write-Warn $_ } }
        if ($softwareLoaded) { try { Dismount-OfflineRegistryHive -HiveMountKey $hiveSoftware } catch { Write-Warn $_ } }

        if ($commitChanges) {
            Write-Info "Saving and dismounting index $($img.ImageIndex)..."
            Dismount-WindowsImage -Path $mountDir -Save | Out-Null
            Write-Ok "Committed changes to index $($img.ImageIndex)."

            try {
                $imgDetails = Get-WindowsImage -ImagePath $installWim -Index $img.ImageIndex
                if ($imgDetails.Version) { $detectedBuild = $imgDetails.Version }
            } catch {}
        } else {
            Write-Warn "Error encountered; discarding mount at $mountDir..."
            Dismount-WindowsImage -Path $mountDir -Discard | Out-Null
        }
    }
}

#endregion

#region Phase 3: Optimize Image Storage (WIM Re-Export or ESD Compression)

Write-Banner "Phase 3: Optimizing Image Storage"

$sourcesDir = Join-Path $isoFolder "sources"
if ($cfg.ConvertToEsd) {
    $targetImage = Join-Path $sourcesDir "install.esd"
    $compression = "Recovery"
    Write-Info "Exporting and compressing to install.esd (Recovery compression — several minutes)..."
} else {
    $targetImage = Join-Path $sourcesDir "install.optimized.wim"
    $compression = "Max"
    Write-Info "Re-exporting install.wim with Max compression to reclaim space..."
}

if (Test-Path -LiteralPath $targetImage) { Remove-Item -LiteralPath $targetImage -Force }

$beforeMB = [math]::Round((Get-Item -LiteralPath $installWim).Length / 1MB, 1)
foreach ($img in $wimImages) {
    Export-WindowsImage -SourceImagePath $installWim -SourceIndex $img.ImageIndex `
        -DestinationImagePath $targetImage -CompressionType $compression | Out-Null
}

Remove-Item -LiteralPath $installWim -Force
if (-not $cfg.ConvertToEsd) {
    Rename-Item -LiteralPath $targetImage -NewName "install.wim"
    $finalImagePath = $installWim
} else {
    $finalImagePath = $targetImage
}
$afterMB = [math]::Round((Get-Item -LiteralPath $finalImagePath).Length / 1MB, 1)
Write-Ok "Image optimized: $beforeMB MB -> $afterMB MB ($(Split-Path $finalImagePath -Leaf))"

#endregion

#region Phase 4: Master Final Bootable BIOS + UEFI ISO

Write-Banner "Phase 4: Building Bootable BIOS + UEFI ISO"

if ($cfg.IncludeRogXboxAllyWifiFix) {
    $autounattendXml = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
    <settings pass="specialize">
        <component name="Microsoft-Windows-Deployment" processorArchitecture="$($cfg.Arch)" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <RunSynchronous>
                <RunSynchronousCommand wcm:action="add">
                    <Order>1</Order>
                    <Description>Apply ROG Xbox Ally Win10 MediaTek Wi-Fi Fix (specialize)</Description>
                    <Path>cmd.exe /c "%SystemRoot%\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Run-OnSetup.cmd" specialize</Path>
                </RunSynchronousCommand>
            </RunSynchronous>
        </component>
    </settings>
    <settings pass="oobeSystem">
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$($cfg.Arch)" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
            <FirstLogonCommands>
                <SynchronousCommand wcm:action="add">
                    <Order>1</Order>
                    <Description>Verify and Apply ROG Xbox Ally Win10 MediaTek Wi-Fi Fix (first logon)</Description>
                    <CommandLine>cmd.exe /c "%SystemRoot%\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Run-OnSetup.cmd" firstlogon</CommandLine>
                </SynchronousCommand>
            </FirstLogonCommands>
        </component>
    </settings>
</unattend>
"@
    Set-Content -LiteralPath (Join-Path $isoFolder "autounattend.xml") -Value $autounattendXml -Encoding UTF8
    Write-Ok "Added minimal autounattend.xml to ISO root (runs Wi-Fi fix in specialize & FirstLogonCommands)."
}

$isoTool = Ensure-IsoMasteringTool -UupDir $uupDir
Write-Info "Using ISO mastering tool: $isoTool"

$etfsboot = Join-Path $isoFolder "boot\etfsboot.com"
$efisys   = Join-Path $isoFolder "efi\microsoft\boot\efisys.bin"
if (-not (Test-Path -LiteralPath $etfsboot)) { throw "Missing BIOS boot sector: $etfsboot" }
if (-not (Test-Path -LiteralPath $efisys))   { throw "Missing UEFI boot image: $efisys" }

$safeBuild  = ($detectedBuild -replace '[^0-9A-Za-z._-]', '')
$editionTag = switch ($cfg.Edition) {
    "professional"  { "Pro" }
    "core"          { "Home" }
    "professionaln" { "ProN" }
    "coren"         { "HomeN" }
    default         { $cfg.Edition }
}

$suffix = if ($cfg.OutputTag) {
    $cfg.OutputTag
} else {
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($cfg.StoreAppsProfile -ne "None") { $parts.Add("Debloated") }
    if ($cfg.IncludeRogXboxAllyDrivers)   { $parts.Add("ROGAllyDrivers") }
    elseif ($cfg.IncludeRogXboxAllyWifiFix) { $parts.Add("ROGAllyWiFi") }
    if ($parts.Count -gt 0) { "_" + ($parts -join "_") } else { "" }
}

$isoFileName = "Win10_22H2_${safeBuild}_${editionTag}_$($cfg.Arch)_$($cfg.Language)${suffix}.iso"
$outputIso   = Join-Path $OutputDir $isoFileName
if (Test-Path -LiteralPath $outputIso) { Remove-Item -LiteralPath $outputIso -Force }

$volumeLabel = "WIN10_22H2_ESU"
$bootDataArg = "-bootdata:2#p0,e,b$etfsboot#pEF,e,b$efisys"

Invoke-NativeChecked -FilePath $isoTool `
    -ArgumentList @($bootDataArg, "-o", "-m", "-u2", "-udfver102", "-l$volumeLabel", $isoFolder, $outputIso) `
    -Description "ISO mastering"

$isoItem   = Get-Item -LiteralPath $outputIso
$isoSizeGB = [math]::Round($isoItem.Length / 1GB, 2)
$isoHash   = (Get-FileHash -LiteralPath $outputIso -Algorithm SHA256).Hash

if (-not $SkipCleanupWorkDir) {
    Write-Info "Cleaning up working directory: $WorkDir"
    Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Write-Info "Keeping working directory (-SkipCleanupWorkDir specified): $WorkDir"
}

Write-Banner "Build Complete"
Write-Ok "Output ISO : $outputIso"
Write-Ok "Size       : $isoSizeGB GB"
Write-Ok "SHA-256    : $isoHash"
Write-Output ""
Write-Info "Flash to USB with Rufus (NTFS + UEFI:NTFS if >4 GB install.wim, or FAT32 if built with ConvertToEsd) or Ventoy."
Write-Info "Note: ESU updates up to this build are integrated offline. Continuing to receive future monthly ESU updates via Windows Update requires a valid ESU enrollment/license."

#endregion
