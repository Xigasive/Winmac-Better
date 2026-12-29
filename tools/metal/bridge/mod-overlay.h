// Entry 35 (`mod_overlay_call`): mod overlay textures and triangle draw list over Metal presents.
// Supports the standard `winmac_overlay_*` C ABI (`register`, `create_texture`, `destroy_texture`, `submit`).
// When no mod has submitted commands, draw functions exit on a single relaxed atomic load (zero overhead).

enum {
    MOD_OV_MAX_TEX = 64,
    MOD_OV_MAX_VTX = 65536,
    MOD_OV_MAX_IDX = 196608,
    MOD_OV_MAX_CMD = 512,
    MOD_OV_RING_SLOTS = 3,
};

struct mod_ov_vert {
    float x, y, u, v;
    uint32_t rgba;
};

struct mod_ov_cmd {
    float x1, y1, x2, y2;
    uint64_t texture;
    uint32_t elems, idx_offset;
    int32_t vtx_offset;
    uint32_t pad;
};

struct mod_ov_uniform {
    float inv_w, inv_h;
    uint32_t idx_offset;
    int32_t vtx_offset;
    uint32_t has_tex, pad0, pad1, pad2;
};

struct mod_overlay_args {
    u64 op;      // 1 = create_tex, 2 = destroy_tex, 3 = submit
    u64 handle;  // in/out texture handle
    u64 w;       // create: width; submit: vp_w (f32 bits)
    u64 h;       // create: height; submit: vp_h (f32 bits)
    u64 ptr1;    // create: rgba ptr; submit: vtx ptr
    u64 count1;  // submit: vtx_count
    u64 ptr2;    // submit: idx ptr
    u64 count2;  // submit: idx_count
    u64 ptr3;    // submit: cmds ptr
    u64 count3;  // submit: cmd_count
};

static os_unfair_lock mod_ov_lock = OS_UNFAIR_LOCK_INIT;
static id<MTLTexture> mod_ov_tex[MOD_OV_MAX_TEX];
static uint32_t mod_ov_gen[MOD_OV_MAX_TEX];
static uint32_t mod_ov_next_gen = 1;

// Persistent triple-buffered vertex/index ring: avoids per-frame MTLBuffer creation
// and Metal 4 residency set churn on the present thread.
static id<MTLBuffer> mod_ov_vring[MOD_OV_RING_SLOTS];
static id<MTLBuffer> mod_ov_iring[MOD_OV_RING_SLOTS];
static size_t mod_ov_vcap[MOD_OV_RING_SLOTS];
static size_t mod_ov_icap[MOD_OV_RING_SLOTS];
static uint32_t mod_ov_ring_slot = 0;

static id<MTLBuffer> mod_ov_vbuf;
static id<MTLBuffer> mod_ov_ibuf;
static uint32_t mod_ov_vtx_count;
static uint32_t mod_ov_idx_count;
static float mod_ov_vp_w, mod_ov_vp_h;
static uint32_t mod_ov_cmd_count;
static struct mod_ov_cmd mod_ov_cmds[MOD_OV_MAX_CMD];
static _Atomic int mod_ov_active = 0;

static size_t mod_ov_align_cap(size_t need, size_t min_cap)
{
    size_t cap = need < min_cap ? min_cap : need;
    return (cap + 4095u) & ~(size_t)4095u;
}

static id<MTLTexture> mod_ov_lookup_locked(uint64_t handle)
{
    if (!handle) return nil;
    uint32_t slot = (uint32_t)((handle & 0xFFFFu) - 1u);
    uint32_t gen = (uint32_t)(handle >> 16);
    if (slot >= MOD_OV_MAX_TEX || !gen || mod_ov_gen[slot] != gen) return nil;
    return mod_ov_tex[slot];
}

