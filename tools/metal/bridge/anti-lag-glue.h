// SPDX-License-Identifier: GPL-3.0-or-later
// anti-lag-glue.h: bridge hooks and pre-input hold for anti-lag.h.
// Adapted from earlier GPL-3.0-or-later projects (see NOTICE).
//
// WINMAC_ANTI_LAG: unset or 1: on (default on Metal). 0: off. 2: measured only (never holds).
// 3: alternates on and off every AL_TURN seconds to compare in one session.
// WINMAC_ANTI_LAG_TIMES=1: prints one ANTILAG line per presented picture.
// The in-game settings menu (F10) also turns it on and off live.
#pragma once
#include <errno.h>
#include <time.h>

enum { AL_RING = 8, AL_LOOKS = 16, AL_TURN = 10 };
static _Atomic int al_menu = -1;
static int al_mode(void)
{
    static int mode = -1;
    const int menu = atomic_load_explicit(&al_menu, memory_order_relaxed);
    if (menu >= 0) return menu;
    if (mode < 0) {
        const char *e = getenv("WINMAC_ANTI_LAG");
        const int m = e ? atoi(e) : 1;
        mode = (m < 0 || m > 3) ? 0 : m;
    }
    return mode;
}
static int al_times(void)
{
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("WINMAC_ANTI_LAG_TIMES");
        on = e && e[0] == '1';
    }
    return on;
}
static double al_now(void) { return now_ns() * 1e-9; }

static void al_sleep(double seconds)
{
    if (seconds <= 0.0) return;
    struct timespec req, rem;
    req.tv_sec = (time_t)seconds;
    req.tv_nsec = (long)((seconds - (double)req.tv_sec) * 1e9);
    if (req.tv_nsec < 0) req.tv_nsec = 0;
    if (req.tv_nsec >= 1000000000L) { req.tv_sec++; req.tv_nsec -= 1000000000L; }
    while (nanosleep(&req, &rem) == -1 && errno == EINTR) req = rem;
}

static int al_side(double now, int *settled)
{
    static double began; // under al_lock
    if (!began) began = now;
    const double turn = (now - began) / AL_TURN;
    *settled = al_mode() != 3 || (turn - floor(turn)) * AL_TURN > 1.5;
    return al_mode() == 1 || (al_mode() == 3 && ((long)turn & 1));
}
static os_unfair_lock al_lock = OS_UNFAIR_LOCK_INIT;
static ALState al_state;
static struct al_picture {
    ALFrame f;
    int open, orders, closed;
    double shown_made, room, lost, cost, did, reserve;
} al_ring[AL_RING];
static struct al_title {
    unsigned nr;
    double asked, origin, slack, flip, ready;
    int side, settled;
} al_titles[AL_RING];
static struct al_look { double asked, went; int side, settled; } al_looks[AL_LOOKS];
static unsigned al_look_n;
static int al_ahead[AL_LOOKS];
static unsigned al_aheads;
static struct al_sum {
    int n, shown, made_n, held_n;
    double held, lead, lost, done, real, made, most;
} al_sums[2];
static double al_told;
static int al_lines;
static unsigned al_presented;
static unsigned al_nr;
static double al_begun, al_handed;

