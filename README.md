# Codex Quota Pilot

Codex Quota Pilot 是一个面向 Windows 的本地 Codex 剩余额度查看小工具。它提供系统托盘图标和始终置顶的悬浮额度窗，用来快速查看 5 小时和一周额度剩余情况。

这是非官方工具。它不读取浏览器 cookies，不要求粘贴 `Cookie:` header，也不会直接读取 `auth.json`。

## 功能

- 系统托盘常驻显示 Codex 额度状态。
- 悬浮窗显示 5 小时和一周剩余额度及重置时间。
- 支持紧凑/完整显示模式。
- 支持隐藏/显示悬浮窗。
- 支持拖动位置、重置位置、透明度调整。
- 支持暂停刷新 30 分钟。
- 低额度时变色并弹出一次提醒。
- 后台复用同一个 Codex app-server session，减少刷新延迟和进程开销。

## 前置条件

- Windows。
- 已安装并登录官方 Codex app/CLI。
- PowerShell 5 或更高版本。

工具会优先寻找官方 OpenAI Codex 路径下的 `codex.exe`。如果 PATH 中存在其他同名 `codex` 命令，工具会尽量避开旧的 npm `codex-cli`。

## 项目结构

```text
.
├── README.md
├── LICENSE
├── SECURITY.md
├── CHANGELOG.md
├── .gitignore
├── src/
│   ├── CodexQuotaCore.psm1
│   ├── CodexQuotaTray.ps1
│   ├── CodexQuotaNow.ps1
│   ├── Start-CodexQuotaTray.bat
│   └── Check-CodexQuota.bat
└── tests/
    ├── FakeCodexAppServer.ps1
    └── FakeCodexBrokenAppServer.ps1
```

### 根目录文件

- `README.md`：项目首页说明，介绍功能、安装使用、安全边界和开发测试方法。
- `LICENSE`：开源许可证。本项目使用 MIT License。
- `SECURITY.md`：安全说明，解释工具不读取 cookies、不读取 auth 文件、不上传凭据。
- `CHANGELOG.md`：更新日志，记录每个版本的功能和修复。
- `.gitignore`：忽略构建产物、临时文件、本机设置和探索性 schema 文件。

### 源码目录

- `src/CodexQuotaCore.psm1`：核心模块。负责启动官方 Codex app-server、发送 JSON-RPC 请求、读取并解析额度、格式化输出、清理子进程。
- `src/CodexQuotaTray.ps1`：托盘和悬浮窗主程序。负责系统托盘、右键菜单、悬浮窗、后台刷新、偏好保存、低额度提醒。
- `src/CodexQuotaNow.ps1`：命令行单次查询脚本。适合调试、排错或确认 app-server 返回是否正常。
- `src/Start-CodexQuotaTray.bat`：双击启动托盘版的入口，会隐藏 PowerShell 窗口并运行托盘脚本。
- `src/Check-CodexQuota.bat`：双击执行一次额度查询的入口，会保留命令行窗口方便查看结果。

### 测试辅助

- `tests/FakeCodexAppServer.ps1`：模拟正常 Codex app-server 返回，用来测试额度解析和多 bucket 展示。
- `tests/FakeCodexBrokenAppServer.ps1`：模拟异常/超时场景，用来验证错误处理和自动重连。

## 使用

下载或 clone 本仓库后，进入 `src` 目录。

启动托盘版：

```powershell
.\Start-CodexQuotaTray.bat
```

执行一次命令行查询：

```powershell
.\Check-CodexQuota.bat
```

也可以直接运行 PowerShell 脚本：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File .\CodexQuotaTray.ps1
```

自定义刷新间隔，例如每 120 秒刷新：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File .\CodexQuotaTray.ps1 -PollSeconds 120
```

## 托盘菜单

右键托盘图标或悬浮窗可以：

- 立即刷新
- 查看详情
- 隐藏或显示悬浮窗
- 切换紧凑/完整显示
- 调整透明度
- 重置悬浮窗位置
- 暂停或恢复刷新
- 复制当前状态
- 打开官方用量页面
- 退出工具

## 配置文件

托盘版会把悬浮窗位置、隐藏状态、显示模式、透明度和刷新间隔保存到：

```text
%APPDATA%\CodexQuota\settings.json
```

卸载时可以删除该文件。升级时保留该文件即可继承偏好。

## 安全边界

查询时会启动：

```text
codex -s read-only -a untrusted app-server --listen stdio://
```

这表示 Codex 子进程运行在只读沙箱和 `untrusted` approval 模式下。工具本身不会碰浏览器 cookies，也不会读取浏览器 profile。

需要注意的是：这个工具仍然必须信任你本机安装的官方 `codex.exe` 和你当前的 Codex 登录态，因为只有官方 Codex 组件能读取账号额度信息。

## 已知限制

- 如果当前环境没有 Codex 登录态，会提示 `codex account authentication required to read rate limits`。
- 如果 app-server 协议变更、连接断开或登录态不可用，托盘会显示错误状态，并在后续刷新中自动重建连接。
- 普通权限脚本无法保证覆盖管理员权限窗口、UAC 安全桌面、全屏独占游戏或全屏独占视频。
- PowerShell 脚本公开分发时可能被 Windows 或杀毒软件提示风险，请只从可信来源下载。

## 开发

语法检查：

```powershell
$p = Get-Content .\src\CodexQuotaCore.psm1 -Raw
[scriptblock]::Create($p) | Out-Null

$p = Get-Content .\src\CodexQuotaTray.ps1 -Raw
[scriptblock]::Create($p) | Out-Null
```

使用 fake app-server 测试：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\CodexQuotaNow.ps1 -CodexCommand .\tests\FakeCodexAppServer.ps1
```

## License

MIT
