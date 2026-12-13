# PortDeck 开发文档

本文面向从源码构建、调试或维护 PortDeck 的开发者。应用安装与使用见 [README](../README.md)。

## 工具链与依赖

- **从源码构建**：Apple Swift 工具链及对应 macOS SDK。建议使用 Swift 6.2 或更新版本；可使用配套 Command Line Tools，无需完整 Xcode。安装后用 `swift --version` 和 `xcode-select -p` 核对实际选择的工具链。构建主机所需的 macOS 版本取决于所选工具链。
- **测试依赖**：`Package.resolved` 固定 Swift Testing 与 SwiftSyntax；首次解析需联网。根包的 `swift-tools-version: 5.10` 不代表所有测试依赖兼容 Swift 5.10，固定的 [Swift Testing 6.2.4 包清单](https://github.com/swiftlang/swift-testing/blob/6.2.4/Package.swift)要求 Swift 6.1 或更新版本。

## 构建与运行

下载源码或克隆仓库后，在包含 `Package.swift` 的目录执行：

```bash
./script/build_and_run.sh --build-only
open dist/PortDeck.app
```

构建前请正常退出正在运行的 PortDeck，并按退出提示处理服务。构建脚本会拒绝在 PortDeck 仍运行时继续，不会替你终止主应用或其受管服务。

脚本生成 `dist/PortDeck.app`，使用本地 ad-hoc 签名（`codesign --sign -`）。

| 命令 | 行为 |
| --- | --- |
| `./script/build_and_run.sh` | 构建并启动 `dist/PortDeck.app` |
| `./script/build_and_run.sh --build-only` | 仅生成应用 |
| `./script/build_and_run.sh --verify` | 构建、启动并核对该应用路径对应的进程 |
| `./script/build_and_run.sh --install` | 备份旧版，安装到 `/Applications/PortDeck.app`，启动并核对进程 |
| `./script/build_and_run.sh --install-desktop` | 备份旧版并安装到当前用户桌面，不启动 |
| `./script/build_and_run.sh --debug` | 使用 LLDB 启动构建结果 |
| `./script/build_and_run.sh --logs` | 启动应用并查看该进程的系统日志 |
| `./script/build_and_run.sh --telemetry` | 启动应用并查看应用 subsystem 的系统日志 |

安装前确认目标目录可由当前用户写入。脚本不会自动提权；旧应用备份保存在源码目录的 `.old-portdeck-copies/`。`script/renew_installed_app.sh` 是兼容入口，实际会重新构建并安装应用，不是签名续期工具。

已有构建可打包为拖拽安装的 DMG：

```bash
./script/build_dmg.sh
# 或指定已有应用和输出位置
./script/build_dmg.sh /Applications/PortDeck.app dist/PortDeck.dmg
```

打包使用 macOS 自带的 `hdiutil`，无需额外依赖，也不启动或终止应用。默认输出 `dist/PortDeck-<版本>-<架构>.dmg` 和对应的 `.sha256` 校验文件，包含应用、Applications 快捷方式、安装说明和 MIT 许可证；打开 DMG 后将应用拖入 Applications 即可。打包保留源应用签名，不执行签名或公证，也不会把本机服务配置、日志或源码装入映像。

可选使用 Xcode：安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.38.0 或更新版本，运行 `xcodegen generate`，再打开生成的 `PortDeck.xcodeproj`。`project.yml` 是工程配置来源，仅含主应用 target，默认仍为 ad-hoc 签名，无需选择开发团队。两个构建入口都从 `Sources/PortDeck/Resources/Info.plist` 读取版本号和构建号。

## 验证

```bash
swift build --force-resolved-versions
swift test --force-resolved-versions
```

现有测试覆盖端口输出解析、命令与端口配置、运行状态、JSON/日志持久化、外部进程控制、HTTP 探测及 Tunnel 失败处理。部分测试会创建短时子进程和临时 TCP 监听项；不要求安装 Docker、Ollama 或 cloudflared，也不建立真实公网 Tunnel。测试通过不能替代真实应用的界面、Gatekeeper、外部工具兼容性与跨架构验证。

[基础 CI](../.github/workflows/ci.yml) 在 push、pull request 或手动触发时执行 SwiftPM 编译和现有测试，使用只读仓库权限，不安装应用、不上传构建包，也不执行发布或公网分享。使用 macOS 15 runner 和 Xcode 26.3。

应用场景在 `Sources/PortDeck/App/`，界面在 `Views/`，进程、扫描、持久化和外部工具适配在 `Services/`，状态协调在 `Stores/`，数据模型在 `Models/`；测试位于 `Tests/PortDeckTests/`。图标源文件位于 `Sources/PortDeck/Resources/`，可通过 `script/generate_app_icon.sh` 重新生成。

## 运行数据与日志实现

服务恢复记录保存 PID、内核启动时间和启动配置；环境变量值只保留摘要，文件权限为 `0600`。恢复身份与配置均核验通过的进程后，控制仍需逐项确认。

受管服务由同一应用可执行文件的内部中继模式采集日志。每次运行独立路由，结束时先排空末尾输出再完成记录；保留运行退出后不能重新接入后续输出。临时采集位于随机私有目录，最多保留 5 MiB 加截断提示，清理后继续排空输出以避免阻塞服务。

Tunnel 诊断通过非阻塞管道读取，内存中最多保留最近 20 KB，不生成临时日志文件。应用未启用 App Sandbox。端口扫描优先使用 `/usr/sbin/netstat -anv -p tcp`，执行失败或未识别到监听端口时，改用 `/usr/sbin/lsof` 核对 TCP 监听列表。自动刷新、启动前检查和进程控制前的复查共用此流程。若扫描失败，界面保留上次结果并提示重试，启动预检仍要求新的有效扫描。

端口扫描与 Docker 列表独立刷新。`LocalCommandOutput` 同时读取标准输出和错误输出，合计上限为 8 MiB。单次扫描命令超时为 3 秒，Docker 列表查询为 5 秒，容器操作命令为 30 秒。
