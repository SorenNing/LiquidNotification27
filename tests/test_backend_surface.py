#!/usr/bin/env python3
"""Compile and execute production surface-mapping, IPC geometry, and 17-slider prefs checks."""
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
#include "LNNotificationPrefs.h"
#include "LNNotificationSlots.h"
#include "LNStackGeometry.h"

__SURFACE_MAPPING__

static bool nearf(float a, float b) {
    return fabsf(a - b) < 1e-4f;
}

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

static void check_all_17_prefs(void) {
    LNNotificationPrefs def = LNNotificationDefaultPrefs();
    assert(def.magic == LN_NOTIF_PREFS_MAGIC && def.version == LN_NOTIF_PREFS_VERSION);
    assert(def.blurStrength == 50 && def.blurOpacity == 50);
    assert(def.innerRefraction == 50 && def.innerRefractionHeight == 50 && def.outerRefraction == 50);
    assert(def.edgeWidth == 50 && def.chromaticSpread == 50);
    assert(def.faceLift == 50 && def.colorSaturation == 50 && def.faceFillTint == 50);
    assert(def.edgeGlowStrength == 50 && def.highlightBoost == 50);
    assert(def.edgeDarkStrength == 50 && def.innerSoftShade == 50);
    assert(def.shadowOpacity == 50 && def.shadowRadius == 50 && def.shadowOffsetY == 50);

    // Verify default 50 matches Folder 27 0.1.14 / Notification 27 0.1.0 exactly
    assert(nearf(LNPrefsBlurSigmaPt(&def), 1.31f));
    assert(nearf(LNPrefsBlurOpacityCenter(&def), 1.0f));
    assert(nearf(LNPrefsBlurOpacityEdge(&def), 0.5f));
    assert(nearf(LNPrefsInnerRefractionScale(&def), 1.0f));
    assert(nearf(LNPrefsInnerRefractionHeightScale(&def), 1.0f));
    assert(nearf(LNPrefsOuterRefractionShare(&def), 0.12f));
    assert(nearf(LNPrefsOuterRefractionScale(&def), 1.0f));
    assert(nearf(LNPrefsEdgeWidthPt(&def), 10.0f));
    assert(nearf(LNPrefsChromaticSplitPt(&def), 1.5f));
    assert(nearf(LNPrefsFaceBlackLift(&def), 0.125f));
    assert(nearf(LNPrefsFaceWhiteGain(&def), 1.08f));
    assert(nearf(LNPrefsLuminanceLift(&def), 31.0f / 255.0f));
    assert(nearf(LNPrefsColorSaturation(&def), 1.06f));
    float r = 1, g = 1, b = 1, a = 1;
    LNPrefsFaceFillRGBA(&def, &r, &g, &b, &a);
    assert(nearf(a, 0.0f));
    assert(nearf(LNPrefsEdgeGlowGain(&def), 1.3f));
    assert(nearf(LNPrefsEdgeGlowMix(&def), 0.8f));
    assert(nearf(LNPrefsHighlightGain(&def), 1.2666f));
    assert(nearf(LNPrefsHighlightBias(&def), 0.20f));
    assert(nearf(LNPrefsEdgeDarkGain(&def), 1.3f));
    assert(nearf(LNPrefsInnerSoftShadeGain(&def), 1.0f));
    assert(nearf(LNPrefsShadowOpacity(&def), 0.0156f));
    assert(nearf(LNPrefsShadowRadiusPt(&def), 2.8f));
    assert(nearf(LNPrefsShadowOffsetYPt(&def), 8.03f));

    // Verify 0 endpoints disable effects cleanly and 100 endpoints clamp safely
    LNNotificationPrefs lo = def;
    memset(&lo.blurStrength, 0, 17);
    assert(nearf(LNPrefsBlurSigmaPt(&lo), 0.0f));
    assert(nearf(LNPrefsBlurOpacityCenter(&lo), 0.0f));
    assert(nearf(LNPrefsInnerRefractionScale(&lo), 0.0f));
    assert(nearf(LNPrefsOuterRefractionShare(&lo), 0.0f));
    assert(nearf(LNPrefsChromaticSplitPt(&lo), 0.0f));
    assert(nearf(LNPrefsEdgeGlowGain(&lo), 0.0f));
    assert(nearf(LNPrefsEdgeDarkGain(&lo), 0.0f));
    assert(nearf(LNPrefsInnerSoftShadeGain(&lo), 0.0f));
    assert(nearf(LNPrefsShadowOpacity(&lo), 0.0f));
    LNPrefsFaceFillRGBA(&lo, &r, &g, &b, &a);
    assert(r < 0.2f && nearf(a, 0.55f));

    LNNotificationPrefs hi = def;
    memset(&hi.blurStrength, 250, 17);
    LNNotificationSanitizePrefs(&hi);
    assert(hi.blurStrength == 100 && hi.shadowOffsetY == 100);
    assert(nearf(LNPrefsBlurSigmaPt(&hi), 5.24f));
    assert(nearf(LNPrefsShadowOpacity(&hi), 0.18f));
    assert(nearf(LNPrefsShadowOffsetYPt(&hi), 16.06f));
    LNPrefsFaceFillRGBA(&hi, &r, &g, &b, &a);
    assert(r > 0.9f && nearf(a, 0.55f));
}

