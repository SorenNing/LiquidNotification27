#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <simd/simd.h>
#include <stddef.h>
#include <stdint.h>
#include "LNNotificationIPC.h"
#include "LNNotificationPrefs.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LNTheseusBlurParams {
    simd_float2 texelSize;
    int32_t blurRadius;
    int32_t encodedAverage;
} LNTheseusBlurParams;

typedef struct LNTheseusQuadVertex {
    simd_float2 position;
    simd_float2 texCoord;
} LNTheseusQuadVertex;

typedef struct LNTheseusMergeShape {
    simd_float2 center;
    simd_float2 halfSize;
    float cornerRadius;
    float pad0;
    float pad1;
    float pad2;
} LNTheseusMergeShape;

typedef struct LNTheseusGlassParams {
    simd_float2 viewSize;
    float cornerRadius;
    float opacity;
    float edgeWidth;
    float iorFactor;
    float luminanceLift;
    float rimGlow;
    float lensRiseStart;
    float lensRiseEnd;
    float specularIntensity;
    float specularFocus;
    float lensFrost;
    float lensContour;
    float oppositeFalloff;
    float chromaticSpread;
    float mirrorMode;
    float bodyPole;
    simd_float2 stretchScale;
    simd_float2 shapePadding;
    float interiorSharpness;
    float magCenterY;
    simd_float4 tint;
    simd_float4 farSpecularColor;
    simd_float4 nearSpecularColor;
    simd_float4 tintWeights;
    simd_float4 mergeParams;
    simd_float4 lensLight;
    simd_float4 lensFall;
    simd_float4 bodyParams;
    simd_float4 tintParams;
    simd_float4 lensRim;
    simd_float4 lensRim2;
    simd_float4 lensRim3;
    simd_float4 lensRim4;
    simd_float4 lensRim5;
    simd_float4 lensRim6;
    simd_float4 lensRim7;
    simd_float4 lensRim8;
    simd_float4 lensRim9;
    simd_float4 shapeEdge;
    simd_float4 chainWarp;
    simd_float4 chainItems;
    simd_float4 chainSplit;
    simd_float4 chainInner;
    simd_float4 tintModel;
    simd_float4 glassRim;
    simd_float4 glassShadow;
    simd_float4 glassHighlight;
    simd_float4 glassScale;
    simd_float4 glassBlur;
    simd_float4 glassBlurOpacity;
    simd_float4 glassBlurSigma;
    simd_float4 glassFace;
    simd_float4 glassFaceFill;
    simd_float4 glassOuter;
    simd_float4 glassTintRed;
    simd_float4 glassTintGreen;
    simd_float4 glassTintBlue;
    simd_float4 bodyCurve[4];
    simd_float4 bodyCurveInfo;
    simd_float4 lens26;
    simd_float4 lens26Face;
    simd_float4 lens26BlurDistance;
    simd_float4 lens26BlurOpacity;
    simd_float4 lens26Blur;
    simd_float4 lens26Aberration;
    simd_float4 lens26AberrationAngle;
    simd_float4 lens26Shadow;
    simd_float4 lens26ShadowOffset;
    simd_float4 lens26Key0;
    simd_float4 lens26Key1;
    simd_float4 lens26Line;
    simd_float4 lens26Red0;
    simd_float4 lens26Green0;
    simd_float4 lens26Blue0;
    simd_float4 lens26Red1;
    simd_float4 lens26Green1;
    simd_float4 lens26Blue1;
    simd_float4 lens26Items;
    simd_float4 flexGlow;
    simd_float4 flexGlowCenter;
    simd_float4 flexBigRed;
    simd_float4 flexBigGreen;
    simd_float4 flexBigBlue;
} LNTheseusGlassParams;

#ifdef __cplusplus
static_assert(sizeof(LNTheseusBlurParams) == 16, "GaussianBlurParams must be 16 bytes");
static_assert(sizeof(LNTheseusQuadVertex) == 16, "QuadVertex must be 16 bytes");
static_assert(sizeof(LNTheseusMergeShape) == 32, "MergeShape must be 32 bytes");
static_assert(offsetof(LNTheseusGlassParams, tint) == 96, "GlassParams.tint must be at offset 96");
static_assert(sizeof(LNTheseusGlassParams) == 1152, "GlassParams must be 1152 bytes");
#endif

