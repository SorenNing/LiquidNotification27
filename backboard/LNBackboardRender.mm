#import "LNBackboardRender.h"
#import "LNTheseusClearRenderer.h"
#import "LNNotificationIPC.h"
#import "LNNotificationPrefs.h"
#import <dispatch/dispatch.h>
#import <os/lock.h>
#include <atomic>
#include <notify.h>
#include <string.h>
#include <stdio.h>

namespace {

static LNBackboardRenderBindings gBindings{};
static bool gConfigured = false;
static os_unfair_lock gNotifyLock = OS_UNFAIR_LOCK_INIT;
static int gStateTokens[LN_NOTIF_MAX_SLOTS] = {};
static bool gStateRegistered[LN_NOTIF_MAX_SLOTS] = {};
static bool gHasCachedGeometry[LN_NOTIF_MAX_SLOTS] = {};
static LNNotificationGeometryState gCachedGeometry[LN_NOTIF_MAX_SLOTS] = {};
static int gPrefsToken = -1;
static bool gPrefsRegistered = false;
static bool gHasCachedPrefs = false;
static LNNotificationPrefs gCachedPrefs{};
static std::atomic<uint64_t> gPrefsGeneration{0};
static os_unfair_lock gPrefsLock = OS_UNFAIR_LOCK_INIT;
static std::atomic<ptrdiff_t> gSurfaceBoundsOffset{-1};
static os_unfair_lock gBoundsProbeLock = OS_UNFAIR_LOCK_INIT;
static uint32_t gSurfaceCandidateMask = 0u;
static bool gSurfaceCandidatesInitialized = false;

// Self-calibrating CA::OGL::Surface active bounds reader (synced from Folder 27 0.1.15).
// Verified in QuartzCore ARM64 (bind_surface / create_variable_blur_mip_surface):
// CA::OGL::Surface stores contiguous int32_t { backingW, backingH, worldOriginX,
// worldOriginY, activeW, activeH } strictly before the MTLTexture field (e.g.
// +0x30..+0x47 before MTLTexture at +0x60/+0xb0). worldOriginX/Y are signed
// screen/render-space pixel coordinates (often > backingW/H or negative when
// scrolled off the left/top edge), while the active pixels inside MTLTexture
// always live at texture origin (0, 0) with size (activeW, activeH). Matching
// both sourceSurface and destSurface against their MTLTexture dimensions plus
// world-origin coherence locks onto the exact OS-specific offset immediately
// without per-frame 31-slot probe churn.
static bool MatchesSurfaceBoundsAt(const void *surface, ptrdiff_t offset,
                                   NSUInteger texW, NSUInteger texH,
                                   LNSurfaceRect *outRect,
                                   int32_t *outWorldX = nullptr,
                                   int32_t *outWorldY = nullptr) {
    if (!surface || offset < 0x08 || texW == 0 || texH == 0 ||
        texW > 8192u || texH > 8192u) return false;
    int32_t f[6] = {};
    memcpy(f, (const char *)surface + offset, sizeof(f));
    if (f[0] != (int32_t)texW || f[1] != (int32_t)texH) return false;
    if (f[2] < -32768 || f[2] > 32768 || f[3] < -32768 || f[3] > 32768) return false;
    if (f[4] <= 0 || f[5] <= 0) return false;
    if (f[4] > (int32_t)texW || f[5] > (int32_t)texH) return false;
    if (outRect) *outRect = {0ULL, 0ULL, (uint64_t)f[4], (uint64_t)f[5]};
    if (outWorldX) *outWorldX = f[2];
    if (outWorldY) *outWorldY = f[3];
    return true;
}

static bool MatchesSurfaceBoundsPairAt(const void *srcSurface, NSUInteger srcTexW, NSUInteger srcTexH,
                                       const void *dstSurface, NSUInteger dstTexW, NSUInteger dstTexH,
                                       ptrdiff_t offset,
                                       LNSurfaceRect *outSrc, LNSurfaceRect *outDst,
                                       int32_t *outSrcWorldX = nullptr, int32_t *outSrcWorldY = nullptr,
                                       int32_t *outDstWorldX = nullptr, int32_t *outDstWorldY = nullptr) {
    LNSurfaceRect s{}, d{};
    int32_t sx = 0, sy = 0, dx = 0, dy = 0;
    if (!MatchesSurfaceBoundsAt(srcSurface, offset, srcTexW, srcTexH, &s, &sx, &sy) ||
        !MatchesSurfaceBoundsAt(dstSurface, offset, dstTexW, dstTexH, &d, &dx, &dy)) {
        return false;
    }
    int64_t diffX = (int64_t)sx - (int64_t)dx;
    int64_t diffY = (int64_t)sy - (int64_t)dy;
    if (diffX < -512 || diffX > 512 || diffY < -512 || diffY > 512) return false;
    if (outSrc) *outSrc = s;
    if (outDst) *outDst = d;
    if (outSrcWorldX) *outSrcWorldX = sx;
    if (outSrcWorldY) *outSrcWorldY = sy;
    if (outDstWorldX) *outDstWorldX = dx;
    if (outDstWorldY) *outDstWorldY = dy;
    return true;
}

static ptrdiff_t ResolveSurfaceBoundsPair(const void *srcSurface, NSUInteger srcTexW, NSUInteger srcTexH,
                                          const void *dstSurface, NSUInteger dstTexW, NSUInteger dstTexH,
                                          ptrdiff_t maxTextureOffset,
                                          LNSurfaceRect *outSrc, LNSurfaceRect *outDst,
                                          int32_t *outSrcWorldX = nullptr, int32_t *outSrcWorldY = nullptr,
                                          int32_t *outDstWorldX = nullptr, int32_t *outDstWorldY = nullptr) {
    *outSrc = {0, 0, (uint64_t)srcTexW, (uint64_t)srcTexH};
    *outDst = {0, 0, (uint64_t)dstTexW, (uint64_t)dstTexH};
    if (outSrcWorldX) *outSrcWorldX = 0;
    if (outSrcWorldY) *outSrcWorldY = 0;
    if (outDstWorldX) *outDstWorldX = 0;
    if (outDstWorldY) *outDstWorldY = 0;
    const ptrdiff_t maxOffset = maxTextureOffset - 24;
    if (!srcSurface || !dstSurface || maxOffset < 0x08) return -1;

    ptrdiff_t locked = gSurfaceBoundsOffset.load(std::memory_order_acquire);
    if (locked >= 0) {
        LNSurfaceRect s{}, d{};
        int32_t sx = 0, sy = 0, dx = 0, dy = 0;
        if (locked <= maxOffset &&
            MatchesSurfaceBoundsPairAt(srcSurface, srcTexW, srcTexH,
                                       dstSurface, dstTexW, dstTexH,
                                       locked, &s, &d, &sx, &sy, &dx, &dy)) {
            *outSrc = s;
            *outDst = d;
            if (outSrcWorldX) *outSrcWorldX = sx;
            if (outSrcWorldY) *outSrcWorldY = sy;
            if (outDstWorldX) *outDstWorldX = dx;
            if (outDstWorldY) *outDstWorldY = dy;
            return locked;
        }
        return -1;
    }

    uint32_t frameMask = 0u;
    uint32_t validSlots = 0u;
    for (ptrdiff_t off = 0x08; off <= maxOffset && validSlots < 31u; off += 4, ++validSlots) {
        if (MatchesSurfaceBoundsPairAt(srcSurface, srcTexW, srcTexH,
                                       dstSurface, dstTexW, dstTexH,
                                       off, nullptr, nullptr)) {
            frameMask |= (1u << validSlots);
        }
    }
    if (!frameMask) return -1;

    ptrdiff_t chosen = -1;
    os_unfair_lock_lock(&gBoundsProbeLock);
    ptrdiff_t again = gSurfaceBoundsOffset.load(std::memory_order_relaxed);
    if (again >= 0) {
        chosen = again;
    } else {
        if (!gSurfaceCandidatesInitialized) {
            gSurfaceCandidateMask = frameMask;
            gSurfaceCandidatesInitialized = true;
        } else {
            uint32_t narrowed = gSurfaceCandidateMask & frameMask;
            if (narrowed) gSurfaceCandidateMask = narrowed;
        }
        uint32_t mask = gSurfaceCandidateMask;
        if (mask && (mask & (mask - 1u)) == 0u) {
            unsigned bit = (unsigned)__builtin_ctz(mask);
            chosen = 0x08 + (ptrdiff_t)bit * 4;
            gSurfaceBoundsOffset.store(chosen, std::memory_order_release);
        } else if (mask & (1u << ((0x30 - 0x08) / 4))) {
            // Prefer QuartzCore's canonical +0x30 offset while multiple candidates remain.
            chosen = 0x30;
        }
    }
    os_unfair_lock_unlock(&gBoundsProbeLock);

    if (chosen >= 0 && chosen <= maxOffset) {
        LNSurfaceRect s{}, d{};
        int32_t sx = 0, sy = 0, dx = 0, dy = 0;
        if (MatchesSurfaceBoundsPairAt(srcSurface, srcTexW, srcTexH,
                                       dstSurface, dstTexW, dstTexH,
                                       chosen, &s, &d, &sx, &sy, &dx, &dy)) {
            *outSrc = s;
            *outDst = d;
            if (outSrcWorldX) *outSrcWorldX = sx;
            if (outSrcWorldY) *outSrcWorldY = sy;
            if (outDstWorldX) *outDstWorldX = dx;
            if (outDstWorldY) *outDstWorldY = dy;
            return chosen;
        }
    }
    return -1;
}

struct RenderCall {
    void *self;
    void *filter;
    uintptr_t opaque2;
    void *context;
    float opacity;
    void *surface;
    float scale;
    uintptr_t flags;
    uintptr_t tail0;
    uintptr_t tail1;
    uintptr_t tail2;
    bool legacy;
    double opaqueD2;
};

template <typename T>
static T ReadField(const void *base, ptrdiff_t offset) {
    T value{};
    if (base && offset >= 0) memcpy(&value, (const char *)base + offset, sizeof(T));
    return value;
}

static id ReadObjCField(const void *base, ptrdiff_t offset) {
    if (!base || offset < 0) return nil;
    uintptr_t raw = ReadField<uintptr_t>(base, offset);
    if (raw < 0x10000u) return nil;
    return (__bridge id)(void *)raw;
}

static LNNotificationPrefs ReadCurrentPrefs(void) {
    // Lock-free, syscall-free steady-state hot path on the 120Hz Metal render thread.
    static thread_local uint64_t tlGen = 0;
    static thread_local LNNotificationPrefs tlPrefs{};
    uint64_t gen = gPrefsGeneration.load(std::memory_order_acquire);
    if (gen != 0 && tlGen == gen) {
        return tlPrefs;
    }
    os_unfair_lock_lock(&gPrefsLock);
    if (!gPrefsRegistered) {
        int token = -1;
        dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        if (notify_register_dispatch(LN_NOTIF_PREFS_CHANGED_NOTIFY, &token, q, ^(__unused int t) {
            LNNotificationPrefs reloaded = LNNotificationLoadPrefs();
            os_unfair_lock_lock(&gPrefsLock);
            gCachedPrefs = reloaded;
            gHasCachedPrefs = true;
            gPrefsGeneration.fetch_add(1, std::memory_order_release);
            os_unfair_lock_unlock(&gPrefsLock);
        }) == NOTIFY_STATUS_OK) {
            gPrefsToken = token;
            gPrefsRegistered = true;
        }
    }
    if (!gHasCachedPrefs) {
        gCachedPrefs = LNNotificationLoadPrefs();
        gHasCachedPrefs = true;
        if (gPrefsGeneration.load(std::memory_order_relaxed) == 0) {
            gPrefsGeneration.store(1, std::memory_order_release);
        }
    }
    LNNotificationPrefs snapshot = gCachedPrefs;
    uint64_t snapshotGen = gPrefsGeneration.load(std::memory_order_acquire);
    os_unfair_lock_unlock(&gPrefsLock);
    if (snapshotGen != 0) {
        tlPrefs = snapshot;
        tlGen = snapshotGen;
    }
    return snapshot;
}

static LNNotificationGeometryState ReadNotificationGeometry(uint32_t slot) {
    LNNotificationGeometryState empty{};
    if (slot >= LN_NOTIF_MAX_SLOTS) return empty;
    os_unfair_lock_lock(&gNotifyLock);
    if (!gStateRegistered[slot]) {
        char name[128];
        snprintf(name, sizeof(name), LN_NOTIF_STATE_SLOT_PREFIX "%u", slot);
        int token = -1;
        if (notify_register_check(name, &token) == NOTIFY_STATUS_OK) {
            gStateTokens[slot] = token;
            gStateRegistered[slot] = true;
        }
    }
    int token = gStateRegistered[slot] ? gStateTokens[slot] : -1;
    if (token < 0) { os_unfair_lock_unlock(&gNotifyLock); return empty; }
    int changed = 0;
    if (gHasCachedGeometry[slot] &&
        notify_check(token, &changed) == NOTIFY_STATUS_OK && changed == 0) {
        LNNotificationGeometryState cached = gCachedGeometry[slot];
        os_unfair_lock_unlock(&gNotifyLock);
        return cached;
    }
    uint64_t packed = 0;
    bool ok = notify_get_state(token, &packed) == NOTIFY_STATUS_OK;
    // A failed IPC read is not explicit retirement (packed==0). Preserve the
    // last valid state so unlock-time notify churn cannot blank a live layer.
    if (!ok && gHasCachedGeometry[slot]) {
        LNNotificationGeometryState cached=gCachedGeometry[slot];
        os_unfair_lock_unlock(&gNotifyLock);
        return cached;
    }
    LNNotificationGeometryState decoded = ok ? LNNotificationUnpackGeometryState(packed) : empty;
    gCachedGeometry[slot] = decoded;
    gHasCachedGeometry[slot] = ok;
    os_unfair_lock_unlock(&gNotifyLock);
    return decoded;
}

static void RunStockPass(const RenderCall &a) {
    if (a.legacy && gBindings.previousRender14) {
        gBindings.previousRender14(a.self, a.filter, a.opaque2, a.context, a.opacity,
                                   a.surface, 0.0f, a.opaqueD2, a.tail0, a.tail1, a.tail2);
    } else if (gBindings.previousRender13) {
        gBindings.previousRender13(a.self, a.filter, a.opaque2, a.context, a.opacity,
                                   a.surface, 0.0f, a.flags, a.tail0, a.tail1, a.tail2);
    }
}

enum LNRenderFailure : unsigned {
    LNNilSourceBeforeStock, LNNilCommandBeforeStock, LNNilDestinationSurface,
    LNNilDestination, LNNilCommandAfterStock, LNNilSourceAfterStock,
    LNNilSourceDevice, LNNilDestinationDevice, LNTextureDeviceMismatch,
    LNCommandDeviceMismatch, LNDimensionMismatch, LNSourceUsageMismatch,
    LNDestinationUsageMismatch, LNStopEncoderUnavailable, LNNilCommandAfterStop,
    LNCommandStateUnavailable, LNEncodeUnavailable, LNSharedCommandError,
    LNEncodedSuccess, LNRegionUnavailable, LNRenderFailureCount
};

// Scalar metadata only: async diagnostics and completion blocks never retain a
// source/destination texture, surface, screenshot, command or device.
struct LNTextureDiagnostic {
    NSUInteger width, height, pixelFormat, usage;
    bool present, hasDevice;
};
struct LNRenderSnapshot {
    LNTextureDiagnostic source{}, destination{};
    LNSurfaceRect sourceRect{}, destinationRect{};
    int32_t srcWorldX = 0, srcWorldY = 0, dstWorldX = 0, dstWorldY = 0;
    ptrdiff_t boundsOffset = -1;
    LNNotificationGeometryState geometry{};
    bool commandPresent = false, commandHasDevice = false;
    bool sourceChangedByStock = false, commandChangedByStock = false;
    bool commandChangedByStop = false;
    NSUInteger commandStatus = 0;
};
static LNTextureDiagnostic LNDescribeTexture(id<MTLTexture> texture) {
    return {texture.width, texture.height, texture.pixelFormat, texture.usage,
            texture != nil, texture.device != nil};
}
static void LNDescribeCommand(LNRenderSnapshot &snapshot, id<MTLCommandBuffer> command) {
    snapshot.commandPresent = command != nil;
    snapshot.commandHasDevice = command.device != nil;
    snapshot.commandStatus = command.status;
}
static NSDictionary *LNTextureReport(const LNTextureDiagnostic &t) {
    return @{ @"present": @(t.present), @"width": @(t.width), @"height": @(t.height),
              @"pixelFormat": @(t.pixelFormat), @"usage": @(t.usage), @"hasDevice": @(t.hasDevice) };
}
static std::atomic<unsigned> gDiagnosticSuccesses{0};

static void LNRenderDiagnostic(LNRenderFailure reason, uint32_t slot, LNRenderSnapshot snapshot) {
    // At most one event per (reason, slot), with a process-wide hard bound.
    // Success cannot exhaust the independent failure budget. No per-frame I/O.
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static uint32_t recorded[LN_NOTIF_MAX_SLOTS] = {};
    static unsigned failures = 0, successes = 0;
    if (reason >= LNRenderFailureCount || slot >= LN_NOTIF_MAX_SLOTS) return;
    os_unfair_lock_lock(&lock);
    uint32_t bit = 1U << reason;
    unsigned &count = reason == LNEncodedSuccess ? successes : failures;
    unsigned limit = reason == LNEncodedSuccess ? 8 : 64;
    bool first = !(recorded[slot] & bit) && count < limit;
    if (first) {
        recorded[slot] |= bit;
        ++count;
        if (reason == LNEncodedSuccess) gDiagnosticSuccesses.store(successes, std::memory_order_relaxed);
    }
    os_unfair_lock_unlock(&lock);
    if (!first) return;
    double timestamp = [NSDate date].timeIntervalSince1970;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.ning.liquidnotification.diagnostic", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        static NSMutableArray *events;
        if (!events) events = [NSMutableArray array];
        const char *names[] = {"source-before-stock-unavailable", "command-before-stock-unavailable",
            "destination-surface-unavailable", "destination-texture-unavailable", "command-after-stock-unavailable",
            "source-after-stock-unavailable", "source-device-unavailable", "destination-device-unavailable",
            "texture-device-mismatch", "command-device-mismatch", "texture-dimensions",
            "source-usage", "destination-usage", "stop-encoder-unavailable", "command-after-stop-unavailable",
            "command-state-unavailable", "encode-unavailable", "shared-command-error", "encoded-success",
            "surface-region-unavailable"};
        const auto &g = snapshot.geometry;
        const auto &sr = snapshot.sourceRect;
        const auto &dr = snapshot.destinationRect;
        [events addObject:@{@"reason": @(names[reason]), @"slot": @(slot), @"time": @(timestamp),
            @"source": LNTextureReport(snapshot.source), @"destination": LNTextureReport(snapshot.destination),
            @"boundsOffset": @(snapshot.boundsOffset),
            @"srcWorldOrigin": @{@"x": @(snapshot.srcWorldX), @"y": @(snapshot.srcWorldY)},
            @"dstWorldOrigin": @{@"x": @(snapshot.dstWorldX), @"y": @(snapshot.dstWorldY)},
            @"sourceRect": @{@"x": @(sr.x), @"y": @(sr.y), @"w": @(sr.w), @"h": @(sr.h)},
            @"destinationRect": @{@"x": @(dr.x), @"y": @(dr.y), @"w": @(dr.w), @"h": @(dr.h)},
            @"geometry": @{@"valid": @(g.valid), @"widthPt": @(g.widthPt), @"heightPt": @(g.heightPt),
                @"cornerRadiusPt": @(g.cornerRadiusPt), @"screenScale": @(g.screenScale),
                @"isDark": @(g.isDark), @"continuousCapsule": @(g.continuousCapsule)},
            @"commandPresent": @(snapshot.commandPresent), @"commandHasDevice": @(snapshot.commandHasDevice),
            @"commandStatus": @(snapshot.commandStatus), @"sourceChangedByStock": @(snapshot.sourceChangedByStock),
            @"commandChangedByStock": @(snapshot.commandChangedByStock), @"commandChangedByStop": @(snapshot.commandChangedByStop)}];
        NSDictionary *report = @{@"version": @"0.1.4", @"policy": @"skip-frame-retain-replacement",
                                  @"events": events};
        NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        [data writeToFile:@LN_NOTIF_RENDER_DIAGNOSTIC_PATH options:NSDataWritingAtomic error:nil];
    });
}

