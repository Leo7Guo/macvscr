# macvscr WindowServer 崩溃修复 · 交接文档

- 日期：2026-11-29（最后一轮更新 13:35）
- 机器：Mac mini 8,1（Intel UHD 630，x86_64），macOS 15.1
- 代码基线：`08035ba`（工作区有未提交改动，即本次修复）
- 线上 bundle：`~/.macvscr/macvscr.app`（当前 PID 68305 运行中）
- 构建产物：`dist/macvscr.app`
- 崩溃报告：`/Library/Logs/DiagnosticReports/WindowServer-2026-11-29-120138.ips`（当天 6 份，最后一崩 12:01:36）

## 1. 结论（TL;DR）

| 项目 | 状态 |
|---|---|
| 原地切换（不销毁重建虚拟屏） | 已实现，实机验证通过 |
| 菜单勾选跟随当前分辨率（含 DPI%） | 已修复，实机验证通过 |
| 超核显规格配置拦截 | 已实现，实机验证通过（5120×2880 被拒） |
| 旧崩溃版本遗留的幽灵虚拟屏 | **启动时自动替换为自有屏，已实机验证，不再需要注销/重启** |
| RD/UU 四个常用预设 | 全部首次点击即生效，勾选跟随 |
| 1x 预设（如 2560×1440） | 首次点击切换成功 |
| 连续快速切换 | 7 连切无丢弃、无崩溃；WindowServer 未重启 |
| 异常重启后的崩溃循环保护 | 已实现 |
| 打包替换 | 已完成并安装 |

一句话：**问题已修好并在本机实测通过。之前「完全点不动」不是 4096×2304 上限拦截，而是旧版本遗留的无主虚拟屏模式表被冻结，新尺寸永远注册不进去；现在启动时会把这块遗留屏安全替换成自有屏，之后每次切换都是原地换模式。**

## 2. 根因

### 2.1 WindowServer 为什么崩

崩溃报告触发线程是 WindowServer 主线程，`EXC_CRASH / SIGABRT`：

```
libsystem_c.dylib  __assert_rtn
SkyLight  (anonymous namespace)::PKGDisplay_display_config_changed(...)
SkyLight  ServerNotifier::invoke_callbacks(...)
SkyLight  WSPostLocalNotification
CoreDisplay  CGXDisplaysDidReconfigure
CoreDisplay  reconfigureDisplays(CGXReconfigurationOptions*)
SkyLight  run_timer_pass
SkyLight  CGXRunOneServicesPass
SkyLight  server_loop
```

即：显示配置变更 → 广播变更通知 → `PKGDisplay_display_config_changed` 断言失败 → abort。崩溃点在 WindowServer 自己的重配回调里，不在 macvscr 进程里。

触发链：

1. 旧实现每次切换走 `safeRebuild()`：销毁虚拟屏 → 重建 → 校验/回滚，一次点击产生多次显示配置广播。
2. `3440×1440 @2x` 的描述符是 6880×2880，远超 UHD 630 的物理能力；WindowServer 在重配广播里断言。
3. WindowServer 被 launchd 拉起后，macvscr 也被 `KeepAlive` 拉起，旧代码启动即重建，形成「崩溃 → 重启 → 再重建 → 再崩」循环，CPU 打满。
4. 死掉的进程留下 `CGVirtualDisplay`，所有权随进程消失，其他进程**无法销毁**，成了幽灵屏。

### 2.2 为什么「所有分辨率都点不动」

这一轮实测确认：**4096×2304 上限并不是主因**。用户常用预设的物理像素都远低于上限：

| 预设 | 逻辑 | 物理 | 是否被上限拦截 |
|---|---|---|---|
| MBP | 1280×800 | 2560×1600 | 否 |
| RD 1/2 | 960×768 | 1920×1536 | 否 |
| UU 1/2 | 960×754 | 1920×1508 | 否 |
| UU 1/3 | 852×1005 | 1704×2010 | 否 |
| RD 1/3 | 852×1018 | 1704×2036 | 否 |

日志里点击 852×1018 时是 `mode.select ok=false valid=false ... modes=9`，而不是 `apply.rejected`：请求通过了上限检查，卡在幽灵屏只有 9 个冻结模式、无法新增。

根因有两层：

1. **幽灵屏模式表冻结**：无主屏只能切换到它已注册的模式，`applySettings` 无法作用于不拥有的对象，所以任何新尺寸都失败。
2. **CoreGraphics 异步注册**：即使在自有屏上 `applySettings` 成功，新加的模式也不会立刻出现在本进程的 `CGDisplayCopyAllDisplayModes` 里，必须完成一次显示配置事务才会合并；旧代码在事务前就校验，导致「第一次点失败、第二次点成功」。

## 3. 改了什么

