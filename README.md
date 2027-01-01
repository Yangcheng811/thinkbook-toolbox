<img width="1280" height="640" alt="GitHub Banner" src="https://github.com/user-attachments/assets/bcf324bd-c78b-4aec-a52d-3f3de5ef2cd7" />

# ThinkBook 16p G6 Toolbox for macOS

[English](README.en.md) | **简体中文**

![由 Google Antigravity（反重力）协作开发](https://img.shields.io/badge/%E5%8D%8F%E4%BD%9C%E5%BC%80%E5%8F%91-Google%20Antigravity%20(%E5%8F%8D%E9%87%8D%E5%8A%9B)-4285F4?logo=googlegemini&logoColor=white)

适用于 **ThinkBook 16p 2025 G6 ADR (`21U0`, AMD Ryzen 9 8945HX)** 与 **ThinkBook 16p G4 IRH (`21J8`)** 的 macOS 版 Lenovo Vantage 原生替代工具，常驻菜单栏，采用 macOS 液态玻璃原生界面。

> [!TIP]
> **您是否在找 ThinkBook 16p G6 安装 macOS 的方法？**
>
> 本仓库是进入 macOS 后使用的配套控制中心工具。如需 **ThinkBook 16p 2025 (G6 ADR · `21U0`) 完整 OpenCore EFI（支持 RTX 5060 独显直连 / Radeon 610M 核显双卡、MT7925 Wi-Fi 7 & 5 GHz 热点 & 隔空投送）与从零安装 macOS 26 Tahoe 详细教程**，请前往主项目仓库：
>
> 👉 **[`Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh)**（最新正式版：独显直连 [`v1.2.5.1`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases/tag/v1.2.5.1) ｜ 核显双卡 [`v1.0.5.1-igpu`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases/tag/v1.0.5.1-igpu)）

> [!NOTE]
> **ThinkBook 16p 2025 G6 ADR (`21U0`) 专属深度适配（`v3.3.0` + `ThinkBookVPC.kext v1.7.0`）**：
> - **`v3.3.0` + `ThinkBookVPC.kext v1.7.0` 特性**：专为 **Ryzen 9 8945HX** 打造静音与温控专项升级——① 重新调校 8945HX 友好型「静音」双风扇曲线（`50°C→1500 / 70°C→1900 / 85°C→2300 / 92°C→2800 / 96°C→3600 / 99°C→4600 RPM`），开机登录自动平滑接管压住刚开机 5000 RPM 狂转；② 100% 洁净室接入官方 BIOS **`\_SB.ALIB(0x0C)` DPTCi + `DYTC` Custom Mode (`0x1F5001`) + `WQA5`/`WMAE`**（需配套 `SSDT-ALIBFix.aml` Rev 3，零裸 SMN/PCI 写入、零直写 EC 端口，自动识别旧版 Rev 2 拦截并给出升级提示），内核强制白名单与 `SPL ≤ sPPT ≤ fPPT` 约束，支持 **CPU 温度墙 (`70–100°C`)、SPL (`25–125 W`)、sPPT (`30–145 W`)、fPPT (`35–155 W`)**；③ 全新双标签「散热与温控中心」窗口提供 **极静低温 (`75°C · 35 W`) / 均衡办公 (`85°C · 55 W`) / 性能释放 (`95°C · 95 W`) / 原厂 DYTC** 一键预设与精细滑块，并新增 `tbctl power-limit status|set|reset` CLI。
> - **`v3.2.1` + `ThinkBookVPC.kext v1.6.1` 热修**：修复 `21U0` 智能散热模式下「一键全速」仅写 `WMAE 0x04020000` 被 EC 忽略的问题——同步将 Fan 1 / Fan 2 拉满至固件 `WQAB maxRPM` (`5500 RPM`) 并挂租约看门狗；贴合 Ryzen 9 8945HX（TjMax `100°C`）将过温应急阈值调整为 **`CPU ≥ 100°C / GPU ≥ 87°C`**（回落 `93°C / 80°C`），触发时改为**自动拉满 `maxRPM` 强力降温且禁止 `< 80% maxRPM` 低速锁定**（不再踢回慢速 EC 帮倒忙；看门狗到期/断连/休眠/关机仍严格写 `0` 交还 EC）。
> - **`v3.2.0` + `ThinkBookVPC.kext v1.6.0` 特性**：100% 洁净室原创实现**双风扇自定义温控曲线与一键全速（FullSpeed）**——内核层仅通过 BIOS 官方 ACPI WMI `GZFD`（`_WDG` / `WQAB` / `WQA9` / `WMAE`，不直写 EC 端口，保留现有 `ECSource = "acpi"` 传感器只读契约），内置**强制 2–15 秒 `IOTimerEventSource` 内核租约看门狗**与客户端断开/休眠/关机同步写 `0` 交还 EC；应用层新增三模式切换（EC 自动温控 / 一键全速 / 自定义双风扇曲线，静音/均衡/狂暴预设、3.5°C 滞回防抖、100 RPM 量化、可视化曲线编辑器、一键恢复 EC 自动）与 `tbctl fan status|auto|fullspeed|set` CLI；并完整整合 `v3.1.6` 纯用户态 RTX 5060 实时遥测。
> - **`v3.1.6` 特性**：新增**纯用户态 RTX 5060 实时遥测**（零内核/kext 改动，基于 NVIDIA MIT `open-gpu-kernel-modules` `RM_USER_SHARED_DATA` 只读共享内存页与无锁序列号校验，兼容 RM610 / RM620 布局），在菜单栏面板、「ThinkBook 驱动 → 显卡」分区及 `tbctl gpu` / `tbctl status` 中实时展示 GPU 温度、实时功耗 / 功耗上限 (W)、核心与显存频率 (MHz)、P-State、利用率 (%) 及显存已用/总量 (MB)；无 NullMoth 环境自动静默降级。
> - **`v3.1.5.2` 修复**：彻底修复 OpenCore 浅色开机主题（如橘雪莉）启动项文字呈白色看不清的根因——同步读写并清理 `4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:background-color` 与 `4D1EDE05-38C7-4A6A-9CC6-4BCCA8B38C14:DefaultBackgroundColor`（`NVRAM → Add/Delete`），并在升级 EFI 保留自定义主题时自动修复旧版 `00000000` 残留；同步更新内置 `OpenCanopy Theme Studio.app`。
> - **`v3.1.5.1` 修复**：彻底重构在线 EFI / 应用更新下载管线为原生 `URLSession`（自动兼容 macOS 系统代理），补齐连接超时（20s）、低速断流看门狗（< 1 KB/s 持续 25s 自动中断）与总超时（240s），在「ThinkBook 驱动」页与「软件更新」弹窗中新增实时百分比 / MB 下载进度条与随时可点的**「取消」**按钮，超时/断流时弹出清晰提示并支持一键切至「本地文件」安装。
> - **`v3.1.5` 特性**：正式内置跨平台 Rust + Tauri v2 独立工具 **[OpenCanopy Theme Studio](https://github.com/Yangcheng811/OpenCanopy-Theme-Studio)**（打包于 `Contents/Helpers/OpenCanopy Theme Studio.app`，复用内置 GPL-3.0 橘雪莉主题避免重复占位），点击「选择主题…」直接唤起完整 16:10 无裁切预览、**✨ 图片一键制作壁纸主题**、3 步导入教程与 `config.plist` 备份还原工具，切回 Toolbox 自动同步当前主题状态。
> - **`v3.1.4` 特性**：修复 `-v` 啰嗦模式开关 NVRAM 读取/删除双根因、访达弹出/挂载 EFI 自动刷新、提权弹窗后窗口防消失以及 `VERSIONS.md` GitHub API Raw 自动兜底。
> - **`v3.1.3.1` 修复**：将设置窗口中的「应用更新」与「OpenCore EFI 更新」拆至独立的第 5 个 **「更新」** 标签页（`通用 | 键盘 | 显示 | 电池 | 更新`），并合并版本号/状态与检查按钮为同行紧凑排版，彻底解决设置页过长被 Dock 遮挡的问题。
> - **`v3.1.3` 特性**：新增 **App 与 OpenCore EFI 双通道「接收 Beta 版本更新」开关**（默认关闭；设置页与「驱动」页双向同步，切换即时刷新，支持 GitHub `prerelease` 与无 API 限流 Atom 回退，自动过滤 `isDeprecated` 废弃版并展示 `Beta` 徽章）；新增 `tbctl efi-check [discrete|hybrid] [--beta|--stable]`；修复混合分支 `-igpu-beta` 版本号比较逻辑。
> - **`v3.1.2` 特性**：全应用正式更名为 **`ThinkBook 16p G6 Toolbox`**（保持 `CFBundleIdentifier = local.thinkbook.Toolbox` 与安装包名不变）；「驱动」页显卡分区内置 **NullMoth RTX 5060 在线视频绿屏修复（`nvrm610.conf`）五态检测 + 原子提权一键修复/还原开关**（含自动备份、旧 `NVMTL_NVENCVT` 清理、`VTDecoderXPCService` 重启与 `tbctl nvdec-fix`）。
> - 完整包含上游 `v2.1.0-beta.3` 特性：**`ThinkBookVPC.kext 1.5.0`**（只读 ACPI `CPUT`/`GPUT`/`FANS`/`FA2S` + `VPCMailbox` 事件位图，**G6 ADR 开箱支持 `Fn + Q` 循环切换性能模式**）、**出厂 X-Rite 色彩校准自动导入**（`设置 → 显示` / `tbctl color`）、**10 分钟温度与风扇历史曲线**、**性能模式随充电器自动切换**、**充电器功率检测**，以及 **macOS 26 快捷指令与控制中心控制项**。
> - 完整保留 **G6 ADR 专属驱动状态页**、**OpenCore EFI 在线/本地严格 SHA-256 自动更新器**、**全部历史版本独立更新日志窗口** 与 **OpenCore `-v` 啰嗦模式一键开关**（在 G4 IRH 上自动回退显示原版 G4 声卡/麦克风界面）。
> - 本适配与定制功能由 **Gemini 反重力（Google Antigravity）** 协助完成，配套 EFI 仓库：[`Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh)。

> [!CAUTION]
> **正在使用 NullMoth（1401）NVIDIA 驱动？** 截至 2026 年 12 月，社区有用户反馈该驱动可能导致部分 RTX 30–50 系列显卡损坏，初步怀疑与 GPU 固件（GSP）接管电源管理有关。此问题**尚未证实**，但在明确解决前请自行承担风险，避免在 macOS 中长时间运行高负载显卡任务，并留意本工具「性能模式」中的 GPU 温度。ThinkBook Toolbox 本身不依赖也不安装该驱动。

---

## 目录

- [核心功能](#核心功能)
- [安装指南](#安装指南)
- [完整使用教程](#完整使用教程)
  - [1. 菜单栏主面板](#1-菜单栏主面板)
  - [2. 驱动监控与 OpenCore EFI 自动更新（G6 ADR）](#2-驱动监控与-opencore-efi-自动更新g6-adr)
  - [3. 一键切换 `-v` 啰嗦模式启动](#3-一键切换--v-啰嗦模式启动)
  - [4. 设置窗口（通用 / 键盘 / 显示 / 电池）](#4-设置窗口通用--键盘--显示--电池)
  - [5. 桌面小组件与快捷键浮窗](#5-桌面小组件与快捷键浮窗)
  - [6. 命令行工具 `tbctl`](#6-命令行工具-tbctl)
- [常见问题排查](#常见问题排查)
- [从源码编译](#从源码编译)

---

## 核心功能

- **性能与散热控制**：切换 **电池节能 / 智能散热 / 极致性能**（`DYTC v5`），实时读取 CPU / GPU 温度与双风扇转速（RPM）。
- **杜比风格扬声器调校**：内置 **动态 / 电影 / 音乐 / 游戏 / 人声** 5 种预设，动态模式通过 Apple 本地音频分类器自动识别人声或音乐并实时调节均衡与声场。
- **电池与电源管理**：80% 电池养护模式、快速充电、睡眠 USB 常供电，查看电量、健康度、循环次数与电池温度。
- **键盘与快捷键**：Fn 锁定、4 档键盘背光（关 / 低 / 高 / 自动）、F1/F4 静音键及指示灯与 macOS 同步、F10 / PrtSc 截屏键，以及液态玻璃快捷键浮窗。
- **G6 ADR 专属「驱动」与 EFI 中心**：
  - 实时诊断 **显卡**（NullMoth RTX 5060 / 混合双显 Radeon 610M）、**Wi-Fi 7 / 蓝牙 / 隔空投送**（MT7925 `WTLWireless` / `awdl0` / `BTLEAdvFixup`）、**音频**（ALC3287/ALC257 `17AA:3E22` + `Layout 18` + `SimpleHDA` + `NMXAudio`）及 **平台 / EC / 输入设备**，支持一键复制脱敏 Markdown 诊断报告。
  - **OpenCore EFI 自动更新与回退**：自动拉取 GitHub Releases（最新版）与 [`VERSIONS.md`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/blob/main/VERSIONS.md)（全部历史版本），支持双分支自动识别、严格 SHA-256 与 OpenCore 结构校验、本地 `.zip` 文件核验安装、自动全量备份与 SMBIOS 三码保留。
  - **独立「更新日志」窗口**：按分支查看全部历史版本的精确更新时间、中英双语更新日志与 SHA-256。
  - **OpenCore `-v` 啰嗦模式开关**：安全修改 `EFI/OC/config.plist`，自动备份并校验，重启生效。
- **应用内自动更新**：支持在设置中独立开关应用与 EFI 自动检查更新，内置 GitHub API `HTTP 403/429` 无限流自动回退，下载后自动校验 `.sha256` 并原地重启升级。
- **桌面小组件**：macOS 14+ 支持在桌面添加 *ThinkBook 状态* 小组件。

---

## 安装指南

### 情况 A：已使用本机配套 EFI（推荐，最简单）

如果你已使用 [`ThinkBook-16p-2025-G6-ADR-Hackintosh`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/releases) 的 **`v1.2.2`+**（独显直连 `main`）或 **`v1.0.2-igpu`+**（核显双卡 `igpu`）EFI，驱动 **`ThinkBookVPC.kext`** 与 **`SSDT-KBC0-MicMute.aml`** 已经内置好，**只需要安装主程序即可**：

1. 前往 [Releases](https://github.com/Yangcheng811/thinkbook-toolbox/releases) 下载最新 `ThinkBookToolbox-<版本>.dmg`。
2. 双击打开 DMG，将 **ThinkBook Toolbox** 拖入 **应用程序（Applications）** 文件夹并打开。
3. 应用使用本地自签名（未经过 Apple 公证），首次打开若提示无法验证开发者，请右键点按应用 → **打开**，或在终端执行：
   ```bash
   xattr -dr com.apple.quarantine "/Applications/ThinkBookToolbox.app"
   ```

### 情况 B：自行维护的 EFI（ThinkBook 16p G6 ADR 或 G4 IRH）

1. 从 [Releases](https://github.com/Yangcheng811/thinkbook-toolbox/releases) 下载最新 `ThinkBookToolbox-<版本>.dmg`。
2. **安装内核驱动 `ThinkBookVPC.kext`**：
   - 将 DMG 中 `OpenCore kext/ThinkBookVPC.kext` 复制到 `EFI/OC/Kexts/`。
   - 在 `config.plist → Kernel → Add` 中添加并启用 `ThinkBookVPC.kext`（可用 ProperTree 的 *OC Snapshot*）。
   - 如果此前装有 `YogaSMC.kext`，请**停用或删除**它（两者都会绑定同一个 `VPC2004` ACPI 设备）。
3. **可选：启用 F4 麦克风静音键与指示灯**：
   - **AMD G6 ADR (`21U0`)**：复制 `OpenCore kext/SSDT-KBC0-MicMute.aml`（对应 `\_SB.PCI0.LPC0.KBC0`）到 `EFI/OC/ACPI/` 并在 `ACPI → Add` 启用。
   - **Intel G4 IRH (`21J8`)**：复制 `OpenCore kext/SSDT-PS2K-MicMute.aml`（对应 `\_SB.PC00.LPCB.PS2K`）到 `EFI/OC/ACPI/` 并在 `ACPI → Add` 启用。
4. 重启电脑，然后将 **ThinkBook Toolbox** 拖入 **应用程序** 文件夹运行（当前 macOS 账户需为管理员）。

---

## 完整使用教程

### 1. 菜单栏主面板

点击顶部菜单栏图标即可打开主面板，常用控制一目了然：

<p align="center">
  <img src="docs/screenshots/g6-adr-panel.jpg" width="380" alt="ThinkBook Toolbox 主面板" />
</p>

- **性能模式**：一键切换 **电池节能 / 智能散热 / 极致性能**（也支持直接按键盘 `Fn + Q` 循环切换），下方实时显示 `CPU / GPU` 温度与双风扇转速。
- **扬声器调校**：打开开关后可选 **动态 / 电影 / 音乐 / 游戏 / 人声** 5 种模式。
  - 需 macOS 14.2+，首次开启会请求一次「系统音频录制」权限；若界面提示未授权，点击 **重新请求** 并在系统设置中允许即可（音频仅实时处理，不会录制或保存；仅在内置扬声器输出时生效，插耳机自动暂停）。
- **键盘快捷控制**：直接切换 **Fn 锁定**（无需按住 Fn 即可使用 F1–F12）与 **4 档背光**（关 / 低 / 高 / 自动）。
- **底部按钮**：左侧 **驱动** 打开驱动与 EFI 管理中心，右侧齿轮图标打开 **设置（⌘,）**，电源图标退出应用。

---

### 2. 驱动监控与 OpenCore EFI 自动更新（G6 ADR）

点击主面板左下角 **驱动** 打开 **ThinkBook 驱动** 窗口（右上角工具栏提供 **复制诊断报告** 与 **刷新** 按钮）：

<p align="center">
  <img src="docs/screenshots/g6-adr-drivers-efi.png" width="760" alt="ThinkBook 驱动 — 机型概览与 OpenCore EFI 自动更新" />
</p>

#### ① 机型概览与驱动诊断报告
- 自动显示当前显卡运行模式（独显直连 / 混合双显）、macOS 版本号及驱动仓库直达按钮。
- 点击右上角 **复制诊断报告** 图标，可将完整的 Markdown 硬件与驱动健康状态复制到剪贴板（**不含任何 SMBIOS 三码隐私**），方便提 Issue 或排查问题。

#### ② OpenCore EFI 在线更新与历史版本回退
- **自动识别分支**：自动读取当前 EFI 实际安装的分支（`独显直连 (main)` 或 `混合双显 (igpu)`）。切换到另一分支时，会明确提示当前已安装的是另一分支并显示 **切换到 vX.Y.Z…**，不会误报“已是最新”。
- **多版本选择**：**目标版本** 下拉列表同时整合 GitHub Releases（最新正式版）与 [`VERSIONS.md`](https://github.com/Yangcheng811/ThinkBook-16p-2025-G6-ADR-Hackintosh/blob/main/VERSIONS.md)（全部历史版本），支持升级最新版或随时回退任意历史版本。
- **查看更新日志**：点击左下角 **查看更新日志** 会打开独立分栏窗口，按 **全部版本 / 独显直连 / 混合双显** 浏览所有版本的精确更新时间、中英双语更新日志与 SHA-256（支持一键复制和一键选定该版本）。
- **一键安全更新流程**：点击 **自动更新 EFI / 安装 / 切换到…** 并确认后，应用将自动：
  1. 下载目标版本并强制校验 **SHA-256**（最新版校验 `ZIP SHA-256` + `EFI Tree SHA-256`，历史版校验确定性 `EFI Tree SHA-256`）。
  2. 解压校验 `EFI/BOOT/BOOTx64.efi`、`EFI/OC/OpenCore.efi` 的 UEFI PE32+ 文件头、`plutil -lint config.plist` 与核心 kext 完整性。
  3. 自动挂载 EFI 分区（若未挂载），并将现有 `EFI/BOOT` 与 `EFI/OC` 完整备份至 **`~/Documents/ThinkBookToolbox Backups/<时间戳>-efi-.../`**。
  4. 自动保留你原有的真实 **SMBIOS**（`SystemProductName`、`SystemSerialNumber`、`MLB`、`SystemUUID`、`ROM` 等）、启动语言（`prev-lang:kbd`）以及 `-v` 开关状态。
  5. **仅原子替换 `EFI/BOOT` 与 `EFI/OC`**（失败自动回滚），绝不触碰 `EFI/Microsoft`、`EFI/Lenovo` 等双系统目录。完成后重启即可引导新版 EFI。

#### ③ 选择本地 EFI 文件并严格校验 SHA-256
将 **安装来源** 切换为 **本地文件**，点击 **选择本地 EFI…** 选择任意本地 `.zip` 压缩包，后台立即同时核验：
1. **SHA-256 核验**（满足以下任意一项方可通过）：
   - 自动匹配全部 18 个官方版本的 `ZIP SHA-256` 或 `EFI Tree SHA-256`；
   - 自动读取同目录 `.sha256` 文件，或点击 **选择 .sha256…** 手动指定；
   - 在输入框手动粘贴 64 位 SHA-256。
2. **OpenCore 结构核验**：验证 PE32+ 引导文件、合法 `config.plist` 与核心驱动。
- **硬性安全拦截**：若 SHA-256 未核验/不匹配或结构不合法，安装按钮保持禁用，**拒绝安装**；点击安装时还会再次重算磁盘文件 SHA-256 后再执行备份、三码保留与替换。

#### ④ 全量硬件与驱动实时状态

向下滚动即可查看本机四大模块实时健康状态：

<p align="center">
  <img src="docs/screenshots/g6-adr-drivers-gpu-wifi.jpg" width="760" alt="显卡与 Wi-Fi 7 / 蓝牙 / 隔空投送实时状态" />
</p>
<p align="center">
  <img src="docs/screenshots/g6-adr-drivers-audio-platform.jpg" width="760" alt="音频与平台 / EC / 输入设备实时状态" />
</p>

- **显卡**：实时显示 `NullMoth`（`NVRM` / `NVAccel` / `NVRMFB` / `NVRMAGDC`）及混合双显下的 `RembrandtGfx`（独显直连 BIOS 模式下显示蓝色信息提示而非报错）。
- **Wi-Fi 7、蓝牙与隔空投送**：显示 `WTLWireless` 版本、MT7925 频宽与 ABI、`awdl0` 信道与频宽、`WTLWirelessBt` / `BlueToolFixup` / `LegionBtFix` 版本，以及 `BTLEAdvFixup` 实时广播与 IRK 管道计数。
- **音频**：显示声卡 `17AA:3E22`（ALC3287/ALC257）、`Lilu` / `AppleALC`、`Layout 18`、`SimpleHDA` 已发布音频引擎数与 `NMXAudio`（HDMI/DP 音频）。
- **平台、EC 与输入设备**：显示 `ThinkBookVPC`（含 `ACPI EC (CPUT/GPUT/FANS/FA2S)` 实时字段）、`ForgedInvariant`、`VirtualSMC` / `SMCBatteryManager`、`VoodooI2C` / `VoodooPS2`、`USBToolBox` / `NVMeFix` 等。

> **注**：在 Intel **ThinkBook 16p G4 IRH (`17AA:38AB`)** 上，「驱动」窗口会自动保留原版 G4 扬声器与内置麦克风驱动安装界面。

---

### 3. OpenCore 开机引导主题管理（内置 OpenCanopy Theme Studio + 橘雪莉主题）

在 **「驱动 → OpenCore 开机引导主题」** 或 **「设置 → 更新 → 开机主题」** 点击 **选择主题…** 即可直接启动内置的独立主题工具 **[OpenCanopy Theme Studio](https://github.com/Yangcheng811/OpenCanopy-Theme-Studio)**（打包在 `Contents/Helpers/OpenCanopy Theme Studio.app`；标题旁点 `?` 可随时查看安全机制与使用说明，切换完成后切回 Toolbox 自动刷新「当前主题」显示）：

<p align="center">
  <img src="docs/screenshots/g6-adr-theme-studio.jpg" width="760" alt="内置 OpenCanopy Theme Studio — 橘雪莉主题 16:10 完整预览" />
</p>
<p align="center">
  <img src="docs/screenshots/g6-adr-theme-wallpaper.jpg" width="720" alt="内置 OpenCanopy Theme Studio — 图片一键制作壁纸主题" />
</p>

- **16:10 完整预览与内置主题**：开箱即附带默认 **`GoldenGate`** 与 **2560×1600 16:10 HiDPI 二次元「橘雪莉（Tachibana Sherry）」主题**（GPL-3.0 独立仓库：[Tachibana-Sherry-OpenCore-Theme](https://github.com/Yangcheng811/Tachibana-Sherry-OpenCore-Theme)），提供无裁切 16:10 完整预览与一键切换。
- **✨ 图片一键制作壁纸主题 & 自定义导入**：支持任意本地图片一键裁切生成 2560×1600 HiDPI `Background.icns` 壁纸主题，并内附 3 步自定义主题导入教程，自动匹配浅色/深色文字反色（`DefaultBackgroundColor`）且自动拦截 `.efi` 等非主题文件。
- **全流程安全、备份还原与升级保留**：支持 `config.plist` 自动备份与一键还原，经 `plutil -lint` 校验后原子写入，**绝不修改 `.efi` 与 SMBIOS 三码**（不影响 UEFI Secure Boot）；后续通过 Toolbox 升级 OpenCore EFI 时自动保留 `EFI/OC/Resources/Image/Custom/` 目录及当前主题配置。

---

### 4. 一键切换 `-v` 啰嗦模式启动

在 **「驱动 → OpenCore EFI 与自动更新」** 或 **「设置 → 更新 → OpenCore EFI 更新」** 中均可直接切换 **以 `-v` 啰嗦模式启动** 开关（两端实时同步）：

- **真实状态检测**：同时读取已挂载 `config.plist` 与系统实时 `kern.bootargs` / `IODeviceTree:/options` NVRAM，未挂载 EFI 时也能准确显示当前 `-v` 状态。
- **精准词元与 NVRAM 覆盖**：仅增删独立 `-v` 词元，**绝不影响** `-vi2c-force-polling` 等其他参数；同步补齐 `NVRAM → Delete → boot-args`，确保关闭后重启立即生效、不残留跑码。
- **安全机制**：自动备份 `config.plist` 到 `文稿/ThinkBookToolbox Backups/`，通过 `plutil -lint` 与 SHA-256 校验后原子写入；外部在访达弹出/挂载 EFI 分区也会自动刷新挂载状态，提权后自动恢复窗口置顶。

---

### 5. 设置窗口（通用 / 键盘 / 显示 / 电池 / 更新）

点击主面板右下角齿轮图标（或按 `⌘,`）打开设置（共 5 个独立标签页，紧凑排版不遮挡程序坞）：

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-general.jpg" alt="设置 — 通用" /><br/><sub><b>通用</b></sub></td>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-keyboard.png" alt="设置 — 键盘" /><br/><sub><b>键盘与静音灯</b></sub></td>
  </tr>
  <tr>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-display.png" alt="设置 — 显示（出厂色彩校准）" /><br/><sub><b>显示与出厂 X-Rite 色彩校准</b></sub></td>
    <td align="center" width="50%"><img src="docs/screenshots/g6-adr-settings-battery.jpg" alt="设置 — 电池" /><br/><sub><b>电池健康与养护</b></sub></td>
  </tr>
</table>
<p align="center">
  <img src="docs/screenshots/g6-adr-settings-updates.png" width="460" alt="设置 — 更新（双 Beta 通道 / -v 开关 / 开机主题）" /><br/>
  <sub><b>更新（应用 & EFI 双 Beta 通道、-v 开关、开机主题快捷入口）</b></sub>
</p>

- **通用**：**登录时启动**、**启动时重新应用性能模式**、**随充电器切换性能模式**（拔电/插电分别记忆上次模式）、**面板外观**（自动 / 深色 / 浅色）。
- **更新**：
  - **应用更新**：独立开关 **自动检查应用更新** 与 **接收 Beta 版本更新**，查看当前版本并手动 **检查更新…**（内置 GitHub API 无限流自动回退）。
  - **OpenCore EFI 更新**（G6 ADR）：独立开关 **自动检查驱动 / EFI 更新** 与 **接收 Beta 版本 EFI 更新**、快捷切换 **以 `-v` 啰嗦模式启动**、快捷打开 **开机主题（选择主题…）** 与 **检查 EFI 更新…**（`VERSIONS.md` 内置 GitHub API Raw 自动兜底）。
- **键盘**：
  - **静音键与指示灯**：F1（扬声器静音）与 F4（麦克风静音，需配套 SSDT）状态灯与 macOS 同步。
  - **截屏键**：F10 区域截屏到剪贴板（会占用 `⌘⇧S`），PrtSc 打开系统截屏工具栏。
- **显示（出厂色彩校准）**：
  - 自动在已挂载的 Windows 分区查找联想每台出厂经 X-Rite 实测的校色文件（如 `TPLCD_1659_Default.icm`），校验屏幕型号（如 `CSW 1659`）并展示色准（平均 ΔE / 最大 ΔE）与测量亮度条件，支持一键安装、**选择文件…** 手动导入、**重新安装**或**关闭**恢复 macOS 默认描述文件。
  - macOS 原生色彩管理会自动将所有应用转换至该描述文件，无需联想 Windows 下的 sRGB / P3 / Adobe RGB 切换模式。
- **电池**：
  - 实时查看电量、充放电功率、电压与电流、容量、健康度、循环次数、电池温度与充电器功率（低功率充电器掉电提醒）。
  - **养护模式**：充到约 80% 停止充电以延长电池寿命（开启快充时会自动关闭养护模式）。
  - **快速充电**：加速充电。
  - **USB 常供电**：睡眠时继续为 USB 设备供电。

---

### 5. 桌面小组件与快捷键浮窗

- **桌面小组件（macOS 14+）**：在桌面空白处右键 → **编辑小组件…** → 搜索 **ThinkBook**，添加 *ThinkBook 状态* 小组件即可在桌面直接查看性能模式、温度、风扇与扬声器调校（需保持菜单栏应用运行）。
- **快捷键浮窗**：按下 `Fn + 空格`（背光）、`Fn + Esc`（Fn 锁定）、`Fn + Q`（性能模式）或 `F4`（麦克风静音）时，屏幕下方会自动弹出与 macOS 原生风格一致的液态玻璃提示浮窗。

---

### 6. 命令行工具 `tbctl`

打开 DMG 中的 `Command line` 文件夹，双击 `Install tbctl.command` 将 `tbctl` 安装到 `/usr/local/bin/tbctl` 后，可在终端直接控制全部功能：

```bash
# 查看硬件、性能模式、电池与电源设置
tbctl status

# 电池与键盘开关
tbctl conservation on|off
tbctl rapid on|off
tbctl usb on|off
tbctl fnlock on|off
tbctl kbd off|low|high|auto

# 性能模式（saving=电池节能, cooling=智能散热, extreme=极致性能）
tbctl perf saving|cooling|extreme

# 实时查看 EC 温度与风扇原始数据
tbctl ec [watch]

# 查看全套驱动状态 / 导出 Markdown 诊断报告
tbctl drivers
tbctl drivers --report

# 实时查看 RTX 5060 温度、功耗、频率、P-State 与显存（纯用户态）
tbctl gpu [watch [seconds]]

# 检查 GitHub OpenCore EFI 更新（支持指定 discrete / hybrid 分支）
tbctl efi-check [discrete|hybrid]

# 校验本地 EFI 压缩包的 SHA-256 与 OpenCore 结构
tbctl efi-verify /path/to/EFI.zip [expected-sha256]

# 查看或切换 OpenCore -v 啰嗦模式启动
tbctl verbose [on|off]

# 查看或切换 OpenCore 开机引导主题（golden-gate / tachibana-sherry / 自定义目录）
tbctl theme [status | set golden-gate|tachibana-sherry | import <dir>]

# RTX 5060 视频绿屏修复（nvrm610.conf）状态检测与一键开关
tbctl nvdec-fix [status|on|off]

# 出厂 X-Rite 色彩校准（自动查找 Windows 分区 TPLCD_*_Default.icm）
tbctl color [install [file.icm] | off]

# 查看或设置 Fn+Q 事件位（G6 ADR 默认自动启用 bit 0）
tbctl fnq-bit [0-15|off]
```

---

## 常见问题排查

- **提示「驱动未加载」**：确认 `EFI/OC/Kexts/ThinkBookVPC.kext` 已在 `config.plist → Kernel → Add` 启用并重启，且已停用 `YogaSMC.kext`。
- **无温度或风扇读数**：确保 EFI 中的 `ThinkBookVPC.kext` 为 `v1.2.0` 或更高版本（G6 ADR 需 `v1.3.0`+）。
- **扬声器调校提示缺少权限**：点击界面中的 **重新请求**，在 *系统设置 → 隐私与安全性 → 录屏与系统录音* 中允许 **ThinkBook Toolbox**（应用更新后若开关看起来仍是打开状态，关闭再重新打开一次即可）。
- **电池信息为空**：确认 EFI 已加载 `VirtualSMC.kext` 与 `SMCBatteryManager.kext`。
- **更新 EFI 后想回退**：所有历史版本均可在「驱动」页面在线回退，同时每次修改前的完整旧 EFI 已保存在 `~/Documents/ThinkBookToolbox Backups/`。
- **出现异常想彻底还原**：从 `config.plist` 移除 `ThinkBookVPC.kext`（如需则重新启用 `YogaSMC.kext`）后重启即可。

---

## 从源码编译

需要 Xcode 16 或 Xcode Command Line Tools（macOS 13+）：

```bash
bash build.sh       # 编译输出 dist/ThinkBookVPC.kext、dist/ThinkBookToolbox.app、dist/tbctl
bash make-dmg.sh    # 打包输出 dist/ThinkBookToolbox-<版本>.dmg 与 .sha256
```

- 技术细节与逆向文档见 [docs/details.md](docs/details.md) 与 [docs/vantage-reverse-engineering.md](docs/vantage-reverse-engineering.md)。
- `ThinkBookVPC.kext` 仅允许白名单内的联想标准固件调用，对 EC 传感器保持只读访问，绝不直接写入 EC 寄存器。

## 贡献者与致谢

- **[@pandariayu](https://github.com/pandariayu)** — `thinkbook-toolbox` 原作者（ThinkBook 16p G4 IRH 原生控制中心与 `ThinkBookVPC.kext` 架构）
- **[@Yangcheng811](https://github.com/Yangcheng811)** — ThinkBook 16p 2025 G6 ADR (`21U0`) 适配维护与实机验证
- **Google Antigravity（Gemini 反重力）** — 协作完成 G6 ADR AMD EC0 适配、专属驱动监控页、OpenCore EFI 自动更新器、`-v` 开关、开机引导主题管理与中英双语文档

### 内置主题许可说明（GPL-3.0）

应用内通过内置助手 `Contents/Helpers/OpenCanopy Theme Studio.app`（独立仓库 [Yangcheng811/OpenCanopy-Theme-Studio](https://github.com/Yangcheng811/OpenCanopy-Theme-Studio)）随包分发的 OpenCore 开机引导主题 **`TachibanaSherry`（橘雪莉）**（源码 `assets/Themes/TachibanaSherry/`，应用内 `Contents/Helpers/OpenCanopy Theme Studio.app/Contents/Resources/resources/themes/TachibanaSherry/`，独立仓库 [Yangcheng811/Tachibana-Sherry-OpenCore-Theme](https://github.com/Yangcheng811/Tachibana-Sherry-OpenCore-Theme)）作为独立资源目录随应用分发，单独遵循 **GNU General Public License v3.0 (GPL-3.0)** 开源协议（完整 `LICENSE` 与 `CREDITS.md` 均已保留在目录内）：
- **上游 GRUB 主题原作者**：`ylhcq` — [Tachibana_Sherry_Fedora_Grub_theme](https://github.com/ylhcqN/Tachibana_Sherry_Fedora_Grub_theme) / [GNOME-Look #2369430](https://www.gnome-look.org/p/2369430)
- **角色版权**：橘雪莉（Tachibana Sherry）出自《魔法少女的魔女审判》（*Mahou Shoujo no Majo Saiban*），© Acacia

---

本项目与联想（Lenovo）无关，使用风险自负。

<a href="https://www.star-history.com/#pandariayu/thinkbook-toolbox&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date&theme=light" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=pandariayu/thinkbook-toolbox&type=Date" />
  </picture>
</a>
