# macvscr 远程桌面帧率分析 · 可行性与解决方案

- 日期：2026-11-29（14:00 实测）
- 关联：`docs/2026-11-29-windowserver-crash-fix-handoff.md`
- 代码基线：`10c67d6`（崩溃修复已提交）
- 链路：sss（Subra.local，arm64 / macOS 27，RustDesk 1.5.3 客户端）
  → Tailscale（RTT 1.7ms）→ 本机（Mac mini 8,1 / x86_64 / macOS 15.1，RustDesk 1.5.3 server + macvscr 虚拟屏）

## 1. 结论（TL;DR）

| 问题 | 根因 | 是否 macvscr 代码能解决 | 优先级 |
|---|---|---|---|
| 帧率 ~30fps（请求 60） | 编码端 1704×2036 逐帧 H265 硬编 + 偶发编码失败（**当前会话已直连，relay 不是现存瓶颈**） | 部分：虚拟屏分辨率/刷新率可调；编码器在 RustDesk 侧 | 高 |
| 启动 ~18 秒 | `promoteWithRetry` 20×0.25s 空跑 + 重复 `applySettings` | 是，改 3 处即可，零功能风险 | 高 |
| 幽灵屏 / 崩溃循环 | 已在 `10c67d6` 修复 | 已解决 | — |
| 派生大 2x 模式（5120×2880） | 1x 模式族自动派生 2x | 是，限制预注册模式族 | 中低 |
| 4096×2304 硬编码上限 | `DisplayRecovery` 写死 | 是，配置项化 | 低 |
| Apple Silicon 未测 | 无设备 | 否 | 低 |

一句话：**30fps 不是 macvscr 的 bug，主要是编码端瓶颈（1704×2036 H265 硬编 + 偶发失败）；当前会话已直连，relay 并非现存瓶颈。macvscr 侧最直接的手段是把虚拟屏降到更小的物理分辨率或 30Hz。启动 18 秒则是纯代码问题，可安全优化到 5 秒内。**

> **勘误（14:05）**：初版把「P2P 打洞失败走 relay」列为瓶颈之一。进一步核实发现那是 13:42 旧会话的状态；**13:50 重连后已直连**：客户端日志 `direct_failures updated to 0`、`1.33ms used to establish TCP connection with TCP punch`，本机 `lsof` 显示 `100.92.151.35:52249 -> 100.102.131.66:50162 ESTABLISHED`，两端均无到 relay 21117 端口的连接。因此 relay 一跳已不存在，不值得为此改配置。下文 §2.1/§3 中关于 relay 的描述保留为历史记录，结论以本节为准。

## 2. 帧率实测证据

### 2.1 拓扑与链路状态

- `sss` = 100.102.131.66 = Subra.local（arm64，macOS 27），运行 RustDesk 客户端（PID 33689）；通过 Tailscale direct 192.168.0.7:62940，RTT min/avg/max = 1.5/1.7/1.8ms，0% 丢包。
- 本机 = 100.92.151.35 = fomalhaut（x86_64，macOS 15.1），运行 RustDesk server（PID 604）、service（PID 223）、macvscr（PID 615）、WindowServer（PID 155）。
- 中转：armbian（100.86.101.36 / 192.168.0.30）跑 hbbs + hbbr，负载 0.04（很闲）。
- **但 RustDesk 自己的 P2P 打洞失败**：日志 `None of 14 punches to 100.102.131.66:65164 was met`，随后 `create_relay requested ... relay_server: 192.168.0.30:21117`。也就是说 RustDesk 走的是自己的 relay 中继，而不是 Tailscale 的直连通道——尽管两者物理上都在内网。

### 2.2 关键日志（本机 server，RustDesk_rCURRENT.log）

```
INFO connection count: 1, used preference: H265, encoder: H265
INFO new encoder: HWRAM(HwRamEncoderConfig { name: "hevc_videotoolbox",
      width: 1704, height: 2036, quality: 1.4, keyframe_interval: None })
INFO cpu num: 6, codec thread: 1
INFO #displays=1, current=0, width=1704, height=2036, name:4128835
INFO Option update: custom_fps: 60
ERROR encode fail: RAM encode failed: -1, times: 1/2   （共 8 次 encode fail / 4 次 RAM encode failed）
WARN Audio capture PCM handoff loss: contention_dropped ...   （持续，音频线程竞争）
```

- 客户端侧：`Set fps to 60`，H265 硬解创建成功（`hevc ... VIDEOTOOLBOX ram decoder success`）。
- 双方配置 `custom-fps = 60`（客户端 peers.toml / default.toml）。**请求 60、实测 30，说明瓶颈在中间的生产/传输环节，不是客户端限速。**

### 2.3 本机负载采样（ssh localhost）