### 3.1 `Sources/macvscr/VirtualDisplay.swift`

- **接管遗留屏**（`adoptOrphan`，L739）：发现上一个进程留下的虚拟屏时先附着，保证任何时刻都有屏幕，绝不先销毁。
- **一次性替换遗留屏**（新逻辑）：附着后若不在崩溃恢复模式，就在遗留屏仍在线时创建一块自有屏；新屏校验通过后，`commit` 里的 `retireOrphanVirtualDisplays` 才停用遗留屏，**不存在零屏幕窗口**。失败则原样保留附着屏。用 `isReplacingGhost` 防递归。
- **切换只做原地 mode select**（`reconfigure`，L1073）：自有屏/附着屏都在同一个 `CGVirtualDisplay` 上换模式，`safeRebuild()`（销毁重建）整段删除。
- **未预注册模式原地追加**（`selectExisting`）：容量内先 `reapply` 把新尺寸追加到同一描述符，再选模式。
- **提交事务 + 重试**（关键修复）：`reapply` 后调用新增的 `vsc_recommit_current_mode()` 完成一次显示配置事务，强制 WindowServer 合并新模式；随后最多 12 次「选模式 + 泵 run loop + 校验」，解决异步注册导致的首次失败。
- **run loop 泵**（`pumpDisplayNotifications`）：`create` 阻塞主 run loop 时，本进程读不到新模式表（其他进程能看到）。创建/切换/重试期间短暂泵 run loop，让显示变更通知落地。
- **描述符容量固定 GPU 上限** `4096×2304`，预注册只保留 `commonModes` + 当前目标，避免超大模式族。
- **硬拦截**：`create` / `reconfigure` 入口先 `DisplayRecovery.fitsHardware(cfg)`，超限不发出任何显示事务。
- **串行化**：`isReconfiguring` + `createDepth`（创建期间泵 run loop 可能派发菜单动作，直接丢弃嵌套重配）。
- **崩溃恢复模式**：`enterCrashRecovery()` 后只附着、不创建，创建预算 60s → 8s。

### 3.2 `Sources/VSCBridge/`（C++ 桥）

- 新增 `vsc_recommit_current_mode(displayID)`：用当前模式完成一次 `CGBeginDisplayConfiguration → CGConfigureDisplayWithDisplayMode → CGCompleteDisplayConfiguration`，把 `applySettings` 新增的模式族真正合并进 WindowServer。这是「第一次点击不生效」的直接修复。
- `vsc_validate_display` / `vsc_apply_hidpi_mode` 保持原语义。

### 3.3 `Sources/macvscr/TrayController.swift`

- **启动标记 / 崩溃循环保护**：启动写 `~/.macvscr/startup.inflight`；已存在则进入 attach-only。稳定 8 秒且 `displayID != 0` 后删除。
- **切换防抖**：120ms `DispatchWorkItem` 合并连续点击，只应用最后一次。
- **超限提示**：显示事务前检查 `fitsHardware`，超限弹通知「超出本机显卡上限（最大 4096×2304）」。
- **勾选修复**（`isActive(_:)`，L599）：按 `applied` 匹配宽、高、密度、实际 DPI%；内置与自定义一视同仁。
- **「分辨率」菜单即收藏列表**：内置预设一次性种入 `PresetLibrary`，所有行都可编辑/删除/排序。

### 3.4 `Sources/macvscrCore/`

- `DisplayRecovery`：新增 `maxPhysicalWidth/Height = 4096/2304` 与 `fitsHardware(...)`。
- `Presets` / `PresetStore`：内置预设转成可编辑 `CustomPreset`；首次启动种入，老库一次性补齐；`macvscr.presetLibrarySeeded` 防止删掉的内置项复活。
- `L10n`：新增超限提示中英文。

### 3.5 测试

- `swift test`：116 个用例全部通过（新增硬件上限边界用例）。

## 4. 实机验证结果（最终版，PID 68305）

当前显示：`id=4128834`，`virtual=true`，`active=true`，`main=4128834`，`mode=852x1018`；`config.json` 为 852×1018@2x。

