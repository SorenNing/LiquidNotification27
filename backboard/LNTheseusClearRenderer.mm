#import "LNTheseusClearRenderer.h"
#include "LNExactCache.h"
#import <os/lock.h>
#include <math.h>
#include <string.h>
#include <vector>

#ifndef LN_TESTING
#include "LNTheseusMetallib.inc"
#endif

namespace {

struct ScopedUnfairLock {
    os_unfair_lock *lock;
    explicit ScopedUnfairLock(os_unfair_lock *l) : lock(l) { os_unfair_lock_lock(lock); }
    ~ScopedUnfairLock() { os_unfair_lock_unlock(lock); }
};

struct PipelineSet {
    id<MTLRenderPipelineState> blurH;
    id<MTLRenderPipelineState> blurV;
    id<MTLRenderPipelineState> composite;
};

struct PooledTexture {
    id<MTLTexture> texture;
    NSUInteger width;
    NSUInteger height;
    MTLPixelFormat format;
    bool inUse;
    uint64_t lastUsedFrame;
};

struct CachedWeights {
    int32_t radius;
    float sigma;
    int32_t pairCount;
    id<MTLBuffer> buffer;
};

struct RenderUniformSet {
    LNTheseusGlassParams glass;
    int32_t blurRadius;
    float blurSigma;
};

struct ActiveCmdScratch {
    uintptr_t cmdKey;
    uint64_t entryId;
    NSUInteger width;
    NSUInteger height;
    MTLPixelFormat format;
    id<MTLTexture> scratchA;
    id<MTLTexture> blurTex;
};

static LNExactCache<LNRenderUniformKey, RenderUniformSet, 32> gUniformCache;
static PipelineSet gLastPipelines{};
static id<MTLLibrary> gPipelineLibrary = nil;
static MTLPixelFormat gLastScratchFormat = MTLPixelFormatInvalid;
static MTLPixelFormat gLastDestFormat = MTLPixelFormatInvalid;

static os_unfair_lock gRenderLock = OS_UNFAIR_LOCK_INIT;
static id<MTLDevice> gDevice = nil;
static id<MTLLibrary> gEmbeddedLibrary = nil;
static bool gEmbeddedAttempted = false;
static id<MTLBuffer> gQuadBuffer = nil;
static id<MTLTexture> gClear1x1 = nil;
static NSMutableDictionary<NSNumber *, NSArray *> *gPipelinesByFormat = nil;
static std::vector<PooledTexture> *gTexturePool = nullptr;
static std::vector<CachedWeights> *gWeightsCache = nullptr;
static std::vector<ActiveCmdScratch> *gActiveCmdScratch = nullptr;
static uint64_t gPoolFrameSeq = 0;
static uint64_t gCmdScratchSeq = 0;

static constexpr float kTintSpectrum = 0.5f;
static constexpr float kBlurSoftnessPt = 0.33f;
static constexpr float kClearDetailShare = 0.5f;
static constexpr float kClearCoarseShare = 1.0f;
static constexpr size_t kMaxPooledTextures = 24;
static constexpr size_t kMaxActiveCmdEntries = 32;

static inline NSUInteger AlignBucket64(NSUInteger value) {
    if (value <= 64u) return 64u;
    return (value + 63u) & ~((NSUInteger)63u);
}

static RenderUniformSet BuildRenderUniformSet(const LNRenderUniformKey &key) {
    RenderUniformSet value{};
    LNTheseusComputeBlurSpecWithPrefs(key.blurScale, &key.prefs,
                                      nullptr, nullptr,
                                      &value.blurRadius, &value.blurSigma);
    bool hasBlur = (value.blurRadius > 0);
    LNTheseusBuildClearParamsWithPrefs(key.width, key.height, key.radius, key.scale,
                                       key.isDark, key.continuousCapsule, hasBlur, &key.prefs, &value.glass);
    return value;
}

static void ResetDeviceCacheLocked(id<MTLDevice> device) {
    if (gDevice == device) return;
    gDevice = device;
    gEmbeddedLibrary = nil;
    gEmbeddedAttempted = false;
    gQuadBuffer = nil;
    gClear1x1 = nil;
    gPipelinesByFormat = [NSMutableDictionary dictionary];
    gUniformCache.clear();
    gLastPipelines = {};
    gPipelineLibrary = nil;
    gLastScratchFormat = gLastDestFormat = MTLPixelFormatInvalid;
    if (!gTexturePool) gTexturePool = new std::vector<PooledTexture>();
    gTexturePool->clear();
    gPoolFrameSeq = 0;
    if (!gWeightsCache) gWeightsCache = new std::vector<CachedWeights>();
    gWeightsCache->clear();
    if (!gActiveCmdScratch) gActiveCmdScratch = new std::vector<ActiveCmdScratch>();
    gActiveCmdScratch->clear();
}

static id<MTLLibrary> EnsureLibraryLocked(id<MTLDevice> device, id<MTLLibrary> explicitLibrary) {
    if (explicitLibrary) return explicitLibrary;
#ifndef LN_TESTING
    if (!gEmbeddedAttempted) {
        gEmbeddedAttempted = true;
        if (kLNTheseusMetallibSize > 4) {
            dispatch_data_t data = dispatch_data_create(kLNTheseusMetallibBytes, kLNTheseusMetallibSize,
                                                        nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
            NSError *error = nil;
            gEmbeddedLibrary = [device newLibraryWithData:data error:&error];
        }
    }
    return gEmbeddedLibrary;
#else
    (void)device;
    return nil;
#endif
}

static id<MTLBuffer> EnsureQuadBufferLocked(id<MTLDevice> device) {
    if (gQuadBuffer) return gQuadBuffer;
    static const LNTheseusQuadVertex kVertices[4] = {
        { { -1.0f, -1.0f }, { 0.0f, 1.0f } },
        { {  1.0f, -1.0f }, { 1.0f, 1.0f } },
        { { -1.0f,  1.0f }, { 0.0f, 0.0f } },
        { {  1.0f,  1.0f }, { 1.0f, 0.0f } },
    };
    gQuadBuffer = [device newBufferWithBytes:kVertices
                                      length:sizeof(kVertices)
                                     options:MTLResourceStorageModeShared];
    return gQuadBuffer;
}

static id<MTLTexture> EnsureClearTextureLocked(id<MTLDevice> device) {
    if (gClear1x1) return gClear1x1;
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                    width:1
                                                                                   height:1
                                                                                mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
#if TARGET_OS_OSX
    desc.storageMode = device.hasUnifiedMemory ? MTLStorageModeShared : MTLStorageModeManaged;
#else
    desc.storageMode = MTLStorageModeShared;
#endif
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (tex) {
        uint32_t zero = 0;
        [tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&zero bytesPerRow:4];
        gClear1x1 = tex;
    }
    return gClear1x1;
}

static bool EnsurePipelinesLocked(id<MTLDevice> device,
                                  id<MTLLibrary> library,
                                  MTLPixelFormat scratchFormat,
                                  MTLPixelFormat destFormat,
                                  PipelineSet *outSet) {
    if (!library || scratchFormat == MTLPixelFormatInvalid || destFormat == MTLPixelFormatInvalid) return false;
    if (gPipelineLibrary != library) {
        gPipelineLibrary = library;
        gPipelinesByFormat = [NSMutableDictionary dictionary];
        gLastPipelines = {};
    }
    if (gLastPipelines.composite && gLastScratchFormat == scratchFormat && gLastDestFormat == destFormat) {
        *outSet = gLastPipelines;
        return true;
    }
    if (!gPipelinesByFormat) gPipelinesByFormat = [NSMutableDictionary dictionary];

    auto getBlur = [&](MTLPixelFormat fmt) -> NSArray * {
        NSNumber *key = @((uint64_t)fmt | (1ULL << 32));
        NSArray *cached = gPipelinesByFormat[key];
        if (cached) return cached;
        id<MTLFunction> vtx = [library newFunctionWithName:@"vertexPassthrough"];
        id<MTLFunction> fh = [library newFunctionWithName:@"gaussianBlurHorizontal"];
        id<MTLFunction> fv = [library newFunctionWithName:@"gaussianBlurVertical"];
        if (!vtx || !fh || !fv) return nil;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = vtx;
        d.colorAttachments[0].pixelFormat = fmt;
        d.colorAttachments[0].blendingEnabled = NO;
        NSError *err = nil;
        d.fragmentFunction = fh;
        id<MTLRenderPipelineState> ph = [device newRenderPipelineStateWithDescriptor:d error:&err];
        d.fragmentFunction = fv;
        id<MTLRenderPipelineState> pv = ph ? [device newRenderPipelineStateWithDescriptor:d error:&err] : nil;
        if (!ph || !pv) return nil;
        NSArray *pair = @[ph, pv];
        gPipelinesByFormat[key] = pair;
        return pair;
    };

    auto getComposite = [&](MTLPixelFormat fmt) -> id<MTLRenderPipelineState> {
        NSNumber *key = @((uint64_t)fmt | (2ULL << 32));
        NSArray *cached = gPipelinesByFormat[key];
        if (cached.count == 1) return cached[0];
        id<MTLFunction> vtx = [library newFunctionWithName:@"vertexPassthrough"];
        id<MTLFunction> frag = [library newFunctionWithName:@"glassRenderFragment"];
        if (!vtx || !frag) return nil;
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = vtx;
        d.fragmentFunction = frag;
        MTLRenderPipelineColorAttachmentDescriptor *att = d.colorAttachments[0];
        att.pixelFormat = fmt;
        // CABackdropLayer writes into an opaque destination surface. Disabling
        // blending halves destination memory traffic (no read-modify-write) and
        // prevents uninitialized MTLLoadActionDontCare tile memory from bleeding
        // dark arcs into rounded corners (Folder 27 0.1.15 invariant).
        att.blendingEnabled = NO;
        NSError *err = nil;
        id<MTLRenderPipelineState> ps = [device newRenderPipelineStateWithDescriptor:d error:&err];
        if (!ps) return nil;
        gPipelinesByFormat[key] = @[ps];
        return ps;
    };

    NSArray *blurPair = getBlur(scratchFormat);
    id<MTLRenderPipelineState> comp = getComposite(destFormat);
    if (blurPair.count != 2 || !comp) return false;
    outSet->blurH = blurPair[0];
    outSet->blurV = blurPair[1];
    outSet->composite = comp;
    gLastPipelines = *outSet;
    gLastScratchFormat = scratchFormat;
    gLastDestFormat = destFormat;
    return true;
}

static id<MTLBuffer> WeightsBufferLocked(id<MTLDevice> device, int32_t radius, float sigma, int32_t *outPairCount) {
    if (!gWeightsCache) gWeightsCache = new std::vector<CachedWeights>();
    for (const auto &entry : *gWeightsCache) {
        if (entry.radius == radius && fabsf(entry.sigma - sigma) < 1e-5f) {
            if (outPairCount) *outPairCount = entry.pairCount;
            return entry.buffer;
        }
    }
    int32_t maxPairs = radius > 0 ? ((radius + 1) / 2) : 0;
    std::vector<simd_float2> taps((size_t)(maxPairs + 1), simd_make_float2(0.0f, 0.0f));
    int32_t pairCount = LNTheseusComputeLinearBlurTaps(radius, sigma, taps.data());
    id<MTLBuffer> buf = [device newBufferWithBytes:taps.data()
                                            length:(size_t)(pairCount + 1) * sizeof(simd_float2)
                                           options:MTLResourceStorageModeShared];
    if (!buf) return nil;
    if (gWeightsCache->size() >= 16) gWeightsCache->erase(gWeightsCache->begin());
    gWeightsCache->push_back({radius, sigma, pairCount, buf});
    if (outPairCount) *outPairCount = pairCount;
    return buf;
}

static id<MTLTexture> CheckoutBucketedScratchLocked(id<MTLDevice> device,
                                                    NSUInteger reqW,
                                                    NSUInteger reqH,
                                                    MTLPixelFormat format) {
    if (!gTexturePool) gTexturePool = new std::vector<PooledTexture>();
    uint64_t seq = ++gPoolFrameSeq;
    // Pick the smallest idle pooled texture that fits (reqW, reqH) within a 256px headroom
    // so multi-height notification cards reuse warm VRAM with zero per-frame allocations.
    PooledTexture *best = nullptr;
    uint64_t bestArea = UINT64_MAX;
    for (auto &slot : *gTexturePool) {
        if (slot.inUse || slot.format != format) continue;
        if (slot.width < reqW || slot.height < reqH) continue;
        if (slot.width > reqW + 256u || slot.height > reqH + 256u) continue;
        uint64_t area = (uint64_t)slot.width * (uint64_t)slot.height;
        if (area < bestArea) {
            best = &slot;
            bestArea = area;
        }
    }
    if (best) {
        best->inUse = true;
        best->lastUsedFrame = seq;
        return best->texture;
    }
    if (gTexturePool->size() >= kMaxPooledTextures) {
        auto oldest = gTexturePool->end();
        for (auto it = gTexturePool->begin(); it != gTexturePool->end(); ++it) {
            if (!it->inUse && (oldest == gTexturePool->end() || it->lastUsedFrame < oldest->lastUsedFrame)) {
                oldest = it;
            }
        }
        if (oldest != gTexturePool->end()) {
            gTexturePool->erase(oldest);
        }
    }
    NSUInteger bucketW = AlignBucket64(reqW);
    NSUInteger bucketH = AlignBucket64(reqH);
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                                    width:bucketW
                                                                                   height:bucketH
                                                                                mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    desc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (!tex) return nil;
    if (gTexturePool->size() < kMaxPooledTextures) {
        gTexturePool->push_back({tex, bucketW, bucketH, format, true, seq});
    }
    return tex;
}

static void CheckinScratchPairLocked(id<MTLTexture> t0, id<MTLTexture> t1) {
    if (!gTexturePool) return;
    for (auto &slot : *gTexturePool) {
        if (slot.texture == t0 || slot.texture == t1) {
            slot.inUse = false;
        }
    }
}

static void ReleaseActiveCmdScratch(uint64_t pairId, id<MTLTexture> t0, id<MTLTexture> t1) {
    ScopedUnfairLock guard(&gRenderLock);
    if (pairId && gActiveCmdScratch) {
        for (auto it = gActiveCmdScratch->begin(); it != gActiveCmdScratch->end(); ++it) {
            if (it->entryId == pairId) {
                gActiveCmdScratch->erase(it);
                break;
            }
        }
    }
    if (t0 || t1) CheckinScratchPairLocked(t0, t1);
}

static bool EncodeSubrectBlurPass(id<MTLCommandBuffer> commandBuffer,
                                  id<MTLRenderPipelineState> pipeline,
                                  id<MTLTexture> srcTex,
                                  id<MTLTexture> dstTex,
                                  NSUInteger dstVpW,
                                  NSUInteger dstVpH,
                                  float u0, float v0, float u1, float v1,
                                  simd_float4 uvBounds,
                                  simd_float2 texelSize,
                                  id<MTLBuffer> weightsBuffer,
                                  int32_t radius) {
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = dstTex;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:pass];
    if (!enc) return false;
    MTLViewport vp = { 0.0, 0.0, (double)dstVpW, (double)dstVpH, 0.0, 1.0 };
    [enc setViewport:vp];
    const LNTheseusQuadVertex verts[4] = {
        { { -1.0f, -1.0f }, { u0, v1 } },
        { {  1.0f, -1.0f }, { u1, v1 } },
        { { -1.0f,  1.0f }, { u0, v0 } },
        { {  1.0f,  1.0f }, { u1, v0 } },
    };
    LNTheseusBlurParams blurParams;
    blurParams.texelSize = texelSize;
    blurParams.blurRadius = radius;
    blurParams.encodedAverage = 1;
    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:verts length:sizeof(verts) atIndex:0];
    [enc setFragmentTexture:srcTex atIndex:0];
    [enc setFragmentBytes:&blurParams length:sizeof(blurParams) atIndex:0];
    [enc setFragmentBuffer:weightsBuffer offset:0 atIndex:1];
    [enc setFragmentBytes:&uvBounds length:sizeof(uvBounds) atIndex:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return true;
}

} // namespace

