//! External mod overlay bridge (`winmac_overlay_*` C ABI) over the native Metal backend.
//!
//! Mods running in the game process resolve four exported C functions from `winmac.exe`:
//! - `winmac_overlay_register(tick_fn, user) -> i32`
//! - `winmac_overlay_create_texture(w, h, rgba) -> u64`
//! - `winmac_overlay_destroy_texture(handle)`
//! - `winmac_overlay_submit(w, h, vtx, vtx_count, idx, idx_count, cmds, cmd_count)`
//!
//! Each frame right before `Call::Present`, registered callbacks run on the presenting
//! thread and submit straight-RGBA textures and textured/tinted triangles to bridge entry 35.

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Instant;

use super::bridge::{Call, ModOverlayArgs};

/// Per-frame callback registered by a mod (`void (*)(void* user, void* hwnd, uint32_t w, uint32_t h)`).
pub type TickFn = unsafe extern "C" fn(*mut c_void, *mut c_void, u32, u32);

/// Vertex layout matching the `winmac_overlay_*` ABI (20 bytes).
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Vert {
    pub x: f32,
    pub y: f32,
    pub u: f32,
    pub v: f32,
    pub rgba: u32,
}

/// Draw command layout matching the `winmac_overlay_*` ABI (40 bytes).
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Cmd {
    pub x1: f32,
    pub y1: f32,
    pub x2: f32,
    pub y2: f32,
    pub texture: u64,
    pub elems: u32,
    pub idx_offset: u32,
    pub vtx_offset: i32,
    pub pad: u32,
}

#[derive(Clone, Copy)]
struct Registered {
    cb: TickFn,
    user: usize,
}

static HOOKS: Mutex<Vec<Registered>> = Mutex::new(Vec::new());
/// True when the last `submit()` drew at least one command (e.g. ViceMenu / toast is visible).
/// When false (overlay idle / closed), `tick()` throttles to ~12.5 Hz (80 ms) so GDI/software
/// overlay polling doesn't stall the Metal present thread every frame during gameplay.
static LAST_SUBMIT_ACTIVE: AtomicBool = AtomicBool::new(false);
static LAST_TICK_US: AtomicU64 = AtomicU64::new(0);
static LAST_REPORT_US: AtomicU64 = AtomicU64::new(0);
static TICK_SUM_US: AtomicU64 = AtomicU64::new(0);
static TICK_MAX_US: AtomicU64 = AtomicU64::new(0);
static TICK_COUNT: AtomicU64 = AtomicU64::new(0);
static EPOCH: OnceLock<Instant> = OnceLock::new();

const IDLE_TICK_INTERVAL_US: u64 = 80_000;
const REPORT_INTERVAL_US: u64 = 30_000_000;

fn now_us() -> u64 {
    EPOCH.get_or_init(Instant::now).elapsed().as_micros() as u64
}

fn metal_selected() -> bool {
    if super::made().is_some() {
        return true;
    }
    // Metal is WinMac's default unless WINMAC_GPU explicitly chooses D3D12.
    match std::env::var("WINMAC_GPU") {
        Ok(v) => !v.eq_ignore_ascii_case("d3d12"),
        Err(_) => true,
    }
}

/// Registers a per-frame overlay callback. Returns `1` when Metal mode is active, `0` otherwise.
pub fn register(cb: Option<TickFn>, user: *mut c_void) -> i32 {
    if !metal_selected() {
        return 0;
    }
    let Some(cb) = cb else {
        return 0;
    };
    let mut hooks = HOOKS.lock().unwrap_or_else(|e| e.into_inner());
    let user_addr = user as usize;
    if !hooks.iter().any(|h| h.cb as usize == cb as usize && h.user == user_addr) {
        hooks.push(Registered { cb, user: user_addr });
    }
    tracing::info!("winmac_overlay: registered mod overlay callback ({} total)", hooks.len());
    1
}

