<#
.SYNOPSIS
    Builds a Windows 10 22H2 (x64, en-US, Pro) bootable ISO with the latest
    Extended Security Updates (ESU) integrated and all consumer Microsoft Store
    apps removed (keeping Microsoft Store and core runtime frameworks).

.DESCRIPTION
    1. Queries UUP dump for the latest Windows 10 22H2 (19045.xxxx) amd64
       Feature Update build (which includes the latest ESU Cumulative Update,
       Servicing Stack Update, and .NET updates directly from Microsoft's
       Windows Update servers) and builds an updated ISOFOLDER via
       uup-converter-wimlib. (Alternatively, accepts an existing -BaseIsoPath.)
    2. Optionally slipstreams any additional .msu or .cab packages placed in
       the ExtraUpdates folder (e.g., ESU Licensing Preparation Package or
       newer Microsoft Update Catalog packages).
    3. Mounts install.wim, removes all provisioned Microsoft Store apps except
       Microsoft Store + core frameworks, and applies offline registry policies
       to stop Windows Consumer Experiences / ContentDeliveryManager from
       re-downloading Store apps after installation.
    4. Exports install.wim to reclaim space (or converts to install.esd with
       -ConvertToEsd) and masters a dual BIOS + UEFI bootable ISO using
       cdimage.exe (bundled with UUP dump) or Windows ADK oscdimg.exe.

.EXAMPLE
    .\Build-Win10Iso.ps1
    Builds the latest Windows 10 22H2 Pro x64 en-US ISO with ESU updates and
    Store apps stripped.

.EXAMPLE
    .\Build-Win10Iso.ps1 -BuildNumber "19045.7940" -ConvertToEsd
    Pins a specific build (e.g., Dec 2026 Patch Tuesday ESU) and compresses
    install.wim to install.esd so the ISO fits on FAT32 USB drives.

.EXAMPLE
    .\Build-Win10Iso.ps1 -BaseIsoPath "D:\ISOs\Win10_22H2.iso"
    Skips UUP dump and customizes an existing local Windows 10 ISO instead.
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string]$WorkDir = "",

    [Parameter()]
    [string]$OutputDir = "",

    [Parameter()]
    [string]$ExtraUpdatesDir = "",

    [Parameter()]
    [string]$DriversDir = "",

    [Parameter()]
    [switch]$IncludeRogXboxAllyWifiFix,

    [Parameter()]
    [string]$OutputTag = "",

    [Parameter()]
    [ValidateSet("professional", "core", "professionaln", "coren")]
    [string]$Edition = "professional",

    [Parameter()]
    [string]$Language = "en-us",

    [Parameter()]
    [ValidateSet("amd64", "x86", "arm64")]
    [string]$Arch = "amd64",

    [Parameter()]
    [string]$BuildNumber = "",

    [Parameter()]
    [string]$BuildUuid = "",

    [Parameter()]
    [string]$BaseIsoPath = "",

    [Parameter()]
    [string]$ExistingIsoFolder = "",

    [Parameter()]
    [string[]]$KeepAppPatterns = @(
        '^Microsoft\.WindowsStore$',
        '^Microsoft\.StorePurchaseApp$',
        '^Microsoft\.DesktopAppInstaller$',
        '^Microsoft\.SecHealthUI$',
        '^Microsoft\.VCLibs\.',
        '^Microsoft\.NET\.Native\.',
        '^Microsoft\.UI\.Xaml\.',
        '^Microsoft\.Services\.Store\.Engagement$'
    ),

    [Parameter()]
    [switch]$IncludeNetFx3,

    [Parameter()]
    [switch]$IncludeTerminalCanary,

    [Parameter()]
    [switch]$IncludePowerShellPreview,

    [Parameter()]
    [switch]$IncludeChrome,

    [Parameter()]
    [switch]$ApplyStasixUltraPerformance,

    [Parameter()]
    [switch]$UltraDebloat,

    [Parameter()]
    [switch]$KeepDefender,

    [Parameter()]
    [switch]$KeepOneDrive,

    [Parameter()]
    [switch]$KeepEdge,

    [Parameter()]
    [switch]$ConvertToEsd,

    [Parameter()]
    [switch]$CreateUsb,

    [Parameter()]
    [int]$UsbDiskNumber = -1,

    [Parameter()]
    [ValidateSet("MBR", "GPT")]
    [string]$UsbPartitionScheme = "MBR",

    [Parameter()]
    [switch]$UsbUseDualPartition,

    [Parameter()]
    [string]$UsbVolumeLabel = "WIN10_22H2",

    [Parameter()]
    [switch]$ForceUsbFormat,

    [Parameter()]
    [switch]$SkipCleanupWorkDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

# Ensure TLS 1.2 works in Windows PowerShell 5.1 for GitHub / UUP dump / Microsoft endpoints
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {}

$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $WorkDir)         { $WorkDir         = Join-Path $scriptRoot "work" }
if (-not $OutputDir)       { $OutputDir       = Join-Path $scriptRoot "output" }
if (-not $ExtraUpdatesDir) { $ExtraUpdatesDir = Join-Path $scriptRoot "ExtraUpdates" }

#region Helper Functions

function Write-Step {
    param([string]$Message)
    [Console]::WriteLine("")
    [Console]::WriteLine("======================================================================")
    [Console]::WriteLine("  $Message")
    [Console]::WriteLine("======================================================================")
}

function Write-Info {
    param([string]$Message)
    [Console]::WriteLine("[INFO] $Message")
}

function Write-Ok {
    param([string]$Message)
    [Console]::WriteLine("[ OK ] $Message")
}

function Write-Warn {
    param([string]$Message)
    [Console]::WriteLine("[WARN] $Message")
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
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
        $exitCode = $LASTEXITCODE
        if ($exitCode -ne 0) {
            throw "$Description failed with exit code $exitCode."
        }
    } finally {
        if ($pushed) {
            Pop-Location
        }
    }
}

