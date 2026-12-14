# AHU 校园网助手 Windows 版

面向 Windows 10/11、当前用户、固定 Dr.COM Portal 的 PowerShell 5.1 / .NET Framework 4.8 项目。包含开机一次认证、无界面 Worker、WPF 托盘、辅助 WLAN 重连、隔离安装升级与诊断。生产端点固定为 `172.16.253.3`，不能通过配置替换。

## 下载安装

从 [最新发布页](https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest) 下载 `AHU-Campus-Helper-Windows-v*.zip`，完整解压后双击 `安装.cmd`。左键单击系统托盘中的校园网助手图标打开主窗口，右键单击打开快捷菜单。首次使用时，在“账号管理”中保存校园网账号和密码。

## Windows 忘记校园 Wi-Fi 后继续重连

在“设置 → 校园 Wi-Fi”中选择已保存的目标网络，勾选“断网时自动尝试连接校园 Wi-Fi”，保存设置。开启后台自动登录并保持助手运行。助手仅为选中的网络保存一份加密连接配置。升级时，若已启用此功能且目标仍保存在 Windows 中，后台会自动保存该配置。

Windows 忘记该网络后，助手会在没有其他有效连接时尝试使用临时配置，沿用原网络的名称和安全设置，不把它重新加入 Windows 已知网络列表。打开“连接记录”可查看临时配置使用情况。若还希望自动打开已关闭的 Wi-Fi 开关，请同时勾选“无宽带时自动开启 Wi-Fi”，并可按需设置“Wi-Fi 关闭后的自动开启时间”（默认立即开启，可选 5/15/30/60 秒或自定义 0–3600 秒；旧配置缺省按 0 秒处理）。外部手动恢复 Wi-Fi 后，后台状态文件与连接记录会同步更新，无需手动点击重试。

若 Windows 和助手都没有该网络配置，请先在 Windows 中连接一次，然后重新保存助手设置。信号、系统权限及网络安全配置仍会影响连接。关闭自动重连或清空目标网络并保存可删除助手的当前副本。卸载时会清理该副本。副本使用当前 Windows 用户的 DPAPI 加密，存放在安装目录的 `wifi-target.bin`，不请求明文 Wi-Fi 密钥，不随安装包或诊断报告导出。

## 掉线后如何重试

Wi-Fi 已连接但无法上网时，助手会复查校园网是否明确未登录。开启自动登录且满足登录条件后，首次检测到掉线就会尝试登录。若未收到明确回复，会先等待 15 秒复查，避免重复提交。复查仍未登录时按设置间隔自动重试，也可直接点击“登录校园网”提前尝试。检测到可以上网后，助手会清除这次掉线的失败计数和自动重试等待。能上网不代表已确认校园网登录成功。

“检测校园网”只检查状态。“重试校园 Wi-Fi”用于无线网络断开时重新连接，不会直接提交账号密码。若校园网明确拒绝登录，自动登录会暂停，请核对账号和密码。

手动检测或重连 Wi-Fi 时，已到期的自动检查会在操作完成后尽快补跑。若系统时间向前回调，助手会等待最多 15 秒防止重复提交。托盘提示会区分等待确认和等待重试。独立脚本 `Invoke-CampusAuthentication.ps1` 可提前重试，但不会自动解除账号被拒绝后的暂停。

## 查看连接记录

在主窗口的“运行概况”旁点击“连接记录”，也可以右键托盘图标选择“连接记录”。窗口按本地时间倒序显示最近 500 条记录。按网络检测、Wi-Fi、校园网认证或助手筛选，选中后可按 Ctrl+C 复制。

排查掉线时，可以先看何时检测到 Wi-Fi 关闭、助手何时请求打开及 Windows 何时确认开启。随后查看是否发起连接、取得网络地址、检测到校园网未认证、提交登录以及后续是否确认在线。Windows 受理连接请求时仍需等待网络就绪。遇到宽带占用、飞行模式、登录被拒绝或响应超时等情况，记录中也会显示跳过或等待的原因。

记录区分自动、开机和手动操作。检测时间代表助手观察到变化的时间，与实际切换开关的时刻可能相差一个巡检周期。相同状态的例行检测会合并，实际重试逐次记录。升级后开始生成记录，不回填旧版历史。

记录保存在安装目录下的 `campus-activity.log` 及其轮转文件中，时间以 UTC 存储。可在“设置”的高级选项调整保留天数和文件大小，默认 14 天、单文件 5 MB。记录不含账号、密码、Wi-Fi 名称、网络地址或请求内容。

