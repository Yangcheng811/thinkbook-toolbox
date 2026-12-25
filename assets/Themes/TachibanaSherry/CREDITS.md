# Tachibana Sherry OpenCore (OpenCanopy) Theme

Ported and deeply adapted for **OpenCore 1.0.9 (OpenCanopy)** on **2560×1600 (16:10 HiDPI)** displays from the original GRUB theme **`Tachibana_Sherry_Fedora_Grub_theme`**.

## Credits & License
- **Original GRUB Theme Author**: `ylhcq` — [Tachibana_Sherry_Fedora_Grub_theme](https://github.com/ylhcqN/Tachibana_Sherry_Fedora_Grub_theme) / [GNOME-Look #2369430](https://www.gnome-look.org/p/2369430)
- **Character**: 橘雪莉 (Tachibana Sherry) from《魔法少女的魔女审判》(*Mahou Shoujo no Majo Saiban*), copyright © Acacia.
- **License**: GNU General Public License v3.0 (GPL-3.0), inherited from the upstream GRUB theme.

## OpenCore Installation Summary
1. Copy this `TachibanaSherry` folder to `EFI/OC/Resources/Image/Custom/TachibanaSherry/`.
2. In `EFI/OC/config.plist` (`Misc → Boot`):
   - `PickerMode` = `External`
   - `PickerVariant` = `Custom\TachibanaSherry`
   - `PickerAttributes` = `145` (`0x91`: enables mouse + custom flavour icons `Apple.icns` / `ResetNVRAM.icns`)
   - `UEFI → Output → Resolution` = `Max`, `UIScale` = `0`