function Enable-OfflineRegistryPrivileges {
    if (-not ("OfflineRegPrivilegeHelper" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class OfflineRegPrivilegeHelper {
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct LUID {
        public uint LowPart;
        public int HighPart;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct TOKEN_PRIVILEGES {
        public int PrivilegeCount;
        public LUID Luid;
        public int Attributes;
    }

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr ProcessHandle, uint DesiredAccess, out IntPtr TokenHandle);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool LookupPrivilegeValueW(string lpSystemName, string lpName, out LUID lpLuid);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool AdjustTokenPrivileges(IntPtr TokenHandle, bool DisableAllPrivileges, ref TOKEN_PRIVILEGES NewState, int BufferLength, IntPtr PreviousState, IntPtr ReturnLength);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    public static void EnableAll() {
        IntPtr token;
        if (!OpenProcessToken(GetCurrentProcess(), 0x0020 | 0x0008, out token)) return;
        try {
            string[] privs = new[] { "SeTakeOwnershipPrivilege", "SeRestorePrivilege", "SeBackupPrivilege" };
            foreach (var p in privs) {
                LUID luid;
                if (LookupPrivilegeValueW(null, p, out luid)) {
                    var tp = new TOKEN_PRIVILEGES { PrivilegeCount = 1, Luid = luid, Attributes = 2 };
                    AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
                }
            }
        } finally {
            CloseHandle(token);
        }
    }
}
"@ -Language CSharp -ErrorAction Stop
    }
    [OfflineRegPrivilegeHelper]::EnableAll()
}

function Grant-OfflineRegistryKeyFullControl {
    param([Parameter(Mandatory)][string]$SubKeyPath)
    Enable-OfflineRegistryPrivileges
    $adminSid = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-32-544")
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $ownKey = $baseKey.OpenSubKey($SubKeyPath, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::TakeOwnership)
        if ($ownKey) {
            try {
                $acl = $ownKey.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Owner)
                $acl.SetOwner($adminSid)
                $ownKey.SetAccessControl($acl)
            } finally {
                $ownKey.Dispose()
            }
        }
        $permKey = $baseKey.OpenSubKey($SubKeyPath, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree, [System.Security.AccessControl.RegistryRights]::ReadPermissions -bor [System.Security.AccessControl.RegistryRights]::ChangePermissions)
        if ($permKey) {
            try {
                $acl = $permKey.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Access)
                $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
                    $adminSid,
                    [System.Security.AccessControl.RegistryRights]::FullControl,
                    [System.Security.AccessControl.InheritanceFlags]::ContainerInherit,
                    [System.Security.AccessControl.PropagationFlags]::None,
                    [System.Security.AccessControl.AccessControlType]::Allow
                )
                $acl.SetAccessRule($rule)
                $permKey.SetAccessControl($acl)
            } finally {
                $permKey.Dispose()
            }
        }
    } finally {
        $baseKey.Dispose()
    }
}

function Set-OfflineRegistryValue {
    param(
        [Parameter(Mandatory)][string]$HiveRelativePath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Name,
        [Parameter(Mandatory)][object]$Value,
        [Parameter(Mandatory)][ValidateSet("DWord", "String", "ExpandString", "Binary")][string]$Kind
    )
    $subKey = $HiveRelativePath -replace '^HKLM\\', ''
    $regKind = [Microsoft.Win32.RegistryValueKind]::$Kind
    $writeVal = $Value
    if ($Kind -eq "DWord") {
        # Convert both signed Int32 and unsigned 32-bit values (e.g. 0x80000001) safely to Int32 for .NET Registry API
        if ($Value -is [int]) {
            $writeVal = $Value
        } else {
            $writeVal = [BitConverter]::ToInt32([BitConverter]::GetBytes([int64]$Value), 0)
        }
    }

    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        try {
            $k = $baseKey.CreateSubKey($subKey, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
            try {
                $k.SetValue($Name, $writeVal, $regKind)
                return $true
            } finally {
                if ($k) { $k.Dispose() }
            }
        } catch {
            $ex = $_.Exception
            $isAuthErr = ($ex -is [System.UnauthorizedAccessException]) -or
                         ($ex -is [System.Security.SecurityException]) -or
                         ($ex.InnerException -is [System.UnauthorizedAccessException]) -or
                         ($ex.InnerException -is [System.Security.SecurityException])
            if (-not $isAuthErr) { throw }

            # Take ownership of the key (and its immediate parent if needed) before retrying write
            $parentPath = Split-Path -Path $subKey -Parent
            if ($parentPath) {
                try { Grant-OfflineRegistryKeyFullControl -SubKeyPath $parentPath } catch {}
            }
            try { Grant-OfflineRegistryKeyFullControl -SubKeyPath $subKey } catch {}

            $k2 = $baseKey.OpenSubKey($subKey, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
            if (-not $k2) {
                $k2 = $baseKey.CreateSubKey($subKey, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
            }
            try {
                $k2.SetValue($Name, $writeVal, $regKind)
                return $true
            } finally {
                if ($k2) { $k2.Dispose() }
            }
        }
    } catch {
        Write-Warn "  Registry write skipped for '$HiveRelativePath\$Name': $($_.Exception.Message)"
        return $false
    } finally {
        $baseKey.Dispose()
    }
}

function Remove-OfflineRegistryValue {
    param(
        [Parameter(Mandatory)][string]$HiveRelativePath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Name
    )
    $subKey = $HiveRelativePath -replace '^HKLM\\', ''
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        try {
            $k = $baseKey.OpenSubKey($subKey, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
        } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
            Grant-OfflineRegistryKeyFullControl -SubKeyPath $subKey
            $k = $baseKey.OpenSubKey($subKey, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
        }
        if ($k) {
            try {
                if ($null -ne $k.GetValue($Name, $null)) {
                    $k.DeleteValue($Name, $false)
                    return $true
                }
            } finally {
                $k.Dispose()
            }
        }
        return $false
    } catch {
        return $false
    } finally {
        $baseKey.Dispose()
    }
}

function Set-RegistryDword {
    param(
        [Parameter(Mandatory)][string]$KeyPath,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][int]$Value
    )
    if (-not (Test-Path -LiteralPath $KeyPath)) {
        New-Item -Path $KeyPath -Force | Out-Null
    }
    New-ItemProperty -Path $KeyPath -Name $Name -Value $Value -PropertyType DWord -Force | Out-Null
}

function Dismount-OfflineRegistryHive {
    param([Parameter(Mandatory)][string]$HiveMountKey)
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        Start-Sleep -Milliseconds 500
        $proc = Start-Process -FilePath "reg.exe" -ArgumentList @("unload", $HiveMountKey) -Wait -NoNewWindow -PassThru
        if ($proc.ExitCode -eq 0) {
            return
        }
        Write-Warn "reg unload $HiveMountKey attempt $attempt failed (exit $($proc.ExitCode)); retrying..."
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
    }
    throw "Failed to unload offline registry hive '$HiveMountKey'. Close any tools accessing the registry and run: reg unload $HiveMountKey"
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

function Find-IsoMasteringTool {
    param([string]$UupDir)

    if ($UupDir -and (Test-Path -LiteralPath $UupDir)) {
        $bundled = Get-ChildItem -LiteralPath $UupDir -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -in @("cdimage.exe", "oscdimg.exe") } |
            Select-Object -First 1
        if ($bundled) {
            return $bundled.FullName
        }
    }

    $candidates = @(
        (Join-Path $PSScriptRoot "tools\cdimage.exe"),
        (Join-Path $PSScriptRoot "tools\oscdimg.exe"),
        "C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe",
        "C:\Program Files (x86)\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\x86\Oscdimg\oscdimg.exe"
    )

    foreach ($path in $candidates) {
        if ($path -and (Test-Path -LiteralPath $path)) {
            return $path
        }
    }

    foreach ($cmd in @("oscdimg.exe", "cdimage.exe")) {
        $found = Get-Command $cmd -ErrorAction SilentlyContinue
        if ($found) {
            return $found.Source
        }
    }

    return $null
}