// LN_SURFACE_MAPPING_BEGIN
#if defined(__clang__)
#if __has_feature(nullability)
#define LN_NULLABLE _Nullable
#else
#define LN_NULLABLE
#endif
#else
#define LN_NULLABLE
#endif
// Resolve QuartzCore's source/destination surfaces safely across steady-state
// folders, blur-margin surfaces (src > dst such as 245x247 -> 194x194 and
// 983x1077 -> 887x970), padded destinations (dst > src such as 194x194 -> 245x247
// and 488x510 -> 510x510), open/close zoom morphs, and partial screen-edge
// scrolls, while strictly rejecting full-screen framebuffers (1293x2856),
// 1px/4px degenerate slivers, and wildly mismatched pooled textures (158x1464).
// Always samples sourceTexture (centered crop when src > dst); never reads destination.
typedef enum LNTheseusSurfaceStatus {
    LNTheseusSurfaceInvalid,
    LNTheseusSurfaceNeedsRegion,
    LNTheseusSurfaceLocal
} LNTheseusSurfaceStatus;

typedef struct LNSurfaceRect {
    uint64_t x, y, w, h;
} LNSurfaceRect;

typedef struct LNTheseusSurfaceMapping {
    float widthPx, heightPx, pixelsPerPoint;
    bool cropSource;
    uint64_t cropX, cropY, cropW, cropH;
    uint64_t dstX, dstY;
    bool coversFullDestination;
} LNTheseusSurfaceMapping;