static NTSTATUS mod_overlay_call(void *p)
{
    struct mod_overlay_args *a = p;
    @autoreleasepool {
        if (a->op == 1) {
            // Create straight RGBA8 texture.
            a->handle = 0;
            if (!device || !a->w || !a->h || a->w > 8192 || a->h > 8192 || !a->ptr1) return 0;
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         width:(NSUInteger)a->w
                                                                                        height:(NSUInteger)a->h
                                                                                     mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead;
            d.storageMode = MTLStorageModeShared;
            id<MTLTexture> t = [device newTextureWithDescriptor:d];
            if (!t) return 0;
            [t replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)a->w, (NSUInteger)a->h)
                 mipmapLevel:0
                   withBytes:(const void *)(uintptr_t)a->ptr1
                 bytesPerRow:(NSUInteger)a->w * 4u];
            make_resident(t);
            uint64_t out = 0;
            os_unfair_lock_lock(&mod_ov_lock);
            for (uint32_t i = 0; i < MOD_OV_MAX_TEX; i++) {
                if (!mod_ov_tex[i]) {
                    uint32_t g = mod_ov_next_gen++;
                    if (g == 0) g = mod_ov_next_gen++;
                    mod_ov_tex[i] = t;
                    mod_ov_gen[i] = g;
                    out = ((uint64_t)g << 16) | (uint64_t)(i + 1u);
                    break;
                }
            }
            os_unfair_lock_unlock(&mod_ov_lock);
            if (!out) {
                defer_unresident(t);
            }
            a->handle = out;
        } else if (a->op == 2) {
            // Destroy texture handle.
            id<MTLTexture> old = nil;
            os_unfair_lock_lock(&mod_ov_lock);
            uint64_t h = a->handle;
            if (h) {
                uint32_t slot = (uint32_t)((h & 0xFFFFu) - 1u);
                uint32_t gen = (uint32_t)(h >> 16);
                if (slot < MOD_OV_MAX_TEX && gen && mod_ov_gen[slot] == gen) {
                    old = mod_ov_tex[slot];
                    mod_ov_tex[slot] = nil;
                    mod_ov_gen[slot] = 0;
                }
            }
            os_unfair_lock_unlock(&mod_ov_lock);
            if (old) defer_unresident(old);
        } else if (a->op == 3) {
            // Submit vertex/index/command list (cmd_count == 0 clears the overlay without churning buffers).
            if (a->count3 == 0 || !a->ptr3 || !a->ptr1 || !a->ptr2 || !a->count1 || !a->count2 || !device) {
                os_unfair_lock_lock(&mod_ov_lock);
                mod_ov_vtx_count = 0;
                mod_ov_idx_count = 0;
                mod_ov_cmd_count = 0;
                atomic_store_explicit(&mod_ov_active, 0, memory_order_release);
                os_unfair_lock_unlock(&mod_ov_lock);
                return 0;
            }
            uint32_t vc = a->count1 > MOD_OV_MAX_VTX ? MOD_OV_MAX_VTX : (uint32_t)a->count1;
            uint32_t ic = a->count2 > MOD_OV_MAX_IDX ? MOD_OV_MAX_IDX : (uint32_t)a->count2;
            uint32_t cc = a->count3 > MOD_OV_MAX_CMD ? MOD_OV_MAX_CMD : (uint32_t)a->count3;
            uint32_t wb = (uint32_t)a->w, hb = (uint32_t)a->h;
            float vw = 0.0f, vh = 0.0f;
            memcpy(&vw, &wb, sizeof(float));
            memcpy(&vh, &hb, sizeof(float));
            if (!(vw > 0.0f && vh > 0.0f)) return 0;

            size_t vbytes = (size_t)vc * sizeof(struct mod_ov_vert);
            size_t ibytes = (size_t)ic * sizeof(uint16_t);
            uint32_t slot = mod_ov_ring_slot;
            mod_ov_ring_slot = (slot + 1u) % MOD_OV_RING_SLOTS;

            id<MTLBuffer> old_v = nil, old_i = nil;
            id<MTLBuffer> vb = mod_ov_vring[slot];
            if (!vb || mod_ov_vcap[slot] < vbytes) {
                size_t cap = mod_ov_align_cap(vbytes, 64u * 1024u);
                id<MTLBuffer> fresh = [device newBufferWithLength:cap options:MTLResourceStorageModeShared];
                if (!fresh) return 0;
                make_resident(fresh);
                old_v = vb;
                vb = fresh;
                mod_ov_vring[slot] = vb;
                mod_ov_vcap[slot] = cap;
            }
            id<MTLBuffer> ib = mod_ov_iring[slot];
            if (!ib || mod_ov_icap[slot] < ibytes) {
                size_t cap = mod_ov_align_cap(ibytes, 32u * 1024u);
                id<MTLBuffer> fresh = [device newBufferWithLength:cap options:MTLResourceStorageModeShared];
                if (!fresh) return 0;
                make_resident(fresh);
                old_i = ib;
                ib = fresh;
                mod_ov_iring[slot] = ib;
                mod_ov_icap[slot] = cap;
            }

            memcpy([vb contents], (const void *)(uintptr_t)a->ptr1, vbytes);
            memcpy([ib contents], (const void *)(uintptr_t)a->ptr2, ibytes);

            os_unfair_lock_lock(&mod_ov_lock);
            mod_ov_vbuf = vb;
            mod_ov_ibuf = ib;
            mod_ov_vtx_count = vc;
            mod_ov_idx_count = ic;
            mod_ov_vp_w = vw;
            mod_ov_vp_h = vh;
            mod_ov_cmd_count = cc;
            memcpy(mod_ov_cmds, (const void *)(uintptr_t)a->ptr3, (size_t)cc * sizeof(struct mod_ov_cmd));
            atomic_store_explicit(&mod_ov_active, 1, memory_order_release);
            os_unfair_lock_unlock(&mod_ov_lock);
            if (old_v) defer_unresident(old_v);
            if (old_i) defer_unresident(old_i);
        }
    }
    return 0;
}

