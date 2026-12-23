// cc -std=c11 -Wall -Wextra -Werror tests/test_ptt.c -o /tmp/shengjian-ptt && /tmp/shengjian-ptt
#include <assert.h>
#include <stdio.h>
#include "../firmware/main/ptt.h"

static void idle(ptt_inputs_t *s, int64_t now, bool boot, bool touch) {
    ptt_edges_t e = ptt_scan(s, now, boot, touch);
    assert(!e.pressed && !e.released);
}

int main(void) {
    ptt_inputs_t s = ptt_init(0);
    assert(ptt_flags(&s) == TOUCH_CAPABLE);
    for (int t = 0; t < 1200; t += 5) {
        idle(&s, t, false, t >= 100 && t < 780);
        assert(!s.armed);
    }
    idle(&s, 1200, false, false);
    assert(ptt_flags(&s) == (TOUCH_CAPABLE | TOUCH_ARMED));
    puts("ok startup, transient high and unplugged input");

    idle(&s, 1310, false, true);
    idle(&s, 1345, false, true);
    idle(&s, 1346, false, false);
    idle(&s, 1360, false, true);
    idle(&s, 1395, false, true);
    assert(ptt_flags(&s) == (TOUCH_CAPABLE | TOUCH_ARMED | TOUCH_HIGH));
    assert(ptt_scan(&s, 1396, false, true).pressed == PTT_TOUCH);
    assert(ptt_flags(&s) == (TOUCH_CAPABLE | TOUCH_ARMED | TOUCH_HIGH | TOUCH_DOWN));
    for (int t = 1416; t < 122000; t += 20) idle(&s, t, false, true);
    idle(&s, 122020, false, false);
    idle(&s, 122040, false, true);
    idle(&s, 122060, false, false);
    idle(&s, 122080, false, false);
    assert(ptt_scan(&s, 122100, false, false).released == PTT_TOUCH);
    idle(&s, 122140, false, false);
    puts("ok debounce on both edges and no repeated press on a long hold");

    s = ptt_init(1000);
    idle(&s, 1000, true, true);
    idle(&s, 1023, true, true);
    assert(ptt_scan(&s, 1024, true, true).pressed == PTT_BOOT);
    idle(&s, 1100, false, true);
    assert(ptt_scan(&s, 1124, false, true).released == PTT_BOOT);
    idle(&s, 2200, false, true);
    assert(s.blocked && !s.armed && (ptt_flags(&s) & TOUCH_BLOCKED));
    idle(&s, 2300, false, false);
    idle(&s, 3100, false, false);
    idle(&s, 4500, false, true);
    idle(&s, 5200, false, true);
    idle(&s, 5300, true, true);
    assert(ptt_scan(&s, 5330, true, true).pressed == PTT_BOOT);
    puts("ok high-at-start lockout preserves active-low BOOT");

    s = ptt_init(0);
    idle(&s, 1190, false, true);
    idle(&s, 1195, false, false);
    idle(&s, 1200, false, false);
    assert(!s.armed && !s.blocked);
    idle(&s, 1395, false, false);
    assert(s.armed);
    idle(&s, 1400, true, true);
    ptt_edges_t e = ptt_scan(&s, 1440, true, true);
    assert(e.pressed == (PTT_TOUCH | PTT_BOOT) && ptt_pick(e) == PTT_BOOT);
    idle(&s, 1460, true, false);
    e = ptt_scan(&s, 1500, true, false);
    assert(e.released == PTT_TOUCH && !(e.released & PTT_BOOT));
    idle(&s, 1520, false, true);
    e = ptt_scan(&s, 1560, false, true);
    assert(e.released == PTT_BOOT && e.pressed == PTT_TOUCH && ptt_pick(e) == PTT_TOUCH);
    puts("ok independent edges and owner priority");
    return 0;
}
