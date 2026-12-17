# macvscr

**v0.7.0** · macOS 13+ · Apple Silicon (arm64) / Intel (x86_64) · MIT

[English](README.md) · **简体中文** · [npm 包](https://www.npmjs.com/package/macvscr) · [上游项目：Gaubee/macvscr](https://github.com/Gaubee/macvscr)

一个 macOS 菜单栏工具，用来创建**一块可自由控制的虚拟显示器**——任意逻辑分辨率、HiDPI / Retina `@2x`（或 `@1x`）、DPI 缩放、宽高比和刷新率都能随时调整。它主要解决无头 Mac（例如不接显示器的 Mac mini）远程屏幕共享被锁死在 1920×1080、且没有 Retina 的问题。

![macvscr 托盘菜单：上方为逻辑分辨率，下方为物理像素尺寸](https://raw.githubusercontent.com/Gaubee/macvscr/main/screenshot/menu.png)

> 本仓库维护 macvscr 的 **0.7.0** 版本线，fork 自 [Gaubee/macvscr](https://github.com/Gaubee/macvscr)，感谢上游作者与贡献者。

## 主要特性

- **单虚拟屏原地切换**：只要新几何尺寸装得下现有 `CGVirtualDisplay` 的描述符，就直接复用它，不再销毁重建，远程捕获目标不会中断；上一次进程崩溃遗留的「幽灵屏」会被接管，而不是再建一块。
- **HiDPI 可靠生效**：桥接层主动选中「物理 = 逻辑 × 2」（或自定义 100–400% DPI）的模式，并在密度变化时重建模式族，`1x → 2x` 切换不再失效。
- **崩溃 / 重启安全**：单实例锁、策略看门狗、启动时的 1x 应急回退、以及 4096×2304 物理像素上限校验，避免让 WindowServer 崩溃的描述符进入显示事务。
- **Headless 模式**：把虚拟屏设为主屏并关闭其它显示器，仅对本次登录会话生效；还可以按 EDID 指纹为每块物理屏设置白名单 / 仅镜像 / 黑名单角色。
- **实时可控**：内置分辨率预设、自定义宽 / 高 / 比例 / DPI、30/60/120 Hz 刷新率、登录自启开关，以及完整本地化（跟随系统 / 简体中文 / English）的托盘菜单。
- **内建显示器控制**：从托盘菜单或 `macvscr display off|on` 断开 / 重新连接 iMac 内屏，虚拟屏保持会话不断（合并自上游 v0.6.0）。
- **针对远程桌面调优**：给出 30 Hz 与 `@1x` 的实用建议，并附可复现的实测基准。

## 安装

```bash
npx -y macvscr@latest setup       # 零安装：稳定二进制 + shell alias + 登录 LaunchAgent
# 或
npm install -g macvscr && macvscr setup
```

如果想从源码构建本 fork 的 0.7.0：

```bash
git clone https://github.com/Leo7Guo/macvscr.git
cd macvscr
swift build -c release
.build/release/macvscr --help
```

`macvscr setup` 会安装用户级 LaunchAgent、把二进制复制成稳定的 `~/.macvscr/macvscr.app`（让 Finder / 强制退出里显示应用图标），必要时还会写入 shell alias。需要 macOS 13+（arm64 或 x86_64）。**无需关闭 SIP**，不用内核扩展，也不做 `dlopen`。

> 如果你要把本 fork 发布到 npm，请把上面的安装命令换成自己的包名 / tag。打 `v*` 标签会触发 `.github/workflows/release.yml`，但 npm 可信发布（trusted publishing）需要先在你自己的仓库里配置好。

## 三种运行方式

| 模式 | 命令 | 行为 | 停止 |
|---|---|---|---|
| ① 前台 | `macvscr`（默认）/ `macvscr run` | 占用终端，打印引导信息 | Ctrl+C |
| ② 后台 | `macvscr run -d` | detached，终端立即返回 | `macvscr stop` |
| ③ 登录服务 | `macvscr setup` | LaunchAgent，登录自启 + 崩溃重启 | `macvscr stop` / `macvscr uninstall` |

```bash
macvscr                                  # 前台，默认 1280×800 @2x（或上次配置）
macvscr --auto                           # 按主屏物理像素自适应，@2x
macvscr --width 2560 --ratio 16:9 --hidpi
macvscr --width 899 --height 1096 --no-hidpi   # 远程场景的低 GPU 负载模式
macvscr run -d --width 2560 --ratio 16:9
macvscr setup --auto                     # 登录自启 + 自适应尺寸
macvscr status | start | stop | restart | uninstall
macvscr display status | off | on          # 内建显示器控制
```

npm 包装脚本会把参数原样透传给 Swift 二进制，`run` 与 `setup` 完全一致。未指定的参数回退到 `~/.macvscr/config.json`；首次安装（没有保存的配置）时使用内置第一项 **MBP**（`1280×800 @2x`），之后你改动过的内容会记入 `config.json`，后续启动沿用你的选择。

### 命令行参数

| 参数 | 含义 |
|---|---|
| `--width <px>` / `--height <px>` | 逻辑尺寸；指定 `--ratio` 时高度由比例推导 |
| `--ratio <W:H>` | 由宽度算高度，如 16:9、21:9 |
| `--auto` | 逻辑尺寸 = 主屏物理像素 ÷ 2 并开启 HiDPI；无头 Mac 回退到 5120×2880 物理 → `2560×1440 @2x` |
| `--hidpi` / `--no-hidpi` | 开启 / 关闭 Retina `@2x` |
| `--refresh <Hz>` | 刷新率，默认 60 |
| `--dpi <percent>` | HiDPI 缩放倍率，100–400，默认 200 |
| `--headless` / `--no-headless` | 虚拟屏设为主屏并关闭其它屏 |
| `--name <name>` | 显示器名称前缀 |
| `display <status\|off\|on>` | 非 GUI 子命令：查看 / 断开 / 重新连接内建显示器 |
| `-h`、`--help` | 显示帮助 |

## 分辨率模型

输入与显示统一用**逻辑像素**；HiDPI 会让物理面翻倍。

- `2560×1440 @2x` → 逻辑工作区 2560×1440，物理 5120×2880（macOS 描述 5K iMac 的方式）
- `1920×1080`（关闭 HiDPI）→ 逻辑 = 物理 = 1920×1080
- `1200×960 @2x · 5:4`、`1000×1000 @2x · 1:1` → 内置预设（物理分别为 2400×1920、2000×2000）
- `1280×800 @2x · 16:10` → 13 寸 MacBook Retina 原生规格（物理 2560×1600）
- `2560×1080 @2x · 43:18` → 超宽预设（物理 5120×2160）
- `UW` = `2560×1080 @2x`（完整超宽屏）、`1/3UW` = `852×1005 @2x`、`1/2UW` = `960×754 @2x` → 内置竖屏预设，适配远程桌面窗口

托盘头部同时显示逻辑尺寸和物理尺寸，避免混淆。若目标物理尺寸超过显卡上限（4096×2304，例如 Intel UHD 630），程序会在发起任何显示事务之前拒绝切换，当前屏幕保持不变。

## 菜单栏

点击显示器图标可以看到：

| 菜单项 | 作用 |
|---|---|
| **分辨率（Resolution）** | 随代码分发的内置预设，前四项为 **MBP**（1280×800 @2x）、**UW**、**1/3UW**、**1/2UW**；选中即应用，之后的改动会记入 `config.json`。 |
| **宽度 / 高度 / 宽高比** | 快捷列表 + **Custom…** 输入框；宽、高、比例联动（宽度为主轴）。 |
| **缩放（DPI）** | 100–400% 缩放，仅在 HiDPI 开启时出现。 |
| **配置（Config）** | HiDPI、Headless、登录时启动、接入真实显示器时退出、无真实显示器时启动五个复选框；**刷新率 ▸**（30/60/120 Hz）；**显示器黑白名单 ▸**（逐屏角色、全部恢复为自动）；**语言 ▸**（跟随系统 / 简体中文 / English）。 |
| **内建显示器（Built-in Display）** | 断开 / 重新连接本机内屏；没有内屏的机型会置灰并标注「未检测到」。 |
| **退出（Quit）** | 移除虚拟显示器并退出。 |

HiDPI 与 Headless 切换后菜单会关闭，登录时启动开关则保持菜单打开，方便连续勾选。所有开关都是实时生效，无需重启。

**登录时启动**用于安装 / 移除 `~/Library/LaunchAgents/npm.macvscr.plist`，指向稳定的 `~/.macvscr/macvscr.app`。它在**下次登录**时生效，不影响当前运行的实例。plist 里不写任何分辨率参数，应用启动时会从 `config.json` 恢复上次配置；这与 `macvscr setup` 安装的登录服务等价，菜单开关与命令行共用一个 label 和同一份状态。

### 按显示器连接状态自动退出 / 启动

配置菜单里新增两个开关，默认都关闭：

| 开关 | 行为 |
|---|---|
| **接入真实显示器时退出** | 正在运行的 macvscr 收到显示器重配置事件后，延迟约 1.5 秒确认；若存在真实显示器，就释放虚拟显示器并正常退出（菜单栏图标消失）。 |
| **无真实显示器时启动** | 安装 `~/Library/LaunchAgents/npm.macvscr-display-watch.plist`，每 30 秒执行一次 `macvscr display watch`：没有真实显示器且单实例锁空闲时启动 macvscr。进程常驻的只有 launchd，watch 本身是短命命令。 |

「真实显示器」的判定：**非虚拟屏、非内建屏、当前活动、且显示策略角色为 `白名单 · 正常显示`**。HDMI 诱骗器默认归到「仅镜像」，不会触发退出；内建屏被排除，否则笔记本上永远无法自动启动。想让某块诱骗器也算真实屏，可在 **显示器黑白名单 ▸** 里把它改成白名单。

两个开关互相独立：只想「接屏就退」不必装 watch agent；只想「拔屏就开」也不会自动退出。开关状态保存在 `~/.macvscr/display-automation.json`。`macvscr stop` 之后，如果自动启动开着，watch agent 会在下一个 30 秒周期内把 macvscr 拉起来；彻底不想要就先关掉开关或执行 `macvscr uninstall`（会同时移除 watch 任务）。

排查分类结果可以直接跑：

```bash
macvscr display presence   # 列出每块在线显示器的判定与最终 real 列表
macvscr display watch      # 手动执行一次 watch 检查
```

### 内建显示器控制（合并自上游 v0.6.0）

```bash
macvscr display status    # 查看连接状态和显示器 ID
macvscr display off       # 断开内建显示器
macvscr display on        # 重新连接
macvscr display presence  # 查看自动化用的显示器分类
macvscr display watch     # 执行一次自动启动检查
```

托盘菜单里的 **内建显示器** 项作用相同。只有本机还留有另一块活动显示器时才允许断开——macvscr 的虚拟显示器就满足条件，因此远程屏幕共享时不必再接实体显示器。显示器 ID 会保存在 `~/Library/Application Support/macvscr/built-in-display.json`，CLI 退出后仍可用 `on` 恢复。内屏断开期间菜单项保持可用以便重新点亮；没有内屏的 Mac（如 Mac mini）会置灰为 **内建显示器（未检测到）**，`display status` 输出 `Built-in display not detected.`。该操作使用当前用户会话的显示配置，实际行为取决于 Mac 机型与 macOS 版本。

## 远程桌面性能

HiDPI 虚拟屏在 60 Hz 下，屏幕捕获 + 软件编码开销很大，远程操作容易卡顿：

1. 先试 **配置 ▸ 刷新率 ▸ 30 Hz**：编码负载直接减半，远程窗口里观感差别很小。
2. 仍然卡就**关掉 HiDPI**。逻辑分辨率（工作区大小、字体和图标尺寸）完全不变，只是物理 backing store 降到 1×——`899×1096 @2x`（3.94 MP）变成 `899×1096 @1x`（0.99 MP），GPU 合成与远程编码的像素量砍掉 75%。只有远程窗口接近全屏时，才有必要保持 HiDPI。

在 Intel Mac + RustDesk 上实测：同一块 `852×1018` 屏从 `@2x` 切到 `@1x`，编码 CPU 从约 80% 降到约 25%。可复现的基准脚本见 [`Tests/FPS_BENCHMARK.md`](Tests/FPS_BENCHMARK.md)，完整分析见 [`docs/2026-11-29-fps-analysis.md`](docs/2026-11-29-fps-analysis.md)。

## 无头 / 屏幕共享

1. 在无头 Mac 上运行 `macvscr setup`，从菜单栏选一个分辨率。
2. 从另一台 Mac 用屏幕共享连入，在 **View（显示）** 菜单里选中这块 dummy 屏。
3. 远程会话就会以所选尺寸 + Retina 渲染。

真正的无头服务器可以勾选 **配置 ▸ Headless (main + disable others)**（或加 `--headless`）：虚拟显示器被设为**主显示器**（菜单栏移过去），其它显示器全部关闭，只留这块 dummy。取消勾选或用 `--no-headless` 即可恢复。

实现方式：用公开的 `CGConfigureDisplayOrigin` API 提升虚拟屏为主屏；用私有的 `CGSConfigureDisplayEnabled` / `SLSConfigureDisplayEnabled` 关闭其它屏（运行时通过 `dlsym` 查找，与 BetterDisplay 用的是同一个 API）。所有更改**仅对本次登录会话生效**，注销或重启后物理屏一定会恢复。安全保护：绝不关闭虚拟屏自身；当它是唯一活动显示器时什么都不做。若当前 macOS 没有这个私有 API，开关会置灰并说明原因，程序仍以普通模式运行。

**配置 ▸ 显示器黑白名单 ▸** 按 EDID 指纹（vendor / model / serial，重启后仍稳定）给每块物理屏指定角色：

| 角色 | 行为 |
|---|---|
| **白名单 · 正常显示** | 真正的扩展桌面，可以成为主屏；未识别的显示器默认走这一档。 |
| **黑名单 · 仅作为镜像** | 镜像虚拟屏（常见的 HDMI/DP 诱骗器，已知模拟芯片会自动识别），绝不成为主屏。 |
| **黑名单 · 禁用** | Headless 开启期间保持关闭。 |

手动指定会写入 `~/.macvscr/display-policy.json`，**全部恢复为自动**可清空覆盖规则。

## 配置文件

所有状态都保存在用户主目录下：

| 路径 | 内容 |
|---|---|
| `~/.macvscr/config.json` | 上次生效的分辨率 / HiDPI / DPI / 刷新率 / 名称 / headless 状态；命令行参数会覆盖并记住。 |
| `~/.macvscr/presets.json` | 旧版可编辑预设库（菜单已不再读取；分辨率全部随代码内置）。 |
| `~/.macvscr/display-policy.json` | 逐屏的白名单 / 仅镜像 / 黑名单覆盖规则。 |
| `~/.macvscr/instance.lock` | 单实例锁，进程退出时自动释放。 |
| `~/.macvscr/macvscr.app` | `setup` / 登录自启安装的稳定 `.app` 包。 |
| `~/.macvscr/display-automation.json` | 两个按显示器连接状态自动退出 / 启动的开关。 |
| `~/Library/LaunchAgents/npm.macvscr.plist` | 用户级登录自启服务。 |
| `~/Library/LaunchAgents/npm.macvscr-display-watch.plist` | 可选：每 30 秒检查一次「无真实显示器则启动」。 |
| `~/Library/Application Support/macvscr/built-in-display.json` | 保存的内建显示器 ID，供 `macvscr display on` 重新连接。 |

完全卸载：`macvscr uninstall`（删除 LaunchAgent、`~/.macvscr/` 与 shell alias）。

## 0.7.0 更新内容

本版本线汇集了本仓库在 0.5.x 基础上累积的改进：

- **单虚拟屏原地切换**：复用已有描述符、接管遗留幽灵屏，规避切换分辨率时导致 WindowServer 崩溃和崩溃循环的路径（[交接说明](docs/2026-11-29-windowserver-crash-fix-handoff.md)）。
- **重启与崩溃恢复**：单实例锁、策略看门狗、首次镜像重试、启动 1x 应急回退、显卡上限校验。
- **HiDPI 修复**：`1x ↔ 2x` 可靠切换、密度变化时重建模式族、托盘标签与实际密度严格一致、倍率后缀统一为大写 `@2X`。
- **启动提速**：消除启动期间无效显示事务，18 s → 4.58 s。
- **显示器策略**：基于 EDID 的白名单 / 仅镜像 / 黑名单角色，配套 **显示器黑白名单** 菜单。
- **内置分辨率预设**：前四项为 `MBP` / `1/3UW` / `1/2UW`，完整简体中文 / English 本地化与语言切换。
- **Intel x86_64 支持**、自定义 DPI（100–400%）、刷新率控制，以及可复现的远程桌面帧率基准。
- 补齐单元测试（`swift test`）与调查文档。
- **合并上游 v0.6.0**：内建显示器通断控制（`macvscr display status\|off\|on` + 托盘菜单项），以及配套的 CI 冒烟测试。

## 原理

- **Swift**（SwiftPM + AppKit）加一个小的 `VSCBridge` ObjC++ target。虚拟显示器使用私有的 `CGVirtualDisplay*` 类，这些类位于**公开的 CoreGraphics 二进制**里——不需要 `dlopen`，SIP 保持开启；桥接层向 Swift 暴露纯 C API。
- **HiDPI**：`applySettings` 之后 macOS 不一定自动选中 2× 模式（常落到 1×，导致字体小一倍），桥接层会主动找到目标模式并校验当前真正输出的模式。
- **一个进程、一块屏**：`instance.lock` 防止第二个实例争抢虚拟屏；SIGTERM / SIGINT 时干净地销毁虚拟显示器。
- **CLI + 菜单栏 `.app`**：发布的是纯菜单栏应用（`LSUIElement`）。托盘应用需要用户的 GUI 会话，只能在**登录时**启动（LaunchAgent），不能在开机时启动（LaunchDaemon 没有 WindowServer 会话）。
- **CI**：`.github/workflows/ci.yml` 在 macOS 26 上构建 arm64 并冒烟测试 `--help`；`release.yml` 在打 `v*` 标签时构建双架构，通过可信发布（provenance）发到 npm。

## 构建与测试

```bash
swift build -c release                # 本机原生架构
swift build -c release --arch arm64   # 交叉编译 Apple Silicon
swift build -c release --arch x86_64  # 交叉编译 Intel
swift test                           # macvscrCore 单元测试
.build/release/macvscr --help

# 若 SwiftPM 报 sandbox_apply: Operation not permitted，加 --disable-sandbox。
bash scripts/make_app.sh             # 生成带自定义图标的 dist/macvscr.app
cd npm && node bin/macvscr.js --help # 通过 npm 包装脚本调用本地二进制
```

手动发布 npm（需先配置自己的 trusted publisher）：

```bash
swift build -c release --arch arm64
cp .build/release/macvscr npm/binaries/macvscr-darwin-arm64
swift build -c release --arch x86_64
cp .build/release/macvscr npm/binaries/macvscr-darwin-x64
cd npm && npm publish --provenance
```

## 目录结构

```
Sources/
  VSCBridge/         ObjC++ 桥接：声明 CGVirtualDisplay*，暴露纯 C API
  macvscr/           AppKit 应用：TrayController、VirtualDisplay、菜单、CLI、main
  macvscrCore/       纯逻辑：配置、几何、预设、显示策略、恢复、本地化
Tests/
  macvscrCoreTests/  XCTest 用例（swift test）
  FPS_BENCHMARK.md   可复现的远程桌面编码负载基准
  measure_fps.sh     基准驱动脚本（CPU 采样、编码失败计数）
  load_window.swift  基准用的持续刷新窗口
docs/                调查 / 交接文档（帧率分析、WindowServer 崩溃修复）
.github/workflows/   ci.yml（构建检查）、release.yml（tag → npm 发布）
npm/                 可发布的 npm 包（package.json、bin/macvscr.js、README、LICENSE）
scripts/             make_app.sh、应用图标生成脚本
screenshot/          托盘菜单截图
```

## 验证

```bash
system_profiler SPDisplaysDataType | grep -i virtual
```

## 致谢与协议

本仓库 fork 自作者 [Gaubee/macvscr](https://github.com/Gaubee/macvscr)，基于公开的 CoreGraphics 虚拟显示接口构建。采用 MIT 协议，见 [`npm/LICENSE`](npm/LICENSE)。
