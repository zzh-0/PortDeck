# PortDeck

PortDeck 是原生 macOS 端口与本地开发服务管理器，将 TCP 监听端口、项目进程、运行日志、浏览器访问和临时公网分享集中到主窗口与菜单栏中。

当前版本：**v0.2.0** · macOS 14+ · Apple Silicon

## 下载与安装

无需编译源码，可从 [GitHub Releases](https://github.com/zzh-0/PortDeck/releases) 下载 DMG。

| 文件 | 用途 |
| --- | --- |
| [PortDeck-0.2.0-arm64.dmg](https://github.com/zzh-0/PortDeck/releases/download/v0.2.0/PortDeck-0.2.0-arm64.dmg) | Apple Silicon（M 系列芯片）安装包 |
| [PortDeck-0.2.0-arm64.dmg.sha256](https://github.com/zzh-0/PortDeck/releases/download/v0.2.0/PortDeck-0.2.0-arm64.dmg.sha256) | SHA-256 校验文件 |

1. 更新前正常退出 PortDeck，并按提示选择如何处理仍在运行的服务。
2. 打开 DMG，将 `PortDeck.app` 拖入 `Applications`，更新时按系统提示替换旧版。
3. 从“应用程序”打开 PortDeck，再推出磁盘映像。已有服务配置和偏好会保留。

当前安装包使用 **ad-hoc 签名，未进行 Apple 公证**。通过网络下载后，macOS 可能提示无法验证开发者或 App。确认下载来源可信后，可在首次打开受阻后前往“系统设置 > 隐私与安全性”，按系统提示选择“仍要打开”；详见 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。

需要校验下载完整性时，将 DMG 和 `.sha256` 放在同一目录，在该目录执行：

```bash
shasum -a 256 -c PortDeck-0.2.0-arm64.dmg.sha256
```

目前仅提供 Apple Silicon 安装包，未提供 Intel 构建。

## 功能与范围

- 自动刷新 TCP LISTEN 端口，显示地址、PID、进程与局域网暴露提示，关联由 PortDeck 启动的进程树。
- 保存工作目录、可执行文件、参数、环境变量与预期端口，启动、停止和重启服务，查看每次运行的历史日志。
- 对配置端口上已经运行的外部进程，经确认后暂停、继续或停止。
- 探测本地 HTTP/HTTPS 服务，选择浏览器打开。
- 使用本机 Docker CLI 查看容器及已发布的 TCP 端口，启动或停止容器；入口默认显示，可在设置中隐藏。
- 连接本机 Ollama，查看、拉取、删除模型并进行流式测试对话；识别 LM Studio 监听项并打开其桌面应用。两者默认隐藏，可在设置中开启。
- 使用本机 `cloudflared` 创建 Cloudflare Quick Tunnel 临时公开链接。

目前仅支持 macOS 和 TCP；不包含 UDP 扫描、自动提权、强制终止、固定公网域名、应用内分享鉴权、自动更新或 Mac App Store 分发。

服务列表支持按名称、工作目录、进程、端口和 PID 搜索、按状态筛选及自定义分组。分组保存在本机偏好中；同进程的多个监听地址和端口会在列表聚合，详情保留完整信息。日志面板提供终端式等宽输出、换行与横向浏览、历史记录切换和滚动跟随；选择文本或向上翻阅时暂停自动跟随。

## 界面预览

以下截图来自独立预览版本，服务、路径和日志均为演示数据。

**服务详情 · 浅色**

![PortDeck 服务详情，展示示例启动配置、监听端口和运行日志](docs/images/service-detail.png)

**运行日志 · 深色**

![PortDeck 深色日志面板，展示示例输出、运行记录和滚动跟随](docs/images/run-logs.png)

## 系统要求

- **运行应用**：macOS 14 或更高版本。
- **可选组件**：公开分享需要 [cloudflared](https://developers.cloudflare.com/tunnel/downloads/)；容器管理需要 Docker CLI 与正在运行的兼容运行时；模型管理需要已启动的 Ollama 或已安装的 LM Studio。PortDeck 不会自动安装这些组件。

## 使用服务

1. 点击工具栏加号，填写结构化配置；也可粘贴工作目录与单条启动命令：

   ```bash
   cd /path/to/project
   python3 server.py
   ```

   文本会解析为字段，再通过 `Process` 启动，不作为 Shell 脚本执行。不支持管道、重定向、命令替换或复合命令。
2. 配置预期端口及传递方式：`PORT` 环境变量、`--port` 参数或仅探测。参数和环境变量中的 `{port}` 会替换为端口号。
3. 服务开始监听后，点击浏览器按钮打开网页。PortDeck 优先检查预期端口，也可以在监听列表中单独打开某个端口或复制本机地址。在“设置 > 浏览器”中可更改默认浏览器。初始选择 Chrome，不可用时回退到系统默认浏览器。
4. 停止受管服务前确认影响范围；退出应用时按提示选择如何处理仍在运行的服务。

启动前会检查工作目录、可执行文件、明确配置的解释器或虚拟环境，并重新扫描端口冲突；不会自动安装依赖。

从 Finder/Dock 启动时，应用会补充常见 Homebrew 和 `~/.pyenv` 路径。若未配置 `PATH` 且找不到 Node 工具，还会尝试使用 `~/.nvm` 中已安装的默认版本。项目使用虚拟环境或特定运行时时，建议填写可执行文件的绝对路径，避免依赖交互式 Shell 的初始化配置。

### 外部运行的服务

预期端口被占用时，PortDeck 会结合工作目录、可执行文件、参数和进程身份核验归属；证据充分时显示“外部运行”，否则显示“端口被其他进程占用”，避免误认或重复启动。对经核验的外部进程，以下操作都需要确认：

- **暂停**：挂起整个监听进程，同一进程提供的其他端口也会暂停，端口仍被占用；已有公开分享会关闭。
- **继续**：恢复暂停的进程。暂停状态从系统读取。
- **停止**：发送普通终止信号；暂停进程会在收到终止信号后恢复以处理退出，不自动强制结束。IDE 或其他进程管理器可能将其重新拉起。

确认框显示进程与关联端口，执行前重新核对 PID、启动时间和配置端口，拒绝控制其他用户的进程、受保护进程或 PortDeck 自身。操作只作用于所选监听进程，不扩展至其父进程、子进程或进程组。原进程的命令、环境和日志不会自动接管；停止后如需由 PortDeck 启动，仍使用保存的服务配置。“停止全部受管服务”和退出处理只针对 PortDeck 启动的服务。

选择“保留服务并退出”后，PortDeck 会保存 PID、内核启动时间和启动配置（环境变量值只保留摘要）。重新打开时，仅恢复身份与配置均核验通过的进程，包括没有监听端口的后台任务；恢复后的控制仍需逐项确认，不加入“停止全部受管服务”。旧日志保留，但无法重新接入该进程后续的标准输出。

### Docker 与模型工具

在“设置 > 侧边栏显示”中可以分别开启或隐藏 Docker、Ollama 和 LM Studio。Docker 默认显示，Ollama 和 LM Studio 默认隐藏，选择会在重新打开应用后保留。关闭开关会隐藏内置入口、自动发现的对应进程和相关计数，并清除已隐藏入口的当前选择；不会停止真实进程，也不会删除用户保存的“我的服务”或日志。搜索和状态筛选继续作用于开启显示的列表内容。

Docker 管理使用当前用户的 Docker CLI 和当前 Docker context，等同于执行 `docker start` / `docker stop`。应用查找 PATH、Homebrew 与 Docker Desktop 中的 CLI；只可通过主机已发布的端口访问容器网页。Docker Desktop 已安装但未运行时，可从界面打开它；其他兼容运行时需要自行启动。PortDeck 不保存 Docker 凭据，但 Docker context 本身可能指向远程主机，执行操作前请核对当前 context。

Ollama 默认连接 `http://127.0.0.1:11434`，通过本机 HTTP API 读取、拉取和删除模型，或发送测试对话；模型下载会占用 Ollama 管理的磁盘空间，并可能由 Ollama 访问模型仓库。PortDeck 不管理 Ollama 远程地址或账号。LM Studio 入口用于识别监听项与打开已安装的桌面应用。

## 临时公开分享

先按 [Cloudflare 安装说明](https://developers.cloudflare.com/tunnel/downloads/)安装 `cloudflared`；使用 Homebrew 的用户可执行：

```bash
brew install cloudflared
```

服务可通过本地 HTTP/HTTPS 访问后，点击“创建公开链接”并确认风险。PortDeck 启动独立的 `cloudflared` 子进程，将所选服务通过 Cloudflare 转发到临时 `trycloudflare.com` 地址。分享会产生出站网络连接，本地服务内容会经过 Cloudflare；不需要为 Quick Tunnel 登录账号或配置域名。

PortDeck 当前没有配置访问鉴权，**任何拥有链接的人都能访问所分享的服务**。仅分享可公开的测试内容；开发控制台、模型 API、管理后台和含凭据的服务不应直接公开。关闭分享只向对应 Tunnel 发送普通终止信号，不会停止本地服务。若进程未按时退出，界面保留其状态并提示链接可能仍可访问，可重试关闭；不会自动强制结束。Tunnel 意外退出时，应用会清除失效链接并显示诊断。退出 PortDeck 的两种服务处理选择都会关闭全部公网分享，并取消尚在预检或创建中的启动；若分享或所选服务仍未停止，则取消退出并保留控制。

[Cloudflare Quick Tunnel 官方文档](https://developers.cloudflare.com/tunnel/get-started/quick-tunnels/)说明：该服务面向开发测试，没有可用性保证，每个 Tunnel 最多支持 200 个进行中的请求，不支持 SSE，重新创建时域名会变化。PortDeck 尚未提供固定域名或鉴权配置；Cloudflare CLI 的其他能力不代表 PortDeck 已集成。

## 数据与权限

| 数据 | 位置与保存方式 |
| --- | --- |
| 服务配置 | `~/Library/Application Support/PortDeck/services.json`，JSON 明文，包含工作目录、参数与环境变量 |
| 历史运行日志 | `~/Library/Application Support/PortDeck/Logs/`；每服务保留最近 30 次运行，每次最多 5 MiB，实时界面保留最近 2,000 行且不超过 1 MiB |
| 服务恢复记录 | `~/Library/Application Support/PortDeck/running-processes.json`，用于重新打开应用后识别保留运行的服务 |
| 浏览器、服务分组与侧边栏显示偏好 | macOS 本机偏好，应用域 `dev.portdeck.app` |

备份配置前建议退出应用。日志面板可打开目录、复制输出或清理历史；删除服务会删除该服务的历史日志。异常中断的运行记录会在下次读取时标记为“已中断”。移除应用本身不会自动删除 Application Support 中的数据。

服务配置中的环境变量、命令参数及日志可能包含密钥、请求内容与本机路径，当前不加密。分享配置或反馈问题时，请先移除其中的敏感内容。Quick Tunnel 无需 Cloudflare token，应用当前没有 Cloudflare 账号凭据管理。

PortDeck 使用当前用户权限启动进程和访问工作目录，不自动请求管理员权限。`0.0.0.0`、`*`、`::` 等监听地址会标为可能在局域网可见，实际可访问性仍取决于防火墙和网络。HTTP 探测只访问本机 IPv4 或 IPv6 回环地址，不跟随重定向。仅绑定局域网地址的端口仍会列出。PortDeck 不会自动修改防火墙、监听地址或系统服务。

## 从源码运行

需要 Swift 6.2 或更新版本及对应 macOS SDK。先正常退出正在运行的 PortDeck，再在源码目录执行：

```bash
./script/build_and_run.sh --build-only
open dist/PortDeck.app
```

更多构建、测试和打包说明见 [开发文档](docs/DEVELOPMENT.md)。

## 许可证

本项目采用 [MIT 许可证](LICENSE)。Swift Testing、SwiftSyntax 与外部工具各自遵循其上游许可证。
