<h1 align="center">
  <a href="https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows"><img src="docs/assets/icon.png" alt="AHU 校园网助手" width="56" valign="middle" /></a>&nbsp; AHU 校园网助手
</h1>

<p align="center">
  <a href="https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest"><img src="https://img.shields.io/github/v/release/ZhangShuo-Master/AHU-Campus-Helper-Windows?style=flat&amp;label=Release&amp;color=0067C0" alt="Latest Release" /></a>
  <a href="https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases"><img src="https://img.shields.io/github/downloads/ZhangShuo-Master/AHU-Campus-Helper-Windows/total?style=flat&amp;label=Downloads&amp;color=0067C0" alt="Total Downloads" /></a>
  <a href="https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows"><img src="https://img.shields.io/github/stars/ZhangShuo-Master/AHU-Campus-Helper-Windows?style=flat&amp;label=%E2%98%85&amp;color=0067C0" alt="GitHub Stars" /></a>
  <img src="https://img.shields.io/badge/Windows%2010%20%7C%2011-0067C0?style=flat" alt="Windows 10 / 11" />
</p>

<h2 align="center">装上就忘掉校园网登录页</h2>

<p align="center">
  专为安徽大学（AHU）Windows 10/11 打造的轻量原生校园网自动连接助手。<br />
  开机自动认证、断网与休眠唤醒自动重连、校园 Wi-Fi 辅助恢复、多账号加密管理、应用内一键更新——免管理员权限，静默驻留系统托盘。
</p>

<h3 align="center">
  <a href="https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest"><ins>下载最新版本</ins></a>
  &nbsp;·&nbsp;
  <a href="#安装与升级"><ins>安装指南</ins></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/issues"><ins>反馈问题 →</ins></a>
</h3>

---

## 核心特性

<table>
<tr>
<td width="50%" valign="top">

### 断网与唤醒自动重连

开机、睡眠唤醒或校园网掉线后自动检测并完成网页认证。仅在确认未认证且无法访问公共互联网时提交登录；密码被拒时自动暂停，避免反复试错。

</td>
<td width="50%" valign="top">

### 校园 Wi-Fi 辅助恢复

目标网络聚焦校园 Wi-Fi（`ahu.portal` 与 `ahu.dot1x`，自动过滤家庭路由器与手机热点），断网时自动重连并可按需开启「无宽带时自动打开 Wi-Fi」。即使 Windows 忘记该网络，也能通过本地加密副本临时连回，不污染系统配置。

</td>
</tr>
<tr>
<td width="50%" valign="top">

### 多账号与双网络独立管理

在「账号管理」中分别为 `ahu.portal / 校园有线网`（Dr.COM 网页认证）与 `ahu.dot1x`（802.1X 无线认证）保存独立账号密码，两套凭据互不影响；`ahu.dot1x` 凭据保存后自动以当前用户权限同步至 Windows 无线配置（免管理员权限）。所有密码均由当前 Windows 用户的 DPAPI 加密保存，默认遮挡且不写入日志或诊断报告。

</td>
<td width="50%" valign="top">

### 检测频率自由调节

内置「节能 / 均衡 / 快速」三档预设，也可精细自定义 Wi-Fi、校园网状态与公共互联网检测间隔，保存后即时生效，无需重启助手。

</td>
</tr>
<tr>
<td width="50%" valign="top">

### 应用内一键更新

正式版每天自动检查 GitHub 官方发布并桌面提醒。用户确认后校验发布者、SHA-256 与安装包完整性，一键原地升级并保留全部账号设置，失败自动无损回滚。

</td>
<td width="50%" valign="top">

### 透明记录与干净卸载

内置最近 500 条脱敏连接记录，方便排查掉线与重连过程。通过 Windows「已安装的应用」或卸载向导即可彻底清理，也可选择保留账号与设置以便重装。

</td>
</tr>
</table>

---

## 安装与升级

1. **下载单文件安装程序（推荐）**：打开 [官方最新发布页](https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest)（`https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest`），在 **Assets** 中下载 **`AHU-Campus-Helper-Windows-v<版本号>-Setup.exe`**（可选同时下载同名 `.sha256` 校验文件）。
2. **双击直接安装**：双击下载好的 **`Setup.exe`** 即可直接打开中文 Fluent 图形安装向导——**无需手动解压，无需点击 `.cmd`，无需管理员权限**。支持自选安装位置（含 D 盘、中文与空格路径）、原地升级或从旧路径迁移，全程自动保留已有账号与设置，向导关闭后自动清理临时文件。
   > 若首次下载运行遇到 Windows SmartScreen 提示，核对来自本官方仓库（或核验 `.sha256`）后点击「更多信息 → 仍要运行」即可。也同时提供离线压缩包 `AHU-Campus-Helper-Windows-v<版本号>.zip` 供旧版应用内一键升级或脚本部署使用。
