#ifndef VSCBRIDGE_H
#define VSCBRIDGE_H

#include <stdint.h>
#include <stdbool.h>
#include <CoreGraphics/CoreGraphics.h>  // CGDirectDisplayID

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque handle to a live virtual display.
typedef struct VSCDisplay *VSCDisplayRef;

/// Description of the virtual display to create.
typedef struct {
    uint32_t   width;        // physical pixels wide (backing store)
    uint32_t   height;       // physical pixels high (backing store)
    double     refreshRate;  // Hz (60 is a safe default)
    double     scale;        // backing scale = physical/logical (2.0 = Retina @2x)
    double     ppi;          // pixels per inch, drives sizeInMillimeters
    const char *name;        // UTF-8 display name; encoded identity
    bool       headless;     // when true, skip the "don't steal main" handling;
                             // caller then promotes this display and disables others
    uint32_t   maxWidth;     // descriptor backing-size ceiling; 0 = width.
                             // A 1x fallback keeps the target's ceiling so the
                             // same object can later be upgraded to 2x in place.
    uint32_t   maxHeight;    // 0 = height.
} VSCDisplayConfig;

/// Create a virtual display. On success returns a non-NULL handle and, if
/// outDisplayID != NULL, writes the new CGDirectDisplayID. `outApplied`
/// (optional) receives the first `applySettings:` result. Returns NULL on
/// failure (e.g. the private SPI changed shape on a future macOS).
/// `extraWidths`/`extraHeights` (optional, `extraCount` entries) list additional
/// 2x physical sizes pre-registered in the mode family at creation time, so a
/// later switch only has to select an existing mode instead of rebuilding.
VSCDisplayRef vsc_create(const VSCDisplayConfig *cfg,
                         const uint32_t *extraWidths, const uint32_t *extraHeights,
                         uint32_t extraCount,
                         uint32_t *outDisplayID, bool *outApplied);

/// Re-apply settings to an existing virtual display instead of recreating it.
/// Reusing the object avoids a WindowServer display reconfiguration (which
/// makes a physical monitor blink) on every retry. Returns applySettings' result.
bool vsc_reapply_settings(VSCDisplayRef ref, const VSCDisplayConfig *cfg,
                          const uint32_t *extraWidths, const uint32_t *extraHeights,
                          uint32_t extraCount);

/// Tear down the virtual display (releases the strong reference). NULL-safe.
void vsc_destroy(VSCDisplayRef ref);

/// The CGDirectDisplayID of a live display, or 0 if invalid.
uint32_t vsc_display_id(VSCDisplayRef ref);

/// Ensure `displayID` is showing the mode for the given geometry: HiDPI when
/// physical > logical (2× backing), plain 1x when physical == logical. The
/// call is idempotent and returns true when that mode is already active or the
/// switch succeeded. WindowServer registers modes asynchronously, so callers
/// may need to retry for a few seconds after creation.
bool vsc_apply_hidpi_mode(uint32_t displayID,
                          uint32_t physicalW, uint32_t physicalH,
                          uint32_t logicalW, uint32_t logicalH);

/// Re-commit the display's CURRENT mode in a display transaction. WindowServer
/// merges a mode family added via applySettings only when a configuration
/// transaction completes; without this, a newly registered size stays invisible
/// to CGDisplayCopyAllDisplayModes until something else reconfigures the
/// display. Harmless no-op when nothing changed. Returns true on success.
bool vsc_recommit_current_mode(uint32_t displayID);

// MARK: - Headless mode (opt-in)

/// Whether the private display enable/disable SPI (CGSConfigureDisplayEnabled /
/// SLSConfigureDisplayEnabled) is available on this macOS. Resolved via dlsym
/// at runtime, so a missing symbol never causes a link failure or crash.
bool vsc_headless_supported(void);

/// Promote `displayID` to the main display (menu bar). Moves the current main
/// display aside so the target can take the global origin (0,0). Public CoreGraphics API.
bool vsc_set_main_display(uint32_t displayID);

/// Disable every active display except `keepDisplayID`, recording the disabled
/// IDs so vsc_restore_displays() can bring them back. Uses the private SPI.
/// Safety: no-op if the private SPI is missing, the display to keep is not
/// active, or there is only one active display. Returns the number disabled.
int vsc_disable_other_displays(uint32_t keepDisplayID);