void LNTheseusComputeBlurSpecWithPrefs(float pixelsPerPoint,
                                       const LNNotificationPrefs *prefs,
                                       int32_t *outDetailRadius,
                                       float *outDetailSigmaPx,
                                       int32_t *outCoarseRadius,
                                       float *outCoarseSigmaPx) {
    LNNotificationPrefs active = prefs ? *prefs : LNNotificationDefaultPrefs();
    float baseSigmaPt = LNPrefsBlurSigmaPt(&active);
    float opacityCenter = LNPrefsBlurOpacityCenter(&active);
    float opacityEdge = LNPrefsBlurOpacityEdge(&active);
    if (baseSigmaPt <= 0.001f || (opacityCenter <= 0.001f && opacityEdge <= 0.001f)) {
        if (outDetailRadius) *outDetailRadius = 0;
        if (outDetailSigmaPx) *outDetailSigmaPx = 0.01f;
        if (outCoarseRadius) *outCoarseRadius = 0;
        if (outCoarseSigmaPx) *outCoarseSigmaPx = 0.01f;
        return;
    }
    float scale = fminf(fmaxf(pixelsPerPoint, 0.25f), 4.0f);
    float fullSigmaPt = baseSigmaPt * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
    float detailSigmaPt = hypotf(fullSigmaPt * kClearDetailShare, kBlurSoftnessPt);
    float coarseSigmaPt = hypotf(fullSigmaPt * kClearCoarseShare, kBlurSoftnessPt);

    float detailSigmaPx = detailSigmaPt * scale;
    int32_t detailRadius = (int32_t)ceilf(detailSigmaPx * 3.0f);
    if (detailRadius < 1) detailRadius = 1;
    if (detailRadius > 24) detailRadius = 24;
    float detailEffectiveSigma = fminf(detailSigmaPx, (float)detailRadius * 0.5f);
    if (detailEffectiveSigma < 0.01f) detailEffectiveSigma = 0.01f;

    // Single 2-pass (1V + 1H) Gaussian directly targeting coarseSigmaPt (replaces 4-pass chain).
    float coarseSigmaPx = coarseSigmaPt * scale;
    int32_t coarseRadius = (int32_t)ceilf(coarseSigmaPx * 3.0f);
    if (coarseRadius < 1) coarseRadius = 1;
    if (coarseRadius > 24) coarseRadius = 24;
    float coarseEffectiveSigma = fminf(coarseSigmaPx, (float)coarseRadius * 0.5f);
    if (coarseEffectiveSigma < 0.01f) coarseEffectiveSigma = 0.01f;

    if (outDetailRadius) *outDetailRadius = detailRadius;
    if (outDetailSigmaPx) *outDetailSigmaPx = detailEffectiveSigma;
    if (outCoarseRadius) *outCoarseRadius = coarseRadius;
    if (outCoarseSigmaPx) *outCoarseSigmaPx = coarseEffectiveSigma;
}