static void ExecuteRender(const RenderCall &a) {
    if (!gConfigured) {
        RunStockPass(a);
        return;
    }
    const LNBackboardRenderLayout &layout = gBindings.layout;
    if (layout.commandBufferOffset < 0 || layout.sourceTextureOffset < 0 ||
        layout.destinationTextureOffset < 0 || layout.contextDestinationOffset < 0) {
        RunStockPass(a);
        return;
    }

    uint32_t atom = a.filter ? ReadField<uint32_t>(a.filter, layout.filterAtomOffset) : 0;
    LNBackboardRoute route{};
    if (!gBindings.lookupRoute || !gBindings.lookupRoute(atom, &route)) {
        RunStockPass(a);
        return;
    }
    // A removed layer may still have an in-flight render request. Check its
    // geometry before touching surfaces; retirement is never a backend fault.
    LNNotificationGeometryState geometry = ReadNotificationGeometry(route.slot);
    if (!geometry.valid) { RunStockPass(a); return; }

    id<MTLCommandBuffer> initialCommand = ReadObjCField(a.context, layout.commandBufferOffset);
    id<MTLTexture> initialSource = ReadObjCField(a.surface, layout.sourceTextureOffset);
    // Pre-stock nil is not a failed frame: stock can materialize the texture
    // and command as well as the destination. Validate only the post-stock
    // resources; keeping these initial references is for identity comparison.

    // Run stock pass at scale=0 to let QuartzCore allocate and bind the destination surface.
    RunStockPass(a);

    // Stock may replace either the command or the surface's texture. Consume
    // post-stock fields, rather than sampling an obsolete pre-stock texture.
    id<MTLTexture> source = ReadObjCField(a.surface, layout.sourceTextureOffset);
    const bool sourceChangedByStock = (source != initialSource);
    void *destSurface = ReadField<void *>(a.context, layout.contextDestinationOffset);
    id<MTLTexture> destination = (uintptr_t)destSurface >= 0x10000u
        ? ReadObjCField(destSurface, layout.destinationTextureOffset) : nil;
    id<MTLCommandBuffer> command = ReadObjCField(a.context, layout.commandBufferOffset);
    const bool commandChangedByStock = (command != initialCommand);
    bool commandChangedByStop = false;

    // Defer diagnostic ObjC property queries (pixelFormat/usage/device/status)
    // until a failure occurs or while the bounded 8-slot success budget is open.
    LNSurfaceRect srcRect{}, dstRect{};
    int32_t srcWorldX = 0, srcWorldY = 0, dstWorldX = 0, dstWorldY = 0;
    ptrdiff_t boundsOffset = -1;
    auto buildSnapshot = [&]() -> LNRenderSnapshot {
        LNRenderSnapshot s{};
        s.geometry = geometry;
        s.sourceRect = srcRect;
        s.destinationRect = dstRect;
        s.srcWorldX = srcWorldX;
        s.srcWorldY = srcWorldY;
        s.dstWorldX = dstWorldX;
        s.dstWorldY = dstWorldY;
        s.boundsOffset = boundsOffset;
        s.sourceChangedByStock = sourceChangedByStock;
        s.commandChangedByStock = commandChangedByStock;
        s.commandChangedByStop = commandChangedByStop;
        s.source = LNDescribeTexture(source);
        s.destination = LNDescribeTexture(destination);
        LNDescribeCommand(s, command);
        return s;
    };
    auto fail = [&](LNRenderFailure reason) { LNRenderDiagnostic(reason, route.slot, buildSnapshot()); };
    if ((uintptr_t)destSurface < 0x10000u) { fail(LNNilDestinationSurface); return; }
    if (!destination) { fail(LNNilDestination); return; }
    if (!command) { fail(LNNilCommandAfterStock); return; }
    if (!source) { fail(LNNilSourceAfterStock); return; }
    id<MTLDevice> device = source.device;
    if (!device) { fail(LNNilSourceDevice); return; }
    id<MTLDevice> destDevice = destination.device;
    if (!destDevice) { fail(LNNilDestinationDevice); return; }
    if (destDevice != device) { fail(LNTextureDeviceMismatch); return; }
    if (command.device != device) { fail(LNCommandDeviceMismatch); return; }
    const NSUInteger srcW = source.width, srcH = source.height;
    const NSUInteger dstW = destination.width, dstH = destination.height;
    const ptrdiff_t minTexOff = layout.sourceTextureOffset < layout.destinationTextureOffset
        ? layout.sourceTextureOffset : layout.destinationTextureOffset;
    boundsOffset = ResolveSurfaceBoundsPair(a.surface, srcW, srcH,
                                            destSurface, dstW, dstH,
                                            minTexOff, &srcRect, &dstRect,
                                            &srcWorldX, &srcWorldY,
                                            &dstWorldX, &dstWorldY);
    LNTheseusSurfaceMapping surfaceMapping{};
    LNTheseusSurfaceStatus surfaceStatus = LNTheseusResolveSurfaceRects(
        srcW, srcH, &srcRect, dstW, dstH, &dstRect, &geometry, &surfaceMapping);
    if (surfaceStatus != LNTheseusSurfaceLocal) {
        fail(surfaceStatus == LNTheseusSurfaceInvalid ? LNDimensionMismatch : LNRegionUnavailable);
        return;
    }
    // Unknown (0) is Metal's most flexible usage, not a prohibition on access.
    const MTLTextureUsage srcUsage = source.usage;
    if (srcUsage != MTLTextureUsageUnknown &&
        !(srcUsage & MTLTextureUsageShaderRead)) { fail(LNSourceUsageMismatch); return; }
    const MTLTextureUsage dstUsage = destination.usage;
    if (dstUsage != MTLTextureUsageUnknown &&
        !(dstUsage & MTLTextureUsageRenderTarget)) { fail(LNDestinationUsageMismatch); return; }
    if (!gBindings.stopEncoders) { fail(LNStopEncoderUnavailable); return; }

    id<MTLCommandBuffer> beforeStop = command;
    gBindings.stopEncoders(a.context);
    command = ReadObjCField(a.context, layout.commandBufferOffset);
    commandChangedByStop = (command != beforeStop);
    if (!command) { fail(LNNilCommandAfterStop); return; }
    if (command.device != device) { fail(LNCommandDeviceMismatch); return; }
    const MTLCommandBufferStatus cmdStatus = command.status;
    if (cmdStatus != MTLCommandBufferStatusNotEnqueued &&
        cmdStatus != MTLCommandBufferStatusEnqueued) { fail(LNCommandStateUnavailable); return; }

    LNNotificationPrefs activePrefs = ReadCurrentPrefs();
    if (!LNTheseusRenderMappedWithPrefs(device, nil, command, source, destination,
                                        srcW, srcH, &surfaceMapping, &geometry,
                                        geometry.isDark, &activePrefs)) {
        fail(LNEncodeUnavailable); return;
    }
    // This buffer belongs to QuartzCore and may contain other plugins' work.
    // A delayed error must not disable our filter or any other live folder.
    // Skip completion-block allocation once the bounded 8-slot success budget is full.
    if (gDiagnosticSuccesses.load(std::memory_order_relaxed) < 8U) {
        const MTLCommandBufferStatus postStatus = command.status;
        if (postStatus == MTLCommandBufferStatusNotEnqueued ||
            postStatus == MTLCommandBufferStatusEnqueued) {
            LNRenderSnapshot snapshot = buildSnapshot();
            uint32_t slot = route.slot;
            [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                LNRenderSnapshot completedSnapshot = snapshot;
                completedSnapshot.commandStatus = completed.status;
                LNRenderDiagnostic(completed.status == MTLCommandBufferStatusError ? LNSharedCommandError : LNEncodedSuccess,
                                   slot, completedSnapshot);
            }];
        }
    }
}

} // namespace