function Test-ShouldKeepApp {
    param(
        [string]$DisplayName,
        [string]$PackageName,
        [string[]]$Patterns
    )
    foreach ($pattern in $Patterns) {
        if (($DisplayName -match $pattern) -or ($PackageName -match $pattern)) {
            return $true
        }
    }
    return $false
}

#endregion

#region Preflight Checks

Write-Step "Preflight Checks"

if (-not (Test-IsAdministrator)) {
    throw "This script must be run from an elevated PowerShell session (Run as Administrator)."
}

# Resolve paths and verify no spaces (required by UUP dump and cdimage/oscdimg -bootdata)
$WorkDir = [System.IO.Path]::GetFullPath($WorkDir)
$OutputDir = [System.IO.Path]::GetFullPath($OutputDir)
$ExtraUpdatesDir = [System.IO.Path]::GetFullPath($ExtraUpdatesDir)

if ($WorkDir -match '\s') {
    throw "WorkDir '$WorkDir' contains spaces. UUP dump and cdimage.exe require a path with no spaces (e.g. C:\Win10Builder\work)."
}

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
New-Item -ItemType Directory -Path $ExtraUpdatesDir -Force | Out-Null

# Check free disk space on the WorkDir drive (DriveInfo avoids Get-PSDrive hanging on mapped network drives)
$workRoot = [System.IO.Path]::GetPathRoot($WorkDir).TrimEnd('\').TrimEnd(':')
try {
    $driveInfo = [System.IO.DriveInfo]::new($workRoot)
    $freeGB = [math]::Round($driveInfo.AvailableFreeSpace / 1GB, 1)
    Write-Info "Free space on ${workRoot}:\ : $freeGB GB"
    if ($freeGB -lt 18) {
        throw "Insufficient disk space on ${workRoot}:\ ($freeGB GB free). At least 18-25 GB of free space is required."
    } elseif ($freeGB -lt 25) {
        Write-Warn "Less than 25 GB free ($freeGB GB). Build may run tight on disk space."
    }
} catch [System.IO.IOException] {
    Write-Warn "Could not determine free space on ${workRoot}:\ : $_"
}

if ($DriversDir) {
    $DriversDir = [System.IO.Path]::GetFullPath($DriversDir)
    if (-not (Test-Path -LiteralPath $DriversDir)) {
        throw "DriversDir not found: $DriversDir"
    }
    Write-Info "Drivers to integrate from: $DriversDir"
}

if ($ApplyStasixUltraPerformance) {
    $stasixModule = Join-Path $PSScriptRoot "StasixUltraPerf.ps1"
    if (-not (Test-Path -LiteralPath $stasixModule)) {
        throw "Required module not found: $stasixModule"
    }
    . $stasixModule
    Write-Info "Stasix Ultra Performance integration: ENABLED"
}

if ($UltraDebloat) {
    $debloatModule = Join-Path $PSScriptRoot "UltraDebloat.ps1"
    if (-not (Test-Path -LiteralPath $debloatModule)) {
        throw "Required module not found: $debloatModule"
    }
    . $debloatModule
    Write-Info ("Ultra Debloat: ENABLED (Defender={0}, OneDrive={1}, Edge={2})" -f `
        $(if ($KeepDefender) { "KEEP" } else { "REMOVE" }), `
        $(if ($KeepOneDrive) { "KEEP" } else { "REMOVE" }), `
        $(if ($KeepEdge)     { "KEEP" } else { "REMOVE" }))
}

$optionalSoftwarePackages = $null
$hasOptionalSoftware = ($IncludeTerminalCanary -or $IncludePowerShellPreview -or $IncludeChrome)
if ($hasOptionalSoftware) {
    $optModule = Join-Path $PSScriptRoot "OptionalSoftware.ps1"
    if (-not (Test-Path -LiteralPath $optModule)) {
        throw "Required module not found: $optModule"
    }
    . $optModule
    $swNames = [System.Collections.Generic.List[string]]::new()
    if ($IncludeTerminalCanary)    { $swNames.Add("Windows Terminal Canary") }
    if ($IncludePowerShellPreview) { $swNames.Add("PowerShell Preview") }
    if ($IncludeChrome)            { $swNames.Add("Google Chrome") }
    Write-Info ("Optional software to integrate: {0}" -f ($swNames -join ", "))
    $softwareCacheDir = Join-Path $PSScriptRoot "SoftwareCache"
    $optionalSoftwarePackages = Get-OptionalSoftwarePackages `
        -CacheDir $softwareCacheDir `
        -Arch $Arch `
        -IncludeTerminalCanary:$IncludeTerminalCanary `
        -IncludePowerShellPreview:$IncludePowerShellPreview `
        -IncludeChrome:$IncludeChrome
}

if ($CreateUsb) {
    $usbScript = Join-Path $PSScriptRoot "Write-BootableUsb.ps1"
    if (-not (Test-Path -LiteralPath $usbScript)) {
        throw "Required USB writer script not found: $usbScript"
    }
    if ($UsbDiskNumber -ge 0) {
        $chkDisk = Get-Disk -Number $UsbDiskNumber -ErrorAction SilentlyContinue
        if (-not $chkDisk -or $chkDisk.BusType -ne 'USB' -or $chkDisk.IsSystem -or $chkDisk.IsBoot) {
            throw "SAFETY BLOCK: -UsbDiskNumber $UsbDiskNumber is not a valid removable USB data disk. Run .\Write-BootableUsb.ps1 -ListDisks to check."
        }
        Write-Info "Bootable USB creation: ENABLED (Target Disk $UsbDiskNumber : $($chkDisk.FriendlyName), $([math]::Round($chkDisk.Size/1GB, 1)) GB)"
    } else {
        Write-Info "Bootable USB creation: ENABLED (will prompt to pick USB disk after ISO completes)"
    }
}

$wifiFixStagingDir = Join-Path $WorkDir "rog-xbox-ally-win10-wifi-fix"
if ($IncludeRogXboxAllyWifiFix) {
    Write-Info "Downloading freshdex/rog-xbox-ally-win10-wifi-fix scripts from GitHub..."
    New-Item -ItemType Directory -Path $wifiFixStagingDir -Force | Out-Null
    $ghBase = "https://raw.githubusercontent.com/freshdex/rog-xbox-ally-win10-wifi-fix/main"
    foreach ($f in @("Apply-MediaTekWin10WifiFix.ps1", "Run-Fix.bat", "Check-Status.bat", "Rollback-Fix.bat", "README.md")) {
        $dest = Join-Path $wifiFixStagingDir $f
        Invoke-WebRequest -Uri "$ghBase/$f" -OutFile $dest -UseBasicParsing -TimeoutSec 30
    }
    Write-Ok "Downloaded ROG Xbox Ally Win10 Wi-Fi fix scripts to $wifiFixStagingDir"
}

$uupDir = Join-Path $WorkDir "uup"
$mountDir = Join-Path $WorkDir "mount"
$isoFolder = ""
$detectedBuild = "22H2"

# Ensure no stale mount exists from a prior aborted run
$staleMounts = @(Get-WindowsImage -Mounted | Where-Object {
    ($_.Path -ieq $mountDir) -or ($_.ImagePath -like "$WorkDir*")
})
foreach ($m in $staleMounts) {
    Write-Warn "Cleaning up stale mounted image at $($m.Path)..."
    Dismount-WindowsImage -Path $m.Path -Discard -ErrorAction SilentlyContinue | Out-Null
}
if ($staleMounts.Count -gt 0) {
    & dism.exe /Cleanup-Wim | Out-Null
}
if (Test-Path -LiteralPath $mountDir) {
    Remove-Item -LiteralPath $mountDir -Recurse -Force -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Path $mountDir -Force | Out-Null

#endregion

#region Phase 1: Acquire Windows 10 22H2 + ESU Media (ISOFOLDER)

if ($ExistingIsoFolder) {
    Write-Step "Phase 1: Using Existing Unpacked ISO Folder"
    $isoFolder = [System.IO.Path]::GetFullPath($ExistingIsoFolder)
    if (-not (Test-Path -LiteralPath (Join-Path $isoFolder "sources\install.wim"))) {
        throw "ExistingIsoFolder does not contain sources\install.wim: $isoFolder"
    }
    Write-Ok "Using existing ISOFOLDER: $isoFolder"
} elseif (-not $BaseIsoPath) {
    Write-Step "Phase 1: Fetching Latest Windows 10 22H2 (ESU) via UUP dump"

    if (-not $BuildUuid) {
        Write-Info "Querying UUP dump API for Windows 10 22H2 (19045) $Arch builds..."
        $apiResp = Invoke-RestMethod -Uri "https://api.uupdump.net/listid.php?search=19045" -TimeoutSec 30

        if (-not $apiResp -or -not $apiResp.response -or -not $apiResp.response.builds) {
            throw "Unexpected response from UUP dump API."
        }

        # UUP dump returns builds as a keyed JSON object, not an array
        $allBuilds = $apiResp.response.builds.PSObject.Properties | ForEach-Object { $_.Value }

        $candidates = $allBuilds | Where-Object {
            $_.arch -eq $Arch -and
            $_.title -like "Feature update to Windows 10, version 22H2*"
        }

        if ($BuildNumber) {
            $candidates = $candidates | Where-Object { $_.build -eq $BuildNumber }
        }

        $selectedBuild = $candidates | Sort-Object -Property created -Descending | Select-Object -First 1

        if (-not $selectedBuild) {
            $msg = "No matching Windows 10 22H2 ($Arch) Feature Update build found on UUP dump"
            if ($BuildNumber) { $msg += " for BuildNumber '$BuildNumber'" }
            throw "$msg."
        }

        $BuildUuid = $selectedBuild.uuid
        $detectedBuild = $selectedBuild.build
        Write-Ok "Selected build: $($selectedBuild.title)"
        Write-Info "Build: $detectedBuild | UUID: $BuildUuid"
    } else {
        $detectedBuild = if ($BuildNumber) { $BuildNumber } else { $BuildUuid.Substring(0, 8) }
        Write-Info "Using explicit BuildUuid: $BuildUuid"
    }

    if (Test-Path -LiteralPath $uupDir) {
        Write-Info "Clearing previous UUP working directory: $uupDir"
        Remove-Item -LiteralPath $uupDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $uupDir -Force | Out-Null

    $uupZip = Join-Path $WorkDir "uup_package_$detectedBuild.zip"
    $getUrl = "https://uupdump.net/get.php?id=$BuildUuid&pack=$Language&edition=$Edition"
    $postBody = @{
        autodl  = 2   # Download and convert to ISO
        updates = 1   # Include latest updates (ESU LCU, SSU, .NET)
        cleanup = 1   # Enable WinSxS cleanup
    }
    if ($IncludeNetFx3) {
        $postBody.netfx = 1
    }

    Write-Info "Downloading UUP dump converter package..."
    Invoke-WebRequest -Uri $getUrl -Method Post -Body $postBody -OutFile $uupZip -UseBasicParsing -TimeoutSec 60

    Write-Info "Extracting UUP dump package to $uupDir..."
    Expand-Archive -LiteralPath $uupZip -DestinationPath $uupDir -Force

    # Configure ConvertConfig.ini for hands-free WIM generation (SkipISO=1 leaves ISOFOLDER intact)
    $configIni = Join-Path $uupDir "ConvertConfig.ini"
    if (-not (Test-Path -LiteralPath $configIni)) {
        throw "ConvertConfig.ini was not found inside the UUP dump package."
    }

    Write-Info "Configuring ConvertConfig.ini (AddUpdates=1, Cleanup=1, SkipISO=1, AutoExit=1, wim2esd=0)..."
    Set-IniValue -FilePath $configIni -Key "AutoStart"  -Value "1"
    Set-IniValue -FilePath $configIni -Key "AddUpdates" -Value "1"
    Set-IniValue -FilePath $configIni -Key "Cleanup"    -Value "1"
    Set-IniValue -FilePath $configIni -Key "ResetBase"  -Value "0"
    Set-IniValue -FilePath $configIni -Key "NetFx3"     -Value $(if ($IncludeNetFx3) { "1" } else { "0" })
    Set-IniValue -FilePath $configIni -Key "wim2esd"    -Value "0"
    Set-IniValue -FilePath $configIni -Key "SkipISO"    -Value "1"
    Set-IniValue -FilePath $configIni -Key "AutoExit"   -Value "1"

    Write-Info "Running uup_download_windows.cmd (downloads ~3.5-5 GB from Microsoft and integrates ESU updates)..."
    Write-Info "This typically takes 15-45 minutes depending on internet speed and disk I/O."
    # Clear PSModulePath so child Windows PowerShell 5.1 (invoked by uup_download_windows.cmd)
    # initializes its native 5.1 module path instead of inheriting PowerShell 7's module path.
    $savedPsModulePath = $env:PSModulePath
    try {
        Remove-Item Env:PSModulePath -ErrorAction SilentlyContinue
        Invoke-NativeChecked -FilePath "cmd.exe" `
            -ArgumentList @("/c", "uup_download_windows.cmd < NUL") `
            -WorkingDirectory $uupDir `
            -Description "UUP dump download and conversion"
    } finally {
        if ($null -ne $savedPsModulePath) {
            $env:PSModulePath = $savedPsModulePath
        }
    }

    # convert-UUP.cmd renames ISOFOLDER to the build label (e.g. 19045.xxxx..._X64FRE_EN-US) when SkipISO=1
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
    Write-Step "Phase 1: Extracting Existing Base ISO"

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

    # Clear read-only flags copied from ISO media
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
        $proNameMap = @{
            "professional"  = "Windows 10 Pro"
            "core"          = "Windows 10 Home"
            "professionaln" = "Windows 10 Pro N"
            "coren"         = "Windows 10 Home N"
        }
        $targetName = $proNameMap[$Edition]
        $match = $esdImages | Where-Object { $_.ImageName -eq $targetName } | Select-Object -First 1
        if (-not $match) {
            Write-Warn "Edition '$targetName' not found by exact name in install.esd; exporting all indexes."
            foreach ($img in $esdImages) {
                Export-WindowsImage -SourceImagePath $esdPathCheck -SourceIndex $img.ImageIndex `
                    -DestinationImagePath $wimPathCheck -CompressionType Max | Out-Null
            }
        } else {
            Export-WindowsImage -SourceImagePath $esdPathCheck -SourceIndex $match.ImageIndex `
                -DestinationImagePath $wimPathCheck -CompressionType Max | Out-Null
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

#region Phase 2: Service install.wim (Extra ESU Packages, Strip Store Apps, Registry Policies)

Write-Step "Phase 2: Customizing install.wim (Extra Updates, Store App Removal & Policies)"

$extraPackages = @(Get-ChildItem -LiteralPath $ExtraUpdatesDir -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -in @(".cab", ".msu") } |
    Sort-Object Name)

if ($extraPackages.Count -gt 0) {
    Write-Info "Found $($extraPackages.Count) extra update package(s) in ${ExtraUpdatesDir}:"
    $extraPackages | ForEach-Object { Write-Info "  - $($_.Name)" }
} else {
    Write-Info "No extra .cab/.msu files in $ExtraUpdatesDir (using updates integrated by UUP dump)."
}

$wimImages = @(Get-WindowsImage -ImagePath $installWim)
Write-Info "install.wim contains $($wimImages.Count) image index(es)."

$hiveSystem   = "HKLM\Win10Offline_SYSTEM"
$hiveSoftware = "HKLM\Win10Offline_SOFTWARE"
$hiveDefault  = "HKLM\Win10Offline_DEFAULT"
$hasStagedWifiFix = [bool]$IncludeRogXboxAllyWifiFix
$optNeedsSpecialize = $false
$optNeedsFirstLogon = $false

foreach ($img in $wimImages) {
    Write-Host ""
    Write-Info "Mounting index $($img.ImageIndex): $($img.ImageName)..."
    Mount-WindowsImage -ImagePath $installWim -Index $img.ImageIndex -Path $mountDir | Out-Null

    $commitChanges  = $false
    $systemLoaded   = $false
    $softwareLoaded = $false
    $defaultLoaded  = $false

    try {
        # 2A. Slipstream any additional .cab / .msu updates from ExtraUpdatesDir
        foreach ($pkg in $extraPackages) {
            Write-Info "Integrating package: $($pkg.Name)..."
            Add-WindowsPackage -Path $mountDir -PackagePath $pkg.FullName | Out-Null
            Write-Ok "Integrated: $($pkg.Name)"
        }

        # 2A-2. Inject offline drivers (e.g., MediaTek MT7922 WLAN / BT / ACX)
        if ($DriversDir) {
            $infFiles = @(Get-ChildItem -LiteralPath $DriversDir -Filter "*.inf" -Recurse -File | Sort-Object FullName)
            if ($infFiles.Count -eq 0) {
                Write-Warn "No .inf driver files found under $DriversDir."
            } else {
                Write-Info "Injecting $($infFiles.Count) driver INF(s) into install.wim..."
                $injectedDrivers = 0
                foreach ($inf in $infFiles) {
                    try {
                        Write-Info "  Adding driver: $($inf.FullName)"
                        Add-WindowsDriver -Path $mountDir -Driver $inf.FullName | Out-Null
                        Write-Ok "  Injected driver: $($inf.Name)"
                        $injectedDrivers++
                    } catch {
                        # Fail hard if the primary MediaTek WLAN driver fails; warn on optional auxiliary INFs (e.g. Win11-only ACX)
                        if ($inf.Name -match 'mtkwl|wlan|wifi') {
                            throw "Critical Wi-Fi driver '$($inf.FullName)' failed to integrate: $_"
                        }
                        Write-Warn "  Skipped auxiliary driver '$($inf.Name)' (not applicable to this OS image): $($_.Exception.Message)"
                    }
                }
                Write-Ok "Driver integration complete ($injectedDrivers/$($infFiles.Count) INF(s) added)."
            }
        }

        # 2A-3. Stage ROG Xbox Ally Win10 Wi-Fi Fix scripts into image
        if ($IncludeRogXboxAllyWifiFix) {
            Write-Info "Staging ROG Xbox Ally Win10 Wi-Fi fix scripts into install.wim..."
            $setupFixDir = Join-Path $mountDir "Windows\Setup\Scripts\ROGXboxAlly-WiFi-Fix"
            $toolsFixDir = Join-Path $mountDir "ProgramData\ROGXboxAlly-Win10-WiFi-Fix\tools"
            New-Item -ItemType Directory -Path $setupFixDir -Force | Out-Null
            New-Item -ItemType Directory -Path $toolsFixDir -Force | Out-Null

            Copy-Item -Path (Join-Path $wifiFixStagingDir "*") -Destination $setupFixDir -Force
            Copy-Item -Path (Join-Path $wifiFixStagingDir "*") -Destination $toolsFixDir -Force

            # Wrapper executed during specialize (with -NoRestart) and FirstLogonCommands (without -NoRestart)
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
            Write-Ok "Staged ROG Xbox Ally Wi-Fi fix scripts in image (log: C:\Windows\Temp\ROGXboxAlly-WiFi-Fix.log)."
        }

        # 2B. Remove provisioned Microsoft Store apps (keeping Store + core frameworks)
        $effectiveKeepPatterns = @($KeepAppPatterns)
        if ($UltraDebloat -and (-not $KeepDefender)) {
            $effectiveKeepPatterns = @($effectiveKeepPatterns | Where-Object { $_ -ne '^Microsoft\.SecHealthUI$' })
        }

        Write-Info "Querying provisioned Microsoft Store apps..."
        $provisionedApps = @(Get-AppxProvisionedPackage -Path $mountDir)
        $removedCount = 0
        $keptApps = [System.Collections.Generic.List[string]]::new()

        foreach ($app in $provisionedApps) {
            if (Test-ShouldKeepApp -DisplayName $app.DisplayName -PackageName $app.PackageName -Patterns $effectiveKeepPatterns) {
                $keptApps.Add($app.DisplayName)
                Write-Info "  [KEEP]   $($app.DisplayName)"
            } else {
                Write-Info "  [REMOVE] $($app.DisplayName) ($($app.PackageName))"
                Remove-AppxProvisionedPackage -Path $mountDir -PackageName $app.PackageName | Out-Null
                $removedCount++
            }
        }
        Write-Ok "Removed $removedCount provisioned Store app(s); kept $($keptApps.Count) essential package(s)."

        # 2B-2. Ultra Debloat offline capabilities, optional features, OneDrive/Defender/Edge file removal
        if ($UltraDebloat) {
            Invoke-OfflineUltraDebloatPackages `
                -MountDir $mountDir `
                -RemoveDefender:(-not $KeepDefender) `
                -RemoveOneDrive:(-not $KeepOneDrive) `
                -RemoveEdge:(-not $KeepEdge)
        }

        # 2B-3. Optional software offline integration (Terminal Canary, PowerShell Preview, Chrome)
        if ($optionalSoftwarePackages) {
            $optRes = Install-OfflineOptionalSoftware -MountDir $mountDir -Packages $optionalSoftwarePackages
            if ($optRes.NeedsSpecialize) { $optNeedsSpecialize = $true }
            if ($optRes.NeedsFirstLogon) { $optNeedsFirstLogon = $true }
        }

        # 2C. Apply offline registry policies (CloudContent, Stasix Ultra Performance, Ultra Debloat)
        Write-Info "Loading offline registry hives (SYSTEM, SOFTWARE, Default NTUSER.DAT)..."

        $offlineSystemFile   = Join-Path $mountDir "Windows\System32\config\SYSTEM"
        $offlineSoftwareFile = Join-Path $mountDir "Windows\System32\config\SOFTWARE"
        $offlineDefaultFile  = Join-Path $mountDir "Users\Default\NTUSER.DAT"

        Invoke-NativeChecked -FilePath "reg.exe" -ArgumentList @("load", $hiveSystem, $offlineSystemFile) -Description "Load offline SYSTEM hive"
        $systemLoaded = $true

        Invoke-NativeChecked -FilePath "reg.exe" -ArgumentList @("load", $hiveSoftware, $offlineSoftwareFile) -Description "Load offline SOFTWARE hive"
        $softwareLoaded = $true

        Invoke-NativeChecked -FilePath "reg.exe" -ArgumentList @("load", $hiveDefault, $offlineDefaultFile) -Description "Load offline Default NTUSER.DAT hive"
        $defaultLoaded = $true

        Write-Info "Applying offline registry policies (CloudContent & ContentDeliveryManager)..."

        # Machine-wide CloudContent policies (stops consumer apps like Candy Crush, Spotify, etc.)
        $cloudContentPolicy = "Registry::$hiveSoftware\Policies\Microsoft\Windows\CloudContent"
        Set-RegistryDword -KeyPath $cloudContentPolicy -Name "DisableWindowsConsumerFeatures" -Value 1
        Set-RegistryDword -KeyPath $cloudContentPolicy -Name "DisableSoftLanding"             -Value 1
        Set-RegistryDword -KeyPath $cloudContentPolicy -Name "DisableThirdPartySuggestions"   -Value 1

        # Machine-wide ContentDeliveryManager defaults
        $cdmSoftware = "Registry::$hiveSoftware\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
        $cdmZeroValues = @(
            "ContentDeliveryAllowed",
            "FeatureManagementEnabled",
            "OemPreInstalledAppsEnabled",
            "PreInstalledAppsEnabled",
            "PreInstalledAppsEverEnabled",
            "RotatingLockScreenEnabled",
            "RotatingLockScreenOverlayEnabled",
            "SilentInstalledAppsEnabled",
            "SoftLandingEnabled",
            "SubscribedContentEnabled",
            "SystemPaneSuggestionsEnabled",
            "SubscribedContent-310093Enabled",
            "SubscribedContent-338387Enabled",
            "SubscribedContent-338388Enabled",
            "SubscribedContent-338389Enabled",
            "SubscribedContent-338393Enabled",
            "SubscribedContent-353694Enabled",
            "SubscribedContent-353696Enabled"
        )
        foreach ($valName in $cdmZeroValues) {
            Set-RegistryDword -KeyPath $cdmSoftware -Name $valName -Value 0
        }

        # Default User profile (inherited by every new user created during/after OOBE)
        $cdmDefaultUser = "Registry::$hiveDefault\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
        foreach ($valName in $cdmZeroValues) {
            Set-RegistryDword -KeyPath $cdmDefaultUser -Name $valName -Value 0
        }

        Write-Ok "Base CloudContent & ContentDeliveryManager policies applied."

        # 2C-2. Stasix Ultra Performance offline registry & service tuning
        if ($ApplyStasixUltraPerformance) {
            Invoke-OfflineStasixUltraPerformance `
                -MountDir $mountDir `
                -HiveSystem $hiveSystem `
                -HiveSoftware $hiveSoftware `
                -HiveDefault $hiveDefault `
                -DisableDefender:(-not $KeepDefender)
        }

        # 2C-3. Ultra Debloat offline registry policies (applied after Stasix so Defender/Edge removals finalize)
        if ($UltraDebloat) {
            Invoke-OfflineUltraDebloatRegistry `
                -HiveSystem $hiveSystem `
                -HiveSoftware $hiveSoftware `
                -HiveDefault $hiveDefault `
                -RemoveDefender:(-not $KeepDefender) `
                -RemoveOneDrive:(-not $KeepOneDrive) `
                -RemoveEdge:(-not $KeepEdge)
        }

        # 2C-3b. Add PowerShell Preview to offline system PATH & App Paths
        if ($IncludePowerShellPreview) {
            Add-OfflinePowerShellPreviewPath -HiveSystem $hiveSystem -HiveSoftware $hiveSoftware
        }

        # Unload hives before staging scripts / DISM cleanup / dismount
        Dismount-OfflineRegistryHive -HiveMountKey $hiveDefault
        $defaultLoaded = $false
        Dismount-OfflineRegistryHive -HiveMountKey $hiveSoftware
        $softwareLoaded = $false
        Dismount-OfflineRegistryHive -HiveMountKey $hiveSystem
        $systemLoaded = $false

        # 2C-4. Stage online setup scripts (executed via autounattend.xml in specialize & FirstLogonCommands)
        if ($UltraDebloat) {
            Install-UltraDebloatOnlineScripts `
                -MountDir $mountDir `
                -RemoveDefender:(-not $KeepDefender) `
                -RemoveOneDrive:(-not $KeepOneDrive) `
                -RemoveEdge:(-not $KeepEdge)
        }
        if ($ApplyStasixUltraPerformance) {
            Install-StasixUltraPerfOnlineScripts -MountDir $mountDir
        }

        if (-not $hasStagedWifiFix -and (Test-Path -LiteralPath (Join-Path $mountDir "Windows\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Run-OnSetup.cmd"))) {
            $hasStagedWifiFix = $true
            Write-Info "Detected existing ROG Xbox Ally Wi-Fi fix scripts in base image; preserving autounattend.xml entries."
        }

        # 2D. Run component cleanup if extra updates were added
        if ($extraPackages.Count -gt 0) {
            Write-Info "Running DISM StartComponentCleanup..."
            Invoke-NativeChecked -FilePath "dism.exe" `
                -ArgumentList @("/Image:$mountDir", "/Cleanup-Image", "/StartComponentCleanup") `
                -Description "DISM StartComponentCleanup"
        }

        $commitChanges = $true
    } catch {
        Write-Warn "Phase 2 customization failed: $($_.Exception.Message)"
        if ($_.InvocationInfo -and $_.InvocationInfo.PositionMessage) {
            Write-Warn $_.InvocationInfo.PositionMessage.Trim()
        }
        throw
    } finally {
        if ($defaultLoaded) {
            try { Dismount-OfflineRegistryHive -HiveMountKey $hiveDefault } catch { Write-Warn $_ }
        }
        if ($softwareLoaded) {
            try { Dismount-OfflineRegistryHive -HiveMountKey $hiveSoftware } catch { Write-Warn $_ }
        }
        if ($systemLoaded) {
            try { Dismount-OfflineRegistryHive -HiveMountKey $hiveSystem } catch { Write-Warn $_ }
        }

        if ($commitChanges) {
            Write-Info "Saving and dismounting index $($img.ImageIndex)..."
            Dismount-WindowsImage -Path $mountDir -Save | Out-Null
            Write-Ok "Committed changes to index $($img.ImageIndex)."

            # Read final committed OS version for output filename
            try {
                $imgDetails = Get-WindowsImage -ImagePath $installWim -Index $img.ImageIndex
                if ($imgDetails.Version) {
                    $detectedBuild = $imgDetails.Version
                }
            } catch {
                # Non-fatal; keep previously detected build string
            }
        } else {
            Write-Warn "Error encountered; discarding mount at $mountDir..."
            Dismount-WindowsImage -Path $mountDir -Discard | Out-Null
        }
    }
}

#endregion

#region Phase 3: Re-export install.wim to Reclaim Space (or Convert to ESD)

Write-Step "Phase 3: Optimizing Image Storage"

$sourcesDir = Join-Path $isoFolder "sources"
if ($ConvertToEsd) {
    $targetImage = Join-Path $sourcesDir "install.esd"
    $compression = "Recovery"
    Write-Info "Exporting and compressing to install.esd (Recovery compression — this takes several minutes)..."
} else {
    $targetImage = Join-Path $sourcesDir "install.optimized.wim"
    $compression = "Max"
    Write-Info "Re-exporting install.wim with Max compression to reclaim deleted Store app space..."
}

if (Test-Path -LiteralPath $targetImage) {
    Remove-Item -LiteralPath $targetImage -Force
}

$beforeMB = [math]::Round((Get-Item -LiteralPath $installWim).Length / 1MB, 1)
foreach ($img in $wimImages) {
    Export-WindowsImage -SourceImagePath $installWim -SourceIndex $img.ImageIndex `
        -DestinationImagePath $targetImage -CompressionType $compression | Out-Null
}

Remove-Item -LiteralPath $installWim -Force
if (-not $ConvertToEsd) {
    Rename-Item -LiteralPath $targetImage -NewName "install.wim"
    $finalImagePath = $installWim
} else {
    $finalImagePath = $targetImage
}

$afterMB = [math]::Round((Get-Item -LiteralPath $finalImagePath).Length / 1MB, 1)
Write-Ok "Image optimized: $beforeMB MB -> $afterMB MB ($(Split-Path $finalImagePath -Leaf))"

#endregion

#region Phase 4: Build Final Bootable BIOS + UEFI ISO

Write-Step "Phase 4: Building Bootable BIOS + UEFI ISO"

$specializeCmds = [System.Collections.Generic.List[hashtable]]::new()
$firstLogonCmds = [System.Collections.Generic.List[hashtable]]::new()

if ($UltraDebloat) {
    $specializeCmds.Add(@{
        Description = "Apply Ultra Debloat scheduled task cleanup (specialize)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\UltraDebloat\Run-OnSetup.cmd" specialize'
    })
    $firstLogonCmds.Add(@{
        Description = "Apply Ultra Debloat user sweep (first logon)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\UltraDebloat\Run-OnSetup.cmd" firstlogon'
    })
}

if ($ApplyStasixUltraPerformance) {
    $specializeCmds.Add(@{
        Description = "Apply Stasix Ultra Performance power, NTFS, BCD, and firewall tweaks (specialize)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\Stasix-UltraPerf\Run-OnSetup.cmd" specialize'
    })
    $firstLogonCmds.Add(@{
        Description = "Apply Stasix Ultra Performance user, NVIDIA DRS, and BIOS tweaks (first logon)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\Stasix-UltraPerf\Run-OnSetup.cmd" firstlogon'
    })
}

# Run ROG Xbox Ally Wi-Fi fix AFTER Stasix Ultra Performance so -ApplyToAllPowerPlans covers Stasix's Ultimate Performance scheme too
if ($hasStagedWifiFix) {
    $specializeCmds.Add(@{
        Description = "Apply ROG Xbox Ally Win10 MediaTek Wi-Fi Fix (specialize)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Run-OnSetup.cmd" specialize'
    })
    $firstLogonCmds.Add(@{
        Description = "Verify and Apply ROG Xbox Ally Win10 MediaTek Wi-Fi Fix (first logon)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\ROGXboxAlly-WiFi-Fix\Run-OnSetup.cmd" firstlogon'
    })
}

if ($optNeedsSpecialize) {
    $specializeCmds.Add(@{
        Description = "Install optional software (specialize)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\OptionalSoftware\Run-OnSetup.cmd" specialize'
    })
}
if ($optNeedsFirstLogon) {
    $firstLogonCmds.Add(@{
        Description = "Install optional software (first logon)"
        Command     = 'cmd.exe /c "%SystemRoot%\Setup\Scripts\OptionalSoftware\Run-OnSetup.cmd" firstlogon'
    })
}

if ($specializeCmds.Count -gt 0 -or $firstLogonCmds.Count -gt 0) {
    # Minimal autounattend.xml that preserves normal Windows Setup & OOBE while guaranteeing
    # staged scripts execute even on OEM ACPI MSDM-licensed devices (where SetupComplete.cmd is skipped).
    $unattendBody = [System.Text.StringBuilder]::new()
    [void]$unattendBody.AppendLine('<?xml version="1.0" encoding="utf-8"?>')
    [void]$unattendBody.AppendLine('<unattend xmlns="urn:schemas-microsoft-com:unattend">')

    if ($specializeCmds.Count -gt 0) {
        [void]$unattendBody.AppendLine('    <settings pass="specialize">')
        [void]$unattendBody.AppendLine("        <component name=`"Microsoft-Windows-Deployment`" processorArchitecture=`"$Arch`" publicKeyToken=`"31bf3856ad364e35`" language=`"neutral`" versionScope=`"nonSxS`" xmlns:wcm=`"http://schemas.microsoft.com/WMIConfig/2002/State`" xmlns:xsi=`"http://www.w3.org/2001/XMLSchema-instance`">")
        [void]$unattendBody.AppendLine('            <RunSynchronous>')
        $order = 1
        foreach ($item in $specializeCmds) {
            $desc = [System.Security.SecurityElement]::Escape($item.Description)
            $cmd  = [System.Security.SecurityElement]::Escape($item.Command)
            [void]$unattendBody.AppendLine('                <RunSynchronousCommand wcm:action="add">')
            [void]$unattendBody.AppendLine("                    <Order>$order</Order>")
            [void]$unattendBody.AppendLine("                    <Description>$desc</Description>")
            [void]$unattendBody.AppendLine("                    <Path>$cmd</Path>")
            [void]$unattendBody.AppendLine('                </RunSynchronousCommand>')
            $order++
        }
        [void]$unattendBody.AppendLine('            </RunSynchronous>')
        [void]$unattendBody.AppendLine('        </component>')
        [void]$unattendBody.AppendLine('    </settings>')
    }

    if ($firstLogonCmds.Count -gt 0) {
        [void]$unattendBody.AppendLine('    <settings pass="oobeSystem">')
        [void]$unattendBody.AppendLine("        <component name=`"Microsoft-Windows-Shell-Setup`" processorArchitecture=`"$Arch`" publicKeyToken=`"31bf3856ad364e35`" language=`"neutral`" versionScope=`"nonSxS`" xmlns:wcm=`"http://schemas.microsoft.com/WMIConfig/2002/State`" xmlns:xsi=`"http://www.w3.org/2001/XMLSchema-instance`">")
        [void]$unattendBody.AppendLine('            <FirstLogonCommands>')
        $order = 1
        foreach ($item in $firstLogonCmds) {
            $desc = [System.Security.SecurityElement]::Escape($item.Description)
            $cmd  = [System.Security.SecurityElement]::Escape($item.Command)
            [void]$unattendBody.AppendLine('                <SynchronousCommand wcm:action="add">')
            [void]$unattendBody.AppendLine("                    <Order>$order</Order>")
            [void]$unattendBody.AppendLine("                    <Description>$desc</Description>")
            [void]$unattendBody.AppendLine("                    <CommandLine>$cmd</CommandLine>")
            [void]$unattendBody.AppendLine('                </SynchronousCommand>')
            $order++
        }
        [void]$unattendBody.AppendLine('            </FirstLogonCommands>')
        [void]$unattendBody.AppendLine('        </component>')
        [void]$unattendBody.AppendLine('    </settings>')
    }

    [void]$unattendBody.AppendLine('</unattend>')
    $autounattendPath = Join-Path $isoFolder "autounattend.xml"
    Set-Content -LiteralPath $autounattendPath -Value $unattendBody.ToString() -Encoding UTF8
    Write-Ok "Added minimal autounattend.xml to ISO root ($($specializeCmds.Count) specialize + $($firstLogonCmds.Count) FirstLogon commands)."
}

$isoTool = Find-IsoMasteringTool -UupDir $uupDir
if (-not $isoTool) {
    throw @"
Could not locate cdimage.exe or oscdimg.exe.
When using -BaseIsoPath without UUP dump, install the Windows ADK (Deployment Tools)
so oscdimg.exe is available, or place cdimage.exe in your PATH.
"@
}
Write-Info "Using ISO mastering tool: $isoTool"

$etfsboot = Join-Path $isoFolder "boot\etfsboot.com"
$efisys   = Join-Path $isoFolder "efi\microsoft\boot\efisys.bin"

if (-not (Test-Path -LiteralPath $etfsboot)) { throw "Missing BIOS boot sector: $etfsboot" }
if (-not (Test-Path -LiteralPath $efisys))   { throw "Missing UEFI boot image: $efisys" }

$safeBuild = ($detectedBuild -replace '[^0-9A-Za-z._-]', '')
$editionTag = switch ($Edition) {
    "professional"  { "Pro" }
    "core"          { "Home" }
    "professionaln" { "ProN" }
    "coren"         { "HomeN" }
    default         { $Edition }
}
$baseProfileTag = if ($UltraDebloat) { "UltraDebloat" } else { "NoStoreApps" }
if ($OutputTag) {
    $extraTag = $OutputTag
} else {
    $tagParts = [System.Collections.Generic.List[string]]::new()
    if ($ApplyStasixUltraPerformance) { $tagParts.Add("StasixUltraPerf") }
    if ($IncludeRogXboxAllyWifiFix)   { $tagParts.Add("ROGAllyWiFi") }
    $extraTag = if ($tagParts.Count -gt 0) { "_" + ($tagParts -join "_") } else { "" }
}
$isoFileName = "Win10_22H2_${safeBuild}_${editionTag}_${Arch}_${Language}_${baseProfileTag}${extraTag}.iso"
$outputIso   = Join-Path $OutputDir $isoFileName

if (Test-Path -LiteralPath $outputIso) {
    Remove-Item -LiteralPath $outputIso -Force
}

$volumeLabel = "WIN10_22H2_ESU"
$bootDataArg = "-bootdata:2#p0,e,b$etfsboot#pEF,e,b$efisys"

Invoke-NativeChecked -FilePath $isoTool `
    -ArgumentList @($bootDataArg, "-o", "-m", "-u2", "-udfver102", "-l$volumeLabel", $isoFolder, $outputIso) `
    -Description "ISO mastering"

$isoItem = Get-Item -LiteralPath $outputIso
$isoSizeGB = [math]::Round($isoItem.Length / 1GB, 2)
$isoHash = (Get-FileHash -LiteralPath $outputIso -Algorithm SHA256).Hash

if (-not $SkipCleanupWorkDir) {
    Write-Info "Cleaning up working directory: $WorkDir"
    Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Write-Info "Keeping working directory (-SkipCleanupWorkDir specified): $WorkDir"
}

Write-Step "Build Complete"
Write-Ok "Output ISO : $outputIso"
Write-Ok "Size       : $isoSizeGB GB"
Write-Ok "SHA-256    : $isoHash"

if ($CreateUsb) {
    Write-Step "Phase 5: Creating Bootable USB Stick"
    $usbScript = Join-Path $PSScriptRoot "Write-BootableUsb.ps1"
    $usbParams = @{
        IsoPath          = $outputIso
        DiskNumber       = $UsbDiskNumber
        PartitionScheme  = $UsbPartitionScheme
        VolumeLabel      = $UsbVolumeLabel
        UseDualPartition = [bool]$UsbUseDualPartition
        Force            = [bool]$ForceUsbFormat
    }
    & $usbScript @usbParams
}

Write-Host ""
Write-Info "Note: The latest ESU updates are integrated offline into this ISO."
Write-Info "To continue receiving future monthly ESU updates via Windows Update after"
Write-Info "installation, the installed PC must be enrolled in Windows 10 ESU with a valid license."

#endregion