void LNTheseusComputeBlurSpec(float pixelsPerPoint,
                              int32_t *outDetailRadius,
                              float *outDetailSigmaPx,
                              int32_t *outCoarseRadius,
                              float *outCoarseSigmaPx) {
    LNTheseusComputeBlurSpecWithPrefs(pixelsPerPoint, nullptr, outDetailRadius, outDetailSigmaPx,
                                      outCoarseRadius, outCoarseSigmaPx);
}

void LNTheseusComputeGaussianWeights(int32_t radius, float sigma, float *outWeights) {
    if (!outWeights) return;
    if (radius <= 0 || sigma <= 0.0f || !isfinite(sigma)) {
        outWeights[0] = 1.0f;
        return;
    }
    float invTwoSigmaSq = 1.0f / (2.0f * sigma * sigma);
    for (int32_t i = 0; i <= radius; ++i) {
        float x = (float)i;
        outWeights[i] = expf(-(x * x) * invTwoSigmaSq);
    }
    float sum = outWeights[0];
    for (int32_t i = 1; i <= radius; ++i) sum += outWeights[i] * 2.0f;
    float invSum = sum > 0.0f ? (1.0f / sum) : 1.0f;
    for (int32_t i = 0; i <= radius; ++i) outWeights[i] *= invSum;
}