LNBackboardRenderLayout LNBackboardLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset) {
    LNBackboardRenderLayout layout{};
    layout.filterAtomOffset = major < 15 ? 0x14 : 0x18;
    layout.sourceTextureOffset = major < 17 ? 0x58 : 0x60;
    layout.destinationTextureOffset = layout.sourceTextureOffset;
    layout.contextDestinationOffset = major == 16 ? 0x110 : ((major >= 18 || major == 15) ? 0x108 : 0xf8);
    layout.commandBufferOffset = commandBufferOffset;
    return layout;
}

bool LNBackboardRenderConfigure(const LNBackboardRenderBindings *bindings) {
    if (!bindings || !bindings->lookupRoute || !bindings->stopEncoders) return false;
    if (!bindings->previousRender13 && !bindings->previousRender14) return false;
    if (bindings->layout.filterAtomOffset < 0 ||
        bindings->layout.sourceTextureOffset < 0 ||
        bindings->layout.destinationTextureOffset < 0 ||
        bindings->layout.contextDestinationOffset < 0 ||
        bindings->layout.commandBufferOffset < 0) return false;
    gBindings = *bindings;
    gConfigured = true;
    return true;
}

void LNBackboardRender13(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, uintptr_t flags,
                         uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8) {
    @autoreleasepool {
        ExecuteRender({self, filter, opaque2, context, opacity, sourceSurface, scale,
                       flags, opaque6, opaque7, opaque8, false, 0.0});
    }
}

