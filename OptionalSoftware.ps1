<#
.SYNOPSIS
    Downloads and integrates optional software into a Windows 10 22H2 ISO:
      - Windows Terminal Canary (latest .msixbundle + UI.Xaml 2.8 + VCLibs Desktop)
      - PowerShell Preview (latest GitHub prerelease win-<arch>.zip -> offline Program Files\PowerShell\7-preview + PATH + Start Menu)
      - Google Chrome (latest Standalone Enterprise MSI -> silent specialize install + auto-cleanup)

.DESCRIPTION
    Dot-sourced by Build-Win10Iso.ps1 when any of -IncludeTerminalCanary,
    -IncludePowerShellPreview, or -IncludeChrome is specified.
#>

Set-StrictMode -Version Latest

function Invoke-FastDownload {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$OutFile,
        [Parameter()][string]$Label = ""
    )
    $parent = Split-Path -Path $OutFile -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tmpFile = "$OutFile.part"
    if (Test-Path -LiteralPath $tmpFile) { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }

    if ($Label) { Write-Info "Downloading $Label..." }

    $downloaded = $false
    $curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($curl) {
        $global:LASTEXITCODE = 0
        & $curl.Source -fsSL --http1.1 --retry 4 --retry-delay 3 -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" -o $tmpFile $Uri
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmpFile) -and (Get-Item -LiteralPath $tmpFile).Length -ge 1024) {
            $downloaded = $true
        } else {
            Write-Warn "curl.exe failed (exit $LASTEXITCODE) for $Uri; falling back to Invoke-WebRequest..."
            Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not $downloaded) {
        $prevProg = $ProgressPreference
        try {
            $ProgressPreference = "SilentlyContinue"
            $lastErr = $null
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    Invoke-WebRequest -Uri $Uri -OutFile $tmpFile -Headers @{ "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64)" } -UseBasicParsing -MaximumRedirection 5 -TimeoutSec 300
                    if ((Test-Path -LiteralPath $tmpFile) -and (Get-Item -LiteralPath $tmpFile).Length -ge 1024) {
                        $downloaded = $true
                        break
                    }
                } catch {
                    $lastErr = $_
                    Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
                    if ($attempt -lt 3) {
                        Write-Warn "Download attempt $attempt/3 failed ($($_.Exception.Message)); retrying in 3s..."
                        Start-Sleep -Seconds 3
                    }
                }
            }
            if (-not $downloaded) {
                throw "Failed to download '$Uri' after retries: $lastErr"
            }
        } finally {
            $ProgressPreference = $prevProg
        }
    }

    if (-not (Test-Path -LiteralPath $tmpFile) -or (Get-Item -LiteralPath $tmpFile).Length -lt 1024) {
        Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
        throw "Downloaded file '$OutFile' is missing or unexpectedly small."
    }
    Move-Item -LiteralPath $tmpFile -Destination $OutFile -Force
}

