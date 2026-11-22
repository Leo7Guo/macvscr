import Foundation
import CoreGraphics
import VSCBridge
import macvscrCore

/// Owns a single virtual display. Geometry changes are destroy + recreate
/// (the private SPI's applySettings alone does not reliably change maxPixels*).
///
/// Headless mode adds one lifecycle rule: other displays are disabled while
/// headless is active, so before tearing down the virtual display we must bring
/// them back — otherwise there would be a moment with zero active screens.
public final class VirtualDisplay {
    private var ref: VSCDisplayRef?
    public private(set) var displayID: CGDirectDisplayID = 0
    public private(set) var config: VirtualDisplayConfig?

    /// True when we have disabled other physical displays via the headless SPI.
    private var headlessActive = false

    /// Whether the private SPI needed for headless mode exists on this macOS.
    public static var headlessSupported: Bool { vsc_headless_supported() }

    @discardableResult
    public func create(_ cfg: VirtualDisplayConfig) -> Bool {
        // Leaving (or reconfiguring within) headless: restore first so the
        // machine always keeps at least one active screen during the swap.
        restoreDisplaysIfNeeded()
        destroyVirtual()

        let pw = cfg.physicalWidth
        let ph = cfg.physicalHeight
        // Geometry-encoded name => a distinct EDID-ish identity per physical size,
        // so macOS does not confuse window layouts across different geometries.
        let effectiveName = "\(cfg.name) \(pw)x\(ph)"

        let created: (VSCDisplayRef, UInt32)? = effectiveName.withCString { namePtr in
            var c = VSCDisplayConfig(
                width: pw,
                height: ph,
                refreshRate: cfg.refreshRate,
                scale: cfg.scale,
                ppi: cfg.ppi,
                name: namePtr,
                headless: cfg.headless
            )
            var id: UInt32 = 0
            guard let r = vsc_create(&c, &id), id != kCGNullDirectDisplay else { return nil }
            return (r, id)
        }

        guard let (r, id) = created else {
            ref = nil
            displayID = 0
            config = nil
            headlessActive = false
            return false
        }
        ref = r
        displayID = id
        config = cfg

        // Headless: promote the new display to main, then disable every other
        // display. If either step fails, we stay in normal mode (no displays
        // left disabled) so the machine remains usable.
        if cfg.headless {
            if vsc_set_main_display(id) {
                let disabled = vsc_disable_other_displays(id)
                headlessActive = disabled > 0
            }
        }
        return true
    }

    public func destroy() {
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }

    /// Pure teardown of the virtual display handle, with no display restoration.
    private func destroyVirtual() {
        if let r = ref { vsc_destroy(r) }
        ref = nil
        displayID = 0
        config = nil
    }

    /// Bring back any other displays we disabled, once. Idempotent.
    private func restoreDisplaysIfNeeded() {
        if headlessActive {
            vsc_restore_displays()
            headlessActive = false
        }
    }

    /// Live change primitive: destroy + recreate at a new config.
    @discardableResult
    public func reconfigure(_ cfg: VirtualDisplayConfig) -> Bool { create(cfg) }

    deinit {
        restoreDisplaysIfNeeded()
        destroyVirtual()
    }
}
