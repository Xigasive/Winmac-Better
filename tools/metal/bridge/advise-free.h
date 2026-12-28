// SPDX-License-Identifier: GPL-3.0-or-later
// Entry 34 (`advise_free`): marks freed anonymous CPU-half pager ranges as MADV_FREE_REUSABLE
// in macOS XNU so sub-step 64 KiB freed pages leave `phys_footprint` immediately without waiting
// for an entire 32 MiB step to empty or modifying VA mappings.
#pragma once
#include <sys/mman.h>

struct advise_range { u64 addr, len; };
struct advise_free_args { u64 ptr, count, reclaimed_bytes, ok; };

static NTSTATUS advise_free(void *p)
{
    struct advise_free_args *a = p;
    a->reclaimed_bytes = 0;
    a->ok = 0;
    if (!a->ptr || !a->count || a->count > 4096) return 0;
    const struct advise_range *ranges = (const struct advise_range *)(uintptr_t)a->ptr;
    u64 total = 0;
    for (u64 i = 0; i < a->count; i++) {
        u64 addr = ranges[i].addr;
        u64 len = ranges[i].len;
        if (!addr || !len || (addr & 0x3FFFull) || (len & 0x3FFFull)) continue;
        if (madvise((void *)(uintptr_t)addr, (size_t)len, MADV_FREE_REUSABLE) == 0) {
            total += len;
        }
    }
    a->reclaimed_bytes = total;
    a->ok = 1;
    return 0;
}