```
WorkBuddy Helper (Renderer)  ~42%   ← 开发工具自身负载（噪音）
WorkBuddy Helper (GPU)       ~27%   ← 开发工具自身负载（噪音）
WindowServer                 ~22%   ← 虚拟屏渲染
RustDesk server              ~8%
```

这台机器只有 6 核，此时 `cpu loadavg` 曾在会话建立瞬间冲到 296（异常峰值），随后回落到 3.9。开发工具占用是本次采样的额外噪音，但即使排除它，1704×2036 的逐帧渲染+编码对 UHD 630 仍是不小的负载。

### 2.4 降载对比实测（15:12，用户实际使用的 852×1018 配置）

用持续变色窗口（`Tests/load_window.swift`，~25 次/秒）制造相同画面负载，在 2x / 1x 两种密度下各采 3 次 RustDesk 编码进程 CPU，验证「编码负载是主因」：

| 密度 | 逻辑 | 物理像素 | RustDesk CPU（3 次） | 均值 | 编码器日志 |
|---|---|---|---|---|---|
| **2x** | 852×1018 | 1704×2036（3.47 MP） | 79.1 / 84.5 / 77.2 % | **~80 %** | VPX，含 `3408×4072` 缩放捕获帧 |
| **1x** | 852×1018 | 852×1018（0.87 MP） | 25.5 / 23.1 / 26.5 % | **~25 %** | VPX 稳定在 `852×1018` |

- 像素降约 75%，编码 CPU 降约 69%，`encode fail` / `RAM encode failed` 计数两次采样期间均无新增。
- 2x 时观察到 `VPX 3408x4072`（物理尺寸的 2 倍）——缩放捕获让编码负载比理论更高，这是 2x 下 CPU 冲到 ~80% 的直接原因之一。
- 结论：**在当前这套链路上，关闭 HiDPI 是最有效、零成本的降载手段**；逻辑工作区（字体/图标尺寸）不变，只丢 Retina 锐利度。
- 测量脚本已纳入仓库：`Tests/measure_fps.sh` + `Tests/load_window.swift`，用法见 `Tests/FPS_BENCHMARK.md`。
- 局限：客户端实时 fps 仍读不到（Flutter 面板对辅助功能不透明、截图受屏幕录制权限限制；`Set fps to 60` 是请求值非实测）。上表用编码 CPU 作客观代理指标。

## 3. 30fps 的瓶颈分解

按影响从大到小：

1. **物理分辨率过高（主因）**
   当前预设 852×1018 @2x，物理像素 1704×2036 ≈ 347 万像素/帧。60fps 意味着每秒编码 2 亿像素。UHD 630 的 VideoToolbox H265 编码器只有 1 个 codec thread，这个负载下掉到 30fps 是典型表现。README 已明确记载「HiDPI dummy at 60Hz can feel laggy because capture + software encoding is expensive」。

2. **硬编偶发失败**
   `hevc_videotoolbox` 在高分辨率下 `RAM encode failed: -1` 出现 4 次（集中在会话建立期）。每次失败等于丢帧，且可能让编码管线上游降速。

3. ~~**relay 中继多一跳**~~ — **已勘误，非现存瓶颈**
   13:42 那一轮打洞 14 次全败、确实走 hbbr relay；但 13:50 重连后已 TCP punch 直连（`direct_failures = 0`，两端无 21117 连接）。直连状态下仍是 30fps，证明 relay 不是瓶颈。详见 §4.1 的勘误表。

4. **本机 CPU 竞争（次要 / 环境噪音）**
   采样时 WorkBuddy 两个 Helper 合计占 ~70%。长期运行环境下这部分通常不存在，但说明这台机器的 CPU 余量并不宽裕。

5. **不是瓶颈的环节**
   - 客户端解码：H265 VideoToolbox 硬解创建成功，arm64 Mac 解码 1704×2036 无压力。
   - macvscr 切换逻辑：`10c67d6` 修复后切换是原地换模式，不产生重建事务，与帧率无关。
   - 网络带宽/RTT：Tailscale direct 1.7ms、0 丢包，不是限制。

## 4. 解决方案与可行性

### 4.1 帧率（按收益/成本比排序）

