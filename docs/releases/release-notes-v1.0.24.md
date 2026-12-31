# AHU 校园网助手 v1.0.24

本版本升级应用内更新器，正式支持 **单文件安装程序（`-Setup.exe`）与离线压缩包（`.zip`）双通道检测、下载与一键原地升级**：优先识别官方 `-Setup.exe` + `.exe.sha256` 完成纯只读内嵌包提取与升级，同时完整兼容回退 `.zip` + `.zip.sha256` 通道。本次发布同步提供两套正式资产，确保 `v1.0.19`–`v1.0.23` 存量旧版用户可一键平滑升级至 `v1.0.24`，升级后的客户端在未来版本即可仅凭 `-Setup.exe` 完成应用内一键升级。

## 快速下载与安装

- **普通用户（推荐）**：直接下载下方 Assets 中的 **`AHU-Campus-Helper-Windows-v1.0.24-Setup.exe`**，双击打开中文 Fluent 安装向导即可完成安装或覆盖升级（无需解压，无需管理员权限）。
- **已安装旧版用户**：可直接通过应用内「软件更新 → 立即一键更新」原地升级，或下载上述单文件 `-Setup.exe` 直接覆盖升级，均自动保留已有校园网账号（含 `ahu.portal` 与 `ahu.dot1x`）、加密 Wi-Fi 配置与全部设置。

## 主要内容

- **双通道应用内更新器（优先 `-Setup.exe`，兼容回退 `.zip`）**：
  - [ReleasePackage.cs](https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/blob/main/src/Tray/ReleasePackage.cs) 新增 `ReleaseAssetKind`（`SetupExe` / `Zip`）双通道选择逻辑：检测 GitHub 官方正式版时优先匹配 `AHU-Campus-Helper-Windows-v<版本号>-Setup.exe` + `.exe.sha256`（若客户端内置发布签名公钥，则强制校验 `.exe.sha256.sig`），若该通道缺失则自动回退至传统 `.zip` + `.zip.sha256` 通道
  - 新增纯只读 ECMA-335 PE/CLI 元数据资源解析器（`TryLocateEmbeddedResource`）：在不执行下载的 `-Setup.exe`、不调用 `Assembly.Load` 加载程序集的前提下，先核验 GitHub 发布者数字 ID、SHA-256、可选 RSA 发布签名、PE/CLR 结构与外层二进制版本号，再直接只读定位并提取内置 `AHU.CampusHelper.ReleasePackage.zip` 资源流
  - 提取后的内置程序包继续通过与 `.zip` 通道完全一致的安全隔离流水线：Zip-Slip 路径穿越与 Windows 保留设备名拦截、Zip-Bomb 单文件/总量/条目数上限保护、30 项白名单组件完整性校验、内层 `CampusSetup.exe` PE 校验、内层 `CampusTray.exe` 二进制版本号防降级校验，以及外部无损回滚原地升级
- **更新界面与下载指引适配**：
  - 「软件更新」页面与更新弹窗自动识别当前通道为「单文件安装程序」或「离线安装包」；选择「仅下载安装包」保存 `-Setup.exe` 并写入 NTFS `Zone.Identifier`（`ZoneId=3`）后，直接提示双击安装程序升级（`.zip` 通道仍提示完整解压后运行 `安装.cmd`）
  - 同步更新 `release/使用说明.txt` 与安装器默认版本号至 `1.0.24`

## 验证

- Windows PowerShell 5.1 全量回归（10/10 套件）：2,584 项断言 + 独立签名与单文件引导器校验 + `CampusTray.exe -SelfTest` 全部通过，0 失败
  - `ReleaseUpdates.Tests.ps1` 扩展至 179 项断言：覆盖纯只读 PE 内嵌 ZIP 逐字节还原校验、双通道优先 `-Setup.exe`、缺 `.exe.sha256` 自动回退 `.zip`、纯 `-Setup.exe`（无 `.zip`）下载与一键暂存、签名/伪造签名拦截、非 PE/缺资源/外层版本不匹配/内层降级/内嵌 Zip-Slip 拦截，以及直连 GitHub 实网 `-Setup.exe` 下载与暂存验签
- 单文件安装程序：`AHU-Campus-Helper-Windows-v1.0.24-Setup.exe`（1,211,392 字节，嵌入版本 `1.0.24`）
  - SHA-256：`2e11b6255af2b22b7464f321ba7340d3daafcb5266192ab59f32fb106734f6b2`
- 离线压缩包（供 `v1.0.19`–`v1.0.23` 应用内一键升级及脚本使用）：`AHU-Campus-Helper-Windows-v1.0.24.zip`（1,062,261 字节，30 个白名单文件，嵌入版本 `1.0.24`）
  - SHA-256：`109880cfbc9eaca4621d19c6b2240c6d8c2f07ad826b5657a451f9ad5c87fd42`

真实校园网各校区认证、跨用户 UAC、真实 GitHub 跨版本一键升级与长期运行观察仍需在目标设备上持续验证。
