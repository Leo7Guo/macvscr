// ObjC++ shim around the private (header-less) CoreGraphics virtual-display
// classes. Modeled on enfp-dev-studio/node-mac-virtual-display's virtual_display.mm.
// The classes ship in the public CoreGraphics binary; "private" only means
// Apple publishes no headers, so we declare the @interface ourselves.

#import "VSCBridge.h"

#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>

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

static void vsc_remember_disabled(CGDirectDisplayID id) {
    if (s_disabledCount >= 32) return;
    for (int i = 0; i < s_disabledCount; i++) {
        if (s_disabledIDs[i] == id) return;  // already remembered
    }
    s_disabledIDs[s_disabledCount++] = id;
}

#pragma mark - Helpers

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
    NSDictionary *opts = @{ (__bridge id)kCGDisplayShowDuplicateLowResolutionModes: @YES };
    CFArrayRef allModes = CGDisplayCopyAllDisplayModes(displayID, (__bridge CFDictionaryRef)opts);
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
}

bool vsc_apply_hidpi_mode(uint32_t displayID, uint32_t pw, uint32_t ph,
                          uint32_t lw, uint32_t lh) {
    if (displayID == 0 || displayID == kCGNullDirectDisplay) return false;
    if (vsc_mode_is_hidpi(displayID, pw, ph, lw, lh)) return true;
    return vsc_select_hidpi_mode(displayID, pw, ph, lw, lh) ? true : false;
}

VSCDisplayRef vsc_create(const VSCDisplayConfig *cfg, uint32_t *outDisplayID) {
    if (!cfg || cfg->width == 0 || cfg->height == 0) return NULL;

    NSString *name = [NSString stringWithUTF8String:cfg->name ?: "Virtual Display"];

    CGVirtualDisplayDescriptor *d = [[CGVirtualDisplayDescriptor alloc] init];
    d.name = name;
    d.maxPixelsWide = cfg->width;
    d.maxPixelsHigh = cfg->height;
    double mmPerPixel = 25.4 / (cfg->ppi > 0 ? cfg->ppi : 109.0);
    d.sizeInMillimeters = CGSizeMake(cfg->width * mmPerPixel, cfg->height * mmPerPixel);
    d.vendorID = 0xeeee;
    d.productID = (vsc_djb2([name UTF8String]) >> 16) & 0xFFFF;
    d.serialNum = vsc_djb2([name UTF8String]);
    d.dispatchQueue = dispatch_queue_create("com.vsc.virtualdisplay", DISPATCH_QUEUE_SERIAL);

    CGVirtualDisplay *vd = [[CGVirtualDisplay alloc] initWithDescriptor:d];
    if (!vd || vd.displayID == kCGNullDirectDisplay) return NULL;

    CGVirtualDisplaySettings *s = [[CGVirtualDisplaySettings alloc] init];
    // The `hiDPI` flag tells macOS this is a Retina-style backing; the actual
    // backing scale is encoded by the mode list (full physical + a "logical"
    // mode at physical/scale). 1.5×+ reads as HiDPI to the system.
    double scale = cfg->scale > 0 ? cfg->scale : 2.0;
    s.hiDPI = scale >= 1.5 ? 1 : 0;
    CGVirtualDisplayMode *full =
        [[CGVirtualDisplayMode alloc] initWithWidth:cfg->width height:cfg->height refreshRate:cfg->refreshRate];
    if (scale > 1.0) {
        // Logical mode = physical ÷ scale. At scale 2 this is the classic
        // Retina half-mode (logical = physical/2). scale 1.5 → physical/1.5, etc.
        uint32_t lw = (uint32_t)llround(cfg->width / scale);
        uint32_t lh = (uint32_t)llround(cfg->height / scale);
        CGVirtualDisplayMode *logical = [[CGVirtualDisplayMode alloc]
            initWithWidth:lw height:lh refreshRate:cfg->refreshRate];
        s.modes = @[full, logical];
    } else {
        s.modes = @[full];
    }
    [vd applySettings:s];

    // macOS does NOT reliably auto-select the HiDPI mode: it frequently picks
    // the 1x "full" mode instead, so every UI element renders at half size even
    // though the 2x backing mode exists. Explicitly switch to the mode whose
    // backing store is 2x its point size. WindowServer registers modes
    // asynchronously, so poll briefly until it appears.
    if (s.hiDPI) {
        uint32_t targetW = (uint32_t)llround(cfg->width / scale);
        uint32_t targetH = (uint32_t)llround(cfg->height / scale);
        BOOL switched = NO;
        for (int attempt = 0; attempt < 40 && !switched; attempt++) {
            switched = vsc_select_hidpi_mode(vd.displayID, cfg->width, cfg->height, targetW, targetH);
            if (!switched) usleep(50000);
        }
    }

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
            CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly);
        }
    }

    if (outDisplayID) *outDisplayID = vd.displayID;

    struct VSCDisplay *box = (struct VSCDisplay *)calloc(1, sizeof(struct VSCDisplay));
    box->bridged = CFBridgingRetain(vd);
    return (VSCDisplayRef)box;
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
                vsc_remember_disabled(d);
                disabled++;
            }
        }
        CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    }
    free(ids);
    return disabled;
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
