// ObjC++ shim around the private (header-less) CoreGraphics virtual-display
// classes. Modeled on enfp-dev-studio/node-mac-virtual-display's virtual_display.mm.
// The classes ship in the public CoreGraphics binary; "private" only means
// Apple publishes no headers, so we declare the @interface ourselves.

#import "VSCBridge.h"

#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <os/log.h>

static os_log_t VSCLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("com.macvscr.display", "vsc");
    });
    return log;
}

#pragma mark - Private class declarations

@class CGVirtualDisplayDescriptor;
@class CGVirtualDisplay;

@interface CGVirtualDisplayMode : NSObject
@property(readonly, nonatomic) CGFloat refreshRate;
@property(readonly, nonatomic) NSUInteger width;
@property(readonly, nonatomic) NSUInteger height;
- (instancetype)initWithWidth:(NSUInteger)w height:(NSUInteger)h refreshRate:(CGFloat)r;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) dispatch_queue_t dispatchQueue;
@property(copy, nonatomic) void (^terminationHandler)(id, CGVirtualDisplay *);
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@end

#pragma mark - Headless: private display enable/disable SPI

// CGSConfigureDisplayEnabled (exported by CoreGraphics) / SLSConfigureDisplayEnabled
// (SkyLight) are the same underlying symbol. macOS ships no public header, so we
// resolve it with dlsym at runtime: if a future OS removes it, we degrade to a
// clear failure instead of a link error or crash. This is the same call behind
// BetterDisplay's "Disconnect" and DisplayToggle.
typedef CGError (*VSCSetDisplayEnabledFn)(CGDisplayConfigRef, CGDirectDisplayID, bool);

static VSCSetDisplayEnabledFn vsc_set_display_enabled_fn(void) {
    static VSCSetDisplayEnabledFn fn = NULL;
    static BOOL tried = NO;
    if (!tried) {
        tried = YES;
        fn = (VSCSetDisplayEnabledFn)dlsym(RTLD_DEFAULT, "CGSConfigureDisplayEnabled");
        if (!fn) {
            void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
            if (sl) fn = (VSCSetDisplayEnabledFn)dlsym(sl, "SLSConfigureDisplayEnabled");
        }
    }
    return fn;
}

bool vsc_headless_supported(void) {
    return vsc_set_display_enabled_fn() != NULL;
}

// Displays we turned off, remembered so we can restore them on demand.
static CGDirectDisplayID s_disabledIDs[32];
static int s_disabledCount = 0;

// Displays permanently retired (broken 1x leftovers). They must never enter
// the reversible list above, otherwise a later disable_other_displays() or
// deinit restore resurrects the ghost and we loop between two display IDs.
static CGDirectDisplayID s_retiredIDs[32];
static int s_retiredCount = 0;

static void vsc_retire_permanently(CGDirectDisplayID id) {
    if (s_retiredCount >= 32) return;
    for (int i = 0; i < s_retiredCount; i++) {
        if (s_retiredIDs[i] == id) return;
    }
    s_retiredIDs[s_retiredCount++] = id;
}

static BOOL vsc_is_retired(CGDirectDisplayID id) {
    for (int i = 0; i < s_retiredCount; i++) {
        if (s_retiredIDs[i] == id) return YES;
    }
    return NO;
}

static void vsc_remember_disabled(CGDirectDisplayID id) {
    if (vsc_is_retired(id)) return;  // never resurrect a retired leftover
    if (s_disabledCount >= 32) return;
    for (int i = 0; i < s_disabledCount; i++) {
        if (s_disabledIDs[i] == id) return;  // already remembered
    }
    s_disabledIDs[s_disabledCount++] = id;
}

#pragma mark - Helpers

// Options dict asking CoreGraphics to include HiDPI "duplicate low-resolution"
// modes. Built with pure CF APIs so it works inside C functions whose locals
// are named `id` (which would shadow the Objective-C `id` type).
static CFDictionaryRef vsc_all_modes_options(void) {
    static CFDictionaryRef opts = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const void *keys[] = { kCGDisplayShowDuplicateLowResolutionModes };
        const void *vals[] = { kCFBooleanTrue };
        opts = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 1,
                                  &kCFTypeDictionaryKeyCallBacks,
                                  &kCFTypeDictionaryValueCallBacks);
    });
    return opts;
}

static unsigned int vsc_djb2(const char *s) {
    unsigned long hash = 5381;
    if (!s) return (unsigned int)hash;
    for (; *s; ++s) hash = ((hash << 5) + hash) + (unsigned char)*s;
    return (unsigned int)(hash & 0xFFFFFFFF);
}

// Opaque handle holds a CFBridgingRetain'd CGVirtualDisplay* so ARC manages
// the retain count without __strong-in-struct quirks.
struct VSCDisplay {
    CFTypeRef bridged;  // CGVirtualDisplay*
};

#pragma mark - C API

