<p align="center">
  <img src="Sources/PortDeck/Resources/Assets.xcassets/AppIcon.appiconset/icon-128.png" width="84" alt="">
</p>
<h1 align="center">PortDeck</h1>
<p align="center">在 Mac 上集中管理本地网页和服务。查端口、启动项目、打开网页、查看日志，都在一个窗口里。</p>
<p align="center">
  <a href="#使用指南">使用指南</a> · <a href="docs/images/service-detail.png">界面预览</a> · <a href="#下载与安装">下载与安装</a>
</p>

## 使用指南

PortDeck 主要用于这些事情：

- **找端口**　查看哪个程序占用了端口，以及它监听的地址和其他端口。
- **管服务**　保存项目启动命令，之后直接启动、停止或重启。
- **开网页**　从服务或监听端口直接用浏览器打开本机网页。
- **看日志**　查看当前输出和历史运行记录，排查启动失败。
- **做扩展操作**　按需管理 Docker，查看 Ollama 和 LM Studio，或创建临时公开链接。

### 查出谁占用了端口

启动项目时提示「端口 3000 已被占用」？打开 PortDeck 就能查，无需先添加项目。

1. 按 **⌘F**，输入 `3000`。也可以搜索程序名、项目目录或进程编号（PID）。
2. 选中结果，查看程序名称、监听地址，以及同一程序占用的其他 TCP 端口。
3. 如果要释放端口，优先在原程序里停止服务。也可以在「发现的进程」中点击「终止进程」，确认程序和关联端口后再操作。**这会影响整个进程，未保存的内容可能丢失。**

### 保存启动命令，下次一键运行

把常用项目添加到「我的服务」，以后就不用每次打开终端、切换目录、重新输入命令。

1. 点击工具栏的 **＋**，在「快速导入」中粘贴启动步骤。把下面的 `/path/to/project` 换成项目目录，第二行换成平时使用的启动命令。

   ```sh
   cd /path/to/project
   npm run dev
   ```

2. PortDeck 会自动填写启动配置。核对名称和工作目录，点击「保存」。
3. 在「我的服务」中选中项目，点击「启动」。运行后可以直接「重启」或「停止」。

**启动端口怎么填？** 不确定就留空，PortDeck 会自动查找。如果命令已经指定端口，可以填入相同的端口号，将「端口传递方式」设为「仅用于检测」。

### 打开网页或复制地址

- **打开项目首页**　网页就绪后，点击服务顶部的浏览器按钮。展开旁边的菜单，可以只为这一次选择其他浏览器。
- **打开指定端口**　如果一个项目同时提供前台和后台，在「监听端口」中找到对应的一行，点击「打开」或复制图标。
- **更改默认浏览器**　进入「设置 → 浏览器」，在「默认打开浏览器」中选择常用浏览器。

### 查看实时日志，排查启动失败

选中由 PortDeck 启动的服务，在「运行日志」中查看输出。展开「运行记录」，按时间切换到出错的那次启动。

向上滚动或选中文字时，日志会暂停自动滚动。点击「回到底部」继续跟随新输出。右上角的复制按钮可以复制当前日志。

<p align="center">
  <img src="docs/images/run-logs.png" width="680" alt="运行日志示例，显示网站启动命令、本机地址和访问记录">
  <br>
  <sub>运行日志 · 演示数据</sub>
</p>

### 更多功能

<details>
<summary><strong>整理服务列表</strong> · 按项目分组，按运行状态筛选</summary>

1. 右键点击已保存的服务，选择「移到分组 → 新建或编辑分组…」。
2. 输入分组名，例如「个人网站」，点击「保存」。其他服务可以直接移入这个分组。
3. 在侧边栏顶部将「全部状态」切换为「运行中」或「已停止 / 失败」，快速缩小范围。

</details>

<details>
<summary><strong>从菜单栏启停服务</strong> · 退出应用时保留运行</summary>

1. 点击 Mac 菜单栏中的 PortDeck 图标，选择项目旁的「启动」或「停止」。菜单列出前 8 个已保存的服务，其他项目可从「打开 PortDeck」进入主窗口查看。
2. 想让服务在退出后继续运行，选择「退出 PortDeck」，再点击「保留服务并退出」。

重新打开后，PortDeck 会尝试识别保留的服务。旧日志仍可查看，但无法继续接收这次运行的新日志。退出会关闭全部公网分享。

</details>

<details>
<summary><strong>端口已被占用怎么办？</strong> · 接管已有服务，或停止后从 PortDeck 启动</summary>

1. 在「我的服务」中编辑项目，填好工作目录和启动命令。把「启动端口」设为项目实际使用的端口，例如 `4173`。如果命令已指定端口，选择「仅用于检测」并保存。
2. 如果显示「端口占用」，先核对程序名、进程编号（PID）和关联端口，再选择操作。
   - **接管**　保留原进程，在 PortDeck 里暂停、继续或停止。实时日志仍在原来的终端里查看。
   - **停止占用并启动**　结束占用端口的进程，等端口释放后按保存的配置启动。新的输出会显示在「运行日志」中。