int32_t LNTheseusComputeLinearBlurTaps(int32_t radius, float sigma, simd_float2 *outTaps) {
    if (!outTaps) return 0;
    if (radius <= 0 || sigma <= 0.0f || !isfinite(sigma)) {
        outTaps[0] = simd_make_float2(0.0f, 1.0f);
        return 0;
    }
    int32_t clamped = radius > 24 ? 24 : radius;
    float w[25] = {};
    LNTheseusComputeGaussianWeights(clamped, sigma, w);
    outTaps[0] = simd_make_float2(0.0f, w[0]);
    int32_t pairs = 0;
    for (int32_t i = 1; i <= clamped; i += 2) {
        if (i + 1 <= clamped) {
            float w0 = w[i];
            float w1 = w[i + 1];
            float wSum = w0 + w1;
            float offset = (wSum > 1e-8f) ? (((float)i * w0 + (float)(i + 1) * w1) / wSum) : (float)i;
            outTaps[++pairs] = simd_make_float2(offset, wSum);
        } else {
            outTaps[++pairs] = simd_make_float2((float)i, w[i]);
        }
    }
    return pairs;
}

void LNTheseusBuildClearParamsWithPrefs(float widthPx,
                                        float heightPx,
                                        float radiusPt,
                                        float pixelsPerPoint,
                                        bool isDark,
                                        bool continuousCapsule,
                                        bool hasCoarseBlur,
                                        const LNNotificationPrefs *prefs,
                                        LNTheseusGlassParams *outParams) {
    if (!outParams) return;
    memset(outParams, 0, sizeof(*outParams));
    LNNotificationPrefs active = prefs ? *prefs : LNNotificationDefaultPrefs();

    float scale = fminf(fmaxf(pixelsPerPoint, 0.5f), 4.0f);
    float wPx = fmaxf(widthPx, 1.0f);
    float hPx = fmaxf(heightPx, 1.0f);
    float shortSidePt = fminf(wPx, hPx) / scale;
    float clampedRadiusPt = fminf(fmaxf(radiusPt, 0.01f), shortSidePt * 0.5f);
    float baseSigmaPt = LNPrefsBlurSigmaPt(&active);
    float opacityCenter = LNPrefsBlurOpacityCenter(&active);
    float opacityEdge = LNPrefsBlurOpacityEdge(&active);
    bool hasBlur = hasCoarseBlur && (baseSigmaPt > 0.001f) && (opacityCenter > 0.001f || opacityEdge > 0.001f);
    bool uniformFullBlur = hasBlur && (opacityCenter >= 0.999f && opacityEdge >= 0.999f);
    float fullSigmaPt = baseSigmaPt * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
    float coarseSigmaPt = hypotf(fullSigmaPt * kClearCoarseShare, kBlurSoftnessPt);
    float dropShadowSigmaPt = 0.699f * fminf(fmaxf(4.0f + (shortSidePt - 64.0f) * 5.0f / 24.0f, 4.0f), 24.0f);

    float innerAmountPt = fminf(0.65f * shortSidePt, 60.0f) * LNPrefsInnerRefractionScale(&active);
    float innerHeightPt = fminf(0.36f * shortSidePt, 20.0f) * LNPrefsInnerRefractionHeightScale(&active);
    float outerScale = LNPrefsOuterRefractionScale(&active);
    float outerAmountPt = fmaxf(16.0f, shortSidePt * 0.25f) * outerScale;
    float outerHeightPt = fmaxf(16.0f, shortSidePt * 0.2f);
    float outerShare = LNPrefsOuterRefractionShare(&active);
    float edgeWidthPt = LNPrefsEdgeWidthPt(&active);
    float chromaticSplitPt = LNPrefsChromaticSplitPt(&active);

    float fillR = 0.0f, fillG = 0.0f, fillB = 0.0f, fillA = 0.0f;
    LNPrefsFaceFillRGBA(&active, &fillR, &fillG, &fillB, &fillA);

    outParams->viewSize = simd_make_float2(wPx, hPx);
    outParams->cornerRadius = -clampedRadiusPt * scale;
    outParams->opacity = 1.0f;
    outParams->edgeWidth = edgeWidthPt * scale;
    outParams->iorFactor = 1.2f;
    outParams->luminanceLift = LNPrefsLuminanceLift(&active);
    outParams->rimGlow = 0.3f;
    outParams->lensRiseStart = 0.05f;
    outParams->lensRiseEnd = 0.19f;
    outParams->specularIntensity = 0.5f;
    outParams->specularFocus = 0.55f;
    outParams->lensFrost = 0.5f;
    outParams->lensContour = isDark ? 0.23f : 0.235f;
    outParams->oppositeFalloff = 0.6f;
    outParams->chromaticSpread = chromaticSplitPt;
    outParams->mirrorMode = 0.0f;
    outParams->bodyPole = isDark ? 0.1125f : 0.99f;
    outParams->stretchScale = simd_make_float2(1.0f, 1.0f);
    outParams->shapePadding = simd_make_float2(0.0f, 0.0f);
    outParams->interiorSharpness = 0.0f;
    outParams->magCenterY = 0.0f;

    outParams->tint = simd_make_float4(0.0f, 0.0f, 0.0f, 0.0f);
    outParams->farSpecularColor = simd_make_float4(0.0f, 0.0f, 0.0f, 0.7f);
    outParams->nearSpecularColor = simd_make_float4(1.0f, 1.0f, 1.0f, 0.7f);
    outParams->tintWeights = simd_make_float4(1.0f, 0.0f, 0.5f, 0.0f);
    outParams->mergeParams = simd_make_float4(0.0f, 12.0f * scale, 1.0f, 45.0f * scale);
    outParams->lensLight = simd_make_float4(isDark ? 0.12f : 0.22f, 0.12f, 2.0f, 1.0f);
    outParams->lensFall = simd_make_float4(0.37f, 0.08f, isDark ? 0.12f : 0.10f, 18.7f * scale);
    outParams->bodyParams = simd_make_float4(0.0f, 0.0f, 0.95f, 1.11f);
    outParams->tintParams = simd_make_float4(isDark ? 0.146f : 0.0f,
                                             isDark ? 0.872f : 0.0f,
                                             continuousCapsule ? 1.0f : 0.0f,
                                             0.75f);
    outParams->lensRim = simd_make_float4(1.0f, 0.7071f, 18.0f, 30.0f);
    outParams->lensRim2 = simd_make_float4(0.0f, 0.0f, 2.833f * scale, isDark ? 0.0f : 0.012f);
    outParams->lensRim3 = simd_make_float4(0.0f, 0.0f, 0.0f, 0.0f);
    outParams->lensRim4 = simd_make_float4(-1.0f, 0.0f, 0.0f, 0.0f);
    outParams->lensRim5 = simd_make_float4(0.0f, 0.0f, 0.5f, 0.0f);
    outParams->lensRim6 = simd_make_float4(0.0f, -1.0f, 0.0f, 0.0f);
    outParams->lensRim7 = simd_make_float4(1.0f, 1.0f, 1.0f, 0.0f);
    outParams->lensRim8 = simd_make_float4(0.0f, 0.0f, 0.0f, 0.0f);
    outParams->lensRim9 = simd_make_float4(0.27f, 0.7f, 6.0f, 1.0f);
    outParams->shapeEdge = simd_make_float4(0.0f, 0.0f, 1.0f, 0.0f);

    outParams->chainWarp = simd_make_float4(0.0f, 36.0f * scale, 0.8f * scale, 1.0f);
    outParams->chainItems = simd_make_float4(0.0f, 0.0f, 11.2f * scale, 0.5f);
    outParams->chainSplit = simd_make_float4(chromaticSplitPt * scale,
                                             fmaxf(edgeWidthPt * 0.9f, 3.0f) * scale,
                                             3.0f * scale,
                                             hasBlur ? 2.0f : 1.0f);
    outParams->chainInner = simd_make_float4(innerAmountPt * scale, innerHeightPt * scale, 0.0f, 0.0f);
    outParams->tintModel = isDark
        ? simd_make_float4(0.0f, 0.0f, 0.103f, 0.146f)
        : simd_make_float4(0.221f, 0.141f, 0.0f, 0.0f);

    outParams->glassRim = simd_make_float4(1.0f, 1.30900f, 0.0f, 0.0f);
    outParams->glassShadow = simd_make_float4(0.0f, 0.0f, dropShadowSigmaPt * scale, 8.03f * scale);
    outParams->glassHighlight = simd_make_float4(LNPrefsHighlightGain(&active),
                                                 1.0528f,
                                                 LNPrefsHighlightBias(&active),
                                                 isDark ? 0.0f : 1.0f);
    outParams->glassScale = simd_make_float4(scale, 0.0f, 0.0f, 0.0f);
    outParams->glassBlur = simd_make_float4(0.0f, 0.0f, isDark ? 1.0f : 0.0f,
                                            (hasBlur && !uniformFullBlur) ? 1.0f : 0.0f);
    outParams->glassBlurOpacity = simd_make_float4(opacityCenter,
                                                   opacityEdge,
                                                   opacityEdge,
                                                   (shortSidePt * 0.5f) * scale);
    // Single-stage blur spans [kBlurSoftnessPt, coarseSigmaPt] so interior hits 1.0 (1 texture fetch)
    // while rim edges smoothly blend sharp refraction with the 2-pass blur.
    outParams->glassBlurSigma = simd_make_float4(fullSigmaPt * scale,
                                                 kBlurSoftnessPt * scale,
                                                 kBlurSoftnessPt * scale,
                                                 coarseSigmaPt * scale);
    outParams->glassFace = simd_make_float4(LNPrefsFaceBlackLift(&active),
                                            LNPrefsFaceWhiteGain(&active),
                                            LNPrefsColorSaturation(&active),
                                            1.0f);
    outParams->glassFaceFill = simd_make_float4(fillR, fillG, fillB, fillA);
    outParams->glassOuter = simd_make_float4(outerAmountPt * scale,
                                             outerHeightPt * scale,
                                             outerShare,
                                             fmaxf(edgeWidthPt, 1.0f) * scale);
    outParams->glassTintRed = simd_make_float4(0.3125f, 0.0f, 0.0f, -0.25f);
    outParams->glassTintGreen = simd_make_float4(0.0f, 0.3125f, 0.0f, -0.25f);
    outParams->glassTintBlue = simd_make_float4(0.0f, 0.0f, 0.3125f, -0.25f);
    outParams->bodyCurveInfo = simd_make_float4(0.0f, 0.0f, 1.0f, 0.0f);
    outParams->lens26Items = simd_make_float4(11.2f * scale, 0.0f, 0.0f, 0.0f);
    // Default identity sub-rect UVs (overridden per-frame in RenderToDestinationWithPrefs).
    outParams->flexBigRed = simd_make_float4(0.0f, 0.0f, 1.0f, 1.0f);
    outParams->flexBigGreen = simd_make_float4(0.0f, 0.0f, 1.0f, 1.0f);
    outParams->lens26Red0 = simd_make_float4(0.0f, 0.0f, 1.0f, 1.0f);
    outParams->lens26Green0 = simd_make_float4(0.0f, 0.0f, 1.0f, 1.0f);
    // Live shader lighting controls (unused by Theseus while flexGlow.x == 0).
    outParams->flexBigBlue = simd_make_float4(LNPrefsEdgeDarkGain(&active),
                                              LNPrefsEdgeGlowGain(&active),
                                              LNPrefsEdgeGlowMix(&active),
                                              LNPrefsInnerSoftShadeGain(&active));
}

