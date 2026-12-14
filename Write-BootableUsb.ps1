<#
.SYNOPSIS
    Creates a dual UEFI (Secure Boot compatible) + Legacy BIOS bootable Windows 10
    installation USB stick directly from an ISO or unpacked ISO folder — no Rufus needed.

.DESCRIPTION
    Replaces Rufus using 100% native Windows tools (Storage cmdlets, Robocopy, DISM, bootsect):
      - Enforces strict safety checks (only USB bus disks, never system/boot disks, confirmation prompt).
      - Default single-partition FAT32 mode (MBR or GPT):
          * Automatically caps FAT32 partition at 32 GB on >32 GB USB drives so Windows native format succeeds.
          * Automatically splits >4 GB sources\install.wim into sources\install.swm (3800 MB chunks)
            using DISM /Split-Image, keeping 100% Secure Boot compatibility with zero third-party EFI drivers.
          * Writes MBR + VBR boot code via bootsect.exe in MBR mode for Legacy BIOS + UEFI dual boot.
      - Optional -UseDualPartition mode:
          * Creates a 1 GB FAT32 UEFI boot partition + an NTFS data partition so >4 GB install.wim
            copies untouched without WIM splitting (UEFI Secure Boot compatible).

.EXAMPLE
    .\Write-BootableUsb.ps1 -ListDisks
    Lists eligible USB drives attached to this PC.

.EXAMPLE
    .\Write-BootableUsb.ps1 -IsoPath .\output\Win10_22H2_...iso
    Interactively prompts you to select a USB drive and confirm before flashing.

.EXAMPLE
    .\Write-BootableUsb.ps1 -IsoPath .\output\Win10_22H2_...iso -DiskNumber 2 -Force
    Flashes Disk 2 without interactive prompts.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$IsoPath = "",

    [Parameter()]
    [string]$SourceFolder = "",

    [Parameter()]
    [int]$DiskNumber = -1,

    [Parameter()]
    [ValidateSet("MBR", "GPT")]
    [string]$PartitionScheme = "MBR",

    [Parameter()]
    [switch]$UseDualPartition,

    [Parameter()]
    [string]$VolumeLabel = "WIN10_22H2",

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [switch]$ListDisks
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-UsbStep {
    param([string]$Message)
    [Console]::WriteLine("")
    [Console]::WriteLine("======================================================================")
    [Console]::WriteLine("  $Message")
    [Console]::WriteLine("======================================================================")
}

function Write-UsbInfo { param([string]$Message) [Console]::WriteLine("[INFO] $Message") }
function Write-UsbOk   { param([string]$Message) [Console]::WriteLine("[ OK ] $Message") }
function Write-UsbWarn { param([string]$Message) [Console]::WriteLine("[WARN] $Message") }

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-EligibleUsbDisks {
    $disks = @(Get-Disk | Where-Object {
        $_.BusType -eq 'USB' -and (-not $_.IsSystem) -and (-not $_.IsBoot)
    } | Sort-Object Number)

    $result = [System.Collections.Generic.List[psobject]]::new()
    foreach ($d in $disks) {
        $letters = @(Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter } |
            ForEach-Object {
                $vol = Get-Volume -Partition $_ -ErrorAction SilentlyContinue
                if ($vol -and $vol.FileSystemLabel) {
                    "$($_.DriveLetter): ($($vol.FileSystemLabel))"
                } else {
                    "$($_.DriveLetter):"
                }
            })
        $result.Add([pscustomobject]@{
            DiskNumber     = $d.Number
            FriendlyName   = $d.FriendlyName
            SizeGB         = [math]::Round($d.Size / 1GB, 1)
            PartitionStyle = $d.PartitionStyle
            Volumes        = if ($letters.Count -gt 0) { $letters -join ", " } else { "(none)" }
            DiskObject     = $d
        })
    }
    return $result
}

function Invoke-RobocopySafe {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter()][string[]]$ExcludeFiles = @()
    )
    $argsList = @($Source, $Destination, "/E", "/R:2", "/W:2", "/NFL", "/NDL", "/NJH", "/NJS")
    if ($ExcludeFiles.Count -gt 0) {
        $argsList += "/XF"
        $argsList += $ExcludeFiles
    }
    $proc = Start-Process -FilePath "robocopy.exe" -ArgumentList $argsList -Wait -NoNewWindow -PassThru
    if ($proc.ExitCode -ge 8) {
        throw "Robocopy from '$Source' to '$Destination' failed with exit code $($proc.ExitCode)."
    }
}

