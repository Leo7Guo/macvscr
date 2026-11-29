# macvscr

[English](README.md)

一个 macOS 菜单栏工具，用于创建**可自由控制的虚拟显示器**——任意分辨率、HiDPI（Retina `@2x`）、宽高比，以及 iMac 预设。它解决 headless Mac（例如不接显示器的 Mac mini）远程屏幕共享被锁死在 1920×1080 非 HiDPI 的问题。

npm 包：**[macvscr](https://www.npmjs.com/package/macvscr)** · 命令：`macvscr`

![macvscr 托盘菜单](https://raw.githubusercontent.com/Gaubee/macvscr/main/screenshot/menu.png)

## 安装

```bash
npx -y macvscr@latest setup     # 零安装：稳定二进制 + shell alias + 登录 LaunchAgent
# 或
npm install -g macvscr && macvscr setup
```

需要 macOS 13+，支持 Apple Silicon（arm64）与 Intel（x86_64）。

## 三种运行方式（渐进）

| 模式 | 命令 | 行为 | 停止 |
|---|---|---|---|
| ① 前台 | `macvscr`（默认）/`macvscr run` | 占用终端，打印引导；Ctrl+C 退出 | Ctrl+C |
| ② 后台 | `macvscr run -d` | detached，终端立即返回 | `macvscr stop` |
| ③ 登录服务 | `macvscr setup` | LaunchAgent，登录自启 + 崩溃重启 | `macvscr stop` / `uninstall` |

```bash
macvscr                                  # 前台，默认 3440×1440 @2x
macvscr --auto                           # 自适应：主屏物理像素 ÷ 2 作为逻辑尺寸 + @2x
macvscr --width 2560 --ratio 16:9 --hidpi
macvscr --width 899 --height 1096 --no-hidpi   # 远程场景的低 GPU 负载模式
macvscr run -d --width 2560 --ratio 16:9
macvscr setup --auto                     # 登录自启且自适应（5120×2880 → 2560×1440 @2x）
macvscr setup --width 2560 --ratio 16:9
macvscr status | stop | start | restart | uninstall
```

`--auto` 会读取主屏的物理像素并折半，配合 `@2x` 得到 Retina 逻辑工作区：
`5120×2880 → 2560×1440 @2x`。headless Mac 没有真实面板（只有小块帧缓冲），
此时回退到 5K 等效值 `2560×1440 @2x`。`--width / --height / --ratio / --hidpi`
可覆盖自动推导的值。所有参数对 `run` / `setup` 一样透传，`stop` 退出行为与原版一致。

## 分辨率模型

输入与显示统一用**逻辑像素**；HiDPI（`@2x`）表示物理面翻倍。

- `2560×1440 @2x` → 逻辑工作区 2560×1440，物理 5120×2880（与 macOS 描述 5K iMac 的方式一致）
- `1920×1080`（关闭 HiDPI）→ 逻辑 = 物理 = 1920×1080
- `1200×960 @2x · 5:4`、`1000×1000 @2x · 1:1` → 内置预设，出现在 **Presets ▸** 与 **Width ▸**（物理分别为 2400×1920、2000×2000）
- `1280×800 @2x · 13" MacBook` → 13 寸 MacBook Retina 原生规格（物理 2560×1600，16:10）
- `899×1096 @2x · Portrait` → 竖屏预设（物理 1798×2192，自定义比例）
- `2560×1080 @2x · UW` → 超宽预设（物理 5120×2160，约 21:9）

托盘头部同时显示两者，逻辑/物理不再混淆。

## 菜单栏

点击显示器图标：**Presets ▸**（iMac 尺寸合并并带尾标）、**Width ▸ / Height ▸ / Aspect ▸**（各有 `Custom…` 输入对话框）、**DPI ▸**、**Config ▸**、**Quit**。宽/高/比例联动（宽度为主轴）。切换即实时重建显示器，无需重启。

**Config ▸** 把 **HiDPI**、**Headless**、**Launch at Login** 三个开关作为复选框集中放在一起。它们是菜单内的真实控件，每次点击后菜单都保持打开，可以按任意顺序反复勾选/取消，菜单不会收起。其中的 **Refresh rate ▸** 子菜单（30/60/120 Hz）也会写入 `config.json`。用远程软件连入时，60Hz 的 HiDPI 虚拟屏因捕获+软件编码开销大，容易感觉卡顿——建议先试 **30 Hz**：编码负载直接减半，远程场景下观感差别很小。

如果仍然卡，**关掉 HiDPI**。逻辑分辨率（工作区大小和字体/图标尺寸）保持不变，只是物理 backing store 降到 1×——例如 `899×1096 @2x`（3.94MP）变成 `899×1096 @1x`（0.99MP），GPU 合成和远程编码的像素数直接砍掉 75%。远程窗口很小时，放弃 Retina 锐利度肉眼几乎看不出来。只有当远程窗口接近全屏显示时，才有必要保持 HiDPI 开启。

在 Intel Mac + RustDesk 上实测：同一块 `852×1018` 屏从 `@2x` 切到 `@1x`，编码 CPU 从约 80% 降到约 25%。可复现的基准脚本见 `Tests/FPS_BENCHMARK.md`，完整分析见 `docs/2026-11-29-fps-analysis.md`。

**Launch at Login** 是一个勾选框，用于安装/移除用户级 LaunchAgent（`~/Library/LaunchAgents/npm.macvscr.plist`），指向稳定的 `~/.macvscr/macvscr.app`。它在**下次登录**时生效，不影响当前正在运行的实例。plist 里不写分辨率参数——应用启动时会从 `config.json` 恢复上次的配置（分辨率、HiDPI、DPI、headless）。这与 `macvscr setup` 安装的登录服务等价：菜单开关与命令行共用一个 label 和同一份状态。

## 配置文件

所有设置都保存在用户主目录下的 `~/.macvscr/`：

| 文件 | 内容 |
|---|---|
| `~/.macvscr/config.json` | 上次生效的分辨率 / HiDPI / DPI / 名称 / headless 状态（下次启动自动恢复）。命令行参数会覆盖并记住。 |
| `~/.macvscr/presets.json` | 你在 **Manage Custom Presets…** 里添加的自定义预设。 |

完全卸载：`macvscr uninstall`（会删除 LaunchAgent、`~/.macvscr/` 和 shell alias）。

## Headless / 屏幕共享

1. 在 headless Mac 上运行 `macvscr setup`，从菜单栏选一个预设。
2. 从另一台 Mac 屏幕共享连入，在 **View** 菜单选中该 dummy。
3. 远程会话以所选几何尺寸 + Retina 渲染。

### Headless 模式（设为主屏 + 关闭其它屏）

对于真正的无头服务器，在菜单栏勾选 **Headless (main + disable others)**（或用 `--headless` 参数）：把虚拟显示器设为**主显示器**（菜单栏移过去），并**关闭其它所有显示器**，只留这块 dummy。要点：

- 菜单栏：**Headless (main + disable others)** 勾选框，状态持久化到 `config.json`。
- 命令行：`macvscr setup --headless` / `macvscr --headless --width 2560 --ratio 16:9`。
- 取消勾选或用 `--no-headless` 即可恢复所有被关闭的显示器。

实现方式：用公开的 `CGConfigureDisplayOrigin` API 把虚拟显示器提升为主屏；用私有的 `CGSConfigureDisplayEnabled` / `SLSConfigureDisplayEnabled` 调用关闭其它屏（运行时通过 `dlsym` 查找，与 BetterDisplay 用的是同一个 API）。所有更改**仅对本次登录会话生效**，注销或重启后物理屏一定会恢复。安全保护：绝不会关闭虚拟显示器自身；如果它是唯一的活动显示器则不做任何关闭。若你的 macOS 版本没有这个私有 API，菜单项会置灰并说明原因，程序仍以普通模式运行。

## 原理

- **Swift**（SPM，AppKit）。虚拟显示器走私有 `CGVirtualDisplay*` ObjC 类——它们位于**公开的 CoreGraphics 二进制**内，无需 `dlopen`，**SIP 保持开启**。ObjC 声明放在一个小的 `VSCBridge` target，对 Swift 暴露纯 C API。
- **HiDPI**：`applySettings` 后 macOS 不一定会自动选中 2× 模式（常落到 1×，导致字体/图标小一倍）。桥接层会主动找到「物理 = 逻辑 × 2」的模式并切换，确保 `backing scale = 2.0`。
- 纯 CLI，无 `.app`。菜单栏托盘应用只能在**登录时**启动（LaunchAgent），不能在开机时（LaunchDaemon 没有 GUI 会话）。
- 内置 arm64 + x86_64 二进制由 CI 重建，经**可信发布（provenance）**发布到 npm。

## 构建

```bash
swift build -c release                # 本机原生架构（arm64 或 x86_64）
swift build -c release --arch arm64   # 如需交叉编译 arm64
.build/release/macvscr --help

# 若 SwiftPM 报 sandbox_apply: Operation not permitted，加 --disable-sandbox。

# 使用本地构建的二进制走 npm 命令行入口：
cd npm && node bin/macvscr.js --help
```

## 发布（CI）

打 `v*` 标签触发 `.github/workflows/release.yml`（macos-26 runner → 构建 arm64 与 x86_64 → `npm publish --provenance`）。

## 验证

```bash
system_profiler SPDisplaysDataType | grep -i virtual
```

MIT 协议。