// True when the display is already scanning out the requested 2x mode.
static BOOL vsc_mode_is_hidpi(uint32_t displayID, uint32_t pw, uint32_t ph,
                              uint32_t lw, uint32_t lh) {
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(displayID);
    if (!cur) return NO;
    BOOL ok = CGDisplayModeGetPixelWidth(cur) == pw &&
              CGDisplayModeGetPixelHeight(cur) == ph &&
              CGDisplayModeGetWidth(cur) == lw &&
              CGDisplayModeGetHeight(cur) == lh;
    CFRelease(cur);
    return ok;
}

// One attempt: find the mode whose backing store is the full physical size and
// whose point size is the logical size, then make it current.
static BOOL vsc_select_hidpi_mode(uint32_t displayID, uint32_t pw, uint32_t ph,
                                  uint32_t lw, uint32_t lh) {
#if defined(__arm64__)
    // Apple Silicon: the creating process cannot enumerate its own virtual
    // display's mode family, and CGConfigureDisplayWithDisplayMode on a
    // CGVirtualDisplay tears down WindowServer's proxy ("server died") or
    // pins the display at 1x. The original arm64-only implementation (v0.2.0)
    // NEVER issued this transaction: applySettings([full, half]) made
    // WindowServer select 2x on its own. The backing-store size IS readable in
    // the creating process, so reduce this to a read-only "already 2x?" check.
    //
    // The backing-store pixel size alone CANNOT answer that: the 1x and 2x
    // members of the family share the same backing store. CGDisplayBounds
    // reports the LOGICAL point size of the current mode (960x768 for the 2x
    // member, 1920x1536 for the 1x member), which is what actually
    // distinguishes them. CGDisplayPixelsWide follows the current mode too,
    // so it is a logical value as well.
    (void)pw; (void)ph;
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return NO;
    CGRect b = CGDisplayBounds(displayID);
    if (b.size.width < 1.0 || b.size.height < 1.0) return NO;
    return (uint32_t)llround(b.size.width) == lw &&
           (uint32_t)llround(b.size.height) == lh;
#else
    CFArrayRef allModes = CGDisplayCopyAllDisplayModes(displayID, vsc_all_modes_options());
    if (!allModes) return NO;
    CGDisplayModeRef target = NULL;
    for (CFIndex i = 0; i < CFArrayGetCount(allModes); i++) {
        CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        if (CGDisplayModeGetPixelWidth(m) == pw &&
            CGDisplayModeGetPixelHeight(m) == ph &&
            CGDisplayModeGetWidth(m) == lw &&
            CGDisplayModeGetHeight(m) == lh &&
            CGDisplayModeIsUsableForDesktopGUI(m)) {
            target = m;
            break;
        }
    }
    BOOL switched = NO;
    if (target) {
        CGDisplayConfigRef modeCfg = NULL;
        if (CGBeginDisplayConfiguration(&modeCfg) == kCGErrorSuccess) {
            CGError e1 = CGConfigureDisplayWithDisplayMode(modeCfg, displayID, target, NULL);
            CGError e2 = CGCompleteDisplayConfiguration(modeCfg, kCGConfigureForSession);
            switched = (e1 == kCGErrorSuccess && e2 == kCGErrorSuccess);
        }
    }
    CFRelease(allModes);
    return switched;
#endif
}

bool vsc_apply_hidpi_mode(uint32_t displayID, uint32_t pw, uint32_t ph,
                          uint32_t lw, uint32_t lh) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return false;
    if (vsc_mode_is_hidpi(displayID, pw, ph, lw, lh)) return true;
    return vsc_select_hidpi_mode(displayID, pw, ph, lw, lh) ? true : false;
}

bool vsc_recommit_current_mode(uint32_t displayID) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return false;
#if defined(__arm64__)
    // Apple Silicon: a "recommit" is another CGConfigureDisplayWithDisplayMode
    // transaction. The original arm64 implementation never needed it; issuing
    // it here is one of the paths that kills the virtual-display proxy.
    return YES;
#else
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(displayID);
    if (!cur) return false;
    BOOL ok = NO;
    CGDisplayConfigRef cfg = NULL;
    if (CGBeginDisplayConfiguration(&cfg) == kCGErrorSuccess) {
        CGError e1 = CGConfigureDisplayWithDisplayMode(cfg, displayID, cur, NULL);
        CGError e2 = CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession);
        ok = (e1 == kCGErrorSuccess && e2 == kCGErrorSuccess);
    }
    CGDisplayModeRelease(cur);
    os_log_info(VSCLog(), "recommit id=%u ok=%d", displayID, ok);
    return ok ? true : false;
#endif
}