function Get-Fat32SafeLabel {
    param([string]$Label)
    $clean = ($Label.ToUpperInvariant() -replace '[^A-Z0-9_-]', '')
    if (-not $clean) { $clean = "WIN10_USB" }
    if ($clean.Length -gt 11) { $clean = $clean.Substring(0, 11) }
    return $clean
}

# ---- ListDisks Mode ----
if ($ListDisks) {
    $eligible = Get-EligibleUsbDisks
    if ($eligible.Count -eq 0) {
        Write-UsbWarn "No eligible USB disks detected."
        exit 0
    }
    $eligible | Select-Object DiskNumber, FriendlyName, SizeGB, PartitionStyle, Volumes | Format-Table -AutoSize
    exit 0
}

# ---- Preflight Checks ----
Write-UsbStep "Bootable Windows 10 USB Creator (Native — No Rufus Needed)"

if (-not (Test-IsAdmin)) {
    throw "Write-BootableUsb.ps1 must be run from an elevated PowerShell session (Run as Administrator)."
}

if (-not $IsoPath -and -not $SourceFolder) {
    throw "Specify either -IsoPath <file.iso> or -SourceFolder <unpacked_iso_folder>."
}
if ($IsoPath -and $SourceFolder) {
    throw "Specify only one of -IsoPath or -SourceFolder, not both."
}

if ($IsoPath) {
    $IsoPath = [System.IO.Path]::GetFullPath($IsoPath)
    if (-not (Test-Path -LiteralPath $IsoPath)) {
        throw "ISO file not found: $IsoPath"
    }
    Write-UsbInfo "Source ISO  : $IsoPath"
} else {
    $SourceFolder = [System.IO.Path]::GetFullPath($SourceFolder)
    if (-not (Test-Path -LiteralPath $SourceFolder)) {
        throw "SourceFolder not found: $SourceFolder"
    }
    Write-UsbInfo "Source Dir  : $SourceFolder"
}

# ---- USB Disk Selection & Safety Validation ----
$eligibleUsb = Get-EligibleUsbDisks
if ($eligibleUsb.Count -eq 0) {
    throw "No eligible USB drives found. Plug in an 8 GB+ USB flash drive and try again."
}

if ($DiskNumber -lt 0) {
    Write-Output ""
    Write-Output "Detected USB Flash Drives:"
    $eligibleUsb | Select-Object DiskNumber, FriendlyName, SizeGB, PartitionStyle, Volumes | Format-Table -AutoSize
    $picked = Read-Host "Enter the DiskNumber of the USB drive to ERASE and make bootable"
    if ($picked -notmatch '^\d+$') {
        throw "Invalid DiskNumber '$picked'. Aborting."
    }
    $DiskNumber = [int]$picked
}

$targetEntry = $eligibleUsb | Where-Object { $_.DiskNumber -eq $DiskNumber } | Select-Object -First 1
if (-not $targetEntry) {
    $rawDisk = Get-Disk -Number $DiskNumber -ErrorAction SilentlyContinue
    if ($rawDisk) {
        throw "SAFETY BLOCK: Disk $DiskNumber ('$($rawDisk.FriendlyName)', BusType=$($rawDisk.BusType), IsSystem=$($rawDisk.IsSystem), IsBoot=$($rawDisk.IsBoot)) is NOT an eligible removable USB data disk."
    }
    throw "Disk $DiskNumber was not found."
}

if ($targetEntry.SizeGB -lt 7.0) {
    throw "USB Disk $DiskNumber is too small ($($targetEntry.SizeGB) GB). At least an 8 GB USB drive is required."
}

