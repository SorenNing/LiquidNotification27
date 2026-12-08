#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "LNNotificationPrefs.h"

// Call only while the renderer resource lock is held. Stores immutable uniforms,
// NEVER captured pixels, textures, geometry samples or presentation timestamps.
template <typename Key, typename Value, size_t Capacity>
class LNExactCache {
    struct Entry { Key key{}; Value value{}; uint64_t used = 0; bool valid = false; };
    Entry entries_[Capacity]{};
    uint64_t sequence_ = 0;
public:
    void clear() {
        for (auto &e : entries_) e.valid = false;
        sequence_ = 0;
    }
    template <typename Builder>
    const Value &get(const Key &key, Builder build) {
        Entry *victim = &entries_[0];
        for (auto &e : entries_) {
            if (e.valid && e.key == key) {
                e.used = ++sequence_;
                return e.value;
            }
            if (!e.valid || (victim->valid && e.used < victim->used)) victim = &e;
        }
        victim->value = build(key);
        victim->key = key;
        victim->valid = true;
        victim->used = ++sequence_;
        return victim->value;
    }
};

static inline uint32_t LNFloatBits(float value) {
    uint32_t bits;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

struct LNRenderUniformKey {
    float width, height, radius, scale, blurScale;
    bool isDark, continuousCapsule;
    LNNotificationPrefs prefs;
    bool operator==(const LNRenderUniformKey &o) const {
        return LNFloatBits(width) == LNFloatBits(o.width) &&
               LNFloatBits(height) == LNFloatBits(o.height) &&
               LNFloatBits(radius) == LNFloatBits(o.radius) &&
               LNFloatBits(scale) == LNFloatBits(o.scale) &&
               LNFloatBits(blurScale) == LNFloatBits(o.blurScale) &&
               isDark == o.isDark &&
               continuousCapsule == o.continuousCapsule &&
               memcmp(&prefs.blurStrength, &o.prefs.blurStrength, 14) == 0;
    }
};