static void draw_mod_overlay(id<MTLRenderCommandEncoder> encoder, MTLViewport viewport)
{
    if (!mod_overlay_pipeline || !atomic_load_explicit(&mod_ov_active, memory_order_acquire)) return;
    id<MTLBuffer> vb = nil, ib = nil;
    uint32_t vc = 0, ic = 0, cc = 0;
    float vw = 0.0f, vh = 0.0f;
    struct mod_ov_cmd cmds[MOD_OV_MAX_CMD];
    id<MTLTexture> texs[MOD_OV_MAX_CMD];
    os_unfair_lock_lock(&mod_ov_lock);
    vb = mod_ov_vbuf;
    ib = mod_ov_ibuf;
    vc = mod_ov_vtx_count;
    ic = mod_ov_idx_count;
    vw = mod_ov_vp_w;
    vh = mod_ov_vp_h;
    cc = mod_ov_cmd_count;
    if (vb && ib && cc > 0 && vw > 0.0f && vh > 0.0f) {
        memcpy(cmds, mod_ov_cmds, (size_t)cc * sizeof(struct mod_ov_cmd));
        for (uint32_t i = 0; i < cc; i++) texs[i] = mod_ov_lookup_locked(cmds[i].texture);
    } else {
        cc = 0;
    }
    os_unfair_lock_unlock(&mod_ov_lock);
    if (!cc) return;

    MTLScissorRect full = {
        (NSUInteger)viewport.originX, (NSUInteger)viewport.originY,
        (NSUInteger)viewport.width, (NSUInteger)viewport.height
    };
    float sx = (float)viewport.width / vw;
    float sy = (float)viewport.height / vh;
    [encoder setRenderPipelineState:mod_overlay_pipeline];
    [encoder setVertexBuffer:vb offset:0 atIndex:0];
    [encoder setVertexBuffer:ib offset:0 atIndex:1];
    for (uint32_t i = 0; i < cc; i++) {
        const struct mod_ov_cmd *c = &cmds[i];
        if (!c->elems || c->idx_offset >= ic || c->elems > ic - c->idx_offset || vc == 0) continue;
        float cx1 = fmaxf(0.0f, c->x1 * sx);
        float cy1 = fmaxf(0.0f, c->y1 * sy);
        float cx2 = fminf((float)viewport.width, c->x2 * sx);
        float cy2 = fminf((float)viewport.height, c->y2 * sy);
        if (cx2 <= cx1 || cy2 <= cy1) continue;
        MTLScissorRect sc = {
            (NSUInteger)(viewport.originX + floorf(cx1)),
            (NSUInteger)(viewport.originY + floorf(cy1)),
            (NSUInteger)fmaxf(1.0f, ceilf(cx2 - cx1)),
            (NSUInteger)fmaxf(1.0f, ceilf(cy2 - cy1)),
        };
        if (sc.x >= full.x + full.width || sc.y >= full.y + full.height) continue;
        if (sc.x + sc.width > full.x + full.width) sc.width = full.x + full.width - sc.x;
        if (sc.y + sc.height > full.y + full.height) sc.height = full.y + full.height - sc.y;
        [encoder setScissorRect:sc];
        struct mod_ov_uniform u = { 1.0f / vw, 1.0f / vh, c->idx_offset, c->vtx_offset, texs[i] ? 1u : 0u, 0u, 0u, 0u };
        [encoder setVertexBytes:&u length:sizeof(u) atIndex:2];
        [encoder setFragmentBytes:&u length:sizeof(u) atIndex:2];
        if (texs[i]) [encoder setFragmentTexture:texs[i] atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:c->elems];
    }
    [encoder setScissorRect:full];
}
