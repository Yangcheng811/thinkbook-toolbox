<img width="1280" height="640" alt="GitHub Banner" src="https://github.com/user-attachments/assets/bcf324bd-c78b-4aec-a52d-3f3de5ef2cd7" />

# ThinkBook 16p G6 Toolbox for macOS

**English** | [简体中文](README.md)

![Co-built with Google Antigravity (Gemini)](https://img.shields.io/badge/Co--built%20with-Google%20Antigravity%20(Gemini)-4285F4?logo=googlegemini&logoColor=white)

A native macOS menu-bar replacement for Lenovo Vantage on the **ThinkBook 16p 2025 G6 ADR (`21U0`, AMD Ryzen 9 8945HX)** and **ThinkBook 16p G4 IRH (`21J8`)** running macOS via OpenCore.

> [!TIP]
> **Looking for how to install macOS on ThinkBook 16p G6?**
>
> This repository is the post-install companion control center app. For the **complete OpenCore EFI (RTX 5060 Discrete-Direct & Radeon 610M Hybrid Dual-GPU branches, MT7925 Wi-Fi 7 / 5 GHz Instant Hotspot / AirDrop) and full step-by-step macOS 26 Tahoe installation guide** for ThinkBook 16p 2025 (G6 ADR · `21U0`), visit the main project repository:
>
> 👉 **[`Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh)** (Latest Stable: Discrete-Direct [`v1.2.5.1`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases/tag/v1.2.5.1) | Hybrid Dual-GPU [`v1.0.5.1-igpu`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases/tag/v1.0.5.1-igpu))

> [!NOTE]
> **ThinkBook 16p 2025 G6 ADR (`21U0`) Edition (`v3.3.0` + `ThinkBookVPC.kext v1.7.0`)**:
> - **New in `v3.3.0` + `ThinkBookVPC.kext v1.7.0`**: Tailored **Ryzen 9 8945HX Quiet & Thermal Upgrade** — (1) retuned 8945HX-friendly **Quiet** fan curve (`50°C→1500 / 70°C→1900 / 85°C→2300 / 92°C→2800 / 96°C→3600 / 99°C→4600 RPM`) with instant login takeover to tame boot-time fan spikes; (2) clean-room official BIOS **`\_SB.ALIB(0x0C)` DPTCi + `DYTC` Custom Mode (`0x1F5001`) + `WQA5`/`WMAE`** CPU thermal & power limit control (paired with `SSDT-ALIBFix.aml` Rev 3; zero bare-metal SMN/PCI or EC port writes; automatic detection & warning for older Rev 2 SSDTs; kernel-enforced `70–100°C` Tctl, `25–125 W` SPL, `30–145 W` sPPT, `35–155 W` fPPT with `SPL ≤ sPPT ≤ fPPT`); (3) unified **Thermal & Fan Control** window with **Ultra-Quiet Cool (`75°C · 35 W`) / Balanced Office (`85°C · 55 W`) / Performance (`95°C · 95 W`) / Stock DYTC** presets, fine sliders, and `tbctl power-limit status|set|reset` CLI.
> - **Included from `v3.2.1` + `ThinkBookVPC.kext v1.6.1`**: Fixed **Full Speed** being ignored by the `21U0` EC in Intelligent Cooling mode when only `WMAE 0x04020000` was written — Full Speed now also drives Fan 1 & Fan 2 directly to `WQAB maxRPM` (`5500 RPM`) under the watchdog lease (and never conflicts with overheat banners). Raised CPU emergency threshold to **`100°C`** (clear `93°C`, matching Ryzen 9 8945HX TjMax; GPU stays `87°C` / `80°C`) and upgraded overheat emergency response to **boost both fans to `maxRPM` while blocking low-speed locks (`< 80% maxRPM`)** instead of handing back to a slower EC curve (watchdog timeout / disconnect / sleep / shutdown still strictly write `0` to EC).
> - **Included from `v3.2.0` + `ThinkBookVPC.kext v1.6.0`**: Clean-room **dual-fan custom curve & Full Speed control** via official Lenovo ACPI WMI `GZFD` (`_WDG` / `WQAB` / `WQA9` / `WMAE`, zero direct EC port writes, keeping `ECSource = "acpi"` strictly read-only), with a mandatory **2–15s kernel `IOTimerEventSource` lease watchdog**, immediate EC handback (`0`) on client disconnect / sleep / shutdown, dedicated **Dual-Fan Control** window, `tbctl fan` CLI, and `v3.1.6` RTX 5060 live telemetry.
> - **Included from `v3.1.6`**: Added **pure user-space RTX 5060 live telemetry** (zero kext changes; clean-room implementation using NVIDIA MIT `open-gpu-kernel-modules` `RM_USER_SHARED_DATA` read-only mapping with lock-free sequence verification, supporting both RM610 and RM620 layouts). Displays live GPU temperature, power draw / limit (W), core & memory clocks (MHz), P-State, utilization (%), and VRAM usage (MB) in the menu bar panel, **Drivers → Graphics**, and `tbctl gpu` / `tbctl status`, with silent graceful fallback when NullMoth is absent.
> - **Fixed in `v3.1.5.2`**: Fixed white-on-light illegible boot labels on light OpenCore themes (e.g., Tachibana Sherry) by reading, writing, and deleting both `4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:background-color` and `4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:DefaultBackgroundColor` in sync, auto-healing legacy stale `00000000` values during EFI upgrades, and updating the bundled `OpenCanopy Theme Studio.app`.
> - **Fixed in `v3.1.5.1`**: Replaced hanging `curl` and unguarded download calls in EFI and App updaters with a native `URLSession` downloader (honoring macOS system proxies) featuring connect timeout (20s), stall watchdog (< 1 KB/s for 25s), and hard total timeout (240s); added live `% · MB` download progress bars and clickable **Cancel** buttons in both the Drivers window and Software Update dialog, plus a clear timeout/stall alert with one-click switch to **Local Archive**.
> - **New in `v3.1.5`**: Embeds the cross-platform Rust + Tauri v2 **[OpenCanopy Theme Studio](https://github.com/Yangcheng811/OpenCanopy-Theme-Studio)** directly inside `Contents/Helpers/OpenCanopy Theme Studio.app` (sharing the bundled GPL-3.0 Tachibana Sherry theme assets without duplicating them in the DMG). Clicking **Choose Theme…** launches the built-in Studio with uncropped 16:10 previews, **one-click image-to-wallpaper theme creation**, a 3-step custom import guide, and `config.plist` backup/restore; returning to Toolbox auto-refreshes the active theme status.
> - **Included from `v3.1.4`**: Fixed both NVRAM root causes for the `-v` verbose boot switch, added automatic EFI mount/unmount refresh, restored foreground window focus after macOS admin authorization, and added GitHub API Raw fallback for `VERSIONS.md`.
> - **Fixed in `v3.1.3.1`**: Split App Updates and OpenCore EFI Updates out of General into a dedicated 5th **Updates** tab (`General | Keyboard | Display | Battery | Updates`) and placed version/status readouts inline with their Check buttons, eliminating vertical overflow behind the macOS Dock.
> - **Included from `v3.1.3`**: Added **Receive Beta Updates** toggles for both the **App** and **OpenCore EFI** (off by default; synced between Settings and Drivers tab with instant refresh, GitHub `prerelease` + zero-rate-limit Atom fallback, deprecated-release exclusion, and `Beta` badges); added `tbctl efi-check [discrete|hybrid] [--beta|--stable]`; fixed `-igpu-beta` version comparison for hybrid releases.
> - **Included from `v3.1.2`**: Renamed display name and panel title to **`ThinkBook 16p G6 Toolbox`** (keeping `CFBundleIdentifier = local.thinkbook.Toolbox`); built-in **NullMoth RTX 5060 Online Video Green-Screen Fix (`nvrm610.conf`)** 5-state detection + atomic one-click toggle in Drivers tab (`tbctl nvdec-fix`).
> - Includes all upstream `v2.1.0-beta.3` features: **`ThinkBookVPC.kext 1.5.0`** (read-only ACPI `CPUT`/`GPUT`/`FANS`/`FA2S` + `VPCMailbox` event bits with **out-of-the-box `Fn + Q` power-mode cycling on G6 ADR via bit 0**), **Factory X-Rite Color Calibration** (`Settings → Display` / `tbctl color`), **10-minute Temperature & Fan history charts**, **Power mode follows charger**, **Charger wattage check**, and **macOS 26 Shortcuts & Control Center controls**.
> - Retains our tailored **G6 ADR Drivers Dashboard**, **OpenCore EFI Auto-Updater & Local SHA-256 Verifier**, **Standalone All-Versions Changelog Window**, and safe **OpenCore `-v` Verbose Boot Toggle** (automatically falling back to the original G4 speaker/mic UI on Intel G4 IRH).
> - Adaptation assisted by **Gemini Antigravity**. Companion EFI repo: [`Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh).

> [!CAUTION]
> **Using the NullMoth (1401) NVIDIA driver?** As of December 2026, users in Hackintosh communities report that it may have damaged some RTX 30–50 series GPUs, suspected to involve GPU firmware (GSP) power management. This is **unconfirmed**, but until resolved, use that driver at your own risk, avoid heavy GPU loads in macOS, and monitor GPU temperature in ThinkBook Toolbox. ThinkBook Toolbox itself does not install or require that driver.

---

## Table of Contents

- [Features](#features)
- [Installation](#installation)
- [User Guide](#user-guide)
  - [1. Menu Bar Panel](#1-menu-bar-panel)
  - [2. Drivers Dashboard & Safe OpenCore EFI Auto-Updater (G6 ADR)](#2-drivers-dashboard--safe-opencore-efi-auto-updater-g6-adr)
  - [3. Safe Verbose Boot (`-v`) Toggle](#3-safe-verbose-boot--v-toggle)
  - [4. Settings Window (General / Keyboard / Display / Battery)](#4-settings-window-general--keyboard--display--battery)
  - [5. Desktop Widget & Hotkey HUD Popups](#5-desktop-widget--hotkey-hud-popups)
  - [6. Command Line (`tbctl`)](#6-command-line-tbctl)
- [Troubleshooting](#troubleshooting)
- [Build from Source](#build-from-source)

---

## Features

- **Power & Thermal Control**: Switch **Battery Saving / Intelligent Cooling / Extreme Performance** (`DYTC v5`) with live CPU/GPU temperatures and dual-fan RPM.
- **Dolby-Style Speaker Tuning**: Rebuilds Lenovo's speaker DSP with **Dynamic / Movie / Music / Game / Voice** profiles; **Dynamic** uses Apple's on-device sound classifier to adapt live between speech and music.
- **Battery & Charging**: ~80% conservation mode, rapid charge, always-on USB during sleep, plus charge, health, cycle count, power draw, and temperature.
- **Keyboard & Hotkeys**: Fn lock, 4-level keyboard backlight (`Off / Low / High / Auto`), synced F1/F4 mute LEDs, F10/PrtSc screenshot keys, and Liquid Glass HUD popups.
- **G6 ADR Drivers & OpenCore EFI Hub**:
  - Live read-only checks for **Graphics** (NullMoth RTX 5060 & Hybrid Radeon 610M), **Wi-Fi 7 / Bluetooth / AirDrop** (MT7925 `WTLWireless`, `awdl0`, `BTLEAdvFixup`), **Audio** (`17AA:3E22`, `layout-id 18`, `SimpleHDA`, `NMXAudio`), and **Platform / EC / Input**, plus one-click sanitized Markdown **Copy Report**.
  - **OpenCore EFI Auto-Update & Rollback**: Merges GitHub Releases (latest stable) with [`VERSIONS.md`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/blob/main/VERSIONS.md) (all historical versions), auto-detects the active branch, verifies SHA-256 + OpenCore structure strictly, backs up existing EFI, preserves your real SMBIOS, and swaps only `EFI/BOOT` & `EFI/OC`.
  - **Local EFI Archive Verifier**: Verifies local `.zip` archives against official `ZIP SHA-256` / `EFI Tree SHA-256`, `.sha256` sidecars, or manual SHA-256 + PE32+ & `plutil -lint` checks before permitting installation.
  - **Standalone Release Notes Window**: Browse all versions across both branches with exact timestamps, bilingual changelogs, and one-click SHA-256 copy.
  - **Verbose Boot (`-v`) Toggle**: Safely edits `EFI/OC/config.plist` with automatic backup and `plutil -lint` validation.
- **In-App Auto-Updates**: Separate settings toggles for automatic App and EFI update checks, with zero-rate-limit GitHub web/Atom fallback on API `HTTP 403/429`.
- **Desktop Widget**: macOS 14+ *ThinkBook Status* widget.

---

## Installation

### Option A: Using the Companion G6 ADR EFI (Recommended)

If you already use [`ThinkBook-16p-2025-G6-ADR-Hackintosh`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases) **`v1.2.2`+** (`main`) or **`v1.0.2-igpu`+** (`igpu`), both **`ThinkBookVPC.kext`** and **`SSDT-KBC0-MicMute.aml`** are already included — **just install the app**:

1. Download the latest `ThinkBookToolbox-<version>.dmg` from [Releases](https://github.com/Yangcheng811/thinkbook-toolbox/releases).
2. Open the DMG and drag **ThinkBook Toolbox** into **Applications**, then launch it.
3. Because the app is ad-hoc signed (not notarised), right-click → **Open** on first launch if macOS blocks it, or run:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/ThinkBookToolbox.app"
   ```

### Option B: Custom OpenCore EFI (G6 ADR or G4 IRH)

1. Download the latest `ThinkBookToolbox-<version>.dmg` from [Releases](https://github.com/Yangcheng811/thinkbook-toolbox/releases).
2. **Install `ThinkBookVPC.kext`**:
   - Copy `OpenCore kext/ThinkBookVPC.kext` to `EFI/OC/Kexts/`.
   - Add and enable it in `config.plist → Kernel → Add` (ProperTree *OC Snapshot* works cleanly).
   - Disable or remove `YogaSMC.kext` if present (both drivers claim `VPC2004`).
3. **Optional — Enable F4 Mic-Mute Key & LED**:
   - **AMD G6 ADR (`21U0`)**: Copy `OpenCore kext/SSDT-KBC0-MicMute.aml` (`\_SB.PCI0.LPC0.KBC0`) to `EFI/OC/ACPI/` and enable it in `ACPI → Add`.
   - **Intel G4 IRH (`21J8`)**: Copy `OpenCore kext/SSDT-PS2K-MicMute.aml` (`\_SB.PC00.LPCB.PS2K`) to `EFI/OC/ACPI/` and enable it in `ACPI → Add`.
4. Reboot, then drag **ThinkBook Toolbox** to **Applications** and open it (your macOS user must be an administrator).

---

## User Guide

### 1. Menu Bar Panel

Click the menu bar icon for daily controls and live telemetry:

<p align="center">
  <img src="docs/screenshots/g6-adr-panel.jpg" width="380" alt="ThinkBook Toolbox Menu Bar Panel" />
</p>

- **Power Mode**: Switch **Battery Saving / Intelligent Cooling / Extreme Performance** (or cycle with `Fn + Q`), with live CPU/GPU temperatures and dual-fan RPM right underneath.
- **Speaker Tuning**: Toggle on to pick **Dynamic / Movie / Music / Game / Voice**. Requires macOS 14.2+ and one-time *System Audio Recording* permission (click **Ask Again** if prompted; audio is processed live in memory and never recorded; applies only to built-in speakers).
- **Keyboard**: Toggle **Fn Lock** (use F1–F12 without holding Fn) and **Backlight** (`Off / Low / High / Auto`).
- **Footer**: Open **Drivers**, **Settings (`⌘,`)**, or **Quit**.

---

### 2. Drivers Dashboard & Safe OpenCore EFI Auto-Updater (G6 ADR)

Click **Drivers** in the menu bar panel to open the tailored **ThinkBook Drivers** window (toolbar includes **Copy Report** and **Refresh**):

<p align="center">
  <img src="docs/screenshots/g6-adr-drivers-efi.png" width="760" alt="ThinkBook Drivers — Overview and OpenCore EFI Auto-Updater" />
</p>

#### A. Online EFI Updates & Historical Rollbacks
- **Branch-Aware Status**: Reads `EFI/OC/.thinkbook-efi-version` (and `config.plist`) to track the single active installed channel (`Discrete-Direct (main)` or `Hybrid Dual-GPU (igpu)`). Viewing the other branch clearly indicates which branch is currently installed and offers **Switch to vX.Y.Z…**.
- **All Versions Available**: **Target version** lists both latest GitHub Releases and all archived versions from [`VERSIONS.md`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/blob/main/VERSIONS.md).
- **Standalone Release Notes Window**: Click **Release Notes** to inspect every release across all channels with exact publish timestamps, bilingual changelogs, copyable SHA-256 checksums, and one-click version selection.
- **Safe Update Pipeline**: Every installation automatically:
  1. Verifies **SHA-256** (`ZIP SHA-256` and/or deterministic `EFI Tree SHA-256`).
  2. Validates UEFI PE32+ (`MZ`) headers on `BOOTx64.efi` & `OpenCore.efi`, `plutil -lint config.plist`, and core kexts (`Lilu.kext`, `VirtualSMC.kext`).
  3. Mounts the EFI partition if needed and backs up existing `EFI/BOOT` + `EFI/OC` to **`~/Documents/ThinkBookToolbox Backups/<timestamp>-efi-.../`**.
  4. Preserves your real **SMBIOS** (`SystemProductName`, `SystemSerialNumber`, `MLB`, `SystemUUID`, `ROM`), `prev-lang:kbd`, and `-v` verbose flag.
  5. Atomically swaps **only `EFI/BOOT` and `EFI/OC`** (with automatic rollback on failure), leaving `EFI/Microsoft`, `EFI/Lenovo`, etc. completely untouched.

#### B. Local EFI Archive Verification & Installation
Switch **Install source** to **Local Archive** and pick a local `.zip`:
1. **Mandatory SHA-256 Check**: Passes only if it matches an official release (`ZIP SHA-256` or `EFI Tree SHA-256`), a sibling/selected `.sha256` file, or a pasted 64-character SHA-256.
2. **Mandatory Structure Check**: Validates PE32+ binaries, `plutil -lint`, and OpenCore sections.
- Installation stays strictly disabled until **both** checks pass, and re-hashes the file on disk immediately before extraction.

#### C. Live Hardware & Kext Telemetry

Scroll down to inspect all four driver groups in real time:

<p align="center">
  <img src="docs/screenshots/g6-adr-drivers-gpu-wifi.jpg" width="760" alt="Graphics and Wi-Fi 7 / Bluetooth / AirDrop Telemetry" />
</p>
<p align="center">
  <img src="docs/screenshots/g6-adr-drivers-audio-platform.jpg" width="760" alt="Audio and Platform / EC / Input Telemetry" />
</p>

> On Intel **ThinkBook 16p G4 IRH (`17AA:38AB`)**, the Drivers window automatically shows the original G4 speaker and internal microphone installers.

---

### 3. OpenCore Boot Theme Manager (Built-in OpenCanopy Theme Studio + Tachibana Sherry)

Click **Choose Theme…** in **Drivers → OpenCore Boot Theme** or **Settings → Updates → Boot Theme** to launch the bundled **[OpenCanopy Theme Studio](https://github.com/Yangcheng811/OpenCanopy-Theme-Studio)** (`Contents/Helpers/OpenCanopy Theme Studio.app`; click `?` next to the title for the quick guide, and switching back to Toolbox automatically refreshes the active theme):

<p align="center">
  <img src="docs/screenshots/g6-adr-theme-studio.jpg" width="760" alt="Embedded OpenCanopy Theme Studio — Tachibana Sherry Preview" />
</p>
<p align="center">
  <img src="docs/screenshots/g6-adr-theme-wallpaper.jpg" width="720" alt="Embedded OpenCanopy Theme Studio — Wallpaper to Theme Maker" />
</p>

- **Full 16:10 Previews & Built-in Themes**: Ships with stock **`GoldenGate`** and the **2560×1600 16:10 HiDPI Tachibana Sherry** anime theme (standalone GPL-3.0 repo: [Tachibana-Sherry-OpenCore-Theme](https://github.com/Yangcheng811/Tachibana-Sherry-OpenCore-Theme)) with uncropped 16:10 previews and one-click switching.
- **One-Click Wallpaper Theme Creator & Custom Import**: Turn any local image into a 2560×1600 HiDPI `Background.icns` OpenCanopy theme in one click, or follow the built-in 3-step custom import guide with automatic light/dark label contrast (`DefaultBackgroundColor`) and `.efi` filtering.
- **Safe Backup/Restore & Preserved Across Updates**: Automatically backs up `config.plist` (with built-in restore) and validates with `plutil -lint` before atomic replacement without touching `.efi` files or SMBIOS; future EFI updates via Toolbox automatically preserve `EFI/OC/Resources/Image/Custom/` and your active theme settings.

---

### 4. Safe Verbose Boot (`-v`) Toggle

Available in both **Drivers → OpenCore EFI & Updates** and **Settings → Updates → OpenCore EFI Updates** (kept in sync):

- **Accurate Live Detection**: Reads mounted `config.plist` or live `kern.bootargs` / `IODeviceTree:/options` NVRAM so the switch reflects your real `-v` state even when the EFI partition is unmounted.
- **Exact Token Matching & NVRAM Delete**: Adds or removes only standalone `-v` without touching `-vi2c-force-polling`, and keeps `NVRAM → Delete → boot-args` populated so disabling `-v` cleanly overrides cached NVRAM on reboot.
- **Live Volume & Focus Polish**: Automatically refreshes EFI mount state when volumes mount or eject in Finder, and restores the Toolbox window to the foreground after macOS administrator authorization.

---

### 5. Settings Window (General / Keyboard / Display / Battery / Updates)

Open **Settings** from the gear button or `⌘,` (5 compact tabs designed to stay well above the Dock):

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-general.jpg" alt="Settings — General" /><br/><sub><b>General</b></sub></td>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-keyboard.png" alt="Settings — Keyboard" /><br/><sub><b>Keyboard & Mute LEDs</b></sub></td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-display.png" alt="Settings — Display (Factory Color Calibration)" /><br/><sub><b>Display & Factory X-Rite Calibration</b></sub></td>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-battery.jpg" alt="Settings — Battery" /><br/><sub><b>Battery & Charging</b></sub></td>
  </tr>
</table>
<p align="center">
  <img src="docs/screenshots/g6-adr-settings-updates.png" width="460" alt="Settings — Updates (Beta Channels / Verbose Boot / Boot Theme)" /><br/>
  <sub><b>Updates (App & EFI Beta Channels, Verbose Boot Toggle & Boot Theme Shortcut)</b></sub>
</p>

- **General**: Launch at login, re-apply power mode at launch, **switch power mode with the charger** (remembers separate AC and battery modes), and panel appearance (`Auto / Dark / Light`).
- **Updates**: Independent **App Updates** and **OpenCore EFI Updates** auto-check & **Receive Beta Updates** toggles, **Verbose boot (`-v`)** switch, **Boot Theme (`Choose Theme…`)** shortcut, and manual update checks (with automatic GitHub API Raw fallback for `VERSIONS.md` and zero-rate-limit fallback on `HTTP 403/429`).
- **Keyboard**: **Mute keys & lights** (F1/F4 LEDs follow macOS mute) and **Screenshot keys** (F10 area-to-clipboard via `⌘⇧S`, PrtSc screenshot toolbar).
- **Display (Factory Color Calibration)**: Automatically finds Lenovo's per-unit X-Rite factory calibration profile (`TPLCD_<panel>_Default.icm`, e.g. `CSW 1659`) on your mounted Windows partition, validates the panel ID, displays ΔE2000 accuracy and measurement conditions, and lets you apply, choose a file manually, reinstall, or turn off to revert to macOS's default profile.
- **Battery**: Live charge, wattage, voltage/current, max vs design capacity, charger wattage & drain warning, health, cycle count, temperature, **Conservation mode (~80%)**, **Rapid charge**, and **Always-on USB**.

---

### 5. Desktop Widget & Hotkey HUD Popups

- **Desktop Widget (macOS 14+)**: Right-click desktop → *Edit Widgets…* → search **ThinkBook** → add *ThinkBook Status* (keep the menu bar app running).
- **Hotkey HUD Popups**: Pressing `Fn + Space`, `Fn + Esc`, `Fn + Q`, or `F4` displays a native Liquid Glass OSD popup.

---

### 6. Command Line (`tbctl`)

Double-click `Command line/Install tbctl.command` inside the DMG to install `/usr/local/bin/tbctl`:

```bash
tbctl status
tbctl conservation|rapid|usb|fnlock on|off
tbctl kbd off|low|high|auto
tbctl perf saving|cooling|extreme
tbctl ec [watch]                      # Live EC temperatures and fans
tbctl drivers [--report]              # Driver status or Markdown diagnostic report
tbctl gpu [watch [seconds]]           # Live RTX GPU telemetry (pure user-space NVRM RUSD)
tbctl efi-check [discrete|hybrid]     # Check GitHub Releases + VERSIONS.md for EFI updates
tbctl efi-verify <efi.zip> [sha256]   # Verify local EFI archive SHA-256 and structure
tbctl verbose [on|off]                # Inspect or toggle OpenCore -v verbose boot flag
tbctl theme [status|set|import ...]   # Manage OpenCore OpenCanopy boot themes
tbctl nvdec-fix [status|on|off]       # Inspect or toggle RTX 5060 nvrm610.conf video fix
tbctl color [install [file.icm] | off] # Factory X-Rite color calibration from Windows partition
tbctl fnq-bit [0-15|off]              # Fn+Q VPC event bit (defaults to bit 0 on G6 ADR)
```

---

## Troubleshooting

- **"Driver not connected"**: Verify `ThinkBookVPC.kext` is enabled in `config.plist → Kernel → Add`, `YogaSMC.kext` is disabled, and reboot.
- **No temperatures or fans**: Requires `ThinkBookVPC.kext` `1.2.0+` (`1.3.0+` for AMD G6 ADR).
- **Speaker tuning permission warning**: Click **Ask Again** and allow *ThinkBook Toolbox* under *System Settings → Privacy & Security → Screen & System Audio Recording*.
- **Battery stats empty**: Ensure `VirtualSMC.kext` and `SMCBatteryManager.kext` are loaded.
- **Rolling back an EFI change**: Pick any previous version in **Drivers**, or restore from `~/Documents/ThinkBookToolbox Backups/`.

---

## Build from Source

Requires Xcode 16 or Xcode Command Line Tools (macOS 13+):

```bash
bash build.sh       # Builds dist/ThinkBookVPC.kext, dist/ThinkBookToolbox.app, dist/tbctl
bash make-dmg.sh    # Packages dist/ThinkBookToolbox-<version>.dmg and .sha256
```

Technical internals and reverse-engineering notes: [docs/details.md](docs/details.md) and [docs/vantage-reverse-engineering.md](docs/vantage-reverse-engineering.md).

`ThinkBookVPC.kext` only allows a strict whitelist of Lenovo firmware calls and exposes EC sensors read-only; it never writes directly to EC registers.

## Contributors & Credits

- **[@pandariayu](https://github.com/pandariayu)** — Original author of `thinkbook-toolbox` and `ThinkBookVPC.kext`
- **[@Yangcheng811](https://github.com/Yangcheng811)** — ThinkBook 16p 2025 G6 ADR (`21U0`) port maintainer & hardware testing
- **Google Antigravity (Gemini)** — Co-developed G6 ADR AMD EC0 support, tailored Drivers dashboard, safe OpenCore EFI Auto-Updater, `-v` verbose boot toggle, boot theme manager & bilingual documentation

### Bundled Theme License Notice (GPL-3.0)

The bundled **`TachibanaSherry`** OpenCore (OpenCanopy) boot theme — distributed inside the embedded helper `Contents/Helpers/OpenCanopy Theme Studio.app/Contents/Resources/resources/themes/TachibanaSherry/` (source `assets/Themes/TachibanaSherry/`; helper repo [Yangcheng811/OpenCanopy-Theme-Studio](https://github.com/Yangcheng811/OpenCanopy-Theme-Studio); standalone theme repo [Yangcheng811/Tachibana-Sherry-OpenCore-Theme](https://github.com/Yangcheng811/Tachibana-Sherry-OpenCore-Theme)) — is distributed as an independent resource bundle under the **GNU General Public License v3.0 (GPL-3.0)** with its full `LICENSE` and `CREDITS.md` preserved:
- **Upstream GRUB Theme Author**: `ylhcq` — [Tachibana_Sherry_Fedora_Grub_theme](https://github.com/ylhcqN/Tachibana_Sherry_Fedora_Grub_theme) / [GNOME-Look #2369430](https://www.gnome-look.org/p/2369430)
- **Character Copyright**: Tachibana Sherry from *Mahou Shoujo no Majo Saiban* (《魔法少女的魔女审判》), © Acacia

---

Not affiliated with Lenovo. Use at your own risk.

## Star History

<a href="https://www.star-history.com/#pandariayu/thinkbook-toolbox&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date&theme=light" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date" />
  </picture>
</a>
