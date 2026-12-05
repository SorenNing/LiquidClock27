#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t (*LQCInternAtomFn)(const char *);
typedef void (*LQCAddFilterFn)(uint32_t atom, const void *descriptor);
typedef void (*LQCStopEncodersFn)(void *metalContext);

struct LQCResolvedSymbols {
    LQCInternAtomFn internAtom;
    LQCAddFilterFn addFilter;
    LQCStopEncodersFn stopEncoders;
    const void *gaussianDescriptor;
    const uintptr_t *gaussianVtable;
    const uintptr_t *filterTableSlot;
    int renderSlot;
    int edgeInfoSlot;
    ptrdiff_t commandBufferOffset;
};

bool LQCResolverInit(void);
const char *LQCResolverLastError(void);
uintptr_t LQCResolveCAInternAtomWithCString(void);
uintptr_t LQCResolveAddFilter(void);
uintptr_t LQCResolveGaussianCtxSlot(void);
uintptr_t LQCResolveFilterTableSlot(void);
uintptr_t LQCResolveStopEncoders(void);
ptrdiff_t LQCResolveMetalCmdBufOffset(void);
int LQCResolveRenderVtableSlot(const uintptr_t *vtable, unsigned count);
int LQCResolveEdgeInfoVtableSlot(const uintptr_t *vtable, unsigned count);
bool LQCResolveSymbols(struct LQCResolvedSymbols *out, unsigned osMajor);
bool LQCAddressInQuartzCore(uintptr_t address, size_t bytes);

uintptr_t LQCStripCode(uintptr_t pointer);
uintptr_t LQCStripData(uintptr_t pointer);
void *LQCMakeCallable(uintptr_t pointer);

#ifdef __cplusplus
}
#endif
