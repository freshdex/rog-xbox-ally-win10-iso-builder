<#
.SYNOPSIS
    Downloads and extracts all latest official hardware & system driver packages
    for the ASUS ROG Xbox Ally (2025 / RC73YA) from ASUS's support CDN into raw
    INF/SYS/CAT driver folders ready for offline DISM WIM injection.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$OutRoot = "",

    [Parameter()]
    [string]$DownloadCache = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $OutRoot)       { $OutRoot       = Join-Path $scriptRoot "Drivers\RC73YA" }
if (-not $DownloadCache) { $DownloadCache = Join-Path $scriptRoot "Drivers\RC73YA_Downloads" }

$sz = "C:\Program Files\7-Zip\7z.exe"
if (-not (Test-Path -LiteralPath $sz)) {
    throw "7-Zip not found at $sz"
}

$innoExe = Join-Path $scriptRoot "tools\innoextract\innoextract.exe"

New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null
New-Item -ItemType Directory -Path $DownloadCache -Force | Out-Null

# All 17 distinct latest hardware/system driver packages from:
# https://rog.asus.com/uk/gaming-handhelds/rog-ally/rog-xbox-ally-2025/helpdesk_download/
$drivers = @(
    @{ Folder = "01_Networking_MediaTek_WLAN_V3.5.2.1383";          Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Networking/48936/WirelessLan_ROG_MediaTek_B_V3.5.2.1383Sub1_48936.exe?model=RC73YA" }
    @{ Folder = "02_Bluetooth_MediaTek_BT_V1.1146.2.576";           Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Bluetooth/48935/Bluetooth_ROG_MediaTek_B_V1.1146.2.576Sub1_48935.exe?model=RC73YA" }
    @{ Folder = "03_Bluetooth_ROG_Raikiri_Controller_V1.0.0.1";     Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Bluetooth/41569/XboxController_ROG_ASUS_B_V1.0.0.1_41569_1.exe?model=RC73YA" }
    @{ Folder = "04_Chipset_AMD_V1.2.0.126";                        Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Chipset/45167/AMD_Chipset_DriverOnly_ROG_AMD_B_V1.2.0.126Sub33_45167.exe?model=RC73YA" }
    @{ Folder = "05_Chipset_TDK_Gsensor_V20.1.50.78";               Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Chipset/47086/G-sensor_ROG_TDK_B_V20.1.50.78_47086.exe?model=RC73YA" }
    @{ Folder = "06_Chipset_Bosch_Gsensor_V2.0.4.1";                Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Chipset/44004/G-sensor_ROG_Bosch_B_V2.0.4.1_44004_1.exe?model=RC73YA" }
    @{ Folder = "07_Graphics_AMD_V32.0.21045.29003";                Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Graphics/53183/Graphic_DriverOnly_ROG_AMD_B_V32.0.21045.29003Sub2_53183.exe?model=RC73YA" }
    @{ Folder = "08_Audio_Realtek_V6.0.9882.1";                     Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Audio/45421/DriverOnly_Dolby_ROG_Realtek_B_V6.0.9882.1Sub1_45421.exe?model=RC73YA" }
    @{ Folder = "09_Audio_TI_SmartAMP_V3.2.8.1";                    Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/Audio/45904/SmartAMP_TI_DCH_ROG_TexasInstruments_B_V3.2.8.1_45904.exe?model=RC73YA" }
    @{ Folder = "10_CardReader_Realtek_V10.0.26200.21385";          Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/CardReader/44936/CardReader_ROG_Realtek_B_V10.0.26200.21385_44936.exe?model=RC73YA" }
    @{ Folder = "11_CardReader_Genesys_V1.1.54.0";                  Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/CardReader/45901/CardReader_ROG_Genesys_B_V1.1.54.0_45901.exe?model=RC73YA" }
    @{ Folder = "12_PointingDevice_JoyStick_V2.0.9999.0";           Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/PointingDevice/44003/JoyStick_ROG_ASUS_B_V2.0.9999.0Sub1_44003_1.exe?model=RC73YA" }
    @{ Folder = "13_Biometric_Focal_Fingerprint_V4.5.7901.6673";    Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/BiometricAuthentication/48156/Fingerprint_WBF_USB_ROG_Focal_B_V4.5.7901.6673Sub2_48156.exe?model=RC73YA" }
    @{ Folder = "14_Biometric_EGIS_Fingerprint_V1.1.136.0";         Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Driver/BiometricAuthentication/48155/Fingerprint_WBF_USB_ROG_EGIS_B_V1.1.136.0_48155.exe?model=RC73YA" }
    @{ Folder = "15_Software_DolbyAtmos_Driver_V11.130.1340.46";    Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Software/SoftwareandUtility/17507/ASUS_Z_V11.130.1340.46_17507_2.exe?model=RC73YA" }
    @{ Folder = "16_Software_ASUS_SystemControlInterface_V3.1.73.0"; Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Software/SoftwareandUtility/18168/ASUSSystemControlInterfacev3_ASUS_Z_V3.1.73.0_18168.exe?model=RC73YA" }
    @{ Folder = "17_Software_ArmouryCrateControlInterface_V1.2.0.2"; Url = "https://dlcdnets.asus.com/pub/ASUS/IOTHMD/Image/Software/SoftwareandUtility/17535/ArmouryCrateControlInterface_ASUS_Z_V1.2.0.2_17535_2.exe?model=RC73YA" }
)

function Extract-AsusDriverExe {
    param(
        [Parameter(Mandatory)][string]$ExePath,
        [Parameter(Mandatory)][string]$DestDir
    )

    if (Test-Path -LiteralPath $DestDir) {
        Remove-Item -LiteralPath $DestDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $DestDir -Force | Out-Null

    # ASUS driver wrappers embed a .7z payload (stream 3.7z) alongside a ~4.1 MB launcher EXE (stream 2.exe).
    # Using 7-Zip parser mode (-t#) extracts ALL embedded .7z/.zip streams regardless of whether
    # the driver payload is smaller or larger than the 4.1 MB launcher stub.
    $streamsDir = Join-Path $DestDir "_streams"
    New-Item -ItemType Directory -Path $streamsDir -Force | Out-Null
    $null = & $sz x -t# $ExePath "-o$streamsDir" "*.7z" "*.zip" -y 2>&1

    $payloadArchives = @(Get-ChildItem -LiteralPath $streamsDir -File -ErrorAction SilentlyContinue)
    if ($payloadArchives.Count -gt 0) {
        foreach ($arc in $payloadArchives) {
            $null = & $sz x $arc.FullName "-o$DestDir" -y 2>&1
        }
        Remove-Item -LiteralPath $streamsDir -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Remove-Item -LiteralPath $streamsDir -Recurse -Force -ErrorAction SilentlyContinue
        $null = & $sz x $ExePath "-o$DestDir" -y 2>&1
    }

    # Check if any .inf files were found; if not, unpack nested archives (e.g., .zip/.7z/.cab inside)
    $infs = @(Get-ChildItem -LiteralPath $DestDir -Filter "*.inf" -Recurse -File -ErrorAction SilentlyContinue)
    if ($infs.Count -eq 0) {
        $nestedArchives = @(Get-ChildItem -LiteralPath $DestDir -Recurse -File | Where-Object { $_.Extension -in @(".zip", ".7z", ".rar", ".cab") })
        foreach ($arc in $nestedArchives) {
            $subOut = Join-Path $arc.DirectoryName ($arc.BaseName + "_extracted")
            $null = & $sz x $arc.FullName "-o$subOut" -y 2>&1
        }
        $infs = @(Get-ChildItem -LiteralPath $DestDir -Filter "*.inf" -Recurse -File -ErrorAction SilentlyContinue)
    }

    if ($infs.Count -eq 0 -and (Test-Path -LiteralPath $innoExe)) {
        $innoOut = Join-Path $DestDir "_inno"
        $null = & $innoExe --silent --output-dir $innoOut $ExePath 2>&1
        $infs = @(Get-ChildItem -LiteralPath $DestDir -Filter "*.inf" -Recurse -File -ErrorAction SilentlyContinue)
    }

    return $infs
}

$summary = [System.Collections.Generic.List[object]]::new()

foreach ($item in $drivers) {
    $fileName = ([uri]$item.Url).Segments[-1]
    $exePath = Join-Path $DownloadCache $fileName

    if ($item.ContainsKey("LocalCopy") -and (Test-Path -LiteralPath $item.LocalCopy) -and -not (Test-Path -LiteralPath $exePath)) {
        Write-Output "[COPY] $($item.Folder) <- $($item.LocalCopy)"
        Copy-Item -LiteralPath $item.LocalCopy -Destination $exePath -Force
    }

    if (-not (Test-Path -LiteralPath $exePath) -or (Get-Item -LiteralPath $exePath).Length -lt 100KB) {
        Write-Output "[DOWN] Downloading $fileName ..."
        & curl.exe -fL --retry 3 --retry-delay 2 -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -o $exePath $item.Url
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to download $($item.Url) (curl exit $LASTEXITCODE)"
        }
    } else {
        Write-Output "[CACHED] $fileName"
    }

    $destDir = Join-Path $OutRoot $item.Folder
    Write-Output "[EXTR] Extracting $($item.Folder)..."
    $infs = @(Extract-AsusDriverExe -ExePath $exePath -DestDir $destDir)
    $sizeMB = [math]::Round((Get-Item -LiteralPath $exePath).Length / 1MB, 1)

    $summary.Add([PSCustomObject]@{
        Package  = $item.Folder
        ExeMB    = $sizeMB
        InfCount = $infs.Count
        Infs     = ($infs | ForEach-Object { $_.Name }) -join ", "
    })
    Write-Output "[ OK ] $($item.Folder): $($infs.Count) INF(s) found"
}

Write-Output ""
Write-Output "==================== EXTRACTION SUMMARY ===================="
$summary | Format-Table -AutoSize
Write-Output "Total packages: $($summary.Count) | Total INF files: $(($summary | Measure-Object -Property InfCount -Sum).Sum)"