| 操作 | 结果 |
|---|---|
| 启动时发现遗留屏 `1104977158` | 附着 → 创建自有屏 `4128834` → 遗留屏消失，全程有屏 |
| 首次点 `RD 1/2`（需新注册 1920×1536） | 首次点击即成功，`mode=960x768`，勾选跟随 |
| 首次点 `5:4 1200×960 @2X` | `mode.reapply ok=true recommit=true` → `mode=1200x960`，首次成功 |
| `RD 1/2` / `UU 1/2` / `UU 1/3` / `MBP` / `RD 1/3` | 逐个切换全部生效，display id 始终 `4128834`，勾选同步 |
| `16:9 • 2560×1440`（1x） | `mode=2560x1440`，勾选跟随，再切回 RD 1/3 正常 |
| 7 连快速切换 | 最终落在最后一次（RD 1/3），无 `reconfigure.busy`、无崩溃 |
| 超规格 `16:9 • 2560×1440 @2X` | `apply.rejected ... exceeds_gpu_ceiling`，屏幕不变 |
| WindowServer | 仍是最初 PID 54761（12:01 启动），**未再重启** |
| 崩溃报告 | `/Library/Logs/DiagnosticReports` 最新仍是 12:01:38，之后无新增 |
| CPU | macvscr 0%，WindowServer 约 13.7%（远程桌面渲染负载，非满载） |

## 5. 现在的行为与遗留事项

### 5.1 幽灵屏不再是阻塞项

- 旧崩溃版本留下的无主屏会在**启动时自动被替换**，不再需要注销/重启。
- 替换顺序：先创建并校验自有屏，再停用遗留屏，任何时刻至少有一块在线屏。
- 如果替换失败，会原样保留附着屏（仍可显示，但只能用它已有的模式），并在日志里记 `attach.replace.fail`。

### 5.2 仍需注意

1. **启动约 18 秒**（已知问题，详见 §5.3）：启动期间菜单可能短暂无响应。不影响切换正确性，也不是崩溃风险。
2. **强杀进程仍可能留幽灵屏**：`SIGKILL` 不会执行 `shutdown()`；下次启动会自动替换，但会重建一次显示，窗口布局可能被系统挪动。正常退出（菜单退出/SIGTERM）会销毁自有屏。
3. **1x 大尺寸会派生大 2x 模式**：例如注册 2560×1440 1x 时，系统同时派生 5120×2880 的 2x 模式（当前模式表里可见）。这些模式不会被自动选中，但属于 WindowServer 的潜在负担；如后续要更保守，可只注册 ≤2048×1152 的模式族。
4. **上限仍是硬编码 4096×2304**：本机足够（用户预设最大 1704×2036）。换到支持更大描述符的机器时需要调整 `DisplayRecovery.maxPhysicalWidth/Height`。
5. **只在 Intel Mac mini 8,1 + macOS 15.1 实测**，Apple Silicon 未测。

### 5.3 已知问题：启动约 18 秒

#### 现象

从进程启动到虚拟屏可用，稳定在 **18 秒左右**（最近一次 `create.done ... ms=17956`）。期间：

- 菜单栏图标可能已经出现，但点开「分辨率」没有反应，或菜单项点击被丢弃；
- 远程画面可能短暂停在旧画面（替换遗留屏时会有一次显示切换），随后恢复；
- `swift test`、菜单切换等启动后的功能不受影响。

#### 影响

- 只影响**冷启动路径**：登录/重启后的 LaunchAgent 拉起、手动退出后重新打开、安装替换后的首次启动。
- 启动完成后，所有切换仍是 0.7–2.8 秒量级，无累积延迟。
- 不会丢配置：`config.json` / `presets.json` 不受影响；最坏情况是自动化脚本在启动后立刻点菜单会「点了没反应」。
- 不是崩溃风险：WindowServer 在启动期间没有重配异常，实测未再产生崩溃报告。

#### 成因（按 13:17:30–13:17:49 日志拆分）

| 阶段 | 耗时 | 说明 |
|---|---|---|
| 发现遗留屏 → 创建 → 两轮校验 | ≈ 4.6s | 每次 `vsc_apply_config` 内部 `applySettings` 约 2s：它在 40×50ms 内轮询 HiDPI 模式是否注册；首次校验 `current=false`，再 reapply 一次才通过 |
| commit 里 `reassertHiDPI` | ≈ 3.2s | 又一次 `applySettings` + 2s 轮询 |
| `applyDisplayPolicy` → `promoteWithRetry(20, 0.25)` | ≈ 10.2s | 主因。`vsc_set_main_display()` 在显示刚创建、WindowServer 仍在合并模式族时持续返回 false；循环把 20 次全部跑满（20 × 0.5s），即使此时该屏其实已经是 main |
| 最终 `ensureTargetMode` 校验 | ≈ 0.3s | 通过 |

叠加因素：

- 整条链路是**同步阻塞主线程**的；`startup.inflight` 的 8 秒清除定时器要等 `start()` 返回后才开始计时，所以启动期间 run loop 基本不转，菜单自然无响应。
- 我们为了解决「本进程读不到新模式表」而加的 run loop 泵（`pumpDisplayNotifications`）会让启动期间偶发处理 UI 事件，但整体仍被同步流程占住。

#### 后续可优化方向（按收益排序，均未实施）