/// Build the settings for `cfg`, apply them and select the HiDPI mode when
/// requested. Shared by creation and in-place retries so retries never have to
/// recreate the CGVirtualDisplay (which reconfigures WindowServer and makes a
/// physical monitor blink).
static void vsc_add_mode_pair(NSMutableArray *modes, NSMutableSet *seen,
                              uint32_t pw, uint32_t ph, double refresh,
                              BOOL hidpi) {
    if (pw == 0 || ph == 0) return;
    NSString *key = [NSString stringWithFormat:@"%ux%u", pw, ph];
    if (![seen containsObject:key]) {
        [seen addObject:key];
        [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:pw height:ph refreshRate:refresh]];
    }
    // The pw/2 mode is the LOGICAL half of a Retina pair: it only belongs in
    // the family when HiDPI is actually enabled. Registering it in a 1x config
    // leaves a bogus half-size mode that WindowServer can pick, and (with the
    // hiDPI flag set) wraps the whole family in a 2x backing. Skip it for 1x so
    // the mode list is exactly the requested sizes.
    if (!hidpi) return;
    uint32_t lw = pw / 2, lh = ph / 2;
    NSString *lkey = [NSString stringWithFormat:@"%ux%u", lw, lh];
    if (lw > 0 && lh > 0 && ![seen containsObject:lkey]) {
        [seen addObject:lkey];
        [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:lw height:lh refreshRate:refresh]];
    }
}

static BOOL vsc_apply_config(CGVirtualDisplay *vd, const VSCDisplayConfig *cfg,
                             const uint32_t *extraWidths, const uint32_t *extraHeights,
                             uint32_t extraCount) {
    if (!vd || !cfg) return NO;

    CGVirtualDisplaySettings *s = [[CGVirtualDisplaySettings alloc] init];
    // The `hiDPI` flag tells macOS this is a Retina-style backing; the actual
    // backing scale is encoded by the mode list (full physical + a "logical"
    // mode at physical/scale). 1.5×+ reads as HiDPI to the system.
    // Pre-registered extra sizes (extraCount) must NOT force this on: when a
    // 1x config (scale==1) still declares hiDPI, WindowServer wraps every mode
    // in a 2x backing family, so a plain 1x mode never registers and the
    // display stays pinned at 2x even though the config asked for 1x.
    double scale = cfg->scale > 0 ? cfg->scale : 2.0;
    s.hiDPI = (scale >= 1.5) ? 1 : 0;
    NSMutableArray<CGVirtualDisplayMode *> *modes = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    CGVirtualDisplayMode *full =
        [[CGVirtualDisplayMode alloc] initWithWidth:cfg->width height:cfg->height refreshRate:cfg->refreshRate];
    [modes addObject:full];
    [seen addObject:[NSString stringWithFormat:@"%ux%u", cfg->width, cfg->height]];
    if (scale > 1.0) {
        // Logical mode = physical ÷ scale. At scale 2 this is the classic
        // Retina half-mode (logical = physical/2). scale 1.5 → physical/1.5, etc.
        uint32_t lw = (uint32_t)llround(cfg->width / scale);
        uint32_t lh = (uint32_t)llround(cfg->height / scale);
        NSString *lkey = [NSString stringWithFormat:@"%ux%u", lw, lh];
        if (![seen containsObject:lkey]) {
            [seen addObject:lkey];
            [modes addObject:[[CGVirtualDisplayMode alloc] initWithWidth:lw height:lh refreshRate:cfg->refreshRate]];
        }
    }
    // Pre-register every common size so later switches are pure mode selection
    // (no re-apply, no rebuild, stable UUID). Each size gains its 2x logical
    // half only when HiDPI is on.
    //
    // Apple Silicon: SKIP the pre-registered family. The original arm64-only
    // build registered exactly [full, half] and WindowServer picked the 2x mode
    // reliably. The larger family was added for Intel in-place switching; on
    // Apple Silicon it contributes to the mode table being unreadable and to
    // WindowServer choosing a 1x mode. arm64 switches reLaunch the process, so
    // no family is needed here.
#if !defined(__arm64__)
    BOOL hidpi = (s.hiDPI != 0);
    for (uint32_t i = 0; i < extraCount; i++) {
        vsc_add_mode_pair(modes, seen, extraWidths[i], extraHeights[i], cfg->refreshRate, hidpi);
    }
#else
    (void)extraWidths; (void)extraHeights; (void)extraCount;
#endif
    s.modes = modes;
    BOOL applied = [vd applySettings:s];
    os_log_info(VSCLog(), "applySettings id=%u ok=%d hiDPI=%d modes=%lu physical=%ux%u logical=%ux%u extra=%u",
                vd.displayID, applied, s.hiDPI, (unsigned long)s.modes.count,
                cfg->width, cfg->height,
                (unsigned)(cfg->width / scale), (unsigned)(cfg->height / scale), extraCount);

    // macOS does NOT reliably auto-select the HiDPI mode on Intel: it often
    // picks the 1x "full" mode, so explicitly switch to the 2x-backing mode.
    // Apple Silicon: the original arm64-only build skipped this entirely and
    // let WindowServer select 2x; forcing a transaction here is what pins the
    // display at 1x / kills the virtual-display proxy. Only the Intel path
    // polls for the asynchronously registered mode.
#if !defined(__arm64__)
    if (s.hiDPI) {
        uint32_t targetW = (uint32_t)llround(cfg->width / scale);
        uint32_t targetH = (uint32_t)llround(cfg->height / scale);
        BOOL switched = NO;
        for (int attempt = 0; attempt < 40 && !switched; attempt++) {
            switched = vsc_select_hidpi_mode(vd.displayID, cfg->width, cfg->height, targetW, targetH);
            if (!switched) usleep(50000);
        }
    }
#endif
    return applied;
}