static int al_turn(int menu)
{
    os_unfair_lock_lock(&al_lock);
    const int before = al_mode();
    atomic_store_explicit(&al_menu, menu, memory_order_relaxed);
    const int now = al_mode();
    if (now && !before) {
        memset(&al_state, 0, sizeof al_state);
        memset(al_ring, 0, sizeof al_ring);
        memset(al_titles, 0, sizeof al_titles);
        memset(al_looks, 0, sizeof al_looks);
        memset(al_sums, 0, sizeof al_sums);
        al_look_n = al_aheads = al_presented = al_nr = 0;
        al_told = 0.0;
        al_lines = 0;
    }
    os_unfair_lock_unlock(&al_lock);
    return now;
}
static void al_open(unsigned nr)
{
    struct al_picture *p = &al_ring[nr % AL_RING];
    memset(p, 0, sizeof *p);
    p->f.nr = nr;
}
static void al_takes(u64 waited)
{
    if (!al_mode()) return;
    al_begun = al_now();
    al_handed = al_begun - waited * 1e-9;
}
static struct al_picture *al_of(unsigned nr);
static u64 al_part_for(u64 frame)
{
    if (!al_mode() || !frame) return 0;
    const double now = al_now();
    u64 which = 0;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = al_of((unsigned)frame);
    if (p) {
        if (p->f.parts < AL_PARTS) {
            p->f.part[p->f.parts] = (ALPart){ .ready = now, .begun = now, .sent = now };
            which = (u64)p->f.nr << 8 | (u64)++p->f.parts;
            p->open++;
        } else {
            p->f.lost = 1;
        }
    }
    os_unfair_lock_unlock(&al_lock);
    return which;
}
static u64 al_part(void)
{
    if (!al_mode() || !al_nr) return 0;
    const double now = al_now();
    u64 which = 0;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = &al_ring[al_nr % AL_RING];
    if (p->f.parts < AL_PARTS) {
        p->f.part[p->f.parts] = (ALPart){ .ready = al_handed, .begun = al_begun, .sent = now };
        which = (u64)al_nr << 8 | (u64)++p->f.parts;
        p->open++;
    } else {
        p->f.lost = 1;
    }
    os_unfair_lock_unlock(&al_lock);
    al_begun = now;
    return which;
}
static void al_settle(void);
static void al_part_over(u64 which, double from, double to, int well)
{
    if (!which) return;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = &al_ring[(which >> 8) % AL_RING];
    unsigned idx = (unsigned)(which & 255u);
    if (p->f.nr == (unsigned)(which >> 8) && idx >= 1u && idx <= (unsigned)AL_PARTS) {
        ALPart *q = &p->f.part[idx - 1u];
        if (!well || !(from > 0.0 && to >= from)) { p->f.lost = 1; from = to = al_now(); }
        q->from = from;
        q->to = to;
        p->open--;
        al_settle();
    }
    os_unfair_lock_unlock(&al_lock);
}
static void al_presents(u64 frame)
{
    if (!al_mode()) return;
    os_unfair_lock_lock(&al_lock);
    al_presented = (unsigned)frame;
    al_nr = (unsigned)frame + 1;
    al_open(al_nr);
    os_unfair_lock_unlock(&al_lock);
}
static struct al_picture *al_of(unsigned nr)
{
    struct al_picture *p = &al_ring[nr % AL_RING];
    return p->f.nr == nr ? p : NULL;
}
static void al_got(u64 frame, u64 called, u64 got)
{
    if (!al_mode()) return;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = al_of((unsigned)frame);
    if (p) { p->f.called = called * 1e-9; p->f.got = got * 1e-9; }
    os_unfair_lock_unlock(&al_lock);
}
static void al_sends(u64 frame, int last)
{
    if (!al_mode()) return;
    const double now = al_now();
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = al_of((unsigned)frame);
    if (p) { if (!p->f.sent) p->f.sent = now; p->orders++; p->closed |= last; }
    os_unfair_lock_unlock(&al_lock);
}
static void al_drop(u64 frame)
{
    if (!al_mode()) return;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = al_of((unsigned)frame);
    if (p) { p->f.lost = p->closed = 1; p->f.from = p->f.to = al_now(); al_settle(); }
    os_unfair_lock_unlock(&al_lock);
}
static void al_pair_over(char art, u64 frame, double from, double to, int well)
{
    if (!al_mode()) return;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = al_of((unsigned)frame);
    if (p && p->orders > 0) {
        if (!well || !(from > 0.0 && to >= from)) { p->f.lost = 1; from = to = al_now(); }
        if (!p->f.from || from < p->f.from) p->f.from = from;
        if (art == 'g') p->f.made = fmax(p->f.made, to);
        p->f.to = fmax(p->f.to, to);
        p->orders--;
        al_settle();
    }
    os_unfair_lock_unlock(&al_lock);
}
static void al_settle(void)
{
    for (;;) {
        struct al_picture *p = NULL;
        for (int i = 0; i < AL_RING; i++) {
            struct al_picture *q = &al_ring[i];
            if (q->f.nr <= al_state.nr || (!q->closed && q->f.nr < al_presented)) continue;
            if (!p || q->f.nr < p->f.nr) p = q;
        }
        if (!p || !p->closed || p->orders || p->open) return;
        const struct al_title *t = &al_titles[p->f.nr % AL_RING];
        if (t->nr == p->f.nr && t->ready > 0.0) {
            p->f.asked = t->asked;
            p->f.origin = t->origin;
            p->f.slack = t->slack;
            p->f.flip = t->flip;
            p->f.ready = t->ready;
        } else {
            p->f.lost = 1;
        }
        const double before = al_state.to;
        al_state.idle = !t->side;
        if (!al_done(&al_state, &p->f)) continue;
        p->room = al_room(&p->f, before);
        p->lost = al_state.lost;
        p->cost = al_state.cost;
        p->did = al_state.did;
        p->reserve = al_state.reserve;
        if (!t->settled) continue;
        struct al_sum *s = &al_sums[t->side];
        const double held = t->origin - t->asked;
        s->n++;
        s->held += held;
        s->held_n += held > 0.0003;
        s->most = fmax(s->most, held);
        s->lead += p->f.from - p->f.origin - p->did;
        s->lost += p->lost;
        s->done += p->f.to - p->f.origin;
    }
}
static void al_shown(u64 frame, int real, double time)
{
    if (!al_mode() || !(time > 0.0)) return;
    char line[2][480];
    int lines = 0;
    os_unfair_lock_lock(&al_lock);
    struct al_picture *p = al_of((unsigned)frame);
    const struct al_title *t = &al_titles[(unsigned)frame % AL_RING];
    if (p && real && al_times() && t->nr == (unsigned)frame) {
        const double o = t->origin;
        const ALFrame *f = &p->f;
        fprintf(stderr, "ANTILAG %u %d%d at %.6f held %.3f slack %.3f ready %.3f flip %.3f called %.3f got %.3f sent %.3f from %.3f made %.3f to %.3f shown %.3f %.3f | did %.3f room %.3f lost %.3f cost %.3f reserve %.3f parts %d%s\n",
                f->nr, t->side, t->settled, o,
                (o - t->asked) * 1e3, t->slack * 1e3, (f->ready - o) * 1e3,
                f->flip > 0.0 ? (f->flip - o) * 1e3 : 0.0, (f->called - o) * 1e3,
                (f->got - o) * 1e3, (f->sent - o) * 1e3, (f->from - o) * 1e3,
                f->made > 0.0 ? (f->made - o) * 1e3 : 0.0, (f->to - o) * 1e3,
                p->shown_made > 0.0 ? (p->shown_made - o) * 1e3 : 0.0, (time - o) * 1e3,
                p->did * 1e3, p->room * 1e3, p->lost * 1e3, p->cost * 1e3, p->reserve * 1e3,
                f->parts, f->lost ? " incomplete" : "");
    }
    if (p && !real) p->shown_made = time;
    else if (p && t->nr == (unsigned)frame && t->settled && time > t->origin && time - t->origin < 1.0) {
        struct al_sum *s = &al_sums[t->side];
        s->shown++;
        s->real += time - t->origin;
        if (p->shown_made > t->origin) { s->made += p->shown_made - t->origin; s->made_n++; }
    }
    if (!al_told) al_told = time;
    if (time - al_told > (al_mode() == 3 ? 2 * AL_TURN : al_lines ? 30 : 5)) {
        al_lines++;
        for (int i = 0; i < 2; i++) {
            const struct al_sum *s = &al_sums[i];
            if (!s->n || !s->shown) continue;
            snprintf(line[lines++], sizeof line[0],
                     "winmac_metal: anti-lag %s: %d pictures; input->screen %.1f ms (made %.1f ms), input->gpu_done %.1f ms; "
                     "held %.1f ms/frame (%d held, max %.1f ms), %.1f ms ahead of GPU (waited %.2f ms), reserve %.1f ms; shown %d real / %d made",
                     i ? "on" : "off (measured only)", s->n,
                     s->real * 1e3 / s->shown,
                     s->made_n ? s->made * 1e3 / s->made_n : 0.0,
                     s->done * 1e3 / s->n,
                     s->held * 1e3 / s->n, s->held_n, s->most * 1e3,
                     s->lead * 1e3 / s->n, s->lost * 1e3 / s->n,
                     al_state.reserve * 1e3, s->shown, s->made_n);
        }
        memset(al_sums, 0, sizeof al_sums);
        al_told = time;
    }
    os_unfair_lock_unlock(&al_lock);
    for (int i = 0; i < lines; i++) fprintf(stderr, "%s\n", line[i]);
}