1. **主屏提前返回**（预计省 ~10s）：`promoteWithRetry` 先判断 `CGMainDisplayID() == id` 直接成功；或让 `vsc_set_main_display` 在「已经是 main」时返回 true，而不是仍做一次事务。这是最大头。
2. **缩短 `applySettings` 内部的固定轮询**（预计省 3–4s）：`vsc_apply_config` 当前固定最多轮询 2s；可改为「一旦 `CGDisplayCopyAllDisplayModes` 出现目标模式立即返回」，并在 commit 阶段跳过已经满足的 `reassertHiDPI`。
3. **减少重试次数 + 交给看门狗**：`promoteWithRetry` 从 20 次降到 3–5 次，失败后由现有的 `startPolicyWatchdogIfNeeded` 异步补主屏，不再阻塞启动。
4. **启动流程异步化**：把创建/校验移到后台队列，先让菜单可用并显示「正在初始化显示…」状态；注意 CoreGraphics 显示事务的线程约束，需要实测。
5. **缓存创建结果**：同一次启动内记录「该模式族已注册成功」，避免 create 校验与 commit reassert 重复 `applySettings`。

验收建议：以 `create.done ... ms=` 为准，目标从当前 ~18000ms 降到 <5000ms；同时确认启动期间菜单可点、WindowServer 不新增崩溃报告。


## 6. 回滚与应急

### 6.1 应急停用（不卸装）

```bash
launchctl bootout gui/$(id -u)/npm.macvscr 2>/dev/null
osascript -e 'tell application id "local.macvscr.app" to quit' 2>/dev/null
pkill -f '/\.macvscr/macvscr\.app/Contents/MacOS/macvscr'
rm -f ~/.macvscr/startup.inflight

# 恢复自启动
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/npm.macvscr.plist
```

### 6.2 「安全模式」启动（怀疑又会崩时）

```bash
touch ~/.macvscr/startup.inflight   # 强制 attach-only，不创建/不替换
open ~/.macvscr/macvscr.app
```

启动 8 秒后自动清除标记。注意：安全模式下只能使用遗留屏已有的模式。

### 6.3 代码回滚

```bash
cd /Volumes/data/code/macvscr
git diff > /tmp/macvscr-windowserver-fix.patch
git stash push -m "windowserver crash fix"
swift build -c release --disable-sandbox
./scripts/make_app.sh
ditto dist/macvscr.app ~/.macvscr/macvscr.app
```

回滚后是旧的「销毁重建」逻辑，超规格配置仍会崩 WindowServer，只适合临时救急。

### 6.4 数据与路径

| 路径 | 内容 |
|---|---|
| `~/.macvscr/config.json` | 当前/期望分辨率（现为 852×1018@2x） |
| `~/.macvscr/presets.json` | 收藏列表（16 项，内置已并入、可编辑） |
| `~/.macvscr/startup.inflight` | 崩溃标记（仅启动瞬间短暂存在） |
| `~/Library/LaunchAgents/npm.macvscr.plist` | 自启动，Label `npm.macvscr` |
| `/tmp/macvscr.out.log`、`/tmp/macvscr.err.log` | stdout / stderr |

## 7. 排查命令

```bash
log show --last 10m --info --style compact \
  --predicate 'subsystem == "com.macvscr.display"'

log show --last 10m --info --style compact \
  --predicate 'subsystem == "com.macvscr.display"' \
  | grep -E 'attach\.|mode\.reapply|mode\.select|recommit|apply\.rejected|create\.|crash_recovery|shutdown\.'

ls -lt /Library/Logs/DiagnosticReports | grep -i windowserver | head
system_profiler SPDisplaysDataType
```

关键日志含义：

- `attach.begin` / `attach.replace.begin|done|fail`：发现并替换/保留遗留屏
- `mode.reapply ... recommit=true`：新尺寸已追加并完成显示事务
- `mode.select.retry`：异步注册重试后成功
- `reconfigure.busy` / `reconfigure.creating`：丢弃重叠请求（正常保护）
- `apply.rejected` / `create.rejected` / `reconfigure.rejected`：超硬件上限，未发事务
- `startup.crash_recovery active=1`：上次启动未完成，本次 attach-only
- `shutdown.attached ... action=leave_online`：附着屏无法销毁，保持在线

## 8. 已知限制

1. 启动约 18 秒，期间菜单可能短暂无响应（现象/成因/优化方向见 §5.3）。
2. 强杀进程会留下无主虚拟屏；下次启动自动替换，但会重建一次显示。
3. 模式族里存在派生的大 2x 模式（如 5120×2880），当前不会被选中，但属于潜在负担。
4. 4096×2304 为写死上限，仅适配本机；更大 GPU 需调整。
5. 仅 Intel Mac mini 8,1 + macOS 15.1 实测，Apple Silicon 未测。
