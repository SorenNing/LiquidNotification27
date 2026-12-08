#!/usr/bin/env python3
"""Compile and execute production surface-mapping and IPC geometry checks for Notification 27."""
from pathlib import Path
import subprocess, tempfile

P = Path(__file__).resolve().parents[1]

HARNESS = r'''
#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include "LNNotificationIPC.h"
#include "LNNotificationSlots.h"

__SURFACE_MAPPING__

static void check_case(const char *label,
                       uint64_t srcW, uint64_t srcH, const LNSurfaceRect *sr,
                       uint64_t dstW, uint64_t dstH, const LNSurfaceRect *dr,
                       float gw, float gh, float gr, float gs, bool dark, bool cap,
                       LNTheseusSurfaceStatus expected) {
    uint64_t packed = LNNotificationPackGeometryState(gw, gh, gr, gs, dark, cap);
    LNNotificationGeometryState geom = LNNotificationUnpackGeometryState(packed);
    assert(geom.valid);
    LNTheseusSurfaceMapping out;
    LNTheseusSurfaceStatus st = LNTheseusResolveSurfaceRects(srcW, srcH, sr, dstW, dstH, dr, &geom, &out);
    if (st != expected) {
        fprintf(stderr, "FAIL %s: expected=%d got=%d\n", label, (int)expected, (int)st);
        assert(st == expected);
    }
    if (expected == LNTheseusSurfaceLocal) {
        assert(out.pixelsPerPoint >= 0.15f && out.pixelsPerPoint <= 4.0f);
    }
}

int main(void) {
    // 1. Wide top notification banner (370x68 @3x = 1110x204)
    check_case("banner_370x68", 1110, 204, NULL, 1110, 204, NULL,
               370, 68, 24, 3.0f, false, false, LNTheseusSurfaceLocal);
    {
        uint64_t p = LNNotificationPackGeometryState(370, 68, 24, 3.0f, false, false);
        LNNotificationGeometryState g = LNNotificationUnpackGeometryState(p);
        LNTheseusSurfaceMapping m;
        assert(LNTheseusResolveSurface(1110, 204, 1110, 204, &g, &m) == LNTheseusSurfaceLocal);
    }
    // 2. Standard notification card (370x96 @3x = 1110x288)
    check_case("card_370x96", 1110, 288, NULL, 1110, 288, NULL,
               370, 96, 24, 3.0f, true, false, LNTheseusSurfaceLocal);
    // 3. Tall expanded notification / media Live Activity (390x420 @3x = 1170x1260)
    check_case("tall_390x420", 1170, 1260, NULL, 1170, 1260, NULL,
               390, 420, 26, 3.0f, true, false, LNTheseusSurfaceLocal);
    // 4. Focus summary platter (370x63 @3x = 1110x189)
    check_case("summary_370x63", 1110, 189, NULL, 1110, 189, NULL,
               370, 63, 20, 3.0f, false, false, LNTheseusSurfaceLocal);
    // 5. Lock-screen flashlight / camera orb (50x50 @3x = 150x150)
    check_case("orb_50x50", 150, 150, NULL, 150, 150, NULL,
               50, 50, 25, 3.0f, true, true, LNTheseusSurfaceLocal);
    // 6. Pooled backing texture (256x256 with active 150x150 sub-rect)
    LNSurfaceRect activeOrb = {0, 0, 150, 150};
    check_case("pooled_orb_256", 256, 256, &activeOrb, 256, 256, &activeOrb,
               50, 50, 25, 3.0f, true, true, LNTheseusSurfaceLocal);
    // 7. Swipe action button (74x74 @3x = 222x222)
    check_case("swipe_74x74", 222, 222, NULL, 222, 222, NULL,
               74, 74, 18, 3.0f, false, false, LNTheseusSurfaceLocal);
    // 8. Full-screen portrait framebuffer MUST BE REJECTED even for tall cards
    check_case("reject_fullscreen_portrait", 1293, 2856, NULL, 1293, 2856, NULL,
               390, 420, 24, 3.0f, false, false, LNTheseusSurfaceNeedsRegion);
    // 9. Full-screen landscape framebuffer MUST BE REJECTED
    check_case("reject_fullscreen_landscape", 2856, 1293, NULL, 2856, 1293, NULL,
               390, 96, 24, 3.0f, true, false, LNTheseusSurfaceNeedsRegion);
    // 10. Degenerate thin sliver (4x288) MUST BE REJECTED
    check_case("reject_sliver", 4, 288, NULL, 4, 288, NULL,
               370, 96, 24, 3.0f, false, false, LNTheseusSurfaceNeedsRegion);

    // 11. 512-slot allocator full cycle + exhaustion + recycle
    bool used[LN_NOTIF_MAX_SLOTS] = {0};
    for (uint32_t i = 0; i < LN_NOTIF_MAX_SLOTS; ++i) {
        int s = LNNotificationAcquireSlot(used, LN_NOTIF_MAX_SLOTS);
        assert(s == (int)i);
    }
    assert(LNNotificationAcquireSlot(used, LN_NOTIF_MAX_SLOTS) == -1);
    LNNotificationReleaseSlot(used, LN_NOTIF_MAX_SLOTS, 42);
    assert(LNNotificationAcquireSlot(used, LN_NOTIF_MAX_SLOTS) == 42);

    printf("BACKEND SURFACE & IPC OK: 10 notification surface cases + 512-slot lifecycle passed\n");
    return 0;
}
'''


def main():
    hdr = (P / 'backboard/LNTheseusClearRenderer.h').read_text()
    start = hdr.index('// LN_SURFACE_MAPPING_BEGIN')
    end = hdr.index('// LN_SURFACE_MAPPING_END')
    snippet = hdr[start:end]
    with tempfile.TemporaryDirectory(prefix='ln-surface-') as tmp:
        src = Path(tmp) / 'surface_test.c'
        exe = Path(tmp) / 'surface_test'
        src.write_text(HARNESS.replace('__SURFACE_MAPPING__', snippet))
        subprocess.run([
            'cc', '-std=c11', '-O2', '-Wall', '-Wextra', '-Werror',
            '-I', str(P / 'src'), str(src), '-lm', '-o', str(exe),
        ], check=True)
        subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
