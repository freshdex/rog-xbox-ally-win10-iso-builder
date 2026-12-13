<#
.SYNOPSIS
    Dynamically downloads and extracts all latest official ASUS ROG Xbox Ally
    (2025 / RC73YA) hardware & system driver packages into raw INF/SYS/CAT
    folders suitable for offline DISM integration into Windows 10/11 images.

.DESCRIPTION
    Queries the official ASUS Support WebAPI for model RC73YA (Windows 11 64-bit
    catalog — the only catalog ASUS publishes for the ROG Xbox Ally 2025),
    selects the newest release of each distinct hardware/system driver package,
    downloads the official .exe wrappers directly from dlcdnets.asus.com, and
    extracts their embedded .7z driver payloads using 7-Zip parser mode (-t#)
    without executing any vendor installer binaries on the host machine.

    Exact duplicate driver bundles shipped under multiple ASUS categories
    (e.g., MediaTek BT duplicating MediaTek WLAN, EGIS duplicating Focal) are
    automatically deduplicated.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$OutRoot = (Join-Path $PSScriptRoot "..\work\drivers\RC73YA"),

    [Parameter()]
    [string]$DownloadCache = (Join-Path $PSScriptRoot "..\work\drivers\cache"),

    [Parameter()]
    [ValidateSet(
        "All",
        "Networking",
        "Chipset",
        "Graphics",
        "Audio",
        "CardReader",
        "PointingDevice",
        "Bluetooth",
        "Biometric",
        "AsusSystemControl"
    )]
    [string[]]$Categories = @("All"),

    [Parameter()]
    [string]$SevenZipPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-SevenZip {
    param([string]$ExplicitPath)
    if ($ExplicitPath -and (Test-Path -LiteralPath $ExplicitPath)) {
        return $ExplicitPath
    }
    $candidates = @(
        "C:\Program Files\7-Zip\7z.exe",
        "C:\Program Files (x86)\7-Zip\7z.exe"
    )
    foreach ($p in $candidates) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $cmd = Get-Command "7z.exe" -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    throw @"
7-Zip (7z.exe) is required to unpack ASUS driver wrappers safely without running them.
Install 7-Zip via:
  winget install --id 7zip.7zip -e
or download from https://www.7-zip.org/ and re-run.
"@
}

function Get-AsusDriverManifest {
    $ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"
    $apiUrl = "https://rog.asus.com/support/webapi/product/GetPDDrivers?website=uk&model=RC73YA&cpu=&osid=52"

    Write-Output "[INFO] Querying official ASUS Support WebAPI for ROG Xbox Ally (RC73YA)..."
    try {
        $resp = Invoke-RestMethod -Uri $apiUrl -UserAgent $ua -TimeoutSec 30
        if (-not $resp -or -not $resp.Result -or -not $resp.Result.Obj) {
            throw "Unexpected ASUS API payload."
        }

        $selected = [System.Collections.Generic.List[object]]::new()
        $seenTitles = @{}

        # Exclude non-INF utilities, MS Store links, and exact duplicate packages
        # (MediaTek BT package is identical to MediaTek WLAN; EGIS Fingerprint is identical to Focal Fingerprint)
        $excludeTitlePatterns = @(
            'MyASUS',
            'GlideX',
            'Realtek Codec Console',
            'Armoury Crate SE Installer',
            '^MediaTek Bluetooth Driver$',
            '^EGIS Fingerprint Driver$'
        )

        foreach ($cat in $resp.Result.Obj) {
            $catName = [string]$cat.Name
            $normCat = switch -Wildcard ($catName) {
                "Networking*"         { "Networking" }
                "Chipset*"            { "Chipset" }
                "Graphics*"           { "Graphics" }
                "Audio*"              { "Audio" }
                "Card Reader*"        { "CardReader" }
                "Pointing Device*"    { "PointingDevice" }
                "Bluetooth*"          { "Bluetooth" }
                "Biometric*"          { "Biometric" }
                "Software*"           { "AsusSystemControl" }
                default               { "Other" }
            }

            if ($normCat -eq "Other") { continue }

            # Sort newest ReleaseDate first so we pick the latest version for each distinct Title
            $files = @($cat.Files | Sort-Object -Property ReleaseDate -Descending)
            foreach ($f in $files) {
                $title = ([string]$f.Title).Trim()
                $url = if ($f.DownloadUrl -and $f.DownloadUrl.Global) { [string]$f.DownloadUrl.Global } else { "" }
                if (-not $url -or ($url -notmatch '\.exe(\?|$)')) { continue }

                $excluded = $false
                foreach ($pat in $excludeTitlePatterns) {
                    if ($title -match $pat) { $excluded = $true; break }
                }
                if ($excluded) { continue }

                $dedupeKey = "$normCat|$title"
                if ($seenTitles.ContainsKey($dedupeKey)) { continue }
                $seenTitles[$dedupeKey] = $true

                $safeFolder = ("{0}_{1}_{2}" -f $normCat, ($title -replace '[^0-9A-Za-z]+', '_').Trim('_'), ($f.Version -replace '[^0-9A-Za-z._-]', ''))
                $selected.Add([PSCustomObject]@{
                    Category    = $normCat
                    Title       = $title
                    Version     = [string]$f.Version
                    ReleaseDate = [string]$f.ReleaseDate
                    FileSize    = [string]$f.FileSize
                    Folder      = $safeFolder
                    Url         = $url
                })
            }
        }

        if ($selected.Count -ge 10) {
            Write-Output "[ OK ] Retrieved $($selected.Count) latest distinct driver package(s) from ASUS API."
            return $selected
        }
        Write-Output "[WARN] ASUS API returned fewer packages than expected ($($selected.Count)); falling back to verified manifest."
    } catch {
        Write-Output "[WARN] ASUS API query failed ($($_.Exception.Message)); using verified RC73YA manifest."
    }

    # Verified fallback manifest (December 2026 RC73YA official dlcdnets.asus.com URLs)
    return @(
        [PSCustomObject]@{ Category = "Networking";        Title = "MediaTek WLAN + BT + ACX Driver";      Version = "V3.5.2.1383";       ReleaseDate = "2026/03/17"; FileSize = "13.58 MB";  Folder = "Networking_MediaTek_WLAN_V3.5.2.1383";          Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Networking/48936/WirelessLan_ROG_MediaTek_B_V3.5.2.1383Sub1_48936.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Bluetooth";         Title = "ROG Raikiri Pro Controller Driver";    Version = "V1.0.0.1";          ReleaseDate = "2025/04/14"; FileSize = "4.11 MB";   Folder = "Bluetooth_ROG_Raikiri_Controller_V1.0.0.1";     Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Bluetooth/41569/XboxController_ROG_ASUS_B_V1.0.0.1_41569_1.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Chipset";           Title = "AMD Chipset";                          Version = "V1.2.0.126";        ReleaseDate = "2025/09/18"; FileSize = "5.41 MB";   Folder = "Chipset_AMD_V1.2.0.126";                        Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Chipset/45167/AMD_Chipset_DriverOnly_ROG_AMD_B_V1.2.0.126Sub33_45167.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Chipset";           Title = "TDK G-sensor Driver";                  Version = "V20.1.50.78";       ReleaseDate = "2025/12/08"; FileSize = "4.16 MB";   Folder = "Chipset_TDK_Gsensor_V20.1.50.78";               Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Chipset/47086/G-sensor_ROG_TDK_B_V20.1.50.78_47086.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Chipset";           Title = "Bosch G-sensor Driver";                Version = "V2.0.4.1";          ReleaseDate = "2025/06/26"; FileSize = "4.15 MB";   Folder = "Chipset_Bosch_Gsensor_V2.0.4.1";                Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Chipset/44004/G-sensor_ROG_Bosch_B_V2.0.4.1_44004_1.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Graphics";          Title = "AMD Graphics Driver";                  Version = "V32.0.21045.29003"; ReleaseDate = "2026/12/02"; FileSize = "625.47 MB"; Folder = "Graphics_AMD_V32.0.21045.29003";                Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Graphics/53183/Graphic_DriverOnly_ROG_AMD_B_V32.0.21045.29003Sub2_53183.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Audio";             Title = "Realtek Audio";                        Version = "V6.0.9882.1";       ReleaseDate = "2025/10/08"; FileSize = "225.08 MB"; Folder = "Audio_Realtek_V6.0.9882.1";                     Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Audio/45421/DriverOnly_Dolby_ROG_Realtek_B_V6.0.9882.1Sub1_45421.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Audio";             Title = "TI Smart Amplifier Driver";            Version = "V3.2.8.1";          ReleaseDate = "2025/10/31"; FileSize = "4.21 MB";   Folder = "Audio_TI_SmartAMP_V3.2.8.1";                    Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Audio/45904/SmartAMP_TI_DCH_ROG_TexasInstruments_B_V3.2.8.1_45904.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "CardReader";        Title = "Realtek Card Reader Driver";           Version = "V10.0.26200.21385"; ReleaseDate = "2025/09/03"; FileSize = "5.75 MB";   Folder = "CardReader_Realtek_V10.0.26200.21385";          Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/CardReader/44936/CardReader_ROG_Realtek_B_V10.0.26200.21385_44936.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "CardReader";        Title = "Genesys Card Reader Driver";           Version = "V1.1.54.0";         ReleaseDate = "2025/10/31"; FileSize = "4.55 MB";   Folder = "CardReader_Genesys_V1.1.54.0";                  Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/CardReader/45901/CardReader_ROG_Genesys_B_V1.1.54.0_45901.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "PointingDevice";    Title = "Joy Stick Driver";                     Version = "V2.0.9999.0";       ReleaseDate = "2025/06/26"; FileSize = "4.10 MB";   Folder = "PointingDevice_JoyStick_V2.0.9999.0";           Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/PointingDevice/44003/JoyStick_ROG_ASUS_B_V2.0.9999.0Sub1_44003_1.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "Biometric";         Title = "FOCAL + EGIS Fingerprint Drivers";     Version = "V4.5.7901.6673";    ReleaseDate = "2026/01/26"; FileSize = "4.74 MB";   Folder = "Biometric_Focal_EGIS_Fingerprint_V4.5.7901.6673"; Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/BiometricAuthentication/48156/Fingerprint_WBF_USB_ROG_Focal_B_V4.5.7901.6673Sub2_48156.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "AsusSystemControl"; Title = "Dolby Atmos driver";                   Version = "V11.130.1340.46";   ReleaseDate = "2026/02/25"; FileSize = "10.33 MB";  Folder = "AsusSystemControl_DolbyAtmos_V11.130.1340.46";  Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Software/SoftwareandUtility/17507/ASUS_Z_V11.130.1340.46_17507_2.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "AsusSystemControl"; Title = "ASUS System Control Interface v3";     Version = "V3.1.73.0";         ReleaseDate = "2026/10/29"; FileSize = "16.15 MB";  Folder = "AsusSystemControl_ASCIv3_V3.1.73.0";            Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Software/SoftwareandUtility/18168/ASUSSystemControlInterfacev3_ASUS_Z_V3.1.73.0_18168.exe?model=RC73YA" }
        [PSCustomObject]@{ Category = "AsusSystemControl"; Title = "Armoury Crate Control Interface";      Version = "V1.2.0.2";          ReleaseDate = "2026/03/26"; FileSize = "4.42 MB";   Folder = "AsusSystemControl_ACCI_V1.2.0.2";               Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Software/SoftwareandUtility/17535/ArmouryCrateControlInterface_ASUS_Z_V1.2.0.2_17535_2.exe?model=RC73YA" }
    )
}

function Extract-AsusDriverExe {
    param(
        [Parameter(Mandatory)][string]$SevenZip,
        [Parameter(Mandatory)][string]$ExePath,
        [Parameter(Mandatory)][string]$DestDir
    )

    if (Test-Path -LiteralPath $DestDir) {
        Remove-Item -LiteralPath $DestDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $DestDir -Force | Out-Null

    # ASUS driver wrappers embed a .7z payload alongside a ~4.1 MB launcher EXE.
    # 7-Zip parser mode (-t#) extracts embedded .7z/.zip streams reliably regardless of payload size.
    $streamsDir = Join-Path $DestDir "_streams"
    New-Item -ItemType Directory -Path $streamsDir -Force | Out-Null
    $null = & $SevenZip x -t# $ExePath "-o$streamsDir" "*.7z" "*.zip" -y 2>&1

    $payloadArchives = @(Get-ChildItem -LiteralPath $streamsDir -File -ErrorAction SilentlyContinue)
    if ($payloadArchives.Count -gt 0) {
        foreach ($arc in $payloadArchives) {
            $null = & $SevenZip x $arc.FullName "-o$DestDir" -y 2>&1
        }
        Remove-Item -LiteralPath $streamsDir -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Remove-Item -LiteralPath $streamsDir -Recurse -Force -ErrorAction SilentlyContinue
        $null = & $SevenZip x $ExePath "-o$DestDir" -y 2>&1
    }

    $infs = @(Get-ChildItem -LiteralPath $DestDir -Filter "*.inf" -Recurse -File -ErrorAction SilentlyContinue)
    if ($infs.Count -eq 0) {
        $nested = @(Get-ChildItem -LiteralPath $DestDir -Recurse -File | Where-Object { $_.Extension -in @(".zip", ".7z", ".rar", ".cab") })
        foreach ($arc in $nested) {
            $subOut = Join-Path $arc.DirectoryName ($arc.BaseName + "_extracted")
            $null = & $SevenZip x $arc.FullName "-o$subOut" -y 2>&1
        }
        $infs = @(Get-ChildItem -LiteralPath $DestDir -Filter "*.inf" -Recurse -File -ErrorAction SilentlyContinue)
    }

    return $infs
}

$sz = Resolve-SevenZip -ExplicitPath $SevenZipPath
$OutRoot = [System.IO.Path]::GetFullPath($OutRoot)
$DownloadCache = [System.IO.Path]::GetFullPath($DownloadCache)

New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
New-Item -ItemType Directory -Path $DownloadCache -Force | Out-Null

$manifest = @(Get-AsusDriverManifest)
if (-not ($Categories -contains "All")) {
    $manifest = @($manifest | Where-Object { $_.Category -in $Categories })
}

Write-Output "[INFO] Processing $($manifest.Count) ROG Xbox Ally (RC73YA) driver package(s)..."
$totalInfs = 0

foreach ($pkg in $manifest) {
    $fileName = ([uri]$pkg.Url).Segments[-1]
    $exePath = Join-Path $DownloadCache $fileName

    if (-not (Test-Path -LiteralPath $exePath) -or (Get-Item -LiteralPath $exePath).Length -lt 100KB) {
        Write-Output "[DOWN] $($pkg.Title) ($($pkg.Version), $($pkg.FileSize))..."
        & curl.exe -fL --retry 3 --retry-delay 2 -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -o $exePath $pkg.Url
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to download $($pkg.Url) (curl exit $LASTEXITCODE)"
        }
    } else {
        Write-Output "[CACHED] $fileName"
    }

    $destDir = Join-Path $OutRoot $pkg.Folder
    Write-Output "[EXTR] Extracting $($pkg.Folder)..."
    $infs = @(Extract-AsusDriverExe -SevenZip $sz -ExePath $exePath -DestDir $destDir)
    $totalInfs += $infs.Count
    Write-Output "[ OK ] $($pkg.Title): $($infs.Count) INF(s) extracted"
}

Write-Output "[ OK ] ROG Xbox Ally driver staging complete: $totalInfs INF(s) in $OutRoot"
