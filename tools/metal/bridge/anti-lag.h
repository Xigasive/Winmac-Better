// SPDX-License-Identifier: GPL-3.0-or-later
// Pre-input anti-lag (WINMAC_ANTI_LAG): holds the title right before it reads the controller or keyboard so input
// enters the pipeline as late as possible without starving the GPU.
// Adapted from earlier GPL-3.0-or-later projects (see NOTICE).
//
// All times are seconds on the clock of mach_absolute_time.
#pragma once
#include <math.h>
#include <string.h>

enum { AL_PARTS = 160, AL_NEEDS = 32, AL_LATELY = 8, AL_WORKS = 8, AL_PACES = 16 };
#ifndef AL_SHARE
#define AL_SHARE 0.01           // target ceiling for GPU wait caused by holding the title (1%)
#endif
#ifndef AL_GAIN
#define AL_GAIN 0.1             // feedback gain for reserve adjustment
#endif
typedef struct { double ready, begun, sent, from, to; } ALPart;
typedef struct {
    unsigned nr;
    double asked, origin;       // title wanted to read input for this picture, and did
    double slack;               // minimum time recorded lists sat idle before handover
    double flip;                // earliest time the title's own clock releases the picture (0: none)
    double ready;               // title finished recording and waited for its clock or handed over
    double called, got, sent;   // bridge entered present, acquired drawables, and committed the pair
    double from, made, to;      // GPU began pair/present, finished made frame (0: none), finished both
    int parts, lost;            // lost: incomplete timing data for this picture
    ALPart part[AL_PARTS];
} ALFrame;
typedef struct {
    double need[AL_NEEDS], work[AL_WORKS], made[AL_WORKS], pair[AL_WORKS], pace[AL_PACES], alone[AL_PACES];
    unsigned needs, works, paces;
    unsigned nr; double from, to;
    double reserve;
    int tried;
    double lost, cost, did;
    unsigned loose;
    int idle;
} ALState;

static double al_took(const ALPart *p, double before)
{
    return fmax(0.0, p->to - (p->sent < before ? before : p->from));
}
static double al_work(const ALFrame *f, double before)
{
    double work = 0.0;
    for (int i = 0; i < f->parts; i++) {
        work += al_took(&f->part[i], before);
        before = fmax(before, f->part[i].to);
    }
    return work;
}
// How much later the title could have handed over this picture without the GPU starting its present later.
static double al_room(const ALFrame *f, double before)
{
    double took[AL_PARTS], gap[AL_PARTS + 1];
    for (int i = 0; i < f->parts; i++) {
        const ALPart *p = &f->part[i];
        took[i] = al_took(p, before);
        gap[i] = p->sent < before ? 0.0001 : fmax(0.0, p->from - p->sent);
        before = fmax(before, p->to);
    }
    gap[f->parts] = f->sent < before ? 0.0001 : fmax(0.0, f->from - f->sent);
    double chip = f->from;
    double hand = f->from - gap[f->parts] - fmax(0.0, f->sent - f->got);
    double room = hand - f->ready;
    for (int i = f->parts - 1; i >= 0; i--) {
        const ALPart *p = &f->part[i];
        const double begin = chip - fmax(took[i], p->to - p->from);
        hand = fmin(begin - gap[i], hand) - fmax(0.0, p->sent - p->begun);
        room = fmin(room, hand - p->ready);
        chip -= took[i];
    }
    return fmax(0.0, room);
}
static double al_sorted(const double *of, int n, int which)
{
    double v[AL_NEEDS];
    memcpy(v, of, sizeof *v * (size_t)n);
    for (int i = 1; i < n; i++)
        for (int j = i; j > 0 && v[j - 1] > v[j]; j--) {
            const double x = v[j]; v[j] = v[j - 1]; v[j - 1] = x;
        }
    return v[which];
}
static int al_knows(const ALState *s) { return s->needs >= AL_LATELY && s->paces >= AL_PACES; }
static double al_needs(const ALState *s)
{
    double last[AL_LATELY];
    for (unsigned i = 0; i < AL_LATELY; i++) last[i] = s->need[(s->needs - 1 - i) % AL_NEEDS];
    return 0.5 * last[0] + 0.25 * (al_sorted(last, AL_LATELY, AL_LATELY / 2 - 1) + al_sorted(last, AL_LATELY, AL_LATELY / 2));
}
static double al_pace(const ALState *s) { return al_sorted(s->pace, AL_PACES, AL_PACES / 2); }