3. **保存校园网账号**：安装完成后打开主窗口（或右键右下角托盘图标），进入 **「账号管理」** 保存你的校园网账号和密码即可。

> [!WARNING]
> **请勿下错源码包**：不要点击仓库右上角的 `<> Code -> Download ZIP`，也不要下载 Release 底部的 `Source code (zip / tar.gz)`。源码包不含已编译程序，无法直接安装。

- **运行环境**：Windows 10 / 11（基于系统内置 PowerShell 5.1 与 .NET Framework 4.8，免管理员权限）；网页登录需要 Microsoft Edge WebView2 运行时（Windows 11 默认自带）。
- **软件更新**：已安装正式版可在托盘右键菜单或 **设置 → 启动与通知** 中点击 **「检查更新」**，发现新版本后点击 **「立即更新」** 确认即可原地升级，也可选择 **「仅下载安装包」** 手动安装。
- **安全卸载（全程图形界面，无需点击 `.cmd`）**：可通过以下任一入口直接打开 Fluent 安全卸载向导：
  1. 在助手 **应用设置** 页面底部点击 **「打开卸载向导」**；
  2. 在 Windows **设置 → 应用 → 已安装的应用** 中找到「AHU 校园网助手」点击 **「卸载」**；
  3. 在开始菜单中点击 **「卸载 AHU 校园网助手」**；
  4. 再次双击 **`AHU-Campus-Helper-Windows-v<版本号>-Setup.exe`**，点击左下角 **「卸载已安装版本」**（或双击安装目录中的 `CampusSetup.exe`）。
  默认彻底清理程序、账号、Wi-Fi 副本、配置、日志、缓存与升级备份；也可切换保留模式以留存当前账号与设置（历史备份中的旧凭据副本仍会清除）。

---

## 日常使用说明

- **主窗口操作**：「登录校园网」随时可手动提交一次认证并原样展示学校认证页提示；「检测校园网」只查状态不提交；「重试校园 Wi-Fi」只连无线网不提交账号密码。
- **公共互联网检测**：用于判断当前网络是否已能直接访问普通互联网，不代表校园网认证状态。
- **自动更新节奏**：后台服务运行且公共互联网可用约 2 分钟后，每 24 小时检查一次官方正式版（失败冷却 6 小时）；可在设置中关闭自动检查，手动「检查更新」不受间隔限制。
- **隐私与安全边界**：生产认证端点固定为校内 `172.16.253.3`（不可通过配置篡改），通过独立 WebView2 隐私窗口提交且禁用代理与浏览器密码保存；本地日志仅写脱敏事件，不包含账号、密码、Wi-Fi 名称、IP 或请求正文。

---

## 详细参考与开发文档

<details>
<summary><strong>检测间隔预设与高级参数</strong></summary>

首次安装默认使用 **均衡** 模式，修改任意数值自动切为「自定义」，随时可点「恢复默认」还原。

| 常规项目（秒） | 节能 | 均衡 | 快速 |
|---|---:|---:|---:|
| Wi-Fi 开关检测 | 30 | 10 | 5 |
| Wi-Fi 连接检测 | 30 | 15 | 5 |
| 有线网络及宽带检测 | 60 | 30 | 15 |
| 校园网认证状态检测 | 120 | 30 | 15 |
| 公共互联网连通性检测 | 600 | 180 | 60 |
| 网络变化后等待 | 3 | 2.5 | 1 |
| 自动打开 Wi-Fi 延时 | 0 | 0 | 0 |
| Wi-Fi 首次失败重试 | 120 | 60 | 30 |
| 登录首次失败重试 | 120 | 60 | 30 |

| 高级项目（秒） | 默认值 | 可调范围 |
|---|---:|---:|
| Wi-Fi 开启确认间隔 | 2 | 1–10 |
| Wi-Fi 开启超时 | 15 | 5–60 |
| Wi-Fi 最大重试间隔 | 240 | 60–1800 |
| 登录最大重试间隔 | 900 | 60–3600 |
| 请求超时 | 10 | 3–60 |
| 开机等待网络 | 120 | 15–600 |
| 后台心跳 | 15 | 5–60 |
| 主界面刷新 | 5 | 2–60 |

</details>

<details>
<summary><strong>开发者：从源码构建、测试与发布打包</strong></summary>

**构建全部组件**（输出 `CampusNetwork.Core.dll`、`CampusPortal.exe`、`CampusTray.exe`、`CampusSetup.exe`）：

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-All.ps1
```

**运行全量隔离回归测试**（仅使用临时目录、合成 DPAPI 凭据与 `127.0.0.1` 回环模拟，不触碰真实凭据或系统设置）：

```powershell
pwsh.exe -NoProfile -NonInteractive -File .\Test-All.ps1 -IncludePowerShell7
```

单独测试在线更新下载校验可运行 `.\tests\ReleaseUpdates.Tests.ps1 -Live`。实网只读探针与完整验收流程请参考 [docs/验收指南.md](docs/验收指南.md)。

**打包正式发布产物**（同时输出单文件安装程序 `dist\AHU-Campus-Helper-Windows-v<版本>-Setup.exe` 与离线包 `dist\AHU-Campus-Helper-Windows-v<版本>.zip` 及各自 `.sha256`）：

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Package-Release.ps1 -Version 1.0.23
```

