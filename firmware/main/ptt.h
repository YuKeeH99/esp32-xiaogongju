// Portable, deterministic input handling. No GPIO writes, microphone or USB in this file.
#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { TOUCH_SETTLE_MS = 1200, TOUCH_IDLE_MS = 200, BOOT_DEBOUNCE_MS = 24, TOUCH_DEBOUNCE_MS = 36 };
enum { PTT_NONE, PTT_BOOT, PTT_TOUCH };
enum { TOUCH_CAPABLE = 0x80, TOUCH_BLOCKED = 0x08, TOUCH_ARMED = 0x04, TOUCH_DOWN = 0x02, TOUCH_HIGH = 0x01 };

typedef struct {
    int64_t changed_ms;
    bool raw;
    bool down;
} ptt_key_t;

typedef struct {
    ptt_key_t boot;
    ptt_key_t touch;
    int64_t ready_at;
    bool armed;
    bool blocked;
} ptt_inputs_t;

typedef struct {
    uint8_t pressed;
    uint8_t released;
} ptt_edges_t;

static inline ptt_inputs_t ptt_init(int64_t now) {
    return (ptt_inputs_t){.ready_at = now + TOUCH_SETTLE_MS};
}

static inline bool ptt_change(ptt_key_t *key, bool value, int64_t now, int debounce_ms) {
    if (value != key->raw) {
        key->raw = value;
        key->changed_ms = now;
    }
    if (key->down == value || now - key->changed_ms < debounce_ms) return false;
    key->down = value;
    return true;
}

static inline ptt_edges_t ptt_scan(ptt_inputs_t *s, int64_t now, bool boot_down, bool touch_high) {
    ptt_edges_t events = {0};
    if (ptt_change(&s->boot, boot_down, now, BOOT_DEBOUNCE_MS)) {
        if (s->boot.down) events.pressed = PTT_BOOT;
        else events.released = PTT_BOOT;
    }
    bool changed = ptt_change(&s->touch, touch_high, now, TOUCH_DEBOUNCE_MS);
    // An unplugged sensor is pulled down. Never turn an asserted power-up level into a press.
    if (!s->armed && !s->blocked && now >= s->ready_at) {
        // A high idle module would otherwise start a recording on release. Fail closed until restart.
        if (s->touch.down || touch_high) s->blocked = true;
        else if (now - s->touch.changed_ms >= TOUCH_IDLE_MS) s->armed = true;
    }
    if (s->armed && changed) {
        if (s->touch.down) events.pressed |= PTT_TOUCH;
        else events.released |= PTT_TOUCH;
    }
    return events;
}

// The first input owns a take. A second button cannot prolong or interrupt it.
static inline uint8_t ptt_pick(ptt_edges_t edges) {
    if (edges.pressed & PTT_BOOT) return PTT_BOOT;
    return edges.pressed & PTT_TOUCH;
}

// Compatible v1 idle beacon. A passive port reader can test the sensor without enabling I2S.
static inline uint8_t ptt_flags(const ptt_inputs_t *s) {
    return TOUCH_CAPABLE | (s->blocked ? TOUCH_BLOCKED : 0) | (s->armed ? TOUCH_ARMED : 0) |
           (s->touch.down ? TOUCH_DOWN : 0) | (s->touch.raw ? TOUCH_HIGH : 0);
}
