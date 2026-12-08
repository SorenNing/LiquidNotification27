#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#define LN_NOTIF_PREFS_SNAPSHOT_PATH "/var/mobile/Library/Accessibility/ln-prefs.bin"
#define LN_NOTIF_PREFS_MAGIC         0x4C4E5052u /* 'LNPR' */
#define LN_NOTIF_PREFS_VERSION       1u

// All 17 sliders share range [0, 100] with centered default 50.
typedef struct LNNotificationPrefs {
    uint32_t magic;
    uint32_t version;
    uint32_t generation;
    uint8_t blurStrength;           // 1. 模糊强度
    uint8_t blurOpacity;            // 2. 模糊混合度
    uint8_t innerRefraction;        // 3. 内向折射强度
    uint8_t innerRefractionHeight;  // 4. 内向折射弯曲弧度
    uint8_t outerRefraction;        // 5. 外向折射强度
    uint8_t edgeWidth;              // 6. 边缘折射过渡宽度
    uint8_t chromaticSpread;        // 7. 彩虹色散强度
    uint8_t faceLift;               // 8. 玻璃面提亮
    uint8_t colorSaturation;        // 9. 色彩鲜明度
    uint8_t faceFillTint;           // 10. 玻璃雾面底色（左暗·中透·右白）
    uint8_t edgeGlowStrength;       // 11. 边缘白光强度
    uint8_t highlightBoost;         // 12. 高光亮度增益
    uint8_t edgeDarkStrength;       // 13. 左右与圆角暗边
    uint8_t innerSoftShade;         // 14. 内部柔和暗晕
    uint8_t shadowOpacity;          // 15. 外部投影深浅
    uint8_t shadowRadius;           // 16. 外部投影扩散半径
    uint8_t shadowOffsetY;          // 17. 外部投影向下偏移
    uint8_t reserved[3];
} LNNotificationPrefs;

static inline uint8_t LNClampSliderValue(int value) {
    if (value < 0) return 0;
    if (value > 100) return 100;
    return (uint8_t)value;
}

static inline LNNotificationPrefs LNNotificationDefaultPrefs(void) {
    LNNotificationPrefs p;
    memset(&p, 0, sizeof(p));
    p.magic = LN_NOTIF_PREFS_MAGIC;
    p.version = LN_NOTIF_PREFS_VERSION;
    p.generation = 0;
    p.blurStrength = 50;
    p.blurOpacity = 50;
    p.innerRefraction = 50;
    p.innerRefractionHeight = 50;
    p.outerRefraction = 50;
    p.edgeWidth = 50;
    p.chromaticSpread = 50;
    p.faceLift = 50;
    p.colorSaturation = 50;
    p.faceFillTint = 50;
    p.edgeGlowStrength = 50;
    p.highlightBoost = 50;
    p.edgeDarkStrength = 50;
    p.innerSoftShade = 50;
    p.shadowOpacity = 50;
    p.shadowRadius = 50;
    p.shadowOffsetY = 50;
    return p;
}

static inline void LNNotificationSanitizePrefs(LNNotificationPrefs *p) {
    if (!p) return;
    p->magic = LN_NOTIF_PREFS_MAGIC;
    p->version = LN_NOTIF_PREFS_VERSION;
    if (p->blurStrength > 100) p->blurStrength = 100;
    if (p->blurOpacity > 100) p->blurOpacity = 100;
    if (p->innerRefraction > 100) p->innerRefraction = 100;
    if (p->innerRefractionHeight > 100) p->innerRefractionHeight = 100;
    if (p->outerRefraction > 100) p->outerRefraction = 100;
    if (p->edgeWidth > 100) p->edgeWidth = 100;
    if (p->chromaticSpread > 100) p->chromaticSpread = 100;
    if (p->faceLift > 100) p->faceLift = 100;
    if (p->colorSaturation > 100) p->colorSaturation = 100;
    if (p->faceFillTint > 100) p->faceFillTint = 100;
    if (p->edgeGlowStrength > 100) p->edgeGlowStrength = 100;
    if (p->highlightBoost > 100) p->highlightBoost = 100;
    if (p->edgeDarkStrength > 100) p->edgeDarkStrength = 100;
    if (p->innerSoftShade > 100) p->innerSoftShade = 100;
    if (p->shadowOpacity > 100) p->shadowOpacity = 100;
    if (p->shadowRadius > 100) p->shadowRadius = 100;
    if (p->shadowOffsetY > 100) p->shadowOffsetY = 100;
}