/// Runs all registered overlay callbacks on the presenting thread right before `Call::Present`.
pub(crate) fn tick(hwnd: usize, w: u32, h: u32) {
    if w == 0 || h == 0 {
        return;
    }
    let snapshot: Vec<Registered> = {
        let hooks = HOOKS.lock().unwrap_or_else(|e| e.into_inner());
        if hooks.is_empty() {
            return;
        }
        hooks.clone()
    };
    let t0 = now_us();
    if !LAST_SUBMIT_ACTIVE.load(Ordering::Acquire) {
        let last = LAST_TICK_US.load(Ordering::Relaxed);
        if last != 0 && t0.saturating_sub(last) < IDLE_TICK_INTERVAL_US {
            return;
        }
    }
    LAST_TICK_US.store(t0, Ordering::Relaxed);

    for hook in snapshot {
        // SAFETY: Callback and user pointer were supplied by the loaded mod via `winmac_overlay_register`.
        unsafe { (hook.cb)(hook.user as *mut c_void, hwnd as *mut c_void, w, h) };
    }

    let dt = now_us().saturating_sub(t0);
    TICK_SUM_US.fetch_add(dt, Ordering::Relaxed);
    TICK_MAX_US.fetch_max(dt, Ordering::Relaxed);
    let n = TICK_COUNT.fetch_add(1, Ordering::Relaxed) + 1;
    let last_rep = LAST_REPORT_US.load(Ordering::Relaxed);
    if t0.saturating_sub(last_rep) >= REPORT_INTERVAL_US
        && LAST_REPORT_US
            .compare_exchange(last_rep, t0, Ordering::Relaxed, Ordering::Relaxed)
            .is_ok()
    {
        let sum = TICK_SUM_US.swap(0, Ordering::Relaxed);
        let peak = TICK_MAX_US.swap(0, Ordering::Relaxed);
        let cnt = TICK_COUNT.swap(0, Ordering::Relaxed).max(n.min(1));
        if cnt > 0 && (sum / cnt >= 1500 || peak >= 5000) {
            tracing::info!(
                ticks = cnt,
                avg_ms = format_args!("{:.2}", (sum as f64 / cnt as f64) / 1000.0),
                peak_ms = format_args!("{:.2}", peak as f64 / 1000.0),
                active = LAST_SUBMIT_ACTIVE.load(Ordering::Relaxed),
                "winmac_overlay: mod overlay tick timing (last 30s)"
            );
        }
    }
}

/// Uploads a straight RGBA8 texture to the Metal bridge and returns its handle (`0` on failure).
pub fn create_texture(w: u32, h: u32, rgba: *const u8) -> u64 {
    if w == 0 || h == 0 || rgba.is_null() {
        return 0;
    }
    let Some(m) = super::made() else {
        return 0;
    };
    let mut args = ModOverlayArgs {
        op: 1,
        w: u64::from(w),
        h: u64::from(h),
        ptr1: rgba as u64,
        ..Default::default()
    };
    // SAFETY: `ModOverlayArgs` matches `mod_overlay_args` in `mod-overlay.h`; `rgba` is read synchronously.
    unsafe { m.bridge.call(Call::ModOverlay, &mut args) };
    args.handle
}

/// Destroys a previously created overlay texture handle.
pub fn destroy_texture(handle: u64) {
    if handle == 0 {
        return;
    }
    let active = cmd_count > 0 && !cmds.is_null() && vtx_count > 0 && idx_count > 0;
    let was_active = LAST_SUBMIT_ACTIVE.swap(active, Ordering::Release);
    // When idle and already cleared, skip redundant bridge calls on every empty tick.
    if !active && !was_active {
        return;
    }
    let Some(m) = super::made() else {
        return;
    };
    let mut args = ModOverlayArgs {
        op: 2,
        handle,
        ..Default::default()
    };
    // SAFETY: `ModOverlayArgs` matches `mod_overlay_args` in `mod-overlay.h`.
    unsafe { m.bridge.call(Call::ModOverlay, &mut args) };
}

/// Submits the current frame's overlay vertices, indices, and draw commands (`cmd_count == 0` clears).
pub fn submit(
    w: f32,
    h: f32,
    vtx: *const Vert,
    vtx_count: u32,
    idx: *const u16,
    idx_count: u32,
    cmds: *const Cmd,
    cmd_count: u32,
) {
    let active = cmd_count > 0 && !cmds.is_null() && vtx_count > 0 && idx_count > 0;
    let was_active = LAST_SUBMIT_ACTIVE.swap(active, Ordering::Release);
    // When idle and already cleared, skip redundant bridge calls on every empty tick.
    if !active && !was_active {
        return;
    }
    let Some(m) = super::made() else {
        return;
    };
    let mut args = ModOverlayArgs {
        op: 3,
        w: u64::from(w.to_bits()),
        h: u64::from(h.to_bits()),
        ptr1: vtx as u64,
        count1: u64::from(vtx_count),
        ptr2: idx as u64,
        count2: u64::from(idx_count),
        ptr3: cmds as u64,
        count3: u64::from(cmd_count),
        ..Default::default()
    };
    // SAFETY: `ModOverlayArgs` matches `mod_overlay_args` in `mod-overlay.h`; buffers are copied synchronously.
    unsafe { m.bridge.call(Call::ModOverlay, &mut args) };
}