static int al_done(ALState *s, const ALFrame *f)
{
    if (s->nr && f->nr <= s->nr) return 0;
    const double before = s->to, pace = f->from - s->from, lead = f->from - f->origin;
    // Allow down to ~4 fps (`pace < 0.25`, `lead < 1.2`) so GPU-heavy scenes keep learning stably.
    // On an isolated hitch (`0.25 <= pace < 2.0`) or a brief skipped-frame gap (`1 < gap <= 8`),
    // skip the outlier sample instead of wiping the entire learned window (which previously
    // dropped anti-lag to 0 held, letting the CPU race >400 ms ahead of the GPU and stall
    // `MTL4_CMD_RING` with 80-179 ms submit waits + >600 ms input lag).
    const unsigned gap = s->nr ? f->nr - s->nr : 0;
    const int consec = gap == 1;
    const int next = consec && pace > 0.0 && pace < 0.25;
    s->nr = f->nr;
    s->from = f->from;
    s->to = f->to;
    if (!next) {
        if (gap >= 1 && gap <= 8 && pace > 0.0 && pace < 2.0) return 0;
        s->needs = s->works = s->paces = 0;
        return 0;
    }
    if (f->lost || !f->parts || !(f->origin > 0.0 && lead > 0.0 && lead < 1.2)) return 0;
    s->pace[s->paces++ % AL_PACES] = pace;
    const double room = al_room(f, before) + fmax(0.0, f->slack - 0.0002);
    s->did = al_work(f, before);
    s->work[s->works % AL_WORKS] = s->did;
    s->made[s->works % AL_WORKS] = f->made > f->from ? f->made - f->from : f->to - f->from;
    s->pair[s->works++ % AL_WORKS] = f->to - f->from;
    s->alone[s->needs % AL_PACES] = f->from - f->asked;
    s->need[s->needs++ % AL_NEEDS] = lead - room;
    const int early = f->got - f->called > 0.0005 || (f->flip > 0.0 && f->ready < f->flip);
    const double free = before + s->did, let = f->flip > 0.0 ? f->flip + f->sent - f->got : 0.0;
    double end = before;
    for (int i = 0; i < f->parts; i++) end = fmax(end, f->part[i].to);
    if (f->sent < end) s->lost = fmax(0.0, end - fmax(free, early ? f->sent : let));
    else s->lost = early ? 0.0 : fmax(0.0, f->from - fmax(free, let + f->from - f->sent));
    s->loose = f->origin - f->asked > 0.0003 ? 0 : s->loose + 1;
    s->cost = s->loose < 4 ? s->lost : 0.0;
    if (!al_knows(s)) return 1;
    if (!s->tried++) s->reserve = 0.002;
    if (s->idle) return 1;
    const double p = al_pace(s);
    s->reserve += AL_GAIN * (fmin(s->cost, 0.15 * p) - AL_SHARE * p);
    s->reserve = fmax(-0.1 * p, fmin(s->reserve, fmax(0.0, al_sorted(s->alone, AL_PACES, AL_PACES * 3 / 4) - al_needs(s)) + 0.004));
    return 1;
}

static double al_reaches(const ALState *s, const ALFrame *f, double work)
{
    double chip = s->to, did = 0.0;
    for (int i = 0, open = 0; i < f->parts; i++) {
        const ALPart *p = &f->part[i];
        if (p->to > 0.0) { did += al_took(p, chip); chip = fmax(chip, p->to); }
        else if (!open++) chip = fmax(chip, p->sent);
    }
    return chip + fmax(0.0, work - did);
}

static double al_ready(const ALState *s, const ALFrame *f, double now)
{
    if (!al_knows(s) || f->nr != s->nr + 1) return 0.0;
    return fmax(now, al_reaches(s, f, al_sorted(s->work, AL_WORKS, AL_WORKS / 2)));
}

static double al_hold(const ALState *s, unsigned nr, double now, const ALFrame *flying, double flip)
{
    if (!al_knows(s) || nr <= s->nr) return 0.0;
    const double work = al_sorted(s->work, AL_WORKS, AL_WORKS / 2 - 1);
    const double pair = al_sorted(s->pair, AL_WORKS, AL_WORKS / 2 - 1);
    // Clamp queue depth instead of disabling pacing past 5 frames in flight so GPU-bound
    // bursts cannot run away into ring-buffer starvation.
    const unsigned raw_ahead = nr - s->nr - 1;
    const unsigned ahead = raw_ahead > 4 ? 4 : raw_ahead;
    double chip = s->to;
    if (ahead) {
        const double done = flying && flying->nr == s->nr + 1 ? al_reaches(s, flying, work) : chip + work;
        chip = fmax(now, done) + pair + (ahead - 1) * (work + pair);
    }
    const double from = fmax(fmax(now, chip) + work, flip > 0.0 ? flip : s->from + (ahead + 1) * al_sorted(s->pace, AL_PACES, 1));
    const double held = from - al_needs(s) - s->reserve - now;
    return fmin(0.15, fmax(0.0, held));
}
