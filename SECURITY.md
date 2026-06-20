# 安全说明

Codex Quota Pilot 是一个本地运行的非官方 Windows 小工具，用来显示 Codex 额度信息。

## 安全边界

- 不读取浏览器 cookies。
- 不要求粘贴 `Cookie:` header。
- 不直接读取 `auth.json`。
- 不内置、不收集、不上传 Codex 登录凭据。
- 只调用本机官方 Codex CLI 的 `app-server`：

```text
codex -s read-only -a untrusted app-server --listen stdio://
```

## 仍需信任的部分

这个工具必须信任用户本机安装的官方 `codex.exe` 和当前 Codex 登录态，因为额度信息只能由官方 Codex 组件读取。

公开发布版本不应包含：

- 本机 `%APPDATA%\CodexQuota\settings.json`
- cookies
- auth 文件
- 个人账号信息
- 构建临时目录

## 报告安全问题

如果发现安全问题，请在 GitHub 仓库中通过 Issue 联系维护者。请不要在公开 Issue 中贴出账号、token、cookies、auth 文件内容或完整本机路径。
