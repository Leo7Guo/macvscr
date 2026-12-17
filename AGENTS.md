# AGENTS.md — macvscr 协作约定

本文件给在本仓库工作的 AI agent 与开发者看的约定。与用户沟通用**简体中文**，但代码、命令、commit message 按下列规则。

## Git 提交约定（必须遵守）

- **所有 git commit message 一律用英文**，包括标题和正文；不要用中文写 commit。
- 标题采用 Conventional Commits 格式：`type(scope): short imperative description`
  - 合法 type：`feat` / `fix` / `docs` / `test` / `refactor` / `chore` / `perf` / `build`
  - 示例：`fix(presets): align 1/3UW and 1/2UW geometry with UU client`
  - 示例：`feat(presets): add UW preset at 2560x1080 @2x and raise GPU ceiling`
- 正文用英文写明动机、前后差异、验证结果；中文只出现在与用户的对话和工作日志里。
- **本地可以直接 commit，但 git push 必须先得到用户明确同意**（用户说"推送"/"push"才算）。默认只提交，不推送。
- 不要 `git commit --amend` 改写已有提交，也不要 force push；用新提交追加。
- 不要擅自 stash、reset 或丢弃用户未提交的工作。提交前先 `git status`，若工作区有本次任务之外的改动，保留原样或按用户明确指定处理。

## 项目简介

macOS 菜单栏虚拟显示器工具。SwiftPM + AppKit，含一个 ObjC++ 的 VSCBridge target。虚拟显示器使用 CoreGraphics 公共二进制里的私有 `CGVirtualDisplay*` 类（不 dlopen、保持 SIP 开启）。发布形态是菜单栏 agent（`LSUIElement`）+ npm 包；CI 在 `.github/workflows/`。

## 关键约束（改代码前先看）

- **HiDPI**：`applySettings` 后 macOS 常常落到 1x，bridge 必须主动找到并切到目标 2x 模式，并校验实际扫描输出的模式，不能只信任请求值。
- **单实例**：`instance.lock` 防止第二个实例争用虚拟显示器槽位；SIGTERM/SIGINT 退出时清理显示器。
- **启动方式**：菜单栏 app 需要 GUI session，用 LaunchAgent 在登录时启动，绝不用 LaunchDaemon（无 WindowServer session）。
- **GPU 上限**：`DisplayRecovery` 的 `maxPhysical` 为 `5120x2304`，用于放行 UW（5120x2160）同时拦住会令 WindowServer assert 的 6880x2880 / 5120x2880。改动前先确认目标机器 GPU 实际支持的模式表，别只信保守常量，也别盲目放宽。
- **预设几何（当前口径）**：`1/3UW = 852x1005 @2x`（物理 1704x2010，匹配 UU 客户端）、`1/2UW = 960x754 @2x`（物理 1920x1508）、`UW = 2560x1080 @2x`（物理 5120x2160，等同 5K 超宽显示器）。改预设必须同步 `Presets.swift`、`commonModes`、测试和文档；预设不允许分辨率重复。
- **架构**：ssf 是 Intel（x86_64）。`.build/release` 软链可能被交叉编译改成 arm64，构建时显式加 `--arch x86_64` 并用 `file .build/release/macvscr` 确认架构，再 `bash scripts/make_app.sh` 打包。
- **launchd 托管**：ssf 上有 `npm.macvscr` 和 `npm.macvscr-display-watch` 两个 LaunchAgent（KeepAlive）。替换二进制或做分辨率实验前先 unload，完成后 load 回来；实验结束务必把分辨率恢复到正常预设。
- **验证分辨率**：用 CoreGraphics 读实际模式（`mode` 是逻辑尺寸、`backing` 是物理像素），并多次采样确认稳定、config 不回退；不要只看启动瞬间的一次读数。

## 构建与测试

```bash
swift test                                  # 全部单元测试
swift build -c release --arch x86_64         # Intel 主机
swift build -c release --arch arm64          # Apple Silicon
# SwiftPM 报 sandbox_apply: Operation not permitted 时加 --disable-sandbox
bash scripts/make_app.sh                     # 打包 dist/macvscr.app
.build/release/macvscr --help
cd npm && node bin/macvscr.js --help
```

## 验证

```bash
system_profiler SPDisplaysDataType | grep -i virtual
```

更精确的生效模式用 CoreGraphics 脚本读取（逻辑 + backing + 刷新率），改分辨率后连续采样数次确认没有回退。