/// A committed CGConfigureDisplay transaction (e.g. the anti-main-steal
/// mirror/origin change in vsc_create, or the headless promote/disable done by
/// the caller) can make WindowServer drop the Retina "duplicate low-resolution"
/// mode family, leaving the display scanning out the plain 1x mode. Re-applying
/// settings on the SAME CGVirtualDisplay is the only way to re-register those
/// modes — selecting alone cannot bring them back. No-op for non-HiDPI configs
/// or when the target mode is still current.
static void vsc_rebuild_hidpi_after_transaction(CGVirtualDisplay *vd,
                                                const VSCDisplayConfig *cfg) {
    if (!vd || !cfg) return;
#if defined(__arm64__)
    // Apple Silicon: the original arm64-only build never re-applied settings
    // after the anti-main-steal transaction. WindowServer keeps the 2x mode it
    // selected at applySettings time; a second applySettings only risks
    // dropping it. No-op here.
    (void)vd; (void)cfg;
    return;
#else
    double scale = cfg->scale > 0 ? cfg->scale : 2.0;
    if (scale < 1.5) return;
    uint32_t targetW = (uint32_t)llround(cfg->width / scale);
    uint32_t targetH = (uint32_t)llround(cfg->height / scale);
    if (vsc_mode_is_hidpi(vd.displayID, cfg->width, cfg->height, targetW, targetH)) return;
    os_log_info(VSCLog(), "rebuild.after_transaction id=%u reapplying target=%ux%u@%ux%u",
                vd.displayID, cfg->width, cfg->height, targetW, targetH);
    // applySettings re-registers the mode family; vsc_apply_config then selects
    // 2x with bounded retry, so one call is enough here.
    vsc_apply_config(vd, cfg, NULL, NULL, 0);
#endif
}

VSCDisplayRef vsc_create(const VSCDisplayConfig *cfg,
                         const uint32_t *extraWidths, const uint32_t *extraHeights,
                         uint32_t extraCount,
                         uint32_t *outDisplayID, bool *outApplied) {
    if (!cfg || cfg->width == 0 || cfg->height == 0) return NULL;

    NSString *name = [NSString stringWithUTF8String:cfg->name ?: "Virtual Display"];

    uint32_t maxW = cfg->maxWidth > 0 ? cfg->maxWidth : cfg->width;
    uint32_t maxH = cfg->maxHeight > 0 ? cfg->maxHeight : cfg->height;
    for (uint32_t i = 0; i < extraCount && extraWidths && extraHeights; i++) {
        if (extraWidths[i] > maxW) maxW = extraWidths[i];
        if (extraHeights[i] > maxH) maxH = extraHeights[i];
    }
    if (maxW < cfg->width) maxW = cfg->width;
    if (maxH < cfg->height) maxH = cfg->height;

    CGVirtualDisplayDescriptor *d = [[CGVirtualDisplayDescriptor alloc] init];
    d.name = name;
    d.maxPixelsWide = maxW;
    d.maxPixelsHigh = maxH;
    double mmPerPixel = 25.4 / (cfg->ppi > 0 ? cfg->ppi : 109.0);
    d.sizeInMillimeters = CGSizeMake(maxW * mmPerPixel, maxH * mmPerPixel);
    d.vendorID = 0xeeee;
    d.productID = (vsc_djb2([name UTF8String]) >> 16) & 0xFFFF;
    d.serialNum = vsc_djb2([name UTF8String]);
#if defined(__arm64__)
    // Apple Silicon: a CGVirtualDisplay left behind by a hard-killed process
    // keeps its EDID identity (name -> serial). A replacement with the SAME
    // name is rejected (create.null), which deadlocks when an orphan occupies
    // the single virtual-display slot and shares the target geometry. Mix in a
    // per-process nonce so each launch is a distinct identity and can always
    // create the requested 2x display. Normal tray-driven switches exit the
    // old process gracefully (no orphan); the nonce only matters as a recovery
    // path after a crash. The user-visible display name is unchanged.
    static uint32_t s_nonce = 0;
    if (s_nonce == 0) {
        s_nonce = (uint32_t)(getpid() ^ (uint32_t)(CFAbsoluteTimeGetCurrent() * 1000000.0));
        if (s_nonce == 0) s_nonce = 1;
    }
    d.serialNum ^= s_nonce;
    d.productID = (d.productID ^ (s_nonce >> 16)) & 0xFFFF;
#endif
    d.dispatchQueue = dispatch_queue_create("com.vsc.virtualdisplay", DISPATCH_QUEUE_SERIAL);

    CGVirtualDisplay *vd = [[CGVirtualDisplay alloc] initWithDescriptor:d];
    if (!vd || vd.displayID == kCGNullDirectDisplay) return NULL;

    BOOL applied = vsc_apply_config(vd, cfg, extraWidths, extraHeights, extraCount);

    // Post-processing. In normal mode keep the dummy an independent extended
    // display (not a mirror, not stealing main). In headless mode the caller
    // will explicitly promote this display and disable the others, so skip the
    // anti-main-steal step here. Public CoreGraphics C API.
    if (!cfg->headless) {
        uint32_t mainBefore = CGMainDisplayID();
        CGDisplayConfigRef config = NULL;
        if (CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
            CGConfigureDisplayMirrorOfDisplay(config, vd.displayID, kCGNullDirectDisplay);
            if (CGMainDisplayID() == vd.displayID && vd.displayID != mainBefore) {
                CGConfigureDisplayOrigin(config, mainBefore, 0, 0);
            }
            CGError done = CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
            os_log_info(VSCLog(), "create.antimain id=%u complete=%d", vd.displayID, done);
            // This transaction can drop the HiDPI mode family (same class of
            // bug as the headless one). Re-apply on the same object so the 2x
            // mode is re-registered before we hand the display back.
            vsc_rebuild_hidpi_after_transaction(vd, cfg);
        }
    }

    if (outDisplayID) *outDisplayID = vd.displayID;
    if (outApplied) *outApplied = applied ? true : false;

    struct VSCDisplay *box = (struct VSCDisplay *)calloc(1, sizeof(struct VSCDisplay));
    box->bridged = CFBridgingRetain(vd);
    return (VSCDisplayRef)box;
}