void LNBackboardRender14(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, double opaqueD2,
                         uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7) {
    @autoreleasepool {
        ExecuteRender({self, filter, opaque2, context, opacity, sourceSurface, scale,
                       0, opaque5, opaque6, opaque7, true, opaqueD2});
    }
}

void LNBackboardRenderShutdown(void) {
    gConfigured = false;
    os_unfair_lock_lock(&gNotifyLock);
    for (uint32_t i = 0; i < LN_NOTIF_MAX_SLOTS; ++i) {
        if (gStateRegistered[i] && gStateTokens[i] >= 0) notify_cancel(gStateTokens[i]);
        gStateRegistered[i] = false;
        gStateTokens[i] = -1;
        gHasCachedGeometry[i] = false;
    }
    os_unfair_lock_unlock(&gNotifyLock);
    os_unfair_lock_lock(&gPrefsLock);
    if (gPrefsRegistered && gPrefsToken >= 0) notify_cancel(gPrefsToken);
    gPrefsRegistered = false;
    gPrefsToken = -1;
    gHasCachedPrefs = false;
    gPrefsGeneration.store(0, std::memory_order_release);
    os_unfair_lock_unlock(&gPrefsLock);
    os_unfair_lock_lock(&gBoundsProbeLock);
    gSurfaceBoundsOffset.store(-1, std::memory_order_release);
    gSurfaceCandidateMask = 0u;
    gSurfaceCandidatesInitialized = false;
    os_unfair_lock_unlock(&gBoundsProbeLock);
    LNTheseusRendererShutdown();
    memset(&gBindings, 0, sizeof(gBindings));
}