3. 如果已经显示「外部运行」，可以直接选择「暂停」「继续」或「停止」，按提示确认。

**暂停仍会占用端口**，已有公网分享会关闭。暂停或停止会影响同一进程提供的所有服务。请先确认进程属于当前项目，保存正在处理的内容。

</details>

<details>
<summary><strong>临时分享本地网页</strong> · 生成和关闭公开链接</summary>

**任何拿到链接的人都能访问，流量会经过 Cloudflare。** 请只分享可以公开的测试页面，避免分享管理后台或含有私人数据的服务。

1. 安装 [cloudflared](https://developers.cloudflare.com/tunnel/downloads/)，确认本地网页能正常打开。
2. 在服务详情中展开「公网分享」，点击「创建公开链接」并确认。生成地址后，点击复制图标。
3. 演示结束后点击「关闭分享」。本地服务会继续运行。如果提示关闭失败，请点击「重试关闭分享」，在关闭成功前链接可能仍然有效。

</details>

<details>
<summary><strong>管理 Docker 容器</strong> · 启停容器，打开容器里的网页</summary>

1. 启动 Docker Desktop，确认 Docker 当前连接的是你要操作的主机。
2. 在侧边栏「Docker 容器」中选中容器，点击「启动容器」或「停止容器」。
3. 要打开网页，在运行中容器的「已发布端口」里点击浏览器按钮。只有发布到 Mac 且本机可访问的网页端口才能打开。

Docker 默认显示。可以在「设置 → 侧边栏显示」中隐藏入口，隐藏不会停止容器。

</details>

<details>
<summary><strong>使用 Ollama 和 LM Studio</strong> · 下载模型，查看本地服务端口</summary>

这两个入口默认隐藏。先安装需要的应用，再到「设置 → 侧边栏显示」开启对应选项。

- **Ollama**　启动 Ollama，在侧边栏选中它的 `11434` 端口。进入「Ollama 模型管理」，点击「刷新模型」查看本机模型，或输入模型名称后点击「下载」。
- **LM Studio**　在侧边栏选中「打开 LM Studio」，点击同名按钮。到 LM Studio 中启动本地服务器，再回到 PortDeck 查看监听地址和端口。

</details>

## 下载与安装

**[下载 PortDeck v0.2.1（DMG）](https://github.com/zzh-0/PortDeck/releases/download/v0.2.1/PortDeck-0.2.1-arm64.dmg)** · [更新说明](https://github.com/zzh-0/PortDeck/releases/tag/v0.2.1)

支持搭载 **Apple M 系列芯片** 的 Mac，需要 **macOS 14 或更高版本**。

1. 打开下载的 DMG，将 **PortDeck** 拖入「应用程序」文件夹。如果已安装旧版，请先退出旧版，再拖入并选择「替换」。
2. 从「应用程序」打开 PortDeck。更新后，已有服务配置会保留。

**首次打开被拦截？** PortDeck 尚未经过 Apple 公证。如果 macOS 提示无法验证开发者，请先确认下载来源可信，再按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 前往「系统设置 → 隐私与安全性」，选择「仍要打开」。

<details>
<summary><strong>如何校验安装包？</strong></summary>

将 [SHA-256 校验文件](https://github.com/zzh-0/PortDeck/releases/download/v0.2.1/PortDeck-0.2.1-arm64.dmg.sha256) 和 DMG 放在同一文件夹，在该目录打开终端并运行以下命令。显示 `OK` 表示文件与校验值一致。

```sh
shasum -a 256 -c PortDeck-0.2.1-arm64.dmg.sha256
```

</details>

## 常见问题

<details>
<summary><strong>项目在终端里能启动，在 PortDeck 里找不到命令怎么办？</strong></summary>

确认项目依赖已安装，并在「编辑」中检查工作目录。如果使用虚拟环境或特定版本的工具，请在「可执行文件」中填写完整路径。快速导入支持一条 `cd` 和一条启动命令，不支持管道或重定向。

</details>

<details>
<summary><strong>配置和日志存在哪里？</strong></summary>

在 Finder 中按 **⇧⌘G**，输入 `~/Library/Application Support/PortDeck/`。服务配置保存在 `services.json`，历史日志在 `Logs/`。备份前请先退出 PortDeck。

配置和日志未加密，可能包含密钥、命令参数和个人路径。分享前请移除敏感信息。删除服务也会删除它的历史日志。

</details>

---

[反馈问题](https://github.com/zzh-0/PortDeck/issues) · [开发文档](docs/DEVELOPMENT.md) · [MIT 许可证](LICENSE)