static inline LNTheseusSurfaceStatus LNTheseusResolveSurfaceRects(
    uint64_t srcTexW, uint64_t srcTexH, const LNSurfaceRect * LN_NULLABLE srcRectIn,
    uint64_t dstTexW, uint64_t dstTexH, const LNSurfaceRect * LN_NULLABLE dstRectIn,
    const LNNotificationGeometryState * LN_NULLABLE geometry, LNTheseusSurfaceMapping * LN_NULLABLE out) {
    if (out) *out = (LNTheseusSurfaceMapping){0, 0, 0, false, 0, 0, 0, 0, 0, 0, false};
    if (!srcTexW || !srcTexH || !dstTexW || !dstTexH ||
        srcTexW > 8192ULL || srcTexH > 8192ULL ||
        dstTexW > 8192ULL || dstTexH > 8192ULL) return LNTheseusSurfaceInvalid;

    LNSurfaceRect srcRect = srcRectIn ? *srcRectIn : (LNSurfaceRect){0, 0, srcTexW, srcTexH};
    LNSurfaceRect dstRect = dstRectIn ? *dstRectIn : (LNSurfaceRect){0, 0, dstTexW, dstTexH};
    if (!srcRect.w || !srcRect.h || !dstRect.w || !dstRect.h ||
        srcRect.x > srcTexW || srcRect.w > srcTexW - srcRect.x ||
        srcRect.y > srcTexH || srcRect.h > srcTexH - srcRect.y ||
        dstRect.x > dstTexW || dstRect.w > dstTexW - dstRect.x ||
        dstRect.y > dstTexH || dstRect.h > dstTexH - dstRect.y) return LNTheseusSurfaceInvalid;

    const uint64_t sW = srcRect.w, sH = srcRect.h;
    const uint64_t dW = dstRect.w, dH = dstRect.h;
    const bool exactMatch = (sW == dW && sH == dH);
    const uint64_t diffW = sW >= dW ? (sW - dW) : (dW - sW);
    const uint64_t diffH = sH >= dH ? (sH - dH) : (dH - sH);
    const uint64_t minW = sW < dW ? sW : dW;
    const uint64_t minH = sH < dH ? sH : dH;
    const uint64_t maxW_pair = sW > dW ? sW : dW;
    const uint64_t maxH_pair = sH > dH ? sH : dH;
    const bool closePair = exactMatch || (
        diffW <= 128ULL && diffH <= 128ULL &&
        maxW_pair * 2ULL <= minW * 3ULL && maxH_pair * 2ULL <= minH * 3ULL);
    if (!closePair) return LNTheseusSurfaceNeedsRegion;

    // Render into the EXACT active destination rect (dstRect) so right/bottom
    // glass rims never get clipped by pooled backing textures and never leave
    // uncovered 1-2px destination border pixels. Crop source strictly inside
    // srcRect (centered when sW > dW or sH > dH) so pooled padding is never sampled.
    const uint64_t cropW = minW;
    const uint64_t cropH = minH;
    const uint64_t cropX = srcRect.x + (sW - cropW) / 2ULL;
    const uint64_t cropY = srcRect.y + (sH - cropH) / 2ULL;
    const bool cropSource = (cropX != 0ULL || cropY != 0ULL || cropW != srcTexW || cropH != srcTexH);
    const bool coversFullDestination =
        (dstRect.x == 0ULL && dstRect.y == 0ULL && dW == dstTexW && dH == dstTexH);

    float w = (float)dW;
    float h = (float)dH;
    float scale = 3.0f;

    if (geometry && geometry->valid) {
        float gw = geometry->widthPt, gh = geometry->heightPt;
        if (!isfinite(gw) || !isfinite(gh) || gw < 1.0f || gh < 1.0f ||
            !isfinite(geometry->cornerRadiusPt) || geometry->cornerRadiusPt < 0.0f)
            return LNTheseusSurfaceInvalid;

        float geomScale = 3.0f;
        if (isfinite(geometry->screenScale) && geometry->screenScale >= 1.0f && geometry->screenScale <= 4.0f) {
            geomScale = geometry->screenScale;
        }

        // Reject degenerate thin slivers (e.g. 1x192, 4x192) of full-sized geometry
        // while still allowing true small-geometry local unit tests (e.g. 1x192@1).
        if ((w < 16.0f && gw > 8.0f) || (h < 16.0f && gh > 8.0f))
            return LNTheseusSurfaceNeedsRegion;
        if (!exactMatch && (sW < 2ULL || sH < 2ULL || dW < 2ULL || dH < 2ULL))
            return LNTheseusSurfaceNeedsRegion;

        // Reject full-screen display framebuffers explicitly (portrait or landscape)
        // so tall notification cards or banners can never taint the full screen.
        const bool srcFullScreen = (srcTexW >= 1150ULL && srcTexH >= 2400ULL) ||
                                   (srcTexW >= 2400ULL && srcTexH >= 1150ULL);
        const bool dstFullScreen = (dstTexW >= 1150ULL && dstTexH >= 2400ULL) ||
                                   (dstTexW >= 2400ULL && dstTexH >= 1150ULL);
        if (srcFullScreen || dstFullScreen)
            return LNTheseusSurfaceNeedsRegion;

        // Hard upper bound on both backing texture and active destination domain:
        // allow wide banners (~390x68pt@3), tall expanded notifications (~390x500pt@3),
        // and circular lock-screen orbs (~50x50pt@3) while rejecting mismatched buffers.
        float maxW = fmaxf(gw * geomScale * 1.35f + 64.0f, 1280.0f);
        float maxH = fmaxf(gh * geomScale * 1.35f + 64.0f, 1280.0f);
        if (w > maxW || h > maxH ||
            (float)srcTexW > maxW || (float)srcTexH > maxH ||
            (float)dstTexW > maxW || (float)dstTexH > maxH)
            return LNTheseusSurfaceNeedsRegion;

        float sx = w / gw;
        float sy = h / gh;
        float minAxisScale = fminf(sx, sy);
        float maxAxisScale = fmaxf(sx, sy);
        if (!isfinite(minAxisScale) || !isfinite(maxAxisScale) || maxAxisScale < 0.15f)
            return LNTheseusSurfaceNeedsRegion;
        // Allow partial screen-edge scroll crops (e.g. 387x510, 510x66 for 170x170@3)
        // when one axis stays near full scale and the cropped axis is >= 32px;
        // still reject uniform tiny downscales (1x1) and tiny thin slivers.
        if (minAxisScale < 0.15f && (w < 32.0f || h < 32.0f))
            return LNTheseusSurfaceNeedsRegion;

        // Track downscale during closing zoom; clamp upscale at native screenScale so
        // 64pt -> 959x1051 opening zoom and edge-scrolled pods keep crisp @3x rims.
        scale = fminf(maxAxisScale, geomScale);
    } else {
        if (!exactMatch && (sW < 2ULL || sH < 2ULL || dW < 2ULL || dH < 2ULL))
            return LNTheseusSurfaceNeedsRegion;
    }

    if (!isfinite(scale) || scale < 0.15f || scale > 4.0f)
        return LNTheseusSurfaceNeedsRegion;
    if (out) {
        *out = (LNTheseusSurfaceMapping){
            w, h, scale, cropSource, cropX, cropY, cropW, cropH,
            dstRect.x, dstRect.y, coversFullDestination
        };
    }
    return LNTheseusSurfaceLocal;
}