**维护者发布要求（供普通用户下载与应用内一键升级核验）**：
- 须由官方维护账号 `ZhangShuo-Master`（GitHub 数字 ID `279239150`）在官方仓库发布非草稿、非预发布 Release，Tag 为 `vX.Y.Z`，并同时上传单文件安装程序 `AHU-Campus-Helper-Windows-vX.Y.Z-Setup.exe` + `.exe.sha256`，以及离线包 `AHU-Campus-Helper-Windows-vX.Y.Z.zip` + `.zip.sha256`（供已有安装执行应用内一键升级校验）。
- 如需独立 RSA-SHA256 发布验签，可在打包时传入 `-SigningCertificate $cert`，并额外上传生成的 `.zip.sha256.sig`（及 `.exe.sha256.sig`）。

**开发者隔离安装命令**：

```powershell
Import-Module .\src\CampusInstall.psm1
Install-CampusAutoLogin -SourceRoot .\src -RootPath "$env:TEMP\AHUCampusHelper-Dev"
```

</details>

<details>
<summary><strong>AI Agent 协助安装与卸载规范（及 CLI 参数 / 退出码）</strong></summary>

当用户委托 AI Agent 协助获取、安装、升级或卸载本项目时，必须遵守以下边界：

1. **仅获取官方正式版**：仅查询官方仓库 `ZhangShuo-Master/AHU-Campus-Helper-Windows`（`https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest` 或 API `releases/latest`），核验 `draft == false`、`prerelease == false` 且 `tag_name` 符合 `^v(\d+\.\d+\.\d+)$`。严禁使用 `Code -> Download ZIP`、分支归档或 `Source code` 压缩包。
2. **精确匹配附件与校验 SHA-256**：
   - 交互安装推荐下载同版本单文件安装程序 `AHU-Campus-Helper-Windows-v<版本>-Setup.exe` 与 `.exe.sha256`，使用 `Get-FileHash -Algorithm SHA256` 严格核验一致后启动；
   - 脚本/离线解包方式可下载 `AHU-Campus-Helper-Windows-v<版本>.zip` 与 `.zip.sha256`，严格核验一致并完整解压，确认存在 `scripts\CampusSetup.exe`、`scripts\Install-Release.ps1`、`scripts\Uninstall-Release.ps1` 及完整 `payload\`；任何不一致立即中止。
3. **禁止盲跑与暴力删除**：严禁直接执行远程脚本（如 `iwr ... | iex`）或未经用户确认静默改机；升级/迁移前禁止手工删除原目录、`credential.xml`、`config.json` 或 `wifi-target.bin`；卸载时禁止使用 `Remove-Item -Recurse -Force` / `rmdir /s /q` 暴力删目录，必须调用正式卸载入口并先与用户确认是否保留账号与设置。

**常用命令行参数**（`scripts\Install-Release.ps1` / `scripts\Uninstall-Release.ps1`）：
- 安装：`-Wizard` | `-NoWizard` | `-Quiet` | `-ParentDirectory <父目录>` | `-InstallRoot <目录>` | `-MigrateFrom <原目录>` | `-OneClickUpgrade -UpgradeTarget <目录> -PreserveExistingSystemEntries`
- 卸载：`-Wizard` | `-NoWizard` | `-Quiet` | `-Complete` | `-KeepAccountAndSettings` | `-KeepLogs` / `-RemoveLogs` | `-NoShortcuts` | `-NoUninstallEntry`

**稳定退出码**：

| 退出码 | 错误码 | 含义 |
|---:|---|---|
| `0` | — | 成功，或用户主动取消 |
| `10` | `SOURCE_TREE_DETECTED` | 误在源码仓库或源码压缩包中运行 |
| `11` | `INCOMPLETE_RELEASE_PACKAGE` | 安装包未完整解压或必需组件缺失 |
| `12` | `OWNERSHIP_CONFLICT` / `INVALID_PARAMETER_OR_CONFLICT` | 路径非法、参数冲突、目录或入口归属冲突 |
| `13` | `PROCESS_OR_FILE_IN_USE` / `INSTALL_CONCURRENT_BUSY` | 进程未退出、文件被占用或并发安装卸载中 |
| `14` | `ACCESS_DENIED_OR_ELEVATED` | 高权限进程拦截、重解析点/符号链接拦截或权限不足 |
| `15` | `PREREQUISITE_OR_CREDENTIAL_ERROR` | 运行环境不满足、磁盘空间不足或凭据无法解密 |
| `1` | `INSTALL_FAILED` / `UNINSTALL_FAILED` | 其他未预期错误 |

</details>