static inline LNNotificationPrefs LNNotificationLoadPrefs(void) {
    LNNotificationPrefs p = LNNotificationDefaultPrefs();
    int fd = open(LN_NOTIF_PREFS_SNAPSHOT_PATH, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return p;
    LNNotificationPrefs disk;
    ssize_t n = read(fd, &disk, sizeof(disk));
    close(fd);
    if (n == (ssize_t)sizeof(disk) &&
        disk.magic == LN_NOTIF_PREFS_MAGIC &&
        disk.version == LN_NOTIF_PREFS_VERSION) {
        LNNotificationSanitizePrefs(&disk);
        return disk;
    }
    return p;
}

static inline bool LNNotificationSavePrefs(const LNNotificationPrefs *inPrefs) {
    if (!inPrefs) return false;
    LNNotificationPrefs clean = *inPrefs;
    LNNotificationSanitizePrefs(&clean);
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.%d.tmp", LN_NOTIF_PREFS_SNAPSHOT_PATH, (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return false;
    bool ok = write(fd, &clean, sizeof(clean)) == (ssize_t)sizeof(clean);
    if (ok) fchmod(fd, 0644);
    if (ok) fsync(fd);
    close(fd);
    if (ok && rename(tmp, LN_NOTIF_PREFS_SNAPSHOT_PATH) == 0) {
        chmod(LN_NOTIF_PREFS_SNAPSHOT_PATH, 0644);
        return true;
    }
    unlink(tmp);
    return false;
}

// Piecewise-linear helper: 0 -> lo, 50 -> mid (default), 100 -> hi.
static inline float LNMapSlider3(uint8_t v, float lo, float mid, float hi) {
    if (v <= 50) {
        float t = (float)v / 50.0f;
        return lo + (mid - lo) * t;
    }
    float t = (float)(v - 50) / 50.0f;
    return mid + (hi - mid) * t;
}

static inline float LNPrefsBlurSigmaPt(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->blurStrength, 0.0f, 1.31f, 5.24f);
}
static inline float LNPrefsBlurOpacityCenter(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->blurOpacity, 0.0f, 1.0f, 1.0f);
}
static inline float LNPrefsBlurOpacityEdge(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->blurOpacity, 0.0f, 0.5f, 1.0f);
}
static inline float LNPrefsInnerRefractionScale(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->innerRefraction, 0.0f, 1.0f, 2.0f);
}
static inline float LNPrefsInnerRefractionHeightScale(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->innerRefractionHeight, 0.30f, 1.0f, 2.50f);
}
static inline float LNPrefsOuterRefractionShare(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->outerRefraction, 0.0f, 0.12f, 0.55f);
}
static inline float LNPrefsOuterRefractionScale(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->outerRefraction, 0.0f, 1.0f, 2.0f);
}
static inline float LNPrefsEdgeWidthPt(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->edgeWidth, 2.0f, 10.0f, 26.0f);
}
static inline float LNPrefsChromaticSplitPt(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->chromaticSpread, 0.0f, 1.5f, 8.0f);
}
static inline float LNPrefsFaceBlackLift(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->faceLift, 0.0f, 0.125f, 0.30f);
}
static inline float LNPrefsFaceWhiteGain(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->faceLift, 0.95f, 1.08f, 1.25f);
}
static inline float LNPrefsLuminanceLift(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->faceLift, 0.0f, 31.0f / 255.0f, 62.0f / 255.0f);
}
static inline float LNPrefsColorSaturation(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->colorSaturation, 0.0f, 1.06f, 2.0f);
}
static inline void LNPrefsFaceFillRGBA(const LNNotificationPrefs *p,
                                       float *r, float *g, float *b, float *a) {
    if (p->faceFillTint == 50) {
        *r = *g = *b = *a = 0.0f;
    } else if (p->faceFillTint < 50) {
        float t = (float)(50 - p->faceFillTint) / 50.0f;
        *r = 0.08f; *g = 0.08f; *b = 0.10f; *a = 0.55f * t;
    } else {
        float t = (float)(p->faceFillTint - 50) / 50.0f;
        *r = 0.96f; *g = 0.96f; *b = 0.98f; *a = 0.55f * t;
    }
}
static inline float LNPrefsEdgeGlowGain(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->edgeGlowStrength, 0.0f, 1.3f, 2.6f);
}
static inline float LNPrefsEdgeGlowMix(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->edgeGlowStrength, 0.0f, 0.8f, 1.0f);
}
static inline float LNPrefsHighlightGain(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->highlightBoost, 0.50f, 1.2666f, 2.20f);
}
static inline float LNPrefsHighlightBias(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->highlightBoost, 0.0f, 0.20f, 0.50f);
}
static inline float LNPrefsEdgeDarkGain(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->edgeDarkStrength, 0.0f, 1.3f, 2.6f);
}
static inline float LNPrefsInnerSoftShadeGain(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->innerSoftShade, 0.0f, 1.0f, 3.0f);
}
static inline float LNPrefsShadowOpacity(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->shadowOpacity, 0.0f, 0.0156f, 0.18f);
}
static inline float LNPrefsShadowRadiusPt(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->shadowRadius, 0.0f, 2.8f, 14.0f);
}
static inline float LNPrefsShadowOffsetYPt(const LNNotificationPrefs *p) {
    return LNMapSlider3(p->shadowOffsetY, 0.0f, 8.03f, 16.06f);
}