bool vsc_reapply_settings(VSCDisplayRef ref, const VSCDisplayConfig *cfg,
                          const uint32_t *extraWidths, const uint32_t *extraHeights,
                          uint32_t extraCount) {
    if (!ref || !cfg) return false;
    struct VSCDisplay *box = (struct VSCDisplay *)ref;
    if (!box->bridged) return false;
    CGVirtualDisplay *vd = (__bridge CGVirtualDisplay *)box->bridged;
    return vsc_apply_config(vd, cfg, extraWidths, extraHeights, extraCount) ? true : false;
}

void vsc_destroy(VSCDisplayRef ref) {
    if (!ref) return;
    struct VSCDisplay *box = (struct VSCDisplay *)ref;
    if (box->bridged) {
        // nil the strong ref via the bridged release; the system tears the display down.
        CFBridgingRelease(box->bridged);
        box->bridged = NULL;
    }
    free(box);
}

uint32_t vsc_display_id(VSCDisplayRef ref) {
    if (!ref) return 0;
    struct VSCDisplay *box = (struct VSCDisplay *)ref;
    if (!box->bridged) return 0;
    CGVirtualDisplay *vd = (__bridge CGVirtualDisplay *)box->bridged;
    return vd.displayID;
}

bool vsc_set_main_display(uint32_t displayID) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return false;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return false;

    // The display at the global origin (0,0) is the main display. If another
    // display currently owns the origin, nudge it left so the target can take
    // (0,0) without overlapping (same technique Lunar uses).
    CGDirectDisplayID currentMain = CGMainDisplayID();
    if (currentMain != 0 && currentMain != displayID) {
        CGRect mb = CGDisplayBounds(currentMain);
        CGConfigureDisplayOrigin(config, currentMain,
                                 (int32_t)(-mb.size.width),
                                 (int32_t)mb.origin.y);
    }
    CGConfigureDisplayOrigin(config, (CGDirectDisplayID)displayID, 0, 0);

    CGError err = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    return err == kCGErrorSuccess;
}

int vsc_disable_other_displays(uint32_t keepDisplayID) {
    VSCSetDisplayEnabledFn setEnabled = vsc_set_display_enabled_fn();
    if (!setEnabled) return 0;  // private SPI unavailable — degrade gracefully

    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || count <= 1) return 0;
    CGDirectDisplayID *ids = (CGDirectDisplayID *)malloc(sizeof(CGDirectDisplayID) * count);
    uint32_t online = 0;
    CGGetOnlineDisplayList(count, ids, &online);

    // Safety: never disable the last usable screen. The kept (virtual) display
    // must be among the online displays; otherwise abort entirely.
    BOOL keepIsOnline = NO;
    for (uint32_t i = 0; i < online; i++) {
        if (ids[i] == keepDisplayID) { keepIsOnline = YES; break; }
    }
    if (!keepIsOnline || online <= 1) { free(ids); return 0; }

    int disabled = 0;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
        for (uint32_t i = 0; i < online; i++) {
            CGDirectDisplayID d = ids[i];
            if (d == keepDisplayID || d == kCGNullDirectDisplay) continue;
            CGError e = setEnabled(config, d, false);
            if (e == kCGErrorSuccess) {
                // A retired leftover is disabled here (the replacement is
                // already online, so this never causes a zero-display state)
                // but must NOT be remembered — vsc_remember_disabled skips
                // retired IDs, so teardown cannot resurrect the ghost.
                vsc_remember_disabled(d);
                disabled++;
            }
        }
        CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    }
    free(ids);
    return disabled;
}

