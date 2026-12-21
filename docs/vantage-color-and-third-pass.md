# Vantage third pass: color management and what's left

ThinkBook 16p G4 IRH (21J8), Windows 11, Vantage add-ins as of 2026-12-19. Tools: REA 7.2
(`inspect-managed-members --detail complete`), string scans of the native DLLs, the ICC files
themselves, and Vantage's registry and WMI data (read-only).

## 1. Color management (SmartColorAddin 1.1.4.45)

### How it works on Windows

```
Vantage → SmartColorAddin (C#)
   ├─ config.json: list of X-Rite-calibrated models
   │     "ThinkBook 16p G4 IRH", mtcode 21J8, panels AUOF1A7 / CSO1626 → "xrite"
   ├─ PQCNetworkClient: GET supportapi.lenovo.com/v3/ColorCalibration/GetFileBySn?sn=1S<MTM><serial>
   │     → ColorCalibration.zip  (per-unit factory calibration, fetched by serial number)
   │     → %ProgramData%\Lenovo\SmartColorAddin\AddinData\icc\ColorCalibration\
   ├─ SEColorManagerPlugin64.dll + XCASDK.dll (X-Rite SDK) + Prism.dll (X-Rite color engine)
   │     installs TPLCD_<panel>_<mode>.icm into System32\spool\drivers\color
   │     and associates the chosen mode with the display (HKCU …\ICM\ProfileAssociations)
   └─ "color_sync_brightness": selecting a mode also sets screen brightness to the
         level the profile was measured at (70 %), so the calibration holds
```

This laptop's panel is **CSO1626** (CSOT, read from the EDID). Its package, downloaded
2024-01-15, holds six profiles, a `PanelInfo.xml` and a quality report per mode.

### The profiles

All are ICC v4.3 display profiles made by X-Rite (`creator XRCM`, i1Profiler / Prism, measured
at 70 % brightness, 11 measurement sets each, timestamps seconds apart: a factory run).

| Profile | What it is | Useful on macOS? |
|---|---|---|
| `TPLCD_1626_Default` | The panel's real native gamut (red ≈ x 0.680 y 0.318, ≈ DCI-P3), D65, gamma 2.2, **with a `vcgt` calibration curve**. Quality report: **ΔE2000 mean 0.47, max 1.27** | **Yes**: this is the one to install |
| `_sRGB`, `_DisplayP3`, `_AdobeRGB`, `_REC709` | Same measurements, plus Microsoft's `MHC2` tag, which makes the Windows GPU pipeline clamp the panel to that smaller space | **No**: macOS ignores `MHC2`. Installing one would tell ColorSync the panel *is* sRGB/P3 and make colors wrong |
| `_Native` | Description says `TPLCD_0A1F_Native.icm` (a different panel), dated 2021, lower white (116 nits) | **No**: generic template, not this panel |

### Is it needed on macOS?

**The calibrated profile, yes. The "color modes", no.**

- macOS is fully color-managed: ColorSync converts every tagged image and window from its own
  color space into the display profile. Without a real profile, a Hackintosh gets one generated
  from the EDID's chromaticities, with no calibration curve. With the factory profile, the
  wide-gamut panel shows sRGB, P3 and Adobe RGB content at its measured accuracy (ΔE < 1.3),
  in every app, with no mode switching. That is exactly what the Windows modes try to emulate.
- The sRGB/P3/Adobe/Rec.709 switching exists on Windows because most Windows apps are not
  color-managed. macOS doesn't need it, and the Windows profiles can't do it here anyway.
- The calibration was measured at 70 % brightness. Colors stay correct at other levels; only
  absolute luminance differs (158 nits target). Offering "Set brightness to calibration level"
  is a nice extra, not essential.

### Proposed toolbox feature: "Display → Factory color calibration"

1. **Find the profile.** macOS mounts NTFS read-only, so the toolbox can look for
   `/Volumes/*/ProgramData/Lenovo/SmartColorAddin/AddinData/icc/ColorCalibration/TPLCD_*_Default.icm`
   on the Windows partition, or let the user pick the file. (Calling Lenovo's API from macOS is
   possible in principle but undocumented and needs the serial number; copying from Windows is
   simpler and stays private.)
2. **Check it matches**: panel code in the filename vs the display's EDID product code
   (`CGDisplayModelNumber` = 0x1626 here), and the ICC header (`mntr`, creator `XRCM`).
3. **Install and apply**: copy to `~/Library/ColorSync/Profiles/`, then set it as the built-in
   display's profile with `ColorSyncDeviceSetCustomProfiles` (public ColorSync API). Offer
   **Revert** (clear the custom profile).
4. **Show the quality report** (ΔE mean/max from `*_Default_Quality.txt`) and optionally a
   **Set brightness to 70 %** button.
5. Never copy the quality reports or zip anywhere else: they contain the laptop's serial number.

Each unit has its own calibration, so profiles must never be bundled in the app or the public EFI.

## 2. Other add-ins checked

| Add-in | What it does | Verdict for macOS |
|---|---|---|
| **IdeaNotebookAddin** 1.0.13.151 (was .114) | Same IOCTLs, event types and handlers as documented in `vantage-reverse-engineering.md`. No new hardware features | Nothing new to port |
| **AIOSDAddin** 1.1.2611.9 (new) | Styles for the on-screen hotkey popups (four styles, `HKCU\Software\Lenovo\Hotkey`) | Toolbox already has its own hotkey popups (2.0) |
| **SmartColorAddin → Game Tool** | On-screen crosshair and FPS counter overlay | Not worth it: macOS has the Metal HUD |
| **SmartPanelAddin** | Panel timing controller (TCON): overdrive, hardware gamut switch, shadow boost, display modes; plus Windows Auto Color Management | Only ACM state is recorded on this unit; the TCON features are for Yoga/Legion panels. Nothing to port |
| **SmartDisplayAddin** | Wi-Fi repair/boost, super resolution, GPU overclock, camera glare/avatar, fan modes and fan tables | The fan-table WMI data (`LENOVO_FAN_TABLE_DATA`) reports **Not supported** on this model; the rest is Windows software. Power modes already cover the firmware part |
| **IdeaKBDManagerAddin** | Caps/Num Lock OSD, user-defined key (launch an app) | Possible small extra: a user-assignable key in the toolbox. Low priority |
| **SmartInteract / ThinkSmartSense / Multimedia** | Covered in `vantage-more-features.md` | No change |

WMI capability tables (`LENOVO_CAPABILITY_DATA_00/01`, `LENOVO_UTILITY_DATA`) need administrator
rights to read and were not checked.

## Recommendation

1. **Build the factory color calibration feature** (section 1). It is the only new feature with
   real value, and it is small: no kext, public ColorSync API.
2. Optional: user-defined key, and "brightness to calibration level".
3. Nothing else in the current Vantage is worth porting for this model.