function Get-OptionalSoftwarePackages {
    param(
        [Parameter(Mandatory)][string]$CacheDir,
        [Parameter(Mandatory)][string]$Arch,
        [Parameter()][bool]$IncludeTerminalCanary = $false,
        [Parameter()][bool]$IncludePowerShellPreview = $false,
        [Parameter()][bool]$IncludeChrome = $false
    )

    New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null

    $pkgArch = switch ($Arch.ToLowerInvariant()) {
        "amd64" { "x64" }
        "x86"   { "x86" }
        "arm64" { "arm64" }
        default { "x64" }
    }

    $manifest = @{
        TerminalCanary    = $null
        PowerShellPreview = $null
        Chrome            = $null
    }

    # ---- 1. Windows Terminal Canary ----
    if ($IncludeTerminalCanary) {
        Write-Info "Resolving latest Windows Terminal Canary from aka.ms/terminal-canary-installer..."
        $tcDir = Join-Path $CacheDir "TerminalCanary"
        New-Item -ItemType Directory -Path $tcDir -Force | Out-Null

        $resp = Invoke-WebRequest -Uri "https://aka.ms/terminal-canary-installer" -UseBasicParsing -MaximumRedirection 5 -TimeoutSec 30
        $xmlText = if ($resp.Content -is [byte[]]) {
            [System.Text.Encoding]::UTF8.GetString($resp.Content)
        } else {
            [string]$resp.Content
        }
        $xmlText = $xmlText.TrimStart([char]0xFEFF)
        [xml]$appInst = $xmlText

        $bundleUri = $appInst.AppInstaller.MainBundle.Uri
        $bundleVer = $appInst.AppInstaller.MainBundle.Version
        if (-not $bundleUri) {
            throw "Could not parse MainBundle Uri from Windows Terminal Canary .appinstaller XML."
        }
        $bundleFile = Join-Path $tcDir ([System.IO.Path]::GetFileName(($bundleUri -split '\?')[0]))
        if (-not (Test-Path -LiteralPath $bundleFile)) {
            Invoke-FastDownload -Uri $bundleUri -OutFile $bundleFile -Label "Windows Terminal Canary $bundleVer"
        } else {
            Write-Ok "Using cached Windows Terminal Canary: $(Split-Path $bundleFile -Leaf)"
        }

        $depFiles = [System.Collections.Generic.List[string]]::new()

        # Matching architecture dependencies from .appinstaller (e.g. Microsoft.UI.Xaml.2.8)
        foreach ($dep in @($appInst.AppInstaller.Dependencies.Package)) {
            if ($dep.ProcessorArchitecture -and ($dep.ProcessorArchitecture -ieq $pkgArch) -and $dep.Uri) {
                $depName = [System.IO.Path]::GetFileName(($dep.Uri -split '\?')[0])
                $depPath = Join-Path $tcDir $depName
                if (-not (Test-Path -LiteralPath $depPath)) {
                    Invoke-FastDownload -Uri $dep.Uri -OutFile $depPath -Label "Terminal Canary dependency ($depName)"
                }
                $depFiles.Add($depPath)
            }
        }

        # Microsoft.VCLibs.140.00.UWPDesktop (required on Windows 10 for Terminal)
        $vcUrl  = "https://aka.ms/Microsoft.VCLibs.$pkgArch.14.00.Desktop.appx"
        $vcPath = Join-Path $tcDir "Microsoft.VCLibs.$pkgArch.14.00.Desktop.appx"
        if (-not (Test-Path -LiteralPath $vcPath)) {
            Invoke-FastDownload -Uri $vcUrl -OutFile $vcPath -Label "VCLibs Desktop ($pkgArch)"
        }
        $depFiles.Add($vcPath)

        $manifest.TerminalCanary = [pscustomobject]@{
            Version      = $bundleVer
            BundlePath   = $bundleFile
            Dependencies = $depFiles.ToArray()
        }
        Write-Ok "Windows Terminal Canary ready: $(Split-Path $bundleFile -Leaf) (+ $($depFiles.Count) dependency package(s))"
    }

    # ---- 2. PowerShell Preview ----
    if ($IncludePowerShellPreview) {
        Write-Info "Querying GitHub API for latest PowerShell Preview release..."
        $psDir = Join-Path $CacheDir "PowerShellPreview"
        New-Item -ItemType Directory -Path $psDir -Force | Out-Null

        $rels = Invoke-RestMethod -Uri "https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=15" `
            -Headers @{ "User-Agent" = "Win10-ISO-Builder" } -TimeoutSec 30
        $pre = $rels | Where-Object { $_.prerelease -eq $true -and (-not $_.draft) } | Select-Object -First 1
        if (-not $pre) {
            throw "No PowerShell prerelease found on GitHub Releases."
        }

        $zipPattern = "PowerShell-.*-win-$([regex]::Escape($pkgArch))\.zip$"
        $asset = $pre.assets | Where-Object { $_.name -match $zipPattern } | Select-Object -First 1
        if (-not $asset) {
            throw "Could not find matching PowerShell Preview zip asset ($zipPattern) in release $($pre.tag_name)."
        }

        $zipPath = Join-Path $psDir $asset.name
        if (-not (Test-Path -LiteralPath $zipPath)) {
            Invoke-FastDownload -Uri $asset.browser_download_url -OutFile $zipPath -Label "PowerShell Preview $($pre.tag_name) ($($asset.name))"
        } else {
            Write-Ok "Using cached PowerShell Preview: $($asset.name)"
        }

        $manifest.PowerShellPreview = [pscustomobject]@{
            Tag     = $pre.tag_name
            ZipPath = $zipPath
        }
        Write-Ok "PowerShell Preview ready: $($pre.tag_name) ($(Split-Path $zipPath -Leaf))"
    }

    # ---- 3. Google Chrome ----
    if ($IncludeChrome) {
        $chDir = Join-Path $CacheDir "Chrome"
        New-Item -ItemType Directory -Path $chDir -Force | Out-Null

        $chromeUrl = switch ($pkgArch) {
            "x64"   { "https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi" }
            "x86"   { "https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise.msi" }
            "arm64" { "https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise_arm64.msi" }
        }
        $chromeMsi = Join-Path $chDir "GoogleChromeStandaloneEnterprise_$pkgArch.msi"

        $needDownload = $true
        if (Test-Path -LiteralPath $chromeMsi) {
            $ageDays = ((Get-Date) - (Get-Item -LiteralPath $chromeMsi).LastWriteTime).TotalDays
            if ($ageDays -lt 7) {
                $needDownload = $false
                Write-Ok "Using cached Google Chrome Enterprise MSI ($([math]::Round((Get-Item -LiteralPath $chromeMsi).Length / 1MB, 1)) MB, refreshed $([math]::Round($ageDays, 1))d ago)"
            }
        }
        if ($needDownload) {
            Invoke-FastDownload -Uri $chromeUrl -OutFile $chromeMsi -Label "Google Chrome Standalone Enterprise MSI ($pkgArch)"
            Write-Ok "Google Chrome MSI ready: $([math]::Round((Get-Item -LiteralPath $chromeMsi).Length / 1MB, 1)) MB"
        }

        $manifest.Chrome = [pscustomobject]@{
            MsiPath = $chromeMsi
        }
    }

    return $manifest
}

function Install-OfflineOptionalSoftware {
    param(
        [Parameter(Mandatory)][string]$MountDir,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Packages
    )

    $result = @{
        NeedsSpecialize = $false
        NeedsFirstLogon = $false
        TerminalFallbackStaged = $false
        PowerShellInstalled    = $false
        ChromeStaged           = $false
    }

    $optSetupDir = Join-Path $MountDir "Windows\Setup\Scripts\OptionalSoftware"

    # ---- 1. Windows Terminal Canary ----
    if ($Packages.TerminalCanary) {
        $tc = $Packages.TerminalCanary
        Write-Info "Provisioning Windows Terminal Canary ($($tc.Version)) offline into install.wim..."
        try {
            Add-AppxProvisionedPackage -Path $MountDir `
                -PackagePath $tc.BundlePath `
                -DependencyPackagePath $tc.Dependencies `
                -SkipLicense -ErrorAction Stop | Out-Null
            Write-Ok "Provisioned Windows Terminal Canary offline into install.wim."
        } catch {
            Write-Warn "Offline provisioning of Windows Terminal Canary failed ($($_.Exception.Message)); staging for FirstLogonCommands install instead."
            $tcStage = Join-Path $optSetupDir "TerminalCanary"
            New-Item -ItemType Directory -Path $tcStage -Force | Out-Null
            Copy-Item -LiteralPath $tc.BundlePath -Destination $tcStage -Force
            foreach ($dep in $tc.Dependencies) {
                Copy-Item -LiteralPath $dep -Destination $tcStage -Force
            }
            $result.TerminalFallbackStaged = $true
            $result.NeedsFirstLogon = $true
        }
    }

    # ---- 2. PowerShell Preview ----
    if ($Packages.PowerShellPreview) {
        $ps = $Packages.PowerShellPreview
        $psInstallDir = Join-Path $MountDir "Program Files\PowerShell\7-preview"
        Write-Info "Extracting PowerShell Preview ($($ps.Tag)) offline to Program Files\PowerShell\7-preview..."
        if (Test-Path -LiteralPath $psInstallDir) {
            Remove-Item -LiteralPath $psInstallDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $psInstallDir -Force | Out-Null
        Expand-Archive -LiteralPath $ps.ZipPath -DestinationPath $psInstallDir -Force

        # Add pwsh-preview.cmd shim alongside pwsh.exe so both 'pwsh' and 'pwsh-preview' work
        Set-Content -LiteralPath (Join-Path $psInstallDir "pwsh-preview.cmd") -Value '@"%~dp0pwsh.exe" %*' -Encoding ASCII

        $result.PowerShellInstalled = $true
        $result.NeedsSpecialize = $true
        Write-Ok "Extracted PowerShell Preview ($($ps.Tag)) offline (Start Menu shortcut staged for specialize)."
    }

    # ---- 3. Google Chrome ----
    if ($Packages.Chrome) {
        $ch = $Packages.Chrome
        $chStage = Join-Path $optSetupDir "Chrome"
        New-Item -ItemType Directory -Path $chStage -Force | Out-Null
        Copy-Item -LiteralPath $ch.MsiPath -Destination (Join-Path $chStage "GoogleChromeStandaloneEnterprise.msi") -Force
        $result.ChromeStaged = $true
        $result.NeedsSpecialize = $true
        Write-Ok "Staged Google Chrome Standalone Enterprise MSI for silent offline install during specialize."
    }

    # ---- Stage Online Runner Script if needed ----
    if ($result.NeedsSpecialize -or $result.NeedsFirstLogon) {
        New-Item -ItemType Directory -Path $optSetupDir -Force | Out-Null

        $installPs1 = @'
param(
    [ValidateSet("specialize", "firstlogon", "manual")]
    [string]$Stage = "manual"
)

$ErrorActionPreference = "Continue"
$baseDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$logFile = Join-Path $env:SystemRoot "Temp\OptionalSoftware.log"

function Write-Log {
    param([string]$Msg)
    Add-Content -LiteralPath $logFile -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$Stage] $Msg" -ErrorAction SilentlyContinue
}

Write-Log "=== Starting OptionalSoftware ($Stage) ==="

if ($Stage -in @("specialize", "manual")) {
    # 1. Create PowerShell Preview Start Menu shortcut & App Paths entry if installed
    $pwshExe = Join-Path $env:ProgramFiles "PowerShell\7-preview\pwsh.exe"
    if (Test-Path -LiteralPath $pwshExe) {
        try {
            $startDir = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\PowerShell"
            New-Item -ItemType Directory -Path $startDir -Force | Out-Null
            $wsh = New-Object -ComObject WScript.Shell
            $lnk = $wsh.CreateShortcut((Join-Path $startDir "PowerShell 7 Preview.lnk"))
            $lnk.TargetPath = $pwshExe
            $lnk.WorkingDirectory = "%HOMEDRIVE%%HOMEPATH%"
            $lnk.IconLocation = "$pwshExe,0"
            $lnk.Description = "PowerShell 7 Preview"
            $lnk.Save()
            Write-Log "Created Start Menu shortcut for PowerShell 7 Preview."
        } catch {
            Write-Log "PowerShell Preview shortcut warning: $_"
        }
    }

    # 2. Install Google Chrome silently from staged Enterprise MSI, then clean up installer
    $chromeMsi = Join-Path $baseDir "Chrome\GoogleChromeStandaloneEnterprise.msi"
    if (Test-Path -LiteralPath $chromeMsi) {
        Write-Log "Installing Google Chrome Enterprise MSI silently..."
        $proc = Start-Process -FilePath "msiexec.exe" `
            -ArgumentList @("/i", "`"$chromeMsi`"", "/qn", "/norestart") `
            -Wait -NoNewWindow -PassThru
        Write-Log "Google Chrome msiexec exit code: $($proc.ExitCode)"
        if ($proc.ExitCode -in @(0, 3010)) {
            Remove-Item -LiteralPath (Join-Path $baseDir "Chrome") -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log "Cleaned up staged Google Chrome MSI installer."
        }
    }
}

if ($Stage -in @("firstlogon", "manual")) {
    # Fallback installer for Windows Terminal Canary if offline provisioning was skipped
    $tcDir = Join-Path $baseDir "TerminalCanary"
    if (Test-Path -LiteralPath $tcDir) {
        $bundle = Get-ChildItem -LiteralPath $tcDir -Filter "*.msixbundle" -File | Select-Object -First 1
        $deps   = @(Get-ChildItem -LiteralPath $tcDir -Filter "*.appx" -File | ForEach-Object FullName)
        if ($bundle) {
            Write-Log "Installing Windows Terminal Canary ($($bundle.Name)) via Add-AppxPackage..."
            try {
                if ($deps.Count -gt 0) {
                    Add-AppxPackage -Path $bundle.FullName -DependencyPath $deps -ErrorAction Stop
                } else {
                    Add-AppxPackage -Path $bundle.FullName -ErrorAction Stop
                }
                Write-Log "Installed Windows Terminal Canary successfully."
                Remove-Item -LiteralPath $tcDir -Recurse -Force -ErrorAction SilentlyContinue
            } catch {
                Write-Log "Windows Terminal Canary Add-AppxPackage error: $_"
            }
        }
    }
}

Write-Log "=== Finished OptionalSoftware ($Stage) ==="
exit 0
'@

        $runCmd = @'
@echo off
setlocal
set "STAGE=%~1"
if "%STAGE%"=="" set "STAGE=firstlogon"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SystemRoot%\Setup\Scripts\OptionalSoftware\Install-OptionalSoftware.ps1" -Stage %STAGE%
exit /b 0
'@

        Set-Content -LiteralPath (Join-Path $optSetupDir "Install-OptionalSoftware.ps1") -Value $installPs1 -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $optSetupDir "Run-OnSetup.cmd") -Value $runCmd -Encoding ASCII
        Write-Ok "Staged OptionalSoftware setup runner (log: C:\Windows\Temp\OptionalSoftware.log)."
    }

    return $result
}

