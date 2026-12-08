#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <math.h>

#define LN_NOTIF_PREFS_DOMAIN               "com.ning.liquidnotification"
#define LN_NOTIF_PREFS_CHANGED_NOTIFY       "com.ning.liquidnotification/changed"
#define LN_NOTIF_BACKBOARD_READY_STATE      "com.ning.liquidnotification.backboard.ready"
#define LN_NOTIF_BACKBOARD_READY_NOTIFY     "com.ning.liquidnotification/BackboardReady"
#define LN_NOTIF_BACKBOARD_SAFEMODE_NOTIFY  "com.ning.liquidnotification/BackboarddSafeMode"
#define LN_NOTIF_RENDER_DIAGNOSTIC_PATH     "/var/mobile/Library/Accessibility/ln-render-state.json"

// Bounded active slots, reclaimed after the layer-removal transaction completes.
#define LN_NOTIF_MAX_SLOTS 512U
#define LN_NOTIF_STATE_SLOT_PREFIX "com.ning.liquidnotification.geometry.v1."

#define LN_NOTIF_GUARD_PATH                 "/var/mobile/Library/Accessibility/ln-backboardd-guard.bin"
#define LN_NOTIF_IDENTITY_PROBE_PATH        "/var/mobile/Library/Accessibility/ln-gaussian-identity-state.bin"

#define LN_NOTIF_FILTER_PREFIX              "com.ning.liquidnotification.theseus."
// Filter names: prefix + decimal slot + light/dark + v0/v1. Atom resolves the exact slot.
#define LN_NOTIF_READY_OFF                  0ULL
#define LN_NOTIF_READY_IDENTITY_HOOKED      1ULL
#define LN_NOTIF_READY_PROBE_FALLBACK       3ULL

#define LN_NOTIF_STATE_MAGIC                0xE7U

typedef struct LNNotificationGeometryState {
    float widthPt;
    float heightPt;
    float cornerRadiusPt;
    float screenScale;
    bool isDark;
    bool continuousCapsule;
    bool valid;
} LNNotificationGeometryState;

static inline uint16_t LNNotificationClampFixed16(float value, float minVal, float maxVal) {
    if (!isfinite(value)) value = minVal;
    if (value < minVal) value = minVal;
    if (value > maxVal) value = maxVal;
    long scaled = lroundf(value * 16.0f);
    if (scaled < 0) scaled = 0;
    if (scaled > 65535) scaled = 65535;
    return (uint16_t)scaled;
}

static inline uint64_t LNNotificationPackGeometryState(float widthPt, float heightPt, float cornerRadiusPt,
                                                       float screenScale, bool isDark, bool continuousCapsule) {
    if (!isfinite(widthPt) || !isfinite(heightPt) || widthPt < 1.0f || heightPt < 1.0f) return 0ULL;
    float halfShort = fminf(widthPt, heightPt) * 0.5f;
    if (!isfinite(cornerRadiusPt) || cornerRadiusPt < 0.0f) cornerRadiusPt = 0.0f;
    if (cornerRadiusPt > halfShort) cornerRadiusPt = halfShort;
    if (!isfinite(screenScale) || screenScale < 1.0f) screenScale = 2.0f;
    if (screenScale > 4.0f) screenScale = 4.0f;

    uint64_t wBits = (uint64_t)LNNotificationClampFixed16(widthPt, 1.0f, 4095.0f);
    uint64_t hBits = (uint64_t)LNNotificationClampFixed16(heightPt, 1.0f, 4095.0f);
    uint64_t rBits = (uint64_t)LNNotificationClampFixed16(cornerRadiusPt, 0.0f, 2047.5f);
    uint64_t darkBit = isDark ? 1ULL : 0ULL;
    uint64_t capBit = continuousCapsule ? 1ULL : 0ULL;
    long sScaled = lroundf(screenScale * 4.0f);
    if (sScaled < 4) sScaled = 4;
    if (sScaled > 16) sScaled = 16;
    uint64_t sBits = (uint64_t)(sScaled & 0x3F);

    return (wBits)
         | (hBits << 16)
         | (rBits << 32)
         | (darkBit << 48)
         | (capBit << 49)
         | (sBits << 50)
         | ((uint64_t)LN_NOTIF_STATE_MAGIC << 56);
}

static inline LNNotificationGeometryState LNNotificationUnpackGeometryState(uint64_t packed) {
    LNNotificationGeometryState out = {0.0f, 0.0f, 0.0f, 2.0f, false, false, false};
    if (((packed >> 56) & 0xFFU) != LN_NOTIF_STATE_MAGIC) return out;
    float w = (float)(packed & 0xFFFFU) / 16.0f;
    float h = (float)((packed >> 16) & 0xFFFFU) / 16.0f;
    float r = (float)((packed >> 32) & 0xFFFFU) / 16.0f;
    float s = (float)((packed >> 50) & 0x3FU) / 4.0f;
    if (w < 1.0f || h < 1.0f || s < 1.0f || s > 4.0f) return out;
    float halfShort = fminf(w, h) * 0.5f;
    if (r > halfShort) r = halfShort;
    out.widthPt = w;
    out.heightPt = h;
    out.cornerRadiusPt = r;
    out.screenScale = s;
    out.isDark = ((packed >> 48) & 1ULL) != 0ULL;
    out.continuousCapsule = ((packed >> 49) & 1ULL) != 0ULL;
    out.valid = true;
    return out;
}