Write-Output ""
Write-UsbWarn "TARGET USB DRIVE TO BE COMPLETELY ERASED:"
Write-Output ("  Disk Number     : {0}" -f $targetEntry.DiskNumber)
Write-Output ("  Model           : {0}" -f $targetEntry.FriendlyName)
Write-Output ("  Capacity        : {0} GB" -f $targetEntry.SizeGB)
Write-Output ("  Current Volumes : {0}" -f $targetEntry.Volumes)
Write-Output ("  Partition Mode  : {0}{1}" -f $PartitionScheme, $(if ($UseDualPartition) { " (Dual FAT32 Boot + NTFS Data)" } else { " (Single FAT32 + Auto Split-WIM)" }))
Write-Output ""

if (-not $Force) {
    $confirm = Read-Host "ALL DATA ON DISK $DiskNumber WILL BE PERMANENTLY DESTROYED. Type WIPE to continue"
    if ($confirm -cne "WIPE") {
        Write-UsbWarn "Confirmation did not match 'WIPE'. Aborting without touching Disk $DiskNumber."
        exit 1
    }
}

# ---- Mount Source ISO (if applicable) ----
$mountedIso = $null
$srcRoot = ""

try {
    if ($IsoPath) {
        Write-UsbInfo "Mounting ISO image..."
        $mountedIso = Mount-DiskImage -ImagePath $IsoPath -PassThru
        $isoVol = $mountedIso | Get-Volume
        if (-not $isoVol -or -not $isoVol.DriveLetter) {
            throw "Failed to obtain drive letter for mounted ISO."
        }
        $srcRoot = "$($isoVol.DriveLetter):"
        Write-UsbOk "ISO mounted at $srcRoot\"
    } else {
        $srcRoot = $SourceFolder.TrimEnd('\')
    }

    # Verify source looks like valid Windows setup media
    $srcBootWim = Join-Path $srcRoot "sources\boot.wim"
    $srcInstallWim = Join-Path $srcRoot "sources\install.wim"
    $srcInstallEsd = Join-Path $srcRoot "sources\install.esd"
    $srcEfiBoot = Join-Path $srcRoot "efi\boot\bootx64.efi"

    if (-not (Test-Path -LiteralPath $srcBootWim)) {
        throw "Source media is missing sources\boot.wim: $srcRoot"
    }
    if (-not (Test-Path -LiteralPath $srcInstallWim) -and -not (Test-Path -LiteralPath $srcInstallEsd)) {
        throw "Source media is missing sources\install.wim and sources\install.esd: $srcRoot"
    }

    $needsSplit = $false
    $installWimSizeMB = 0
    if (Test-Path -LiteralPath $srcInstallWim) {
        $installWimSizeMB = [math]::Round((Get-Item -LiteralPath $srcInstallWim).Length / 1MB, 1)
        if ($installWimSizeMB -gt 4000) {
            $needsSplit = $true
            Write-UsbInfo "Detected sources\install.wim = $installWimSizeMB MB (> 4 GB FAT32 limit)."
        }
    }

    # ---- Prepare Disk ----
    Write-UsbStep "Partitioning & Formatting USB Disk $DiskNumber"

    if ($targetEntry.DiskObject.IsOffline) {
        Set-Disk -Number $DiskNumber -IsOffline $false
    }
    if ($targetEntry.DiskObject.IsReadOnly) {
        Set-Disk -Number $DiskNumber -IsReadOnly $false
    }

    if ($targetEntry.DiskObject.PartitionStyle -ne 'RAW') {
        Write-UsbInfo "Clearing existing partitions on Disk $DiskNumber..."
        Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
        Start-Sleep -Seconds 1
    }

    $diskAfterClear = Get-Disk -Number $DiskNumber
    if ($diskAfterClear.PartitionStyle -eq 'RAW') {
        Write-UsbInfo "Initializing Disk $DiskNumber as $PartitionScheme..."
        Initialize-Disk -Number $DiskNumber -PartitionStyle $PartitionScheme
        Start-Sleep -Seconds 1
    } elseif ($diskAfterClear.PartitionStyle -ne $PartitionScheme) {
        Write-UsbInfo "Converting Disk $DiskNumber from $($diskAfterClear.PartitionStyle) to $PartitionScheme..."
        Set-Disk -Number $DiskNumber -PartitionStyle $PartitionScheme
        Start-Sleep -Seconds 1
    } else {
        Write-UsbInfo "Disk $DiskNumber is already initialized as $PartitionScheme."
    }

    $fatLabel = Get-Fat32SafeLabel -Label $VolumeLabel
    $bootDriveLetter = ""
    $dataDriveLetter = ""

    if ($UseDualPartition) {
        # Partition 1: 1 GB FAT32 UEFI/BIOS boot partition
        Write-UsbInfo "Creating 1024 MB FAT32 boot partition..."
        $bootPartParams = @{
            DiskNumber        = $DiskNumber
            Size              = 1024MB
            AssignDriveLetter = $true
        }
        if ($PartitionScheme -eq "MBR") {
            $bootPartParams.IsActive = $true
        }
        $bootPart = New-Partition @bootPartParams
        Format-Volume -Partition $bootPart -FileSystem FAT32 -NewFileSystemLabel "UEFI_BOOT" -Confirm:$false | Out-Null
        $bootDriveLetter = $bootPart.DriveLetter

        # Partition 2: Remainder as NTFS data partition
        Write-UsbInfo "Creating NTFS installation data partition..."
        $dataPart = New-Partition -DiskNumber $DiskNumber -UseMaximumSize -AssignDriveLetter
        Format-Volume -Partition $dataPart -FileSystem NTFS -NewFileSystemLabel $VolumeLabel -Confirm:$false | Out-Null
        $dataDriveLetter = $dataPart.DriveLetter

        Write-UsbOk "Partitions ready: Boot=${bootDriveLetter}:\ (FAT32) | Data=${dataDriveLetter}:\ (NTFS)"

        Write-UsbStep "Copying Windows Setup Files (Dual Partition Mode)"
        Write-UsbInfo "Copying boot files to ${bootDriveLetter}:\ (excluding install.wim / install.esd)..."
        Invoke-RobocopySafe -Source "$srcRoot\" -Destination "${bootDriveLetter}:\" -ExcludeFiles @("install.wim", "install.esd")

        Write-UsbInfo "Copying full Windows installation media (including untouched install.wim) to ${dataDriveLetter}:\..."
        Invoke-RobocopySafe -Source "$srcRoot\" -Destination "${dataDriveLetter}:\"
    } else {
        # Single FAT32 partition (capped at 32000 MB if USB > 32 GB for native Windows FAT32 support)
        $partParams = @{
            DiskNumber        = $DiskNumber
            AssignDriveLetter = $true
        }
        if ($targetEntry.SizeGB -gt 31.5) {
            Write-UsbInfo "USB capacity is $($targetEntry.SizeGB) GB; creating 32000 MB FAT32 partition for universal UEFI + BIOS compatibility..."
            $partParams.Size = 32000MB
        } else {
            Write-UsbInfo "Creating FAT32 partition using full USB capacity..."
            $partParams.UseMaximumSize = $true
        }
        if ($PartitionScheme -eq "MBR") {
            $partParams.IsActive = $true
        }

        $usbPart = New-Partition @partParams
        Format-Volume -Partition $usbPart -FileSystem FAT32 -NewFileSystemLabel $fatLabel -Confirm:$false | Out-Null
        $bootDriveLetter = $usbPart.DriveLetter
        $dataDriveLetter = $usbPart.DriveLetter

        Write-UsbOk "FAT32 partition ready at ${bootDriveLetter}:\ (Label: $fatLabel)"

        Write-UsbStep "Copying Windows Setup Files to ${bootDriveLetter}:\"
        if ($needsSplit) {
            Write-UsbInfo "Copying ISO files (excluding sources\install.wim for automatic 3.8 GB SWM split)..."
            Invoke-RobocopySafe -Source "$srcRoot\" -Destination "${bootDriveLetter}:\" -ExcludeFiles @("install.wim")

            $swmTarget = "${bootDriveLetter}:\sources\install.swm"
            Write-UsbInfo "Splitting $srcInstallWim ($installWimSizeMB MB) into $swmTarget (3800 MB chunks via DISM)..."
            $global:LASTEXITCODE = 0
            & dism.exe /Split-Image "/ImageFile:$srcInstallWim" "/SWMFile:$swmTarget" /FileSize:3800
            if ($LASTEXITCODE -ne 0) {
                throw "DISM /Split-Image failed with exit code $LASTEXITCODE."
            }
            Write-UsbOk "Split install.wim into FAT32-safe install.swm chunks."
        } else {
            Write-UsbInfo "Copying all ISO files to ${bootDriveLetter}:\..."
            Invoke-RobocopySafe -Source "$srcRoot\" -Destination "${bootDriveLetter}:\"
            Write-UsbOk "All ISO files copied."
        }
    }

    # ---- Write Legacy BIOS Boot Sector (MBR mode) ----
    if ($PartitionScheme -eq "MBR") {
        $bootsect = Join-Path $srcRoot "boot\bootsect.exe"
        if (-not (Test-Path -LiteralPath $bootsect)) {
            $cmd = Get-Command "bootsect.exe" -ErrorAction SilentlyContinue
            if ($cmd) { $bootsect = $cmd.Source } else { $bootsect = $null }
        }
        if ($bootsect) {
            Write-UsbInfo "Writing MBR + NT60 boot code to ${bootDriveLetter}: via bootsect.exe (enables Legacy BIOS + UEFI boot)..."
            $global:LASTEXITCODE = 0
            & $bootsect /nt60 "${bootDriveLetter}:" /force /mbr | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-UsbWarn "bootsect.exe returned exit code $LASTEXITCODE (UEFI boot still works; Legacy BIOS boot may require bootsect)."
            } else {
                Write-UsbOk "MBR + NT60 boot sector written."
            }
        } else {
            Write-UsbWarn "bootsect.exe not found; USB will boot on all UEFI systems (Legacy BIOS boot sector skipped)."
        }
    }

    # ---- Verify & Flush Buffers ----
    Write-UsbStep "Verifying Bootable USB Media"

    $checks = @(
        @{ Path = "${bootDriveLetter}:\sources\boot.wim"; Name = "WinPE Setup Image (boot.wim)" }
    )
    if (Test-Path -LiteralPath $srcEfiBoot) {
        $checks += @{ Path = "${bootDriveLetter}:\efi\boot\bootx64.efi"; Name = "UEFI Secure Boot Loader (bootx64.efi)" }
    }
    foreach ($c in $checks) {
        if (-not (Test-Path -LiteralPath $c.Path)) {
            throw "Verification failed: missing $($c.Name) at $($c.Path)"
        }
        Write-UsbOk "Verified: $($c.Name)"
    }

    $installFiles = @(Get-ChildItem -LiteralPath "${dataDriveLetter}:\sources" -Filter "install.*" -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @(".wim", ".esd", ".swm") })
    if ($installFiles.Count -eq 0) {
        throw "Verification failed: no install.wim / install.esd / install.swm found on ${dataDriveLetter}:\sources."
    }
    Write-UsbOk ("Verified install image(s) on {0}:\sources : {1}" -f $dataDriveLetter, (($installFiles | ForEach-Object Name) -join ", "))

    if (Test-Path -LiteralPath (Join-Path $srcRoot "autounattend.xml")) {
        if (Test-Path -LiteralPath "${bootDriveLetter}:\autounattend.xml") {
            Write-UsbOk "Verified: autounattend.xml present on boot volume."
        }
    }

    Write-UsbInfo "Flushing USB write caches..."
    Write-VolumeCache -DriveLetter $bootDriveLetter -ErrorAction SilentlyContinue
    if ($dataDriveLetter -and $dataDriveLetter -ne $bootDriveLetter) {
        Write-VolumeCache -DriveLetter $dataDriveLetter -ErrorAction SilentlyContinue
    }

    Write-UsbStep "Bootable USB Ready!"
    Write-UsbOk "USB Disk        : Disk $DiskNumber ($($targetEntry.FriendlyName))"
    Write-UsbOk "Boot Volume     : ${bootDriveLetter}:\ ($PartitionScheme / FAT32)"
    if ($UseDualPartition) {
        Write-UsbOk "Data Volume     : ${dataDriveLetter}:\ (NTFS)"
    }
    Write-UsbOk "Boot Modes      : UEFI (Secure Boot ON/OFF)$(if ($PartitionScheme -eq 'MBR') { ' + Legacy BIOS' })"
    Write-Output ""
    Write-UsbInfo "You can safely eject the USB drive and boot the target PC from it."
} finally {
    if ($mountedIso) {
        Write-UsbInfo "Dismounting source ISO..."
        Dismount-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue | Out-Null
    }
}