## 构建

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-All.ps1
```

输出：
- `src\bin\CampusNetwork.Core.dll`：路由、限定源地址 HTTP、Windows 事件、WLAN 进程封装。
- `src\Tray\CampusTray.exe`：Windows 原生风格 WPF 托盘与状态/账号/设置界面，常用托盘入口分组与日常中文反馈、折叠故障排查与日志导出、支持心跳宽限、PID/启动时间核验、限频重启和停止 ACK。
- WLAN 使用原生 `wlanapi.dll` 与 `rasapi32.dll`，优先使用 Windows 已保存配置，缺失时可使用助手为所选网络保存的临时连接配置。用户可开启“无宽带时自动开启 Wi-Fi”。虚拟网卡过滤、宽带和飞行模式保护仍然生效。

托盘自检（隔离安装后可加 `-ReportPath` 输出根目录核对 JSON）：

```powershell
.\Tray\CampusTray.exe -SelfTest -ReportPath .\tray-report.json
```

## 隔离回归

```powershell
pwsh.exe -NoProfile -NonInteractive -File .\Test-All.ps1 -IncludePowerShell7
```

测试只使用临时目录、合成 DPAPI 凭据和 `127.0.0.1` 回环模拟 Portal，不读取真实凭据、不提交真实认证、不修改网络/电源/旧任务。覆盖协议解析、路由与源绑定、认证事务、Worker 事件与命令、WLAN 策略、安装回滚、日志脱敏和托盘构建。

## 离线发布包

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Package-Release.ps1
```

输出位于 `dist\AHU-Campus-Helper-Windows-v1.0.13.zip` 及同名 `.sha256` 校验文件（可传 `-Version` 指定版本号）。发布包内含已构建好的 `CampusNetwork.Core.dll`、`CampusTray.exe`、运行脚本、`安装.cmd`、`卸载.cmd` 和 `使用说明.txt`，不包含任何真实凭据、账本或私有日志。

普通用户解压后直接双击 `安装.cmd` 即可完成安装，无需拉取源码、手动修改执行策略或手工编译：
- 默认全新隔离安装到 `%LOCALAPPDATA%\AHUCampusHelper`（任务名 `AHUCampusHelper`，自启项 `AHUCampusHelperTray`），不改动旧版 `%LOCALAPPDATA%\CampusAutoLogin` 及旧任务。
- 如需原地迁移旧版，需在安装提示中显式选择并输入 `YES` 确认，程序会先核验旧任务与快捷方式归属、在受限目录备份并验证凭据兼容，失败自动回滚。
- 卸载请双击安装目录或解压包中的 `卸载.cmd`，仅移除经归属核验的任务、自启项、程序文件、凭据与本工具备份目录，默认保留日志且不触碰无关文件与 WLAN 配置。

## 隔离安装（开发者命令）

```powershell
Import-Module .\src\CampusInstall.psm1
Install-CampusAutoLogin -SourceRoot .\src -RootPath "$env:TEMP\CampusAutoLogin-Isolated"
```

默认不注册任务、不写自启动。只有显式 `-RegisterTask` 才操作名为 `CampusAutoLogin` 的任务；归属不明则拒绝。升级保留无关文件并在失败时恢复备份。卸载默认保留日志，`-RemoveLogs` 才删除日志；备份中的凭据会被清理。

## 正式运行

1. 在目标校园网内构建并隔离安装。
2. 通过托盘“账号管理”保存本人授权的校园网账号和密码。密码由 Windows 当前用户的 DPAPI 加密保存，界面默认遮挡。点击密码右侧的眼睛可查看已保存或正在输入的密码，再次点击或切换到其他窗口即可隐藏。
3. 托盘启动后台自动连接（Worker）；需要系统登录时运行一次校园网登录时由安装程序显式注册登录任务。
4. 状态与独立心跳位于安装目录 `worker-state.json` / `worker-state.json.heartbeat.json`。
5. 命令通过 `command.json` 单在途提交，必须匹配当前 `instanceId`；旧实例、过期、重复命令不会操作新实例。

## 安全与边界

- 不使用代理、不跟随重定向；HTTP 请求绑定锁内复核的源 IPv4，响应有超时和 64 KiB 上限。
- 每轮最多提交一次，先原子写未决记录再发送；拒绝持久暂停，结果不明先查状态。
- 日志仅写白名单字段，不记录账号、密码、URL、查询参数或响应正文。
- HTTP 查询传输仍可能暴露凭据，固定端点与路由核验不能验证服务器身份。
- 模拟通过只说明客户端行为符合预期，不等于真实校园网验收通过。

## 实网验收

先运行只读检查（不读取凭据、不提交登录）：

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\tests\Invoke-RealAcceptance.ps1 -AllowReadOnlyNetworkProbe
```

随后按 `docs\验收指南.md` 在授权账号与目标网络执行。未完成真实掉线、休眠唤醒、24 小时和 7 天观察前，不应宣称实网或长期稳定性通过。