#define AL_WORLD 0.004
static int al_look_of(unsigned nr, double recorded)
{
    const unsigned oldest = al_look_n > AL_LOOKS ? al_look_n - AL_LOOKS : 0;
    unsigned last = al_look_n;
    while (last > oldest && al_looks[(last - 1) % AL_LOOKS].went > recorded - AL_WORLD) last--;
    if (last == oldest) return -1;
    al_ahead[al_aheads++ % AL_LOOKS] = (int)(nr - last);
    int ahead = al_ahead[0];
    for (unsigned i = 1; i < al_aheads && i < AL_LOOKS; i++)
        if (al_ahead[i] > ahead) ahead = al_ahead[i];
    last = nr - (unsigned)ahead;
    return last > oldest && last <= al_look_n ? (int)((last - 1) % AL_LOOKS) : -1;
}

// Entry 33: pre-input anti-lag events and pre-input hold (all times in ns).
struct anti_lag_args { u64 what, picture, ago; int64_t tick; u64 apart, slack; };
static NTSTATUS anti_lag(void *args)
{
    const struct anti_lag_args *a = args;
    if (!al_mode()) return 0;
    const unsigned nr = (unsigned)a->picture;
    struct al_title *t = &al_titles[nr % AL_RING];
    const double now = al_now(), tick = now + a->tick * 1e-9, apart = a->apart * 1e-9;
    if (a->what == 0) {
        os_unfair_lock_lock(&al_lock);
        const int look = al_look_of(nr, now - a->ago * 1e-9);
        if (look < 0) t->nr = 0;
        else {
            const struct al_look *l = &al_looks[look];
            *t = (struct al_title){ .nr = nr, .asked = l->asked, .origin = l->went, .side = l->side, .settled = l->settled };
        }
        os_unfair_lock_unlock(&al_lock);
    } else if (a->what == 1) {
        os_unfair_lock_lock(&al_lock);
        if (t->nr == nr) { t->ready = now - a->ago * 1e-9; t->flip = a->apart ? tick : 0.0; t->slack = a->slack * 1e-9; }
        os_unfair_lock_unlock(&al_lock);
    } else if (a->what == 2) {
        struct al_look l = { .asked = now };
        for (;;) {
            os_unfair_lock_lock(&al_lock);
            l.went = al_now();
            l.side = al_side(now, &l.settled);
            double held = 0.0;
            if (l.side && al_aheads >= AL_LOOKS) {
                int ahead = al_ahead[0];
                for (int i = 1; i < AL_LOOKS; i++) if (al_ahead[i] > ahead) ahead = al_ahead[i];
                const unsigned mine = al_look_n + 1 + (unsigned)ahead;
                const struct al_picture *flying = al_of(al_state.nr + 1);
                held = al_hold(&al_state, mine, l.went, flying ? &flying->f : NULL,
                               a->apart ? tick + (int)(mine - nr) * apart : 0.0);
                held = fmin(held, now + 0.9 * al_pace(&al_state) - l.went);
            }
            if (held < 0.0003) al_looks[al_look_n++ % AL_LOOKS] = l;
            os_unfair_lock_unlock(&al_lock);
            if (held < 0.0003) return 0;
            al_sleep(fmin(held, 0.002));
        }
    }
    return 0;
}
