#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LNBackboardRoute {
    uint32_t slot;
    bool isDark;
} LNBackboardRoute;

typedef struct LNBackboardRenderLayout {
    ptrdiff_t filterAtomOffset;
    ptrdiff_t sourceTextureOffset;
    ptrdiff_t destinationTextureOffset;
    ptrdiff_t contextDestinationOffset;
    ptrdiff_t commandBufferOffset;
} LNBackboardRenderLayout;

typedef void (*LNGaussianRender13Fn)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, uintptr_t flags,
    uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);

typedef void (*LNGaussianRender14Fn)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, double opaqueD2,
    uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);

typedef void (*LNBackboardStopEncodersFn)(void *context);
typedef bool (*LNBackboardLookupRouteFn)(uint32_t atom, LNBackboardRoute *outRoute);

typedef struct LNBackboardRenderBindings {
    LNBackboardRenderLayout layout;
    LNGaussianRender13Fn previousRender13;
    LNGaussianRender14Fn previousRender14;
    LNBackboardStopEncodersFn stopEncoders;
    LNBackboardLookupRouteFn lookupRoute;
} LNBackboardRenderBindings;

LNBackboardRenderLayout LNBackboardLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset);
bool LNBackboardRenderConfigure(const LNBackboardRenderBindings *bindings);
void LNBackboardRender13(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, uintptr_t flags,
                         uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);
void LNBackboardRender14(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, double opaqueD2,
                         uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);
void LNBackboardRenderShutdown(void);

#ifdef __cplusplus
}
#endif
