import macvscrCore
import AppKit

/// A custom view placed inside a menu item, hosting the three configuration
/// checkboxes. Clicks land on the NSButtons themselves (not on a menu-item
/// action), so the controller decides when to dismiss: HiDPI and Headless
/// toggles close the menu after applying; Launch at Login keeps it open.
///
/// Each handler receives the desired state and returns the resulting state
/// (so a failed toggle — e.g. a permission error — visually rolls back).
final class SettingsMenuView: NSView {
    private let hiButton = SettingsMenuView.checkbox(L10n.s("HiDPI / Retina @2x"), tag: 1)
    private let headlessButton = SettingsMenuView.checkbox(L10n.s("Headless (main + disable others)"), tag: 2)
    private let loginButton = SettingsMenuView.checkbox(L10n.s("Launch at Login"), tag: 3)

    var onHiDPI: ((Bool) -> Bool)?
    var onHeadless: ((Bool) -> Bool)?
    var onLaunch: ((Bool) -> Bool)?

    init(hidpi: Bool, headless: Bool, launch: Bool, headlessSupported: Bool) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 96))

        hiButton.state = hidpi ? .on : .off
        hiButton.toolTip = L10n.s("Render the virtual display at Retina density.")
        headlessButton.state = headless ? .on : .off
        headlessButton.isEnabled = headlessSupported
        if !headlessSupported {
            headlessButton.toolTip = L10n.s("Not supported on this macOS version (private display API unavailable).")
        }
        loginButton.state = launch ? .on : .off
        loginButton.toolTip = L10n.s("Start macvscr automatically after you log in.")

        for button in [hiButton, headlessButton, loginButton] {
            button.target = self
            button.action = #selector(checkboxToggled(_:))
        }

        let stack = NSStackView(views: [hiButton, headlessButton, loginButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func checkbox(_ title: String, tag: Int) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.setButtonType(.switch)
        b.font = NSFont.systemFont(ofSize: 13)
        b.controlSize = .regular
        b.tag = tag
        return b
    }

    @objc private func checkboxToggled(_ sender: NSButton) {
        let desired = sender.state == .on
        let result: Bool
        switch sender.tag {
        case 1: result = onHiDPI?(desired) ?? !desired
        case 2: result = onHeadless?(desired) ?? !desired
        case 3: result = onLaunch?(desired) ?? !desired
        default: result = !desired
        }
        sender.state = result ? .on : .off
    }

    /// Reflect current state without firing actions (used after external changes).
    func refresh(hidpi: Bool, headless: Bool, launch: Bool) {
        hiButton.state = hidpi ? .on : .off
        headlessButton.state = headless ? .on : .off
        loginButton.state = launch ? .on : .off
    }
}
