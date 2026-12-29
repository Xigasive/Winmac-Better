#pragma once

// `WINMAC_METAL_AMBIENT_SMOOTH=1` (off unless set; Metal 4 path): the shade of the estimated light is worked out in a pass of
// its own and smoothed over 5x5 points of the same surface before it is used. The noise that turns its 12 samples is
// otherwise blended away over the frames only, and behind a car or anything else that moves there are none to blend with.
static id<MTLComputePipelineState> ambient_small, ambient_open, smooth_raise, smooth_cached_raise;
static id<MTLTexture> ambient_open_tex, ambient_small_tex;
static u64 ambient_open_w, ambient_open_h, ambient_open_fmt, ambient_open_usage;
static u64 ambient_small_w, ambient_small_h, ambient_small_fmt, ambient_small_usage;

// Makes its programs, with the options and the source of the estimated light's others.
static void ambient_smooth_make(MTLCompileOptions *co)
{
    NSError *e = nil;
    const char *smooth = getenv("WINMAC_METAL_AMBIENT_SMOOTH");
    if (!smooth || strcmp(smooth, "1")) return;
    NSDictionary *before = co.preprocessorMacros;
    for (int c = 0; c < 2; c++) {
        NSMutableDictionary *macros = [before mutableCopy];
        macros[@"AMBIENT_SMOOTH"] = @1;
        macros[@"AMBIENT_DEPTH_CACHE"] = @(c);
        co.preprocessorMacros = macros;
        id<MTLLibrary> sl = [device newLibraryWithSource:[NSString stringWithUTF8String:AMBIENT_SOURCE] options:co error:&e];
        id<MTLFunction> r = [sl newFunctionWithName:@"ambient_raise"], o = c ? nil : [sl newFunctionWithName:@"ambient_open"];
        id<MTLComputePipelineState> rp = r ? [device newComputePipelineStateWithFunction:r error:&e] : nil;
        if (c) { smooth_cached_raise = rp; continue; }
        id<MTLFunction> small = [sl newFunctionWithName:@"ambient_small"];
        smooth_raise = rp;
        ambient_open = o ? [device newComputePipelineStateWithFunction:o error:&e] : nil;
        ambient_small = small ? [device newComputePipelineStateWithFunction:small error:&e] : nil;
    }
    co.preprocessorMacros = before;
    if (!ambient_small || !ambient_open || !smooth_raise || !smooth_cached_raise) ambient_open = nil;
    fprintf(stderr, "winmac_metal: the estimated light's shade is smoothed (WINMAC_METAL_AMBIENT_SMOOTH=1)%s%s\n",
            ambient_open ? "" : ": failed, ", ambient_open ? "" : e.localizedDescription.UTF8String ?: "?");
}