void LNTheseusBuildClearParams(float widthPx,
                               float heightPx,
                               float radiusPt,
                               float pixelsPerPoint,
                               bool isDark,
                               bool continuousCapsule,
                               bool hasCoarseBlur,
                               LNTheseusGlassParams *outParams) {
    LNTheseusBuildClearParamsWithPrefs(widthPx, heightPx, radiusPt, pixelsPerPoint,
                                       isDark, continuousCapsule, hasCoarseBlur,
                                       nullptr, outParams);
}

BOOL LNTheseusRenderToDestination(id<MTLDevice> device,
                                  id<MTLLibrary> explicitLibrary,
                                  id<MTLCommandBuffer> commandBuffer,
                                  id<MTLTexture> sourceTexture,
                                  id<MTLTexture> destinationTexture,
                                  const LNNotificationGeometryState *geometry,
                                  bool isDark) {
    return LNTheseusRenderToDestinationWithRects(device, explicitLibrary, commandBuffer,
                                                 sourceTexture, destinationTexture,
                                                 nullptr, nullptr, geometry, isDark);
}

BOOL LNTheseusRenderToDestinationWithRects(id<MTLDevice> device,
                                           id<MTLLibrary> explicitLibrary,
                                           id<MTLCommandBuffer> commandBuffer,
                                           id<MTLTexture> sourceTexture,
                                           id<MTLTexture> destinationTexture,
                                           const LNSurfaceRect *sourceRect,
                                           const LNSurfaceRect *destinationRect,
                                           const LNNotificationGeometryState *geometry,
                                           bool isDark) {
    return LNTheseusRenderToDestinationWithPrefs(device, explicitLibrary, commandBuffer,
                                                 sourceTexture, destinationTexture,
                                                 sourceRect, destinationRect,
                                                 geometry, isDark, nullptr);
}

BOOL LNTheseusRenderToDestinationWithPrefs(id<MTLDevice> device,
                                           id<MTLLibrary> explicitLibrary,
                                           id<MTLCommandBuffer> commandBuffer,
                                           id<MTLTexture> sourceTexture,
                                           id<MTLTexture> destinationTexture,
                                           const LNSurfaceRect *sourceRect,
                                           const LNSurfaceRect *destinationRect,
                                           const LNNotificationGeometryState *geometry,
                                           bool isDark,
                                           const LNNotificationPrefs *prefs) {
    if (!device || !commandBuffer || !sourceTexture || !destinationTexture) return NO;
    // Unknown (0) is Metal's unrestricted/default usage, not an empty allowlist.
    if (sourceTexture.usage != MTLTextureUsageUnknown &&
        !(sourceTexture.usage & MTLTextureUsageShaderRead)) return NO;
    if (destinationTexture.usage != MTLTextureUsageUnknown &&
        !(destinationTexture.usage & MTLTextureUsageRenderTarget)) return NO;
    if (sourceTexture.device != device || destinationTexture.device != device ||
        commandBuffer.device != device) return NO;
    if (commandBuffer.status != MTLCommandBufferStatusNotEnqueued &&
        commandBuffer.status != MTLCommandBufferStatusEnqueued) return NO;

    const NSUInteger origSrcW = sourceTexture.width;
    const NSUInteger origSrcH = sourceTexture.height;
    const NSUInteger dstW = destinationTexture.width;
    const NSUInteger dstH = destinationTexture.height;
    LNTheseusSurfaceMapping mapping{};
    if (LNTheseusResolveSurfaceRects(origSrcW, origSrcH, sourceRect, dstW, dstH, destinationRect,
                                     geometry, &mapping) != LNTheseusSurfaceLocal) return NO;
    return LNTheseusRenderMappedWithPrefs(device, explicitLibrary, commandBuffer,
                                          sourceTexture, destinationTexture,
                                          origSrcW, origSrcH, &mapping,
                                          geometry, isDark, prefs);
}