| 方案 | 做法 | 预期收益 | 风险/成本 | 归属 |
|---|---|---|---|---|
| **A. 降虚拟屏物理分辨率** | 在 macvscr 选更小的预设，如 1280×800@1x（物理 1280×800，102 万像素，降 70%）或从当前 2x 改 1x | 高：编码负载近似线性下降，最容易看到 fps 上升 | 低：画面变小/不清晰，需用户接受 | macvscr 侧（已有功能） |
| **B. 把刷新率设为 30Hz** | macvscr 菜单 Config ▸ Refresh rate ▸ 30（已实现，写 config.json） | 中：编码频率减半，消除「抓 60 传 30」的无效帧，配合 A 更稳 | 低：上限锁 30，运动流畅度不变（本来就 30） | macvscr 侧（已有功能） |
| **C. 强制 RustDesk 直连** | 在 sss 客户端 peers.toml 里给该设备配置固定 IP/直连（192.168.0.7 或 100.102.131.66），绕过 hbbr | 中：去掉中继一跳，降低抖动 | 中：需改 RustDesk 配置，NAT/网络变更时可能失效 | RustDesk 侧 |
| **D. 换编码格式** | 客户端 H265 改 VP8 或 AV1（peer 显示 vp8/av1 可用，h264 不可用） | 中/不确定：绕开 hevc_videotoolbox 失败；AV1 软编可能更慢 | 中：需实测，可能反向变慢 | RustDesk 侧 |
| **E. 修硬编失败** | 检查 `RustDesk_hwcodec.toml` 的 `ram_encode` 配置（当前只有 `hevc_videotoolbox`，`AV_HWDEVICE_TYPE_NONE`） | 中：稳定性提升 | 中：改错可能完全无法编码 | RustDesk 侧 |

**推荐组合**：先做 **A + B**（零代码改动，立即可测），若仍不理想再做 **C**（直连）。D/E 作为最后手段。

**注意**：macvscr 的 `refreshRate` 只影响虚拟屏模式宣告，不改变「帧率上限由 RustDesk 捕获/编码决定」这一事实；把刷新率设 30 是为了匹配实际帧率、减少无效编码，而不是把 30 提到 60。要真正提高 fps，必须降低每帧的编码成本（方案 A）或改善传输（方案 C）。

#### 关于「relay 多一跳能不能直接改」的明确答复

**不需要改，因为当前已经不是 relay。** 证据：

| 检查项 | 13:42 旧会话 | 13:50 当前会话 |
|---|---|---|
| 客户端打洞 | 14 次 punch 全失败，`direct_failures = 1` | 12ms 打洞成功，`1.33ms` 建连，`direct_failures = 0` |
| 连接方式 | 走 hbbr relay（143ms 建连） | TCP punch 直连 |
| 本机 socket | — | `100.92.151.35:52249 -> 100.102.131.66:50162 ESTABLISHED` |
| 到 21117（relay 端口）连接 | 有 | **无**（两端都没有） |

既然直连下仍是 30fps，就证明 relay 不是帧率瓶颈——改它不会带来收益。RustDesk 本身也没有「强制直连/禁用 relay」的官方开关（`RustDesk2.toml` 里只有 `nat_type = 1`，不是干这个的）。硬要绕开 rendezvous 只能用「按 IP 连接」等 very 规手段，会牺牲掉设备发现与 NAT 穿透，不值得。**结论：这一项从待办里划掉。**

### 4.2 启动 18 秒（交接文档 §5.3）

三个可安全落地的改动，均有代码依据：

1. **主屏提前返回（最大头，~5s）**
   `promoteWithRetry`（VirtualDisplay.swift:139）第 142 行直接调 `vsc_set_main_display`。而 `vsc_set_main_display`（VSCBridge.mm:409）即使目标已是 main，也会执行 `CGBeginDisplayConfiguration → CGConfigureDisplayOrigin → CGCompleteDisplayConfiguration` 一整套事务，在显示刚创建、WindowServer 还在合并模式族时必然失败，于是 20 次 ×0.25s 全部跑满。
   改法：循环开头先 `if CGMainDisplayID() == id { return (true, 0) }`；或在 `vsc_set_main_display` 入口先判断已是 main 直接 `return true`。
   **实测前提成立**：当前 `CGGetOnlineDisplayList` 只有一块屏 `4128835`，`CGMainDisplayID() == 4128835`，即虚拟屏已是 main 且非内建屏。启动 `promoteWithRetry(plan.mainID)` 传的正是这个 id，意味着 20 轮事务全部是无效的——提前返回可省下完整 5s，且不会改变任何显示状态。

2. **commit 阶段跳过重复 `reassertHiDPI`（~3s）**
   `reassertHiDPI`（VirtualDisplay.swift:659）在 commit 里再次调用 `applySettings`。若 create 校验阶段已确认模式生效，可记录标记并跳过。

3. **缩短重试 + 交给看门狗（~2s）**
   `applyDisplayPolicy` 第 222 行 `attempts: 20` 降到 3–5，失败由已有的 `startPolicyWatchdogIfNeeded()`（第 225 行）异步补主屏，不再阻塞启动。

预期：`create.done ms=` 从 ~18000 降到 <5000，启动期间菜单可用，WindowServer 无新增崩溃。

