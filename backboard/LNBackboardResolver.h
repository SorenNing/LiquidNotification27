#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t (*LNInternAtomFn)(const char *name);
typedef void (*LNAddFilterFn)(uint32_t atom, const void *descriptor);
typedef void (*LNStopEncodersFn)(void *context);

typedef struct LNBackboardResolvedSymbols {
    LNInternAtomFn internAtom;
    LNAddFilterFn addFilter;
    LNStopEncodersFn stopEncoders;
    const void *gaussianDescriptor;
    const uintptr_t *gaussianVtable;
    const uintptr_t *filterTableSlot;
    int renderSlot;
    int edgeInfoSlot;
    ptrdiff_t commandBufferOffset;
} LNBackboardResolvedSymbols;

uintptr_t LNBackboardStripCode(uintptr_t p);
uintptr_t LNBackboardStripData(uintptr_t p);
void *LNBackboardMakeCallable(uintptr_t p);
bool LNBackboardResolveSymbols(LNBackboardResolvedSymbols *out, unsigned osMajor);
const char *LNBackboardResolverLastError(void);

#ifdef __cplusplus
}
#endif