BOOL LNTheseusRenderMappedWithPrefs(id<MTLDevice> device,
                                    id<MTLLibrary> explicitLibrary,
                                    id<MTLCommandBuffer> commandBuffer,
                                    id<MTLTexture> sourceTexture,
                                    id<MTLTexture> destinationTexture,
                                    NSUInteger origSrcW,
                                    NSUInteger origSrcH,
                                    const LNTheseusSurfaceMapping *mappingPtr,
                                    const LNNotificationGeometryState *geometry,
                                    bool isDark,
                                    const LNNotificationPrefs *prefs) {
    if (!device || !commandBuffer || !sourceTexture || !destinationTexture || !mappingPtr ||
        origSrcW == 0 || origSrcH == 0) return NO;
    const LNTheseusSurfaceMapping &mapping = *mappingPtr;

    const float vpW = mapping.widthPx, vpH = mapping.heightPx;
    const float pixelsPerPoint = mapping.pixelsPerPoint;
    const float shortSidePt = fminf(vpW, vpH) / pixelsPerPoint;
    float radiusPt = shortSidePt * 0.35f;
    bool continuousCapsule = false;
    if (geometry && geometry->valid) {
        radiusPt = geometry->cornerRadiusPt;
        continuousCapsule = geometry->continuousCapsule;
        float geomShortPt = fminf(geometry->widthPt, geometry->heightPt);
        if (geomShortPt >= 1.0f && shortSidePt > geomShortPt) {
            float zoomFactor = shortSidePt / geomShortPt;
            radiusPt = fminf(geometry->cornerRadiusPt * zoomFactor, fminf(38.0f, shortSidePt * 0.5f));
        }
    }

    const NSUInteger cropX = (NSUInteger)mapping.cropX;
    const NSUInteger cropY = (NSUInteger)mapping.cropY;
    const NSUInteger cropW = (NSUInteger)mapping.cropW;
    const NSUInteger cropH = (NSUInteger)mapping.cropH;

    // Half-res 32-bit BGRA8Unorm 2-pass blur (1V + 1H). With CABackdropLayer scale=0.5,
    // a full-width notification card blurs at ~280x50 px (~14k px total, 32-bit).
    const NSUInteger blurW = (cropW >= 64) ? ((cropW + 1) / 2) : cropW;
    const NSUInteger blurH = (cropH >= 32) ? ((cropH + 1) / 2) : cropH;
    const float blurScaleX = (float)blurW / (float)cropW;
    const float blurScaleY = (float)blurH / (float)cropH;
    const float blurPixelsPerPoint = pixelsPerPoint * 0.5f * (blurScaleX + blurScaleY);

    LNNotificationPrefs activePrefs = prefs ? *prefs : LNNotificationDefaultPrefs();
    LNNotificationSanitizePrefs(&activePrefs);

    // Always use 32-bit BGRA8Unorm for blur scratch (half the bandwidth of 64-bit BGRA10_XR).
    const MTLPixelFormat destFormat = destinationTexture.pixelFormat;
    const MTLPixelFormat scratchFormat = MTLPixelFormatBGRA8Unorm;
    const uintptr_t cmdKey = (uintptr_t)(__bridge void *)commandBuffer;

    PipelineSet pipes{};
    id<MTLBuffer> quadBuffer = nil;
    id<MTLTexture> clearTex = nil;
    id<MTLBuffer> blurWeights = nil;
    int32_t blurPairCount = 0;
    id<MTLTexture> scratchA = nil;
    id<MTLTexture> blurTex = nil;
    uint64_t ownedPairId = 0;
    RenderUniformSet uniforms{};
    bool needsBlur = false;

    {
        ScopedUnfairLock guard(&gRenderLock);
        ResetDeviceCacheLocked(device);
        id<MTLLibrary> library = EnsureLibraryLocked(device, explicitLibrary);
        if (!library) return NO;
        quadBuffer = EnsureQuadBufferLocked(device);
        clearTex = EnsureClearTextureLocked(device);
        if (!quadBuffer || !clearTex) return NO;
        if (!EnsurePipelinesLocked(device, library, scratchFormat, destFormat, &pipes)) return NO;

        LNRenderUniformKey uKey{vpW, vpH, radiusPt, pixelsPerPoint, blurPixelsPerPoint,
                                isDark, continuousCapsule, activePrefs};
        uniforms = gUniformCache.get(uKey, BuildRenderUniformSet);
        needsBlur = (uniforms.blurRadius > 0);

        if (needsBlur) {
            blurWeights = WeightsBufferLocked(device, uniforms.blurRadius, uniforms.blurSigma, &blurPairCount);
            if (!blurWeights) return NO;
            // Reuse ANY active scratch pair in this commandBuffer large enough for (blurW, blurH):
            // Metal executes render passes sequentially, so all ~20 cards in a frame share 2 small
            // 32-bit BGRA8Unorm textures with zero extra allocations or completion handlers.
            if (gActiveCmdScratch) {
                for (const auto &entry : *gActiveCmdScratch) {
                    if (entry.cmdKey == cmdKey && entry.format == scratchFormat &&
                        entry.width >= blurW && entry.height >= blurH) {
                        scratchA = entry.scratchA;
                        blurTex = entry.blurTex;
                        break;
                    }
                }
            }
            if (!scratchA) {
                // Warm minimum floor (320x128 = 160KB) covers all standard banners/cards/orbs in one slot.
                NSUInteger reqW = blurW < 320u ? 320u : blurW;
                NSUInteger reqH = blurH < 128u ? 128u : blurH;
                scratchA = CheckoutBucketedScratchLocked(device, reqW, reqH, scratchFormat);
                blurTex = scratchA ? CheckoutBucketedScratchLocked(device, reqW, reqH, scratchFormat) : nil;
                if (!scratchA || !blurTex) {
                    CheckinScratchPairLocked(scratchA, blurTex);
                    return NO;
                }
                ownedPairId = ++gCmdScratchSeq;
                if (!gActiveCmdScratch) gActiveCmdScratch = new std::vector<ActiveCmdScratch>();
                if (gActiveCmdScratch->size() < kMaxActiveCmdEntries) {
                    NSUInteger sharedW = scratchA.width < blurTex.width ? scratchA.width : blurTex.width;
                    NSUInteger sharedH = scratchA.height < blurTex.height ? scratchA.height : blurTex.height;
                    gActiveCmdScratch->push_back({cmdKey, ownedPairId, sharedW, sharedH,
                                                  scratchFormat, scratchA, blurTex});
                }
            }
        }
    }

    if (ownedPairId) {
        id<MTLTexture> cbT0 = scratchA;
        id<MTLTexture> cbT1 = blurTex;
        [commandBuffer addCompletedHandler:^(__unused id<MTLCommandBuffer> completed) {
            ReleaseActiveCmdScratch(ownedPairId, cbT0, cbT1);
        }];
    }

    // Exact source sub-rect UVs + half-texel clamp (eliminates separate crop pass completely).
    const float srcU0 = (float)cropX / (float)origSrcW;
    const float srcV0 = (float)cropY / (float)origSrcH;
    const float srcUSpan = (float)cropW / (float)origSrcW;
    const float srcVSpan = (float)cropH / (float)origSrcH;
    const float srcU1 = srcU0 + srcUSpan;
    const float srcV1 = srcV0 + srcVSpan;
    const float srcMinU = ((float)cropX + 0.5f) / (float)origSrcW;
    const float srcMinV = ((float)cropY + 0.5f) / (float)origSrcH;
    const float srcMaxU = ((float)(cropX + cropW) - 0.5f) / (float)origSrcW;
    const float srcMaxV = ((float)(cropY + cropH) - 0.5f) / (float)origSrcH;
    const simd_float4 srcBounds = simd_make_float4(srcMinU, srcMinV,
                                                   fmaxf(srcMaxU, srcMinU),
                                                   fmaxf(srcMaxV, srcMinV));

    simd_float4 blurRect = simd_make_float4(0.0f, 0.0f, 1.0f, 1.0f);
    simd_float4 blurBounds = simd_make_float4(0.0f, 0.0f, 1.0f, 1.0f);

    if (needsBlur) {
        const float scratchW = (float)scratchA.width;
        const float scratchH = (float)scratchA.height;
        const float scratchU1 = (float)blurW / scratchW;
        const float scratchV1 = (float)blurH / scratchH;
        const float scratchMinU = 0.5f / scratchW;
        const float scratchMinV = 0.5f / scratchH;
        const float scratchMaxU = ((float)blurW - 0.5f) / scratchW;
        const float scratchMaxV = ((float)blurH - 0.5f) / scratchH;
        const simd_float4 scratchBounds = simd_make_float4(scratchMinU, scratchMinV,
                                                           fmaxf(scratchMaxU, scratchMinU),
                                                           fmaxf(scratchMaxV, scratchMinV));
        // Pass 1 (Vertical): read cropped sourceTexture -> write scratchA (0..blurW, 0..blurH)
        const simd_float2 vTexel = simd_make_float2(0.0f, srcVSpan / (float)blurH);
        if (!EncodeSubrectBlurPass(commandBuffer, pipes.blurV, sourceTexture, scratchA,
                                   blurW, blurH, srcU0, srcV0, srcU1, srcV1,
                                   srcBounds, vTexel, blurWeights, blurPairCount)) {
            return NO;
        }
        // Pass 2 (Horizontal): read scratchA (0..blurW, 0..blurH) -> write blurTex (0..blurW, 0..blurH)
        const simd_float2 hTexel = simd_make_float2(1.0f / scratchW, 0.0f);
        if (!EncodeSubrectBlurPass(commandBuffer, pipes.blurH, scratchA, blurTex,
                                   blurW, blurH, 0.0f, 0.0f, scratchU1, scratchV1,
                                   scratchBounds, hTexel, blurWeights, blurPairCount)) {
            return NO;
        }
        const float bTexW = (float)blurTex.width;
        const float bTexH = (float)blurTex.height;
        const float bMinU = 0.5f / bTexW;
        const float bMinV = 0.5f / bTexH;
        const float bMaxU = ((float)blurW - 0.5f) / bTexW;
        const float bMaxV = ((float)blurH - 0.5f) / bTexH;
        blurRect = simd_make_float4(0.0f, 0.0f, (float)blurW / bTexW, (float)blurH / bTexH);
        blurBounds = simd_make_float4(bMinU, bMinV, fmaxf(bMaxU, bMinU), fmaxf(bMaxV, bMinV));
    } else {
        blurTex = sourceTexture;
        blurRect = simd_make_float4(srcU0, srcV0, srcUSpan, srcVSpan);
        blurBounds = srcBounds;
    }

    // Pass 3: optimized Theseus glassRenderFragment directly into QuartzCore destination
    LNTheseusGlassParams params = uniforms.glass;
    params.flexBigRed = simd_make_float4(srcU0, srcV0, srcUSpan, srcVSpan);
    params.flexBigGreen = srcBounds;
    params.lens26Red0 = blurRect;
    params.lens26Green0 = blurBounds;
    static const LNTheseusMergeShape kZeroMergeShapes[8] = {};

    MTLRenderPassDescriptor *finalPass = [MTLRenderPassDescriptor renderPassDescriptor];
    finalPass.colorAttachments[0].texture = destinationTexture;
    // NEVER clear destinationTexture to (0, 0, 0, 0).
    finalPass.colorAttachments[0].loadAction = mapping.coversFullDestination ? MTLLoadActionDontCare : MTLLoadActionLoad;
    finalPass.colorAttachments[0].storeAction = MTLStoreActionStore;

    id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:finalPass];
    if (!enc) return NO;

    MTLViewport viewport = { (double)mapping.dstX, (double)mapping.dstY, (double)vpW, (double)vpH, 0.0, 1.0 };
    [enc setViewport:viewport];

    [enc setRenderPipelineState:pipes.composite];
    [enc setVertexBuffer:quadBuffer offset:0 atIndex:0];
    [enc setFragmentTexture:sourceTexture atIndex:0];
    [enc setFragmentTexture:sourceTexture atIndex:1];
    [enc setFragmentTexture:clearTex atIndex:2];
    [enc setFragmentTexture:blurTex atIndex:3];
    [enc setFragmentTexture:clearTex atIndex:4];
    [enc setFragmentBytes:&params length:sizeof(params) atIndex:0];
    [enc setFragmentBytes:kZeroMergeShapes length:sizeof(kZeroMergeShapes) atIndex:1];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return YES;
}

void LNTheseusRendererShutdown(void) {
    ScopedUnfairLock guard(&gRenderLock);
    gDevice = nil;
    gEmbeddedLibrary = nil;
    gEmbeddedAttempted = false;
    gQuadBuffer = nil;
    gClear1x1 = nil;
    gPipelinesByFormat = nil;
    gUniformCache.clear();
    gLastPipelines = {};
    gPipelineLibrary = nil;
    gLastScratchFormat = gLastDestFormat = MTLPixelFormatInvalid;
    if (gTexturePool) gTexturePool->clear();
    if (gWeightsCache) gWeightsCache->clear();
    if (gActiveCmdScratch) gActiveCmdScratch->clear();
    gPoolFrameSeq = 0;
}