static id<MTLComputePipelineState> ambient_pipeline(u64 pass)
{
    static id<MTLComputePipelineState> made[8];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // WINMAC_METAL_AMBIENT_BH: exact-centroid Barnes-Hut multipole gather (4x4 cell blocks).
        // WINMAC_METAL_AMBIENT_HOLD_EARLY: exact lower-bound early-exit in ambient_hold (cloth) and ambient_hold_f.
        // Enabled by default on Apple family 9 (measured on Apple M3 Pro and M4); preserve previous behavior on
        // other GPU families until validated.
        const char *bh = getenv("WINMAC_METAL_AMBIENT_BH");
        int bhMode = (bh && bh[0]) ? atoi(bh) : (gpu_family == 1009 ? 1 : 0);
        ambient_bh_enabled = (bhMode > 0);
        int bhInvTheta2 = (bhMode >= 2) ? 16 : 9;
        const char *holdEarly = getenv("WINMAC_METAL_AMBIENT_HOLD_EARLY");
        BOOL useHoldEarly = (holdEarly && holdEarly[0]) ? (strcmp(holdEarly, "0") != 0) : (gpu_family == 1009);
        ambient_cells = [device newBufferWithLength:(2 * 2304 + 2 + (ambient_bh_enabled ? 4 : 2) * 144) * 16 options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked];
        ambient_points = [device newBufferWithLength:160 * 90 * 48 options:MTLResourceStorageModeShared | MTLResourceHazardTrackingModeUntracked];
        if (ambient_cells) { memset(ambient_cells.contents, 0, ambient_cells.length); make_resident(ambient_cells); }
        if (ambient_points) { memset(ambient_points.contents, 0, ambient_points.length); make_resident(ambient_points); }
        NSError *e = nil;
        // Safe math: the kernels' NaN checks (sane, clamp) must survive, or one NaN
        // from the title's images stays in the running mean and lights nothing.
        MTLCompileOptions *co = [MTLCompileOptions new];
        co.mathMode = MTLMathModeSafe;
        const char *recip = getenv("WINMAC_METAL_AMBIENT_RECIP");
        const char *shade = getenv("WINMAC_METAL_AMBIENT_SHADE");
        BOOL useRecip = recip && !strcmp(recip, "1");
        BOOL useShade = shade && !strcmp(shade, "1");
        const char *unroll = getenv("WINMAC_METAL_AMBIENT_UNROLL");
        BOOL useUnroll = unroll && !strcmp(unroll, "1");
        const char *ao = getenv("WINMAC_METAL_AMBIENT_UNROLL_AO");
        ambient_unroll_ao = ao && !strcmp(ao, "1");
        const char *ftrig = getenv("WINMAC_METAL_AMBIENT_FAST_TRIG");
        BOOL useFastTrig = ftrig && !strcmp(ftrig, "1");
        co.preprocessorMacros = @{@"AMBIENT_RECIP": @(useRecip ? 1 : 0), @"AMBIENT_SHADE": @(useShade ? 1 : 0),
                                  @"AMBIENT_UNROLL_AO": @(ambient_unroll_ao),
                                  @"AMBIENT_FAST_TRIG": @(useFastTrig ? 1 : 0),
                                  @"AMBIENT_UNROLL": @(useUnroll ? 1 : 0),
                                  @"AMBIENT_BH": @(ambient_bh_enabled ? 1 : 0),
                                  @"AMBIENT_BH_INV_THETA2": @(bhInvTheta2),
                                  @"AMBIENT_HOLD_EARLY": @(useHoldEarly ? 1 : 0)};
        if (ambient_bh_enabled)
            fprintf(stderr, "winmac_metal: ambient Barnes-Hut multipole enabled (WINMAC_METAL_AMBIENT_BH=%d, inv_theta2=%d)\n", bhMode >= 2 ? 2 : 1, bhInvTheta2);
        if (useFastTrig)
            fprintf(stderr, "winmac_metal: ambient fast trig and coarse recip enabled (WINMAC_METAL_AMBIENT_FAST_TRIG=1)\n");
        if (useUnroll)
            fprintf(stderr, "winmac_metal: ambient gather unroll count 6 (WINMAC_METAL_AMBIENT_UNROLL=1)\n");
        if (useShade)
            fprintf(stderr, "winmac_metal: ambient shading uses reciprocals (WINMAC_METAL_AMBIENT_SHADE=1)\n");
        if (useRecip) {
            fprintf(stderr, "winmac_metal: ambient gather uses reciprocals (WINMAC_METAL_AMBIENT_RECIP=1)\n");
        }
        id<MTLLibrary> l = [device newLibraryWithSource:[NSString stringWithUTF8String:AMBIENT_SOURCE] options:co error:&e];
        if (!l) fprintf(stderr, "winmac_metal: ambient library failed: %s\n", e.localizedDescription.UTF8String ?: "?");
        static NSString *names[8] = {@"ambient_keep", @"ambient_mean", @"ambient_place", @"ambient_gather", @"ambient_raise", @"ambient_air", @"ambient_hold", @"ambient_hold_f"};
        for (int i = 0; i < 8; i++) {
            id<MTLFunction> f = [l newFunctionWithName:names[i]];
            made[i] = f ? [device newComputePipelineStateWithFunction:f error:&e] : nil;
            if (!made[i]) fprintf(stderr, "winmac_metal: ambient[%d] failed: %s\n", i, e.localizedDescription.UTF8String ?: "?");
        }
        ambient_smooth_make(co);
        const char *large = getenv("WINMAC_METAL_AMBIENT_LARGE_GROUPS");
        if (large && !strcmp(large, "1") && made[4]) {
            ambient_large_groups = made[4].maxTotalThreadsPerThreadgroup >= 1024;
            fprintf(stderr, "winmac_metal: ambient shading groups %s (pipeline limit %lu)\n",
                    ambient_large_groups ? "32x32" : "8x8", (unsigned long)made[4].maxTotalThreadsPerThreadgroup);
        }
        const char *reuse = getenv("WINMAC_METAL_AMBIENT_DEPTH_CACHE");
        if (reuse && !strcmp(reuse, "1") && made[3] && made[4]) {
            NSMutableDictionary *macros = [co.preprocessorMacros mutableCopy];
            macros[@"AMBIENT_DEPTH_CACHE"] = @1;
            const char *occlusion = getenv("WINMAC_METAL_AMBIENT_OCCLUSION_UNROLL");
            BOOL unrollOcclusion = occlusion ? !strcmp(occlusion, "1") : [device.name isEqualToString:@"Apple M2 Pro"];
            macros[@"AMBIENT_OCCLUSION_UNROLL"] = @(useShade && unrollOcclusion && !ambient_unroll_ao);
            co.preprocessorMacros = macros;
            id<MTLLibrary> cached = [device newLibraryWithSource:[NSString stringWithUTF8String:AMBIENT_SOURCE] options:co error:&e];
            id<MTLFunction> gather = [cached newFunctionWithName:names[3]];
            id<MTLFunction> raise = [cached newFunctionWithName:names[4]];
            id<MTLFunction> hold = [cached newFunctionWithName:names[6]];
            id<MTLFunction> hold_f = [cached newFunctionWithName:names[7]];
            if (gather && raise) {
                cached_gather = [device newComputePipelineStateWithFunction:gather error:&e];
                cached_raise = [device newComputePipelineStateWithFunction:raise error:&e];
                cached_hold = hold ? [device newComputePipelineStateWithFunction:hold error:&e] : nil;
                cached_hold_f = hold_f ? [device newComputePipelineStateWithFunction:hold_f error:&e] : nil;
                const char *wide = getenv("WINMAC_METAL_AMBIENT_CACHED_GROUPS");
                // Where the cached program takes fewer than 32x32 threads (896 on an M1 Max, #796), 16x48 keeps the cache.
                BOOL narrow = ambient_large_groups && cached_raise.maxTotalThreadsPerThreadgroup < 1024 && !(wide && !strcmp(wide, "0"));
                if (cached_raise && (narrow || (wide && !strcmp(wide, "1")))) {
                    MTLSize limit = device.maxThreadsPerThreadgroup;
                    BOOL supported = limit.width >= 16 && limit.height >= 48 && cached_raise.maxTotalThreadsPerThreadgroup >= 768;
                    cached_raise_threads = supported ? MTLSizeMake(16, 48, 1) : MTLSizeMake(8, 8, 1);
                }
                if (cached_gather && cached_raise &&
                    (cached_raise_threads.width || !ambient_large_groups || cached_raise.maxTotalThreadsPerThreadgroup >= 1024)) {
                    ambient_depth = [device newBufferWithLength:160 * 90 * 4 * sizeof(float) options:MTLResourceStorageModePrivate];
                    if (ambient_depth) make_resident(ambient_depth);
                }
            }
            if (!ambient_depth)
                fprintf(stderr, "winmac_metal: ambient depth cache unavailable, using original pipelines\n");
        }
    });
    return pass < 8 ? made[pass] : nil;
}
