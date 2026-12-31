# AHU 校园网助手 v1.0.22

本版本推出**单文件 `.exe` 安装程序**，并完成全链路无黑框图形化卸载升级：下载单个 `.exe` 双击即可直接安装、升级或卸载，告别下载压缩包、手动解压与点击 `安装.cmd` / `卸载.cmd`。

## 快速下载与安装

- **普通用户（推荐）**：直接下载下方 Assets 中的 **`AHU-Campus-Helper-Windows-v1.0.22-Setup.exe`**，双击打开中文 Fluent 安装向导即可完成安装或覆盖升级（无需解压，无需管理员权限）。
- **已安装旧版用户**：可直接通过应用内「检查更新 → 立即更新」原地升级，或下载上述单文件 `-Setup.exe` 直接覆盖升级，均自动保留已有校园网账号、加密 Wi-Fi 配置与全部设置。

## 主要内容

- **单文件自包含安装程序（`-Setup.exe`）**：
  - 新增基于系统内置 .NET Framework 4.8 的原生单文件引导器 `SetupBootstrapper.cs`，内嵌经 SHA-256 校验的正式程序包并嵌入 Win32 `asInvoker` 与 Per-Monitor V2 DPI 清单（不触发管理员 UAC 提权弹窗）
  - 双击 `AHU-Campus-Helper-Windows-v1.0.22-Setup.exe` 自动核验内置包完整性并安全解压至隔离临时目录（含路径越界与重解析点拦截），无控制台黑框直接启动原版中文 Fluent 安装向导，向导关闭后自动彻底清理临时文件
  - 保留同步生成 `AHU-Campus-Helper-Windows-v1.0.22.zip` 与 `.zip.sha256`，确保 `v1.0.19`–`v1.0.21` 已安装版本的应用内一键升级与自动化脚本部署继续完全兼容
  - 支持通过 `-Setup.exe` 透传静默/命令行参数（如 `-Quiet`、`-NoWizard` 等）并完整桥接标准输入输出流
- **全链路纯图形卸载与统一入口**：
  - Windows「设置 → 应用 → 已安装的应用」中的卸载入口（`UninstallString`）与开始菜单「卸载 AHU 校园网助手」快捷方式全部升级为直接调用图形向导 `CampusSetup.exe -Uninstall`，彻底消除命令行黑框闪烁（同时保留 `QuietUninstallString` 静默卸载及对旧版入口的归属识别兼容）
  - 全新安装不再往安装目录写入 `卸载.cmd`；从旧版本原地升级时自动清理经归属核验的旧版 `卸载.cmd`（若升级失败可自动无损回滚恢复）
  - 再次运行单文件 `-Setup.exe` 检测到已有安装时，向导左下角新增 **「卸载已安装版本」** 入口，一键切入暖琥珀色 Fluent 卸载向导——一个 `.exe` 完整覆盖安装、升级、迁移与卸载

## 验证

- Windows PowerShell 5.1 全量回归（10/10 套件）：2,534 项断言 + 独立签名与单文件引导器校验 + `CampusTray.exe -SelfTest` 全部通过，0 失败
  - 新增单文件 `Setup.exe` 打包校验、`asInvoker` 清单检测、`-BootstrapSelfTest` 临时目录自清理、直接全新安装、旧版原地升级清理 `卸载.cmd` 与升级 ARP 入口、向导内切入安全卸载等全链路测试
- 单文件安装程序：`AHU-Campus-Helper-Windows-v1.0.22-Setup.exe`（1,191,936 字节，嵌入版本 `1.0.22`）
  - SHA-256：`e716bdaf7384edd9859c03c68ebe95d7478939b026c678928aae673f2b3a3e41`
- 离线压缩包（供旧版应用内一键更新与脚本使用）：`AHU-Campus-Helper-Windows-v1.0.22.zip`（1,042,732 字节，30 个白名单文件，嵌入版本 `1.0.22`）
  - SHA-256：`3f8d156374ab4acb38443d558b972bfcd9fcb06a913990c0635ef4ab86ea10ab`

真实校园网认证、真实 WebView2 会话、跨用户 UAC、硬件网络切换、真实 GitHub 跨版本一键升级与长期运行观察仍需在目标设备上单独验收。
