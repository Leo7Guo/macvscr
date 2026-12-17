import Foundation

/// Central UI string table. English string is the key; Chinese is the
/// translation. Resolution/preset labels are DATA and deliberately bypass
/// this table.
public enum LanguageMode: String, CaseIterable {
    case system, zhHans, en
}

public enum L10n {
    private static let defaultsKey = "macvscr.language"

    public static var mode: LanguageMode {
        get { LanguageMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    public static var effective: LanguageMode {
        switch mode {
        case .system:
            let pref = Locale.preferredLanguages.first ?? "en"
            return pref.hasPrefix("zh") ? .zhHans : .en
        case .zhHans, .en:
            return mode
        }
    }

    /// Language names are autonyms: they are shown the same in every UI language.
    public static let zhHansName = "简体中文"
    public static let englishName = "English"

    public static func s(_ en: String) -> String {
        guard effective == .zhHans else { return en }
        return zh[en] ?? en
    }

    private static let zh: [String: String] = [
        // Tray menu
        "Resolution": "分辨率",
        "Width": "宽度",
        "Height": "高度",
        "Aspect": "宽高比",
        "DPI": "缩放",
        "Config": "配置",
        "Quit": "退出",
        "Built-in Display": "内建显示器",
        "Built-in Display (Not Detected)": "内建显示器（未检测到）",
        "Could not change the built-in display": "无法切换内建显示器",
        "Start macvscr's virtual display or connect another active display on this Mac before disconnecting the built-in display.": "断开内建显示器前，请先启动 macvscr 虚拟屏，或给本机接上另一块活动显示器。",
        "Refresh rate": "刷新率",
        "Displays": "显示器黑白名单",
        "Language": "语言",
        "Follow System": "跟随系统",
        "Simplified Chinese": "简体中文",
        "English": "English",
        "Add Preset…": "添加常用…",
        "Manage Presets…": "管理…",
        "Restore All to Auto": "全部恢复为自动",
        "Resolution too large": "分辨率超出显卡上限",
        "This screen exceeds the GPU limit (max 4096×2304). Current screen unchanged.": "该分辨率超出本机显卡上限（最大 4096×2304），当前屏幕保持不变。",
        "No physical display": "无物理显示器",
        "Auto (%@)": "自动（%@）",
        "Whitelist · normal": "白名单 · 正常显示",
        "Blacklist · mirror only": "黑名单 · 仅作为镜像",
        "Blacklist · disabled": "黑名单 · 关闭",
        "HiDPI / Retina @2X": "HiDPI / Retina 2 倍",
        "Headless (main + disable others)": "无头（主屏 + 关闭其它屏）",
        "Launch at Login": "登录时启动",
        "Render the virtual display at Retina density.": "以 Retina 密度渲染虚拟屏。",
        "Not supported on this macOS version (private display API unavailable).": "当前 macOS 不支持（私有显示接口不可用）。",
        "Start macvscr automatically after you log in.": "登录后自动启动 macvscr。",
        "Quit when real display connects": "接入真实显示器时退出",
        "Start when no real display": "无真实显示器时启动",
        "Quit macvscr as soon as a real (non-virtual, non-dummy) display is connected.": "检测到真实显示器（非虚拟屏、非诱骗器）时立即退出 macvscr。",
        "Install a 30-second watch agent that starts macvscr while no real display is connected.": "安装一个每 30 秒检查一次的任务：没有真实显示器时自动启动 macvscr。",
        // Notifications
        "Display repair stopped": "显示修复已停止",
        "Switch failed": "切换失败",
        "Cannot switch to %@": "无法切换到 %@",
        "Current screen unchanged.": "当前屏幕保持不变。",
        // Preset manager
        "Name": "名称",
        "Shown in the tray menu. Names may repeat.": "显示在菜单中，名称可重复。",
        "Custom": "自定义",
        "Custom · %@": "自定义 · %@",
        "Keep Width": "保持宽度",
        "Keep Height": "保持高度",
        "Density": "密度",
        "Doubles physical pixels for a Retina panel identity.": "为 Retina 面板身份把物理像素翻倍。",
        "Logical %@×%@ → physical %@×%@. %@": "逻辑 %@×%@ → 物理 %@×%@。%@",
        "Apply": "应用",
        "Save": "保存",
        "Saved": "已保存",
        "Confirm": "确认",
        "Cancel": "取消",
        "Delete": "删除",
        "This preset will be removed from your library. This cannot be undone.": "该常用项将从库中删除，且无法撤销。",
        "No preset selected": "未选择常用",
        "DPI scaling": "DPI 缩放",
        "Keep Physical": "保持物理像素",
        "Keep Logical": "保持逻辑像素",
        "Add Preset": "添加常用",
        "Edit Preset": "编辑常用",
        "New Preset": "新建常用",
        "Untitled": "未命名",
        "Add preset (current screen settings)": "添加常用（使用当前屏幕设置）",
        "Delete selected preset": "删除所选常用",
        "Save the preset definition (does not change the display)": "保存常用定义（不改变显示）",
        "Cancel this preview and restore the previous configuration": "取消预览并恢复上一配置",
        "Keep this configuration: save the preset and apply permanently": "保留此配置：保存并永久应用",
        "Preview on the display for 10 seconds": "在屏幕上预览 10 秒",
        "Presets": "常用",
        "Untitled Preset": "未命名常用",
        "Preset %@": "常用 %@",
        "Delete \"%@\"?": "删除“%@”？",
        "Previewing · reverts in %@s": "预览中 · %@ 秒后回退",
        "Previewing · %@s": "预览中 · %@ 秒",
        "Logical %@×%@": "逻辑 %@×%@",
        "Standard": "标准",
        "Revert (%@s)": "回退（%@ 秒）",
        "Height follows aspect": "高度跟随宽高比",
        "Lock aspect ratio": "锁定宽高比",
        "Preset ratio": "预设比例",
        "Anchor": "基准",
        "Logical pixels. Physical = %@×%@.": "逻辑像素。物理 = %@×%@。",
        "Pick a standard ratio, or enter W:H. Keep Width/Height chooses which dimension stays fixed.": "选择标准比例，或输入 W:H。保持宽度/高度决定固定哪一边。",
        "HiDPI / Retina": "HiDPI / Retina",
        "Add a preset with + to get started. New presets use the current display settings.": "点击 + 添加常用项。新常用项使用当前显示设置。",
        "physical %@ · logical %@ · %@ · %@": "物理 %@ · 逻辑 %@ · %@ · %@",
        // Tray headlines / custom dialogs
        "Headless": "无头",
        "Active: %@×%@%@": "当前：%@×%@%@",
        "Physical: %@×%@   ·  %@": "物理：%@×%@   ·  %@",
        "Custom…": "自定义…",
        "Custom: %@": "自定义：%@",
        "Custom width": "自定义宽度",
        "Custom height": "自定义高度",
        "Custom aspect": "自定义宽高比",
        "Custom DPI scaling": "自定义 DPI 缩放",
        "Enter a width in logical pixels.": "输入逻辑像素宽度。",
        "Enter a height in logical pixels.": "输入逻辑像素高度。",
        "Enter an aspect as W:H (e.g. 21:9).": "按 W:H 输入宽高比（例如 21:9）。",
        "Now:  physical %@×%@\n         logical %@×%@\nEnter 100–400.": "当前：物理 %@×%@\n      逻辑 %@×%@\n输入 100–400。",
        "Keep width": "保持宽度",
        "Keep height": "保持高度",
        "OK": "确定",
        "Could not enable Launch at Login. Check permissions for ~/Library/LaunchAgents and ~/.macvscr.": "无法启用“登录时启动”。请检查 ~/Library/LaunchAgents 与 ~/.macvscr 的权限。",
        "Could not disable Launch at Login. Check permissions for ~/Library/LaunchAgents.": "无法关闭“登录时启动”。请检查 ~/Library/LaunchAgents 的权限。",
        "Could not save the display automation setting.": "无法保存显示器自动化设置。",
        "Could not install the display watch agent. Check permissions for ~/Library/LaunchAgents.": "无法安装显示器监听任务。请检查 ~/Library/LaunchAgents 的权限。",
        "Target mode was not registered": "目标模式未注册",
        "Cannot create virtual display": "无法创建虚拟显示器",
        "Mirror/main auto-repair failed repeatedly; stopped retrying to avoid flicker. Current main display %@.": "镜像/主屏自动修复连续失败，已停止重试以避免闪屏。当前主屏 %@。",
    ]
}
