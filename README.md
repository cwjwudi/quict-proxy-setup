# quict-proxy-setup

Windows 下为 **Codex CLI** 和 **系统代理** 快速配置 HTTP/HTTPS/SOCKS 代理的交互式工具。

适用于本机已运行 Clash、v2rayN、Sing-box 等代理客户端，需要让 Codex 走代理访问 API 的场景。

## 功能

- **局域网扫描**：自动发现 LAN 内开放指定端口的设备，选择后写入配置
- **本地回环快速设定**：直接使用 `127.0.0.1`，跳过扫描，适合本机代理客户端
- **清除代理**：可分别关闭 Windows 系统代理、清除 Windows 用户级代理变量和 Codex `.env` 中的代理变量
- **代理写入**：可分别更新 Windows 系统代理、Windows 用户级 `HTTP_PROXY` 和 `HTTPS_PROXY`、Codex `.env`

## 环境要求

- Windows 10 / 11
- PowerShell 5.1 或更高版本
- 管理员权限**不是**必需的（修改的是当前用户的注册表与 `.env` 文件）

## 快速开始

### 方式一：双击运行

| 文件 | 说明 |
|------|------|
| `run-codex-proxy-setup.bat` | 打开完整菜单（扫描 / 本地回环 / 清除） |
| `run-codex-local-proxy-setup.bat` | 直接进入本地回环 `127.0.0.1` 快速设定 |

### 方式二：PowerShell 命令行

```powershell
# 交互式菜单
.\set-codex-proxy.ps1

# 本地回环快速设定（默认端口 7890）
.\set-codex-proxy.ps1 -Local

# 指定端口与协议
.\set-codex-proxy.ps1 -Local -Port 7897 -Scheme http

# 清除代理
.\set-codex-proxy.ps1 -Disable
```

## 交互菜单

```
[1] Scan LAN and set proxy          # 扫描局域网，选择代理主机
[2] Quick setup: local loopback     # 127.0.0.1 快速设定
[3] Clear proxy                     # 清除系统代理、用户级环境变量与 Codex .env
```

本地回环模式会先检测 `127.0.0.1:<端口>` 是否可达；若端口未监听，仍可选择继续写入配置。

## 参数说明

| 参数 | 默认值 | 说明 |
|------|--------|------|
| `-Port` | `7890` | 代理端口 |
| `-Scheme` | `http` | 协议：`http` / `https` / `socks` / `socks5` |
| `-EnvPath` | `%USERPROFILE%\.codex\.env` | Codex `.env` 路径（也可通过 `CODEX_HOME` 推断） |
| `-NoProxy` | `localhost,127.0.0.1,::1` | 不走代理的地址列表。写入前会再追加所选代理所在局域网，例如 `192.168.8.*` 和 `192.168.8.0/24` |
| `-Local` | — | 跳过菜单，直接进入本地回环模式 |
| `-Disable` | — | 跳过菜单，直接进入清除模式 |
| `-TimeoutMs` | `300` | 端口探测超时（毫秒） |
| `-ThrottleLimit` | `256` | LAN 扫描并发连接数 |

## 写入内容

### Windows 用户环境变量

确认写入后，脚本会将所选代理地址写入当前 Windows 用户的 `HTTP_PROXY` 和 `HTTPS_PROXY`。完全退出并重新启动应用后，会读取这些变量的程序即可使用该代理。清除模式可以单独移除这两个变量。

### Codex `.env`

工具会写入（或更新）以下变量：

```
HTTP_PROXY=http://127.0.0.1:7890
HTTPS_PROXY=http://127.0.0.1:7890
ALL_PROXY=http://127.0.0.1:7890
NO_PROXY=localhost,127.0.0.1,::1,192.168.8.*,192.168.8.0/24
http_proxy=...
https_proxy=...
all_proxy=...
no_proxy=...
```

清除模式会删除上述全部代理相关键。

### Windows 系统代理

写入当前用户注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`：

- `ProxyEnable = 1`
- `ProxyServer = <host>:<port>`
- `ProxyOverride = <NO_PROXY 列表>`，其中包含回环地址和所选代理所在的局域网

## 注意事项

1. 修改 `.env` 后需**重启 Codex 或重新打开终端**才能生效。
2. 本工具不会修改 `%CODEX_HOME%` 以外的其他应用配置。
3. `.env` 含代理地址，已被 `.gitignore` 排除，请勿将个人配置提交到版本库。
4. 只有 `/24` 到 `/30` 的 IPv4 网段会自动扫描。前缀短于 `/24`（地址太多）或长于 `/30`（例如 Tailscale 的 `/32`）会列出网卡，但要求手动输入代理 IP。

## 许可证

MIT
