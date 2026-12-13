# Windows 10 22H2 (ESU + Ultra Debloat + Stasix Ultra Performance) ISO & USB Builder

Automates building a clean, ultra-tuned, bootable **Windows 10 Pro (22H2, x64, en-US)** ISO **and** writing it directly to a bootable UEFI + BIOS USB stick without Rufus:

1. Pulls the latest **Windows 10 22H2 (19045.xxxx)** build with **Extended Security Updates (ESU)** integrated directly from Microsoft's Windows Update servers via [UUP dump](https://uupdump.net/) (or customizes an existing `-BaseIsoPath`).
2. Optionally slipstreams extra `.msu` / `.cab` packages from `ExtraUpdates\` and offline drivers from `-DriversDir`.
3. Strips provisioned Microsoft Store bloat apps while keeping **Microsoft Store**, **App Installer**, and core runtime frameworks (`VCLibs`, `UI.Xaml`, `NET.Native`).
4. **Stasix Ultra Performance (`-ApplyStasixUltraPerformance`)** — applies every Ultra Performance & Optimizer tweak from Stasix offline into `install.wim` plus staged `specialize` / `FirstLogonCommands` scripts.
5. **Ultra Debloat (`-UltraDebloat`)** — fully removes **OneDrive**, **Microsoft Defender** (services, `WdFilter`/`WdBoot` kernel drivers, binaries, Tamper Protection, Security Center UI), **Microsoft Edge** browser/updater, bloated Windows capabilities & optional features, telemetry, ads, Cortana, News & Interests, Meet Now, and telemetry/Defender scheduled tasks.
6. **Native Bootable USB Creator (`Write-BootableUsb.ps1` / `-CreateUsb`)** — replaces Rufus completely using native Windows Storage, DISM (`/Split-Image` for >4 GB `install.wim`), Robocopy, and `bootsect.exe` with full **UEFI Secure Boot ON** + **Legacy BIOS** support.

---

## Requirements

- Windows 10 or Windows 11 host machine
- **PowerShell running as Administrator**
- **25 GB+ free disk space** on the drive hosting `work\` and `output\`
- For USB creation: an **8 GB+ USB flash drive** (works with >32 GB USB drives and >4 GB `install.wim` automatically)

---

## Quick Start

### 0. Graphical Interface (Double-Click — Recommended)
Double-click **`Win10-ISO-Builder-GUI.bat`** (auto-elevates via UAC with no lingering console window). Features a dark-mode WPF interface with quick presets (`Ultimate Gaming`, `Fast Local ISO`, `Minimal ESU`), all ISO / Debloat / Stasix Ultra Performance / Drivers / Optional Software / Bootable USB controls, live command preview, streaming real-time log output, cancel button, and standalone USB flashing.

### 0b. Interactive Batch Menu (Console)
Double-click **`Win10-ISO-Builder.bat`** for the keyboard-driven console launcher covering all options.

### 1. Full Gaming Build (Latest ESU + Ultra Debloat + Stasix Ultra Performance + ROG Ally Drivers + Bootable USB)
```powershell
cd rog-xbox-ally-win10-iso-builder
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Build-Win10Iso.ps1 `
    -DriversDir .\Drivers\RC73YA `
    -IncludeRogXboxAllyWifiFix `
    -UltraDebloat `
    -ApplyStasixUltraPerformance `
    -CreateUsb
```

### 2. Fast Rebuild from an Existing Local ISO + Flash to USB
If you already built a base ISO in `output\` (skips UUP dump download):
```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Build-Win10Iso.ps1 `
    -BaseIsoPath .\output\Win10_22H2_10.0.19045.7943_Pro_amd64_en-us_NoStoreApps_ROGAllyAllDrivers.iso `
    -UltraDebloat `
    -ApplyStasixUltraPerformance `
    -CreateUsb
```
*(Existing ROG Xbox Ally Wi-Fi fix scripts inside the base ISO are detected and preserved automatically.)*

### 3. Standalone Bootable USB Creator (No Rufus Needed)
List eligible USB flash drives:
```powershell
.\Write-BootableUsb.ps1 -ListDisks
```

Flash any ISO interactively (lists USB drives and asks you to type `WIPE` to confirm):
```powershell
.\Write-BootableUsb.ps1 -IsoPath .\output\Win10_22H2_...iso
```

Flash a specific USB disk directly:
```powershell
.\Write-BootableUsb.ps1 -IsoPath .\output\Win10_22H2_...iso -DiskNumber 2
```

Optional USB flags:
- `-PartitionScheme GPT` — Pure UEFI GPT layout (default is `MBR` + FAT32 active partition, which boots **both** UEFI Secure Boot ON/OFF and Legacy BIOS).
- `-UseDualPartition` — Creates a 1 GB FAT32 boot partition + NTFS data partition so >4 GB `install.wim` copies untouched without `install.swm` splitting (UEFI Secure Boot compatible).
- `-Force` — Skips the interactive `WIPE` confirmation prompt.

---

## What `-ApplyStasixUltraPerformance` Applies

Synced directly from Stasix (`src/`):
- **Services (`services.rs`)**: Mirrors the exact `LOCKED` (37) + `KEEP` (94) Ultra Performance allowlist offline; disables non-essential Win32 services while preserving Store, Xbox/Game Pass, Bluetooth, Wi-Fi, audio, thermals, anti-cheat, browser cookie elevation, and `SysMain` + Launch Prefetch (`EnablePrefetcher = 3`).
- **Power & OS (`system.rs`)**:
  - Duplicates hidden Ultimate Performance plan to Stasix's fixed GUID (`57a51700-0b00-4c00-8000-000000000001`), disables PCIe ASPM (AC & DC) and disk idle sleep (AC & DC), and activates it.
  - Enables Fast Startup with reduced hibernation file (`powercfg /hibernate /type reduced`).
  - Disables WPAD proxy auto-detection, Multiplane Overlays (`OverlayTestMode = 5`), Explorer ~10s startup app delay, lock screen curtain (`NoLockScreen = 1`), and Windows Firewall profiles (keeping `mpssvc` running for Store/Game Pass).
  - Enables Fast Shutdown & Restart (`2000ms` timeouts, `AutoEndTasks = 1`) and Quiet Boot (`DisableStatusMessages = 1`, `EnableFirstLogonAnimation = 0`, `bootuxdisabled on`).
- **Storage / NTFS (`hdd.rs`)**: Disables Last Access timestamps, 8.3 short names, Windows Search indexing (`WSearch`), Delivery Optimization P2P (`DODownloadMode = 0`), and disk sleep; boosts `NtfsMemoryUsage = 2`, `NtfsMftZoneReservation = 2`, keeps SSD TRIM on, enables `DisablePagingExecutive = 1` automatically on PCs with 8 GB+ RAM, and enables Storage Sense.
- **Boot / BCD (`bcd.rs`)**: Sets legacy boot menu, `bootstatuspolicy IgnoreAllFailures`, `hypervisorlaunchtype off` (+ offline VBS/HVCI disabled), `{fwbootmgr} timeout 0`, and 0s boot menu timeout on single-OS installs.
- **Game Bar (`guide.rs`)**: Disables Xbox Game Bar, GameDVR, and Guide button hooks.
- **Hardware-aware first-logon passes (`nvidia.rs` & `bios.rs`)**:
  - If an NVIDIA GPU (`nvapi64.dll`) is detected: disables NVIDIA RTD3 power management, disables `nWizard_*` nView tasks & `NVWMI` auto-start, and applies all **18 Stasix NVIDIA DRS Global Ultra Performance settings**.
  - If Lenovo ThinkPad WMI BIOS classes are detected (and unlocked): applies all **23 Stasix BIOS Ultra Performance settings** automatically.

Logs on the installed PC: `C:\Windows\Temp\Stasix-UltraPerf.log`.

---

## What `-UltraDebloat` Removes

- **OneDrive** *(opt-out: `-KeepOneDrive`)*: Removes `OneDriveSetup.exe` (x86/x64), Start Menu shortcut, Default User `Run` installer key, File Explorer navigation pin, and disables OneDrive via GPO.
- **Microsoft Defender & Security Center** *(opt-out: `-KeepDefender`)*: Removes `Microsoft.SecHealthUI` Appx & SystemApp, disables Defender optional features/capabilities, disables all 13 Defender/Security Center/System Guard services & kernel drivers (`WinDefend`, `WdFilter`, `WdBoot`, `WdNisSvc`, `WdNisDrv`, `Sense`, `MDCoreSvc`, `SecurityHealthService`, `wscsvc`, `webthreatdef*`, `Sgrm*`) offline with TrustedInstaller ownership takeover, disables Tamper Protection, SmartScreen, Security Center tray/notifications, and removes Defender runtime executables & Defender scheduled tasks (leaving `WinSxS` intact for clean servicing).
- **Microsoft Edge** *(opt-out: `-KeepEdge`)*: Removes Edge browser & EdgeUpdate folders/shortcuts, disables Edge updater services/tasks, and blocks Chromium Edge auto-reinstall (preserves `EdgeWebView` if present).
- **Windows Bloat Capabilities & Features**: Removes Quick Assist, IE11, Math Recognizer, Steps Recorder, WordPad, OneSync, Fax & Scan, Work Folders, XPS Services, Remote Differential Compression, and SMB1 (keeps Media Foundation codecs intact for games).
- **Telemetry, Ads & UI Clutter**: Disables Telemetry (`AllowTelemetry = 0`), DiagTrack & SQM WMI autologgers, Advertising ID, CEIP, Feedback, WER, News & Interests, Meet Now, Cortana/Bing web search, background apps, SCOOBE nag screens, and telemetry scheduled tasks.

Logs on the installed PC: `C:\Windows\Temp\UltraDebloat.log`.

---

## Optional Software Integration

Add any combination of these flags to `Build-Win10Iso.ps1` (or toggle `[13]`, `[14]`, `[15]` in `Win10-ISO-Builder.bat`):

- **`-IncludeTerminalCanary`** — Resolves and downloads the latest **Windows Terminal Canary** `.msixbundle` + `Microsoft.UI.Xaml.2.8` + `Microsoft.VCLibs.140.00.Desktop` from `aka.ms/terminal-canary-installer` and provisions it offline into `install.wim` (with automatic `FirstLogonCommands` fallback if offline DISM provisioning is blocked).
- **`-IncludePowerShellPreview`** — Fetches the latest **PowerShell Preview** prerelease `win-<arch>.zip` from GitHub Releases, extracts it offline to `C:\Program Files\PowerShell\7-preview`, adds it to system `PATH` + `App Paths\pwsh.exe` + `pwsh-preview.cmd`, and creates a Start Menu shortcut during `specialize`.
- **`-IncludeChrome`** — Downloads Google's official **Chrome Standalone Enterprise MSI** for your architecture, stages it into the image, installs silently during `specialize` (`msiexec /qn`), and removes the installer `.msi` afterward to save disk space.

Downloaded installers are cached in `SoftwareCache\` so repeated ISO builds don't re-download the same versions. Logs on the installed PC: `C:\Windows\Temp\OptionalSoftware.log`.

---

## Other Common Options

- `-BuildNumber "19045.7940"` — Pin a specific Patch Tuesday UUP dump build.
- `-ConvertToEsd` — Compress `install.wim` to `install.esd` (smaller ISO).
- `-IncludeNetFx3` — Enable .NET Framework 3.5 offline.
- `-OutputTag "_CustomTag"` — Override the automatic ISO filename suffix.
- Drop extra `.msu` / `.cab` files into `ExtraUpdates\` to slipstream additional Microsoft Update Catalog packages.