function Add-OfflinePowerShellPreviewPath {
    param(
        [Parameter(Mandatory)][string]$HiveSystem,
        [Parameter(Mandatory)][string]$HiveSoftware
    )

    $pwshDir = "%ProgramFiles%\PowerShell\7-preview"
    $envSubKey = "$HiveSystem\ControlSet001\Control\Session Manager\Environment" -replace '^HKLM\\', ''
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $k = $baseKey.OpenSubKey($envSubKey, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
        if ($k) {
            try {
                $curPath = [string]$k.GetValue("Path", "", [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $segments = @($curPath -split ';' | Where-Object { $_ })
                $already = $segments | Where-Object { $_ -ieq $pwshDir -or $_ -ieq "C:\Program Files\PowerShell\7-preview" }
                if (-not $already) {
                    $newPath = ($curPath.TrimEnd(';')) + ";" + $pwshDir
                    $k.SetValue("Path", $newPath, [Microsoft.Win32.RegistryValueKind]::ExpandString)
                    Write-Info "  [OK] Added $pwshDir to offline system PATH."
                }
            } finally {
                $k.Dispose()
            }
        }
    } finally {
        $baseKey.Dispose()
    }

    # Register App Paths so Win+R -> 'pwsh' launches PowerShell Preview
    $appPaths = "$HiveSoftware\Microsoft\Windows\CurrentVersion\App Paths\pwsh.exe"
    Set-OfflineRegistryValue -HiveRelativePath $appPaths -Name "" -Value "C:\Program Files\PowerShell\7-preview\pwsh.exe" -Kind String | Out-Null
    Set-OfflineRegistryValue -HiveRelativePath $appPaths -Name "Path" -Value "C:\Program Files\PowerShell\7-preview" -Kind String | Out-Null
}