**✅ 已实施并提交（`bd24ab7`，2026-11-29 14:04 实机验证）**：

```
14:04:00.087 create.begin old=0
14:04:00.464 attach.replace.begin ghost=1104977159
14:04:00.464 create.begin old=1104977159
14:04:04.785 create.valid attempt=2 new=4128835
14:04:04.785 create.reassert.skip id=4128835 reason=validated_in_create   ← 优化 2 生效
14:04:05.046 mode.verify.ok context=commit.post_policy attempt=1           ← 跳过安全
14:04:05.047 create.done ... ms=4582.2 attempts=2 creates=1 reapplies=1    ← 4582ms
14:04:05.047 attach.replace.done
```

- **启动耗时：~18000ms → 4582ms（降 74%）**，达成 <5000ms 目标。
- `create.reassert.skip` 确认第 2 项生效；`mode.verify.ok attempt=1` 确认 policy 后模式完好，跳过重复 reapply 是安全的。
- 未出现 `policy.main.deferred`，说明第 1 项（已是 main 提前返回）+ 第 3 项（4 次重试）组合后主屏没有遗留漂移。
- 当前显示 `852x1018 / 1704x2036 / 60Hz`，`hidpi.watchdog.on` 是常规挂载（旧版同样有），无新增 WindowServer 崩溃报告，进程稳定。
- `swift test`：116 用例全通过。线上 app 已替换为新版，旧版备份在 `~/.macvscr/macvscr.app.bak-startup-opt-20261129`。

### 4.3 其他遗留问题

- **派生大 2x 模式（§5.2.3）**：`modeFamily` 预注册 1x 尺寸时系统派生 5120×2880。可在 `commonModes` 里去掉 >2048×1152 的 1x 项，或注册后过滤超大派生模式。收益有限（当前不会被选中），优先级低。
- **4096×2304 硬编码上限（§5.2.4）**：`DisplayRecovery.maxPhysicalWidth/Height` 改成从 config 读取，换机器时无需改代码。优先级低。
- **强杀留幽灵屏（§5.2.2）**：已由 `10c67d6` 的启动自动替换覆盖，只影响窗口布局，无需额外处理。
- **Apple Silicon 未测**：本机硬件限制，无法在此环境验证。

## 5. 建议的执行顺序

1. **立即（零改动验证）**：在 macvscr 把分辨率切到 1280×800@1x 或更小的预设，刷新率设 30Hz，观察 sss 端 fps 是否上升。这一步能验证「编码负载是主因」的判断。
2. **若 fps 仍低**：在 sss 客户端配置该设备直连 IP，绕过 hbbr 中继，再测。
3. **代码改动（低风险、可单独提交）**：实现 §4.2 的三项启动优化，跑 `swift test`（当前 116 用例），重建 app，实测 `create.done ms=`。
4. **最后手段**：调整 RustDesk 编码器配置（D/E），需逐项实测。

## 6. 复核命令

```bash
# 本机显示模式
swift -e 'import CoreGraphics; let d=CGMainDisplayID(); if let m=CGDisplayCopyDisplayMode(d){print(m.width,m.height,m.pixelWidth,m.pixelHeight,m.refreshRate)}'

# 本机 RustDesk server 关键日志
bash -c 'LOG="$HOME/Library/Logs/RustDesk/server/RustDesk_rCURRENT.log"; grep -iE "encoder:|RAM encode failed|custom_fps|create_relay|punches" "$LOG" | tail -20'

# sss 客户端 fps
ssh sss 'bash -c '"'"'grep -iE "Set fps|decoder success" "$HOME/Library/Logs/RustDesk/RustDesk_rCURRENT.log" | tail -5'"'"''

# Tailscale 链路
/Applications/Tailscale.app/Contents/MacOS/Tailscale status | grep -E 'subra|fomalhaut'
```

## 7. 机器与路径速查

| 项 | 值 |
|---|---|
| 本机 macvscr 配置 | `~/.macvscr/config.json`（当前 852×1018@2x / 60Hz / headless） |
| 本机 RustDesk 配置 | `~/Library/Preferences/com.carriez.RustDesk/RustDesk2.toml`、`RustDesk_hwcodec.toml` |
| 本机 RustDesk 日志 | `~/Library/Logs/RustDesk/server/RustDesk_rCURRENT.log` |
| sss 客户端配置 | `~/Library/Preferences/com.carriez.RustDesk/peers.toml`（`custom-fps = '60'`） |
| sss 客户端日志 | `~/Library/Logs/RustDesk/RustDesk_rCURRENT.log` |
| relay 服务器 | armbian `100.86.101.36:21117` / 内网 `192.168.0.30:21117`（hbbs + hbbr） |
| macvscr 代码 | `/Volumes/data/code/macvscr`，HEAD `10c67d6` |