int main(void) {
    check_all_17_prefs();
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
    // 7b. 0.1.2 low-power scale=0.5 surfaces (@3x -> 1.5px/pt, @2x -> 1.0px/pt)
    check_case("halfscale_banner_370x68", 555, 102, NULL, 555, 102, NULL,
               370, 68, 24, 3.0f, false, false, LNTheseusSurfaceLocal);
    check_case("halfscale_card_370x96", 555, 144, NULL, 555, 144, NULL,
               370, 96, 24, 3.0f, true, false, LNTheseusSurfaceLocal);
    check_case("halfscale_tall_390x420", 585, 630, NULL, 585, 630, NULL,
               390, 420, 26, 3.0f, true, false, LNTheseusSurfaceLocal);
    check_case("halfscale_orb_50x50", 75, 75, NULL, 75, 75, NULL,
               50, 50, 25, 3.0f, true, true, LNTheseusSurfaceLocal);
    check_case("halfscale_toggle_32x32", 48, 48, NULL, 48, 48, NULL,
               32, 32, 16, 3.0f, false, true, LNTheseusSurfaceLocal);
    check_case("halfscale_2x_toggle_32x32", 32, 32, NULL, 32, 32, NULL,
               32, 32, 16, 2.0f, false, true, LNTheseusSurfaceLocal);
    LNSurfaceRect activeHalfCard = {0, 0, 555, 99};
    check_case("halfscale_pooled_card_576x128", 576, 128, &activeHalfCard, 576, 128, &activeHalfCard,
               370, 66, 24, 3.0f, true, false, LNTheseusSurfaceLocal);
    check_case("halfscale_edge_scroll_555x30", 555, 30, NULL, 555, 30, NULL,
               370, 66, 24, 3.0f, true, false, LNTheseusSurfaceLocal);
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

    // 12. 0.1.3 stack coverage geometry (2-card, 3-card scaled stack, expanded cards)
    LNStackRect front = {14.0, 400.0, 402.0, 80.0};
    LNStackRect rear1 = {26.0, 412.0, 378.0, 80.0}; // 94% width, 12pt peek tail
    LNStackRect rear2 = {46.0, 426.0, 338.0, 80.0}; // 84% width, 26pt peek tail
    LNStackRect nextCard = {14.0, 490.0, 402.0, 80.0}; // normal expanded sibling below
    assert(LNStackCoversRear(front, rear1));
    assert(LNStackCoversRear(front, rear2));
    assert(LNStackCoversRear(rear1, rear2));
    assert(!LNStackCoversRear(front, nextCard));
    assert(!LNStackCoversRear(rear1, front));
    assert(LNStackCoversRear(front, (LNStackRect){14, 400, 402, 80}));
    assert(LNStackCoversRear(front, (LNStackRect){18, 391, 394, 110}));
    assert(!LNStackCoversRear(front, (LNStackRect){14, 466, 402, 80}));

    printf("BACKEND SURFACE, IPC, STACK GEOMETRY & 17-SLIDER PREFS OK\n");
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