void vsc_mark_retired(uint32_t displayID) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return;
    vsc_retire_permanently(displayID);
    os_log_info(VSCLog(), "retire.mark id=%u", displayID);
}

bool vsc_disable_display(uint32_t displayID, bool remember) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return false;
    VSCSetDisplayEnabledFn setEnabled = vsc_set_display_enabled_fn();
    if (!setEnabled) return false;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return false;
    CGError e = setEnabled(config, (CGDirectDisplayID)displayID, false);
    if (e == kCGErrorSuccess) {
        CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
        // Only headless shutdowns are reversible. A retired broken leftover
        // must stay off across launches, otherwise deinit's restore brings
        // the 1x ghost back and we loop forever.
        if (remember) {
            vsc_remember_disabled(displayID);
        } else {
            vsc_retire_permanently(displayID);
        }
        os_log_info(VSCLog(), "disable.one id=%u ok=1 remember=%d", displayID, remember);
        return true;
    }
    CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    os_log_info(VSCLog(), "disable.one id=%u ok=0 err=%d", displayID, e);
    return false;
}

void vsc_restore_displays(void) {
    if (s_disabledCount == 0) return;
    VSCSetDisplayEnabledFn setEnabled = vsc_set_display_enabled_fn();
    if (setEnabled) {
        CGDisplayConfigRef config = NULL;
        if (CGBeginDisplayConfiguration(&config) == kCGErrorSuccess) {
            for (int i = 0; i < s_disabledCount; i++) {
                setEnabled(config, s_disabledIDs[i], true);
            }
            CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
        }
    }
    s_disabledCount = 0;
}

#pragma mark - Validation / recovery

/// True when the display's mode family contains a mode whose backing store is
/// `physical` and whose point size is `logical`.
static BOOL vsc_mode_family_has(CGDirectDisplayID displayID,
                                uint32_t logicalW, uint32_t logicalH,
                                uint32_t physicalW, uint32_t physicalH,
                                int *outCount) {
    // HiDPI modes are "duplicate low-resolution" modes: WindowServer only
    // surfaces them when this option is set. Without it the family looks like
    // two plain 1x modes (physical@1x + logical@1x), validate reports
    // hasTargetMode=false, and we needlessly reapply until we fall back to 1x.
    // Keep this in sync with vsc_select_hidpi_mode.
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(displayID, vsc_all_modes_options());
    if (!modes) {
        if (outCount) *outCount = 0;
        return NO;
    }
    CFIndex count = CFArrayGetCount(modes);
    if (outCount) *outCount = (int)count;
    BOOL found = NO;
    for (CFIndex i = 0; i < count; i++) {
        CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        if (!m) continue;
        size_t pw = CGDisplayModeGetPixelWidth(m);
        size_t ph = CGDisplayModeGetPixelHeight(m);
        size_t w = CGDisplayModeGetWidth(m);
        size_t h = CGDisplayModeGetHeight(m);
        BOOL physicalMatches = (pw == physicalW && ph == physicalH);
        BOOL logicalMatches = (logicalW == 0) || (w == logicalW && h == logicalH);
        if (physicalMatches && logicalMatches) {
            found = YES;
            break;
        }
    }
    CFRelease(modes);
    return found;
}