static inline LNTheseusSurfaceStatus LNTheseusResolveSurface(
    uint64_t srcW, uint64_t srcH, uint64_t dstW, uint64_t dstH,
    const LNNotificationGeometryState * LN_NULLABLE geometry, LNTheseusSurfaceMapping * LN_NULLABLE out) {
    return LNTheseusResolveSurfaceRects(srcW, srcH, NULL, dstW, dstH, NULL, geometry, out);
}
// LN_SURFACE_MAPPING_END

NS_ASSUME_NONNULL_BEGIN

void LNTheseusBuildClearParamsWithPrefs(float widthPx,
                                        float heightPx,
                                        float radiusPt,
                                        float pixelsPerPoint,
                                        bool isDark,
                                        bool continuousCapsule,
                                        bool hasCoarseBlur,
                                        const LNNotificationPrefs * _Nullable prefs,
                                        LNTheseusGlassParams *outParams);

void LNTheseusBuildClearParams(float widthPx,
                               float heightPx,
                               float radiusPt,
                               float pixelsPerPoint,
                               bool isDark,
                               bool continuousCapsule,
                               bool hasCoarseBlur,
                               LNTheseusGlassParams *outParams);

void LNTheseusComputeBlurSpecWithPrefs(float pixelsPerPoint,
                                       const LNNotificationPrefs * _Nullable prefs,
                                       int32_t * _Nullable outDetailRadius,
                                       float * _Nullable outDetailSigmaPx,
                                       int32_t * _Nullable outCoarseRadius,
                                       float * _Nullable outCoarseSigmaPx);

void LNTheseusComputeBlurSpec(float pixelsPerPoint,
                              int32_t * _Nullable outDetailRadius,
                              float * _Nullable outDetailSigmaPx,
                              int32_t * _Nullable outCoarseRadius,
                              float * _Nullable outCoarseSigmaPx);

void LNTheseusComputeGaussianWeights(int32_t radius, float sigma, float *outWeights);
int32_t LNTheseusComputeLinearBlurTaps(int32_t radius, float sigma, simd_float2 *outTaps);

BOOL LNTheseusRenderToDestinationWithPrefs(id<MTLDevice> device,
                                           id<MTLLibrary> _Nullable explicitLibrary,
                                           id<MTLCommandBuffer> commandBuffer,
                                           id<MTLTexture> sourceTexture,
                                           id<MTLTexture> destinationTexture,
                                           const LNSurfaceRect * _Nullable sourceRect,
                                           const LNSurfaceRect * _Nullable destinationRect,
                                           const LNNotificationGeometryState * _Nullable geometry,
                                           bool isDark,
                                           const LNNotificationPrefs * _Nullable prefs);

BOOL LNTheseusRenderMappedWithPrefs(id<MTLDevice> device,
                                    id<MTLLibrary> _Nullable explicitLibrary,
                                    id<MTLCommandBuffer> commandBuffer,
                                    id<MTLTexture> sourceTexture,
                                    id<MTLTexture> destinationTexture,
                                    NSUInteger origSrcW,
                                    NSUInteger origSrcH,
                                    const LNTheseusSurfaceMapping *mapping,
                                    const LNNotificationGeometryState * _Nullable geometry,
                                    bool isDark,
                                    const LNNotificationPrefs * _Nullable prefs);

BOOL LNTheseusRenderToDestinationWithRects(id<MTLDevice> device,
                                           id<MTLLibrary> _Nullable explicitLibrary,
                                           id<MTLCommandBuffer> commandBuffer,
                                           id<MTLTexture> sourceTexture,
                                           id<MTLTexture> destinationTexture,
                                           const LNSurfaceRect * _Nullable sourceRect,
                                           const LNSurfaceRect * _Nullable destinationRect,
                                           const LNNotificationGeometryState * _Nullable geometry,
                                           bool isDark);

BOOL LNTheseusRenderToDestination(id<MTLDevice> device,
                                  id<MTLLibrary> _Nullable explicitLibrary,
                                  id<MTLCommandBuffer> commandBuffer,
                                  id<MTLTexture> sourceTexture,
                                  id<MTLTexture> destinationTexture,
                                  const LNNotificationGeometryState * _Nullable geometry,
                                  bool isDark);

void LNTheseusRendererShutdown(void);

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif
