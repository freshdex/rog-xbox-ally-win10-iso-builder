# ROG Xbox Ally (2025) — Customizable Windows 10 (ESU) ISO Builder

An interactive & scriptable PowerShell builder that creates a clean, fully updated, bootable **Windows 10 22H2** ISO customized for the **ASUS ROG Xbox Ally (`RC73YA`, 2025)** — or any Windows 10 PC.

> **No proprietary binaries are redistributed.** This repository downloads official Windows 10 + ESU packages directly from Microsoft's Windows Update servers (via [UUP dump](https://uupdump.net/)), official `RC73YA` hardware drivers directly from ASUS's support CDN (`dlcdnets.asus.com`), and the Windows 10 MediaTek Wi-Fi drop fix directly from [`freshdex/rog-xbox-ally-win10-wifi-fix`](https://github.com/freshdex/rog-xbox-ally-win10-wifi-fix).

---

## Key Features

- **Latest Windows 10 22H2 + Extended Security Updates (ESU):**
  - Automatically queries UUP dump for the latest Windows 10 22H2 (`19045.xxxx`) build and integrates all latest updates (SSU, 22H2 Enablement, Setup DU, SafeOS/WinRE DU, and latest monthly ESU Cumulative Update).
  - Supports pinning a specific build (`-BuildNumber "19045.7940"`), starting from an existing local Windows 10 ISO (`-BaseIsoPath`), slipstreaming extra `.msu`/`.cab` packages via `ExtraUpdates\`, optional `.NET Framework 3.5`, and optional `install.esd` compression for FAT32 UEFI USB drives.
- **All Official ASUS ROG Xbox Ally (`RC73YA`) Hardware Drivers:**
  - Queries ASUS's official support API, downloads the latest driver wrappers from `dlcdnets.asus.com`, extracts the raw `.inf`/`.sys`/`.cat` files safely using 7-Zip parser mode (`-t#`) **without executing any vendor `.exe` on your host PC**, deduplicates overlapping bundles, and injects them offline into `install.wim`:
    - MediaTek MT7922 / RZ616 Wi-Fi 6E, Bluetooth & ACX
    - AMD Chipset (`GPIO2`, `I2C`, `MicroPEP`, `PCI`, `PPM`, `PSP`, `SMBus`, `UART`)
    - AMD Radeon Graphics + HDMI Audio + I2C
    - Realtek Audio + TI Smart Amplifier (Speakers) + Dolby Atmos
    - Realtek & Genesys SD Card Readers
    - TDK & Bosch G-Sensors
    - ASUS Joystick & ROG Raikiri Pro Controller
    - Focal & EGIS Fingerprint Sensors
    - ASUS System Control Interface v3 & Armoury Crate Control Interface
- **Integrated Windows 10 MediaTek Wi-Fi Drop Fix:**
  - Automatically embeds [`freshdex/rog-xbox-ally-win10-wifi-fix`](https://github.com/freshdex/rog-xbox-ally-win10-wifi-fix) into `C:\Windows\Setup\Scripts\ROGXboxAlly-WiFi-Fix\` (and a copy in `C:\ProgramData\ROGXboxAlly-Win10-WiFi-Fix\tools\` for status/rollback).
  - Adds a minimal `autounattend.xml` (`specialize` + `FirstLogonCommands`) so the fix runs automatically **even on OEM ACPI MSDM-licensed ROG Xbox Ally hardware** (where Windows Setup skips `SetupComplete.cmd`), while keeping normal Windows Setup and OOBE screens intact.
- **Full Interactive Debloat & Privacy Customization:**
  - **Microsoft Store App Removal Profiles:**
    - `KeepStoreOnly` *(recommended)* — strips all consumer/bloat Store apps while keeping Microsoft Store, StorePurchaseApp, App Installer (`winget`), Windows Security UI, and core runtime frameworks (`VCLibs`, `NET.Native`, `UI.Xaml`)
    - `RemoveAllIncludingStore` — removes Microsoft Store itself too (keeps only `SecHealthUI` + runtime frameworks)
    - `KeepEssentialUtilities` — keeps Store + Calculator, Photos, Snip & Sketch, Notepad, Paint
    - `None` — keeps all default Store apps
  - **Disable Telemetry & Diagnostics** (`AllowTelemetry=0`, disables `DiagTrack` and `dmwappushservice`, disables Advertising ID, Activity History / Timeline, AppCompat Telemetry, Tailored Experiences, Feedback prompts)
  - **Disable Cortana & Start Menu Web/Bing Search**
  - **Disable Consumer Features, Ads & Silent Store App Re-installs** (`CloudContent` + `ContentDeliveryManager` in both `SOFTWARE` and `Users\Default\NTUSER.DAT`)
  - **Disable Taskbar News & Interests (Feeds) & Meet Now**
  - **Disable OneDrive Auto-Setup & Sync**
  - **Disable Windows Error Reporting**
  - **Optional: Disable Xbox Game Bar / Game DVR** *(kept enabled by default for handheld gaming)*
  - **Optional: UI Polish** (show file extensions, open File Explorer to *This PC*)

---

## Requirements

- Windows 10 or Windows 11 (64-bit) build host
- **Administrator privileges** (required by DISM to mount/service `install.wim`)
- **25 GB+ free disk space** on the drive where you clone/extract this repo
- **7-Zip** installed (needed to safely unpack ASUS driver `.exe` packages without running them):
  ```powershell
  winget install --id 7zip.7zip -e
  ```
- **No spaces in the folder path** (e.g., `C:\rog-xbox-ally-win10-iso-builder`) — required by UUP dump and `cdimage.exe`

---

## Quick Start

### Option 1 — Interactive Wizard (Recommended)
1. Clone or download this repository to a path with **no spaces** (e.g., `C:\rog-xbox-ally-win10-iso-builder`).
2. Double-click **`Start-Builder.bat`** and accept the Administrator (UAC) prompt.
3. Choose a preset or customize every single option interactively, review the summary, and confirm.
4. Your finished bootable ISO and SHA-256 hash will be saved in `output\`.

### Option 2 — Unattended Build via Preset JSON
Open an **elevated PowerShell** prompt:

```powershell
# Recommended ROG Xbox Ally (2025) build (Win10 Pro + ESU + All RC73YA Drivers + Wi-Fi Fix + Debloat)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Build-Win10Iso.ps1 `
    -ConfigFile .\presets\rog-xbox-ally-recommended.json -NonInteractive

# Ultra-minimal ROG Xbox Ally build (removes Store, disables Game DVR, compresses to install.esd for FAT32)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Build-Win10Iso.ps1 `
    -ConfigFile .\presets\rog-xbox-ally-ultra-minimal.json -NonInteractive

# Generic clean debloated Windows 10 22H2 (ESU) ISO for any PC (no ROG Ally drivers/fix)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Build-Win10Iso.ps1 `
    -ConfigFile .\presets\generic-win10-clean.json -NonInteractive
```

*(Works identically with Windows PowerShell 5.1 `powershell.exe` if `pwsh` is not installed.)*

### Option 3 — Fast Rebuild from an Existing Local ISO
If you already built a base Windows 10 22H2 ESU ISO and only want to tweak drivers or privacy settings without re-downloading ~4 GB from UUP dump:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Build-Win10Iso.ps1 `
    -BaseIsoPath "C:\path\to\Win10_22H2_Base.iso" `
    -ConfigFile .\presets\rog-xbox-ally-recommended.json -NonInteractive
```

---

## Customization Reference (`presets/*.json`)

Every interactive wizard run automatically saves your choices to `last-config.json`. You can edit any preset JSON or copy it to create your own:

| Option | Default | Description |
|---|---|---|
| `Edition` | `"professional"` | `professional`, `core`, `professionaln`, `coren` |
| `Language` | `"en-us"` | UUP dump language pack code (e.g. `en-us`, `en-gb`) |
| `IncludeEsuUpdates` | `true` | Integrate latest 22H2 updates including ESU via UUP dump |
| `IncludeNetFx3` | `false` | Integrate .NET Framework 3.5 |
| `ConvertToEsd` | `false` | Compress `install.wim` to `install.esd` (<4 GB for FAT32 USB) |
| `IncludeRogXboxAllyDrivers` | `true` | Download, unpack & inject official ASUS `RC73YA` drivers |
| `RogDriverCategories` | `["All"]` | `All`, or subset: `Networking`, `Chipset`, `Graphics`, `Audio`, `CardReader`, `PointingDevice`, `Bluetooth`, `Biometric`, `AsusSystemControl` |
| `IncludeRogXboxAllyWifiFix` | `true` | Embed & auto-apply `freshdex/rog-xbox-ally-win10-wifi-fix` |
| `StoreAppsProfile` | `"KeepStoreOnly"` | `KeepStoreOnly`, `RemoveAllIncludingStore`, `KeepEssentialUtilities`, `None` |
| `CustomKeepAppPatterns` | `[]` | Extra regex patterns for Store apps to keep |
| `DisableTelemetry` | `true` | Disable telemetry, `DiagTrack`, `dmwappushservice`, Ad ID, Timeline |
| `DisableCortanaAndWebSearch` | `true` | Disable Cortana and Start Menu Bing/Web Search |
| `DisableConsumerFeatures` | `true` | Disable CloudContent & ContentDeliveryManager (no silent app installs) |
| `DisableNewsAndMeetNow` | `true` | Disable Taskbar News & Interests and Meet Now |
| `DisableOneDrive` | `true` | Remove OneDrive auto-setup and disable FileSyncNGSC |
| `DisableErrorReporting` | `true` | Disable Windows Error Reporting |
| `DisableGameDvr` | `false` | Disable Xbox Game Bar / Game DVR |
| `UiShowFileExtensions` | `true` | Show file extensions and open Explorer to *This PC* |

---

## Flashing to USB & Post-Install Notes

- **USB Flashing:** If `ConvertToEsd` is `false`, `install.wim` exceeds FAT32's 4 GB file limit — use **[Rufus](https://rufus.ie/)** (NTFS + UEFI:NTFS) or **[Ventoy](https://www.ventoy.net/)**. Enable `ConvertToEsd` if you need plain FAT32 compatibility.
- **Verifying the Wi-Fi Fix after Install:** Check `C:\Windows\Temp\ROGXboxAlly-WiFi-Fix.log` or run `C:\ProgramData\ROGXboxAlly-Win10-WiFi-Fix\tools\Check-Status.bat`.
- **ESU Licensing:** Official ESU updates up through the downloaded build are integrated offline into the ISO. Continuing to receive *future* monthly ESU security updates automatically via Windows Update after installation requires a valid Windows 10 ESU enrollment/license.

---

## Credits & Related Projects

- [`freshdex/rog-xbox-ally-win10-wifi-fix`](https://github.com/freshdex/rog-xbox-ally-win10-wifi-fix) — Root-cause fix for MediaTek MT7922 / RZ616 Wi-Fi drops on Windows 10
- [UUP dump](https://uupdump.net/) & `uup-converter-wimlib` (*abbodi1406*) — Official Microsoft UUP retrieval and WIM servicing
- [ASUS ROG Xbox Ally (2025) Support](https://rog.asus.com/uk/gaming-handhelds/rog-ally/rog-xbox-ally-2025/helpdesk_download/) — Official `RC73YA` hardware drivers

## License

MIT — see [LICENSE](LICENSE).