bool vsc_validate_display(uint32_t displayID,
                          uint32_t logicalW, uint32_t logicalH,
                          uint32_t physicalW, uint32_t physicalH,
                          VSCDisplayValidation *out) {
    VSCDisplayValidation v = {0};
    if (displayID == 0) {
        if (out) *out = v;
        return false;
    }

    v.online  = CGDisplayIsOnline(displayID);
    v.active  = CGDisplayIsActive(displayID);
    v.main    = CGDisplayIsMain(displayID);
    v.mirror  = CGDisplayIsInMirrorSet(displayID);
    v.asleep  = CGDisplayIsAsleep(displayID);
    v.vendor  = CGDisplayVendorNumber(displayID);
    v.model   = CGDisplayModelNumber(displayID);
    v.serial  = CGDisplaySerialNumber(displayID);

    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayID);
    v.hasUUID = (uuid != NULL);
    if (uuid) CFRelease(uuid);

    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
    v.hasMode = (mode != NULL);
    if (mode) {
        v.currentWidth = (uint32_t)CGDisplayModeGetWidth(mode);
        v.currentHeight = (uint32_t)CGDisplayModeGetHeight(mode);
        v.currentPixelWidth = (uint32_t)CGDisplayModeGetPixelWidth(mode);
        v.currentPixelHeight = (uint32_t)CGDisplayModeGetPixelHeight(mode);
        CGDisplayModeRelease(mode);
    }

    // The logical point size of the CURRENT mode. On a 2x (Retina) display
    // this is half the backing-store pixel size; on a 1x display it equals it.
    // This is the ONLY signal that tells the two apart, and it is readable
    // even from the process that created the virtual display.
    {
        CGRect b = CGDisplayBounds(displayID);
        if (b.size.width >= 1.0 && b.size.height >= 1.0) {
            v.currentBoundsWidth  = (uint32_t)llround(b.size.width);
            v.currentBoundsHeight = (uint32_t)llround(b.size.height);
        }
    }

    int modeCount = 0;
    v.hasTargetMode = vsc_mode_family_has(displayID, logicalW, logicalH,
                                          physicalW, physicalH, &modeCount);
    v.modeCount = modeCount;

    // Apple Silicon (macOS 26/27): a process CANNOT read the mode table of a
    // CGVirtualDisplay it created itself — CGDisplayCopyDisplayMode returns
    // NULL and CGDisplayCopyAllDisplayModes is empty — even though WindowServer
    // registered every mode and the display scans out correctly (a separate
    // process sees the full family). Without this fallback validate() reports
    // mode=false/target=false/modes=0, the create loop burns all 9 attempts,
    // destroys the good display and leaves an orphan behind.
    //
    // IMPORTANT (1x vs 2x): the mode family registered for a 2x target holds
    // BOTH a 2x member (backing 1920x1536, points 960x768) and a 1x member
    // (backing 1920x1536, points 1920x1536). They share the same backing
    // store, so the backing size alone CANNOT tell which one is live — only
    // the LOGICAL size can.
    //
    // CGDisplayBounds reports the logical point size of the current mode and
    // IS readable from the creating process (unlike the mode table):
    //   960x768  -> the 2x member is live (target achieved)
    //   1920x1536 -> the 1x member is live (fell back, NOT the target)
    // The previous version of this fallback simply ASSUMED the requested
    // logical size, which made a 1x screen look like a successful 2x:
    // validate() returned ok on the first attempt, the caller stopped
    // re-applying settings, and the display stayed at 1x (then got persisted
    // as 1x).
    //
    // Note: CGDisplayPixelsWide/High report the LOGICAL size too (they follow
    // the current mode), so they must be compared against the LOGICAL target,
    // not the physical one.
    if (!v.hasMode && modeCount == 0 && v.online && v.hasUUID
        && physicalW > 0 && physicalH > 0) {
        uint32_t bw = v.currentBoundsWidth;
        uint32_t bh = v.currentBoundsHeight;
        if (bw > 0 && bh > 0) {
            bool logicalIsTarget   = (bw == logicalW   && bh == logicalH);
            bool logicalIsPhysical = (bw == physicalW && bh == physicalH);
            v.hasMode = true;
            v.hasTargetMode = true;
            v.modeCount = 1;
            // The descriptor registered the full physical size, so the
            // backing store is physicalW x physicalH in both members.
            v.currentPixelWidth  = physicalW;
            v.currentPixelHeight = physicalH;
            // Report the OBSERVED logical size, not the requested one, so the
            // caller's currentIsTarget check can tell 1x from 2x.
            v.currentWidth  = bw;
            v.currentHeight = bh;
            os_log_info(VSCLog(), "validate.isolated id=%u fallback bounds=%ux%u logical=%ux%u physical=%ux%u mode=%s",
                        displayID, bw, bh, logicalW, logicalH, physicalW, physicalH,
                        (logicalIsTarget ? "2x" : (logicalIsPhysical ? "1x" : "unknown")));
            // When the bounds show a 1x scanout, do NOT claim the target mode
            // is current: the caller must keep re-applying settings until
            // WindowServer actually switches to 2x.
            if (logicalIsPhysical && !logicalIsTarget) {
                v.hasTargetMode = false;
            }
        }
    }

    v.invalidIdentity = (v.vendor == 0xFFFFFFFF || v.model == 0xFFFFFFFF || v.serial == 0xFFFFFFFF);
    // Phantom IDs report a contradictory mix of these flags.
    v.suspiciousFlags = (v.mirror && v.asleep);

    v.valid = v.online && v.hasUUID && v.hasMode && v.hasTargetMode
              && !v.invalidIdentity && !v.suspiciousFlags;

    if (out) *out = v;
    return v.valid;
}

/// WindowServer does not always surface the vendorID we passed to the
/// descriptor (`0xEEEE`); on macOS 26 a real virtual display reports
/// vendor='unkn' / model='virt' while its UUID keeps the `0000EEEE` prefix.
/// Accept all three fingerprints so a leftover display is recognised instead of
/// silently blocking the single virtual-display slot.
static BOOL vsc_display_fingerprint_is_virtual(uint32_t id) {
    if (CGDisplayVendorNumber(id) == 0xEEEE) return YES;
    if (CGDisplayModelNumber(id) == 0x76697274) return YES; // 'virt'
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(id);
    if (!uuid) return NO;
    CFUUIDBytes b = CFUUIDGetUUIDBytes(uuid);
    BOOL match = (b.byte0 == 0x00 && b.byte1 == 0x00 && b.byte2 == 0xEE && b.byte3 == 0xEE);
    CFRelease(uuid);
    return match;
}