/// Disable one specific display (needed to retire a leftover virtual display
/// whose HiDPI mode family cannot be rebuilt). When `remember` is true the ID
/// is recorded so vsc_restore_displays() can bring it back on teardown; pass
/// false for a permanent retire (a broken leftover must never resurrect on
/// the next launch). Returns true on success.
///
/// WARNING: do NOT use this to retire the only online display — disabling the
/// last screen drives WindowServer into a zero-display state and its
/// hiservices XPC service dies. Use vsc_mark_retired() instead; the leftover
/// is then disabled safely by vsc_disable_other_displays() once a replacement
/// display is online.
bool vsc_disable_display(uint32_t displayID, bool remember);

/// Mark a broken leftover display as permanently retired WITHOUT disabling it.
/// This keeps the current screen online (no zero-display XPC crash). A retired
/// ID is skipped by vsc_remember_disabled(), so a later disable/recycle cycle
/// or teardown restore can never resurrect it.
void vsc_mark_retired(uint32_t displayID);

/// Re-enable all displays previously disabled by vsc_disable_other_displays().
/// Idempotent; safe to call when nothing was disabled.
void vsc_restore_displays(void);

// MARK: - Validation / recovery

/// Result of checking whether a display handle is a usable, fully registered
/// replacement. `valid` is the AND of the individual checks.
typedef struct {
    bool     online;           // CGDisplayIsOnline
    bool     active;           // CGDisplayIsActive
    bool     main;             // CGDisplayIsMain
    bool     mirror;           // CGDisplayIsInMirrorSet
    bool     asleep;           // CGDisplayIsAsleep
    bool     hasUUID;          // CGDisplayCreateUUIDFromDisplayID != NULL
    bool     hasMode;          // current mode readable
    bool     hasTargetMode;    // mode family contains logical/physical target
    bool     invalidIdentity;  // vendor/model/serial are 0xFFFFFFFF
    bool     suspiciousFlags;  // mirror+asleep (phantom signature)
    bool     valid;            // all required checks passed
    uint32_t vendor;
    uint32_t model;
    uint32_t serial;
    int      modeCount;
    uint32_t currentWidth;
    uint32_t currentHeight;
    uint32_t currentPixelWidth;
    uint32_t currentPixelHeight;
    /// Logical point size reported by CGDisplayBounds for the CURRENT mode.
    /// This is the only signal that distinguishes a 1x scanout from a 2x
    /// one: both expose the same backing-store pixel size, but a 2x display
    /// reports half the points (960x768) while a 1x display reports the full
    /// pixel size (1920x1536). 0 means "not readable in this process".
    uint32_t currentBoundsWidth;
    uint32_t currentBoundsHeight;
} VSCDisplayValidation;

/// Validate `displayID` against the target logical/physical pixels. Writes the
/// full breakdown to `out` (optional) and returns `valid`.
bool vsc_validate_display(uint32_t displayID,
                          uint32_t logicalW, uint32_t logicalH,
                          uint32_t physicalW, uint32_t physicalH,
                          VSCDisplayValidation *out);

/// First online display created by us (vendorID 0xEEEE) with a readable mode,
/// or 0. Used to adopt a display left behind by a previous process.
uint32_t vsc_online_virtual_display(void);

// MARK: - Physical display policy (mirror / whitelist / blacklist)

/// Snapshot of one online display, used to classify dummy plugs vs real panels.
typedef struct {
    uint32_t id;          // CGDirectDisplayID (valid only for this session)
    uint32_t vendor;      // EDID vendor
    uint32_t model;       // EDID model
    uint32_t serial;      // EDID serial
    bool     active;
    bool     builtin;
    bool     isVirtual;   // matches our virtual-display fingerprint
    bool     isMain;
} VSCDisplayInfo;

/// Fill `out` with up to `maxCount` online displays. Returns the number written
/// (which may exceed maxCount if you pass a smaller buffer first with NULL).
int vsc_list_displays(VSCDisplayInfo *out, int maxCount);

/// Mirror `mirrorID` onto `sourceID` (both scan out the same framebuffer), or
/// un-mirror it when `sourceID` is 0 / kCGNullDirectDisplay. Returns true on
/// success. Uses the public CoreGraphics API; no private SPI involved.
bool vsc_set_display_mirror(uint32_t mirrorID, uint32_t sourceID);

/// Enable (true) or disable (false) one display without touching others.
/// Unlike vsc_disable_display this does NOT touch the retired list or the
/// reversible restore list — the policy layer owns the full lifecycle.
bool vsc_set_display_enabled(uint32_t displayID, bool enabled);

#ifdef __cplusplus
}
#endif

#endif /* VSCBRIDGE_H */