uint32_t vsc_online_virtual_display(void) {
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || count == 0) {
        return 0;
    }
    uint32_t *ids = (uint32_t *)calloc(count, sizeof(uint32_t));
    if (!ids) return 0;
    uint32_t found = 0;
    if (CGGetOnlineDisplayList(count, ids, &count) == kCGErrorSuccess) {
        for (uint32_t i = 0; i < count; i++) {
            uint32_t id = ids[i];
            if (!CGDisplayIsOnline(id)) continue;
            if (!vsc_display_fingerprint_is_virtual(id)) continue;
            // Ghost IDs report online=true with no mode and an empty mode
            // family; only a registered display is worth adopting.
            CGDisplayModeRef mode = CGDisplayCopyDisplayMode(id);
            if (!mode) continue;
            CGDisplayModeRelease(mode);
            int modes = 0;
            // Count HiDPI modes too — a valid 2x display may expose only
            // duplicate low-res modes on some macOS builds.
            CFArrayRef family = CGDisplayCopyAllDisplayModes(id, vsc_all_modes_options());
            if (family) {
                modes = (int)CFArrayGetCount(family);
                CFRelease(family);
            }
            if (modes == 0) continue;
            os_log_info(VSCLog(), "scan.virtual id=%u vendor=%08x model=%08x modes=%d",
                        id, CGDisplayVendorNumber(id), CGDisplayModelNumber(id), modes);
            found = id;
            break;
        }
    }
    free(ids);
    if (found == 0) {
        os_log_info(VSCLog(), "scan.virtual none online=%u", count);
    }
    return found;
}

#pragma mark - Physical display policy

int vsc_list_displays(VSCDisplayInfo *out, int maxCount) {
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess) return 0;
    CGDirectDisplayID *ids = (CGDirectDisplayID *)calloc(count, sizeof(CGDirectDisplayID));
    if (!ids) return 0;
    uint32_t online = 0;
    if (CGGetOnlineDisplayList(count, ids, &online) != kCGErrorSuccess) {
        free(ids);
        return 0;
    }
    CGDirectDisplayID mainID = CGMainDisplayID();
    int written = 0;
    for (uint32_t i = 0; i < online; i++) {
        CGDirectDisplayID d = ids[i];
        if (!CGDisplayIsOnline(d)) continue;
        if (out && written < maxCount) {
            VSCDisplayInfo *info = &out[written];
            info->id = (uint32_t)d;
            info->vendor = CGDisplayVendorNumber(d);
            info->model = CGDisplayModelNumber(d);
            info->serial = CGDisplaySerialNumber(d);
            info->active = CGDisplayIsActive(d) ? true : false;
            info->builtin = CGDisplayIsBuiltin(d) ? true : false;
            info->isVirtual = vsc_display_fingerprint_is_virtual(d) ? true : false;
            info->isMain = (d == mainID) ? true : false;
        }
        written++;
    }
    free(ids);
    return written;
}

bool vsc_set_display_mirror(uint32_t mirrorID, uint32_t sourceID) {
    if (mirrorID == 0 || mirrorID == kCGNullDirectDisplay) return false;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return false;
    CGDirectDisplayID src = (sourceID == 0) ? kCGNullDirectDisplay : (CGDirectDisplayID)sourceID;
    CGError e = CGConfigureDisplayMirrorOfDisplay(config, (CGDirectDisplayID)mirrorID, src);
    if (e == kCGErrorSuccess) {
        CGError done = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
        os_log_info(VSCLog(), "mirror.set mirror=%u source=%u done=%d", mirrorID, sourceID, done);
        return done == kCGErrorSuccess;
    }
    CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    os_log_info(VSCLog(), "mirror.set mirror=%u source=%u err=%d", mirrorID, sourceID, e);
    return false;
}

bool vsc_set_display_enabled(uint32_t displayID, bool enabled) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return false;
    VSCSetDisplayEnabledFn setEnabled = vsc_set_display_enabled_fn();
    if (!setEnabled) return false;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return false;
    CGError e = setEnabled(config, (CGDirectDisplayID)displayID, enabled);
    if (e == kCGErrorSuccess) {
        CGError done = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
        os_log_info(VSCLog(), "enabled.set id=%u enabled=%d done=%d", displayID, enabled ? 1 : 0, done);
        return done == kCGErrorSuccess;
    }
    CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    os_log_info(VSCLog(), "enabled.set id=%u enabled=%d err=%d", displayID, enabled ? 1 : 0, e);
    return false;
}
