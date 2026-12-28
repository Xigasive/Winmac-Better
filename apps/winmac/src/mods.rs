//! Opt-in native mod loader for `.dll` and `.asi` plugins via `LoadLibraryW`.
//!
//! Covered by `NOTICE` for earlier GPL-3.0-or-later sources.
//! Opt-in on macOS: set `WINMAC_MODS=1` (loads from `mods/` beside the
//! executable) or `WINMAC_MODS_DIR=<path>`.
//!
//! Before calling `LoadLibraryW`, WinMac inspects each plugin's PE header and
//! import directory:
//! - Under Native ARM64EC (`arm64ec-pc-windows-msvc`), known x86_64 host-hook
//!   mods (`vicehook.dll`, `kerosene.asi` — which patch x86_64 `jmp rel32`
//!   bytes over ARM64 code and crash with `0xc000001d`) and plugins importing
//!   `winhttp.dll` (which crash ARM64EC Wine in `rpcrt4.dll`/`secur32.dll`) are
//!   skipped with a clear warning recommending Rosetta 2 unless
//!   `WINMAC_MODS_FORCE_ARM64=1` is set.
//! - Under Rosetta 2 (`x86_64`), ARM64/ARM64EC plugins and 32-bit x86 plugins
//!   are skipped cleanly instead of failing inside `LoadLibraryW`.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

/// Plugin hosts that load the `.asi` files beside them themselves.
const ASI_HOSTS: &[&str] = &["vicehook.dll"];

/// Support runtime shims deployed alongside patched mods (loaded via IAT, not as standalone plugins).
const HELPER_SHIMS: &[&str] = &["wm_arm64_guard.dll", "wm_winhttp_stub.dll"];

/// Known x86_64 hook plugins that write x86_64 `jmp rel32` (0xE9) patches over
/// host code, crashing immediately with `0xc000001d` under ARM64EC.
const KNOWN_X64_HOOK_MODS: &[&str] = &["vicehook.dll", "kerosene.asi"];

/// PE COFF `Machine` architecture of a `.dll` or `.asi` plugin.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PeArch {
    X86,
    X86_64,
    Arm64,
    Arm64Ec,
    Other(u16),
}

impl PeArch {
    fn label(self) -> &'static str {
        match self {
            PeArch::X86 => "x86 (32-bit)",
            PeArch::X86_64 => "x86_64",
            PeArch::Arm64 => "ARM64",
            PeArch::Arm64Ec => "ARM64EC",
            PeArch::Other(_) => "unknown",
        }
    }
}

/// Summary extracted from a plugin's PE header, export table, and import table.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct PeInfo {
    pub(crate) arch: PeArch,
    pub(crate) imports_winhttp: bool,
    pub(crate) arm64ec_safe: bool,
}

/// Compatibility verdict for one mod against the running `winmac.exe` host.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Compat {
    Ok,
    Warn(String),
    Skip(String),
}

/// What happened to one mod file in [`load_folders`].
#[derive(Debug, PartialEq, Eq)]
enum ModEvent {
    /// Loaded.
    Loaded(PathBuf),
    /// Loaded after printing a compatibility warning.
    Warned(PathBuf, String),
    /// Skipped before `LoadLibraryW` because it is incompatible with the host runtime.
    Skipped(PathBuf, String),
    /// `LoadLibraryW` failed with this Windows error.
    Failed(PathBuf, u32),
    /// An `.asi` beside a plugin host that loaded: the host loads it.
    LeftToHost { asi: PathBuf, host: PathBuf },
}

fn read_u16_le(bytes: &[u8], off: usize) -> Option<u16> {
    let slice: [u8; 2] = bytes.get(off..off + 2)?.try_into().ok()?;
    Some(u16::from_le_bytes(slice))
}

fn read_u32_le(bytes: &[u8], off: usize) -> Option<u32> {
    let slice: [u8; 4] = bytes.get(off..off + 4)?.try_into().ok()?;
    Some(u32::from_le_bytes(slice))
}

/// Converts a PE RVA to a file offset using the section table.
fn rva_to_offset(bytes: &[u8], sec_table: usize, num_sections: usize, rva: u32) -> Option<usize> {
    for i in 0..num_sections {
        let off = sec_table.checked_add(i.checked_mul(40)?)?;
        let virt_size = read_u32_le(bytes, off + 8)?;
        let virt_addr = read_u32_le(bytes, off + 12)?;
        let raw_size = read_u32_le(bytes, off + 16)?;
        let raw_ptr = read_u32_le(bytes, off + 20)?;
        let span = virt_size.max(raw_size);
        if rva >= virt_addr && rva < virt_addr.saturating_add(span) {
            let delta = rva - virt_addr;
            if delta < raw_size {
                return (raw_ptr as usize).checked_add(delta as usize);
            }
        }
    }
    None
}

/// Reads the PE COFF machine type and scans the import directory for `winhttp.dll`.
pub(crate) fn inspect_pe(bytes: &[u8]) -> Option<PeInfo> {
    if bytes.len() < 0x40 || &bytes[0..2] != b"MZ" {
        return None;
    }
    let pe_off = read_u32_le(bytes, 0x3C)? as usize;
    if bytes.get(pe_off..pe_off + 4)? != b"PE\0\0" {
        return None;
    }
    let coff = pe_off + 4;
    let machine = read_u16_le(bytes, coff)?;
    let num_sections = read_u16_le(bytes, coff + 2)? as usize;
    let opt_size = read_u16_le(bytes, coff + 16)? as usize;
    let opt = coff + 20;
    let sec_table = opt.checked_add(opt_size)?;

    let mut arch = match machine {
        0x014C => PeArch::X86,
        0x8664 => PeArch::X86_64,
        0xAA64 => PeArch::Arm64,
        0xA641 => PeArch::Arm64Ec,
        other => PeArch::Other(other),
    };

    let mut imports_winhttp = false;
    let mut arm64ec_safe = false;
    if opt_size >= 2 {
        let magic = read_u16_le(bytes, opt)?;
        // DataDirectory[0] (Export), [1] (Import), [10] (LoadConfig for ARM64EC CHPEMetadataPointer).
        let dd_base = match magic {
            0x10B => Some(96),
            0x20B => Some(112),
            _ => None,
        };
        if let Some(base) = dd_base {
            if magic == 0x20B && arch == PeArch::X86_64 && opt_size >= base + 10 * 8 + 8 {
                let lc_rva = read_u32_le(bytes, opt + base + 10 * 8).unwrap_or(0);
                if lc_rva != 0
                    && let Some(lc_off) = rva_to_offset(bytes, sec_table, num_sections, lc_rva)
                {
                    let lc_size = read_u32_le(bytes, lc_off).unwrap_or(0);
                    if lc_size >= 0xD0 {
                        let lo = read_u32_le(bytes, lc_off + 0xC8).unwrap_or(0);
                        let hi = read_u32_le(bytes, lc_off + 0xCC).unwrap_or(0);
                        if lo != 0 || hi != 0 {
                            arch = PeArch::Arm64Ec;
                        }
                    }
                }
            }
            if opt_size >= base + 8 {
                let exp_rva = read_u32_le(bytes, opt + base).unwrap_or(0);
                if exp_rva != 0
                    && let Some(exp_off) = rva_to_offset(bytes, sec_table, num_sections, exp_rva)
                {
                    let num_names = read_u32_le(bytes, exp_off + 24).unwrap_or(0).min(2048) as usize;
                    let names_rva = read_u32_le(bytes, exp_off + 32).unwrap_or(0);
                    if let Some(names_off) = rva_to_offset(bytes, sec_table, num_sections, names_rva) {
                        for i in 0..num_names {
                            let Some(name_rva) = read_u32_le(bytes, names_off + i * 4) else { break };
                            if let Some(name_off) = rva_to_offset(bytes, sec_table, num_sections, name_rva)
                                && let Some(tail) = bytes.get(name_off..)
                            {
                                let end = tail.iter().position(|&b| b == 0).unwrap_or(tail.len().min(128));
                                if let Ok(sym) = std::str::from_utf8(&tail[..end])
                                    && matches!(sym, "vicehook_arm64ec_safe" | "winmac_arm64ec_safe")
                                {
                                    arm64ec_safe = true;
                                    break;
                                }
                            }
                        }
                    }
                }
            }
            let rel = base + 8;
            if opt_size >= rel + 8 {
                let import_rva = read_u32_le(bytes, opt + rel).unwrap_or(0);
                if import_rva != 0
                    && let Some(mut desc_off) = rva_to_offset(bytes, sec_table, num_sections, import_rva)
                {
                    // Cap at 512 descriptors to stay bounded even on malformed PE files.
                    for _ in 0..512 {
                        let Some(name_rva) = read_u32_le(bytes, desc_off + 12) else { break };
                        let orig_thunk = read_u32_le(bytes, desc_off).unwrap_or(0);
                        let first_thunk = read_u32_le(bytes, desc_off + 16).unwrap_or(0);
                        if name_rva == 0 && orig_thunk == 0 && first_thunk == 0 {
                            break;
                        }
                        if name_rva != 0
                            && let Some(name_off) = rva_to_offset(bytes, sec_table, num_sections, name_rva)
                            && let Some(tail) = bytes.get(name_off..)
                        {
                            let end = tail.iter().position(|&b| b == 0).unwrap_or(tail.len().min(256));
                            if let Ok(dll_name) = std::str::from_utf8(&tail[..end])
                                && dll_name.eq_ignore_ascii_case("winhttp.dll")
                            {
                                imports_winhttp = true;
                                break;
                            }
                        }
                        desc_off = desc_off.saturating_add(20);
                    }
                }
            }
        }
    }

    Some(PeInfo { arch, imports_winhttp, arm64ec_safe })
}

fn inspect_pe_file(path: &Path) -> Option<PeInfo> {
    let bytes = std::fs::read(path).ok()?;
    inspect_pe(&bytes)
}

/// Whether the running `winmac.exe` is an ARM64 / ARM64EC binary rather than x86_64 (Rosetta 2).
fn host_is_arm64() -> bool {
    if cfg!(target_arch = "aarch64") {
        return true;
    }
    if let Ok(exe) = std::env::current_exe()
        && let Some(info) = inspect_pe_file(&exe)
    {
        return matches!(info.arch, PeArch::Arm64 | PeArch::Arm64Ec);
    }
    false
}

fn force_arm64_mods() -> bool {
    std::env::var("WINMAC_MODS_FORCE_ARM64")
        .ok()
        .is_some_and(|v| matches!(v.trim(), "1" | "on" | "true"))
}

fn check_compat(path: &Path, pe: Option<PeInfo>, host_arm64: bool, force_arm64: bool) -> Compat {
    let Some(pe) = pe else {
        return Compat::Ok;
    };
    let lower_name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();

    if pe.arch == PeArch::X86 {
        return Compat::Skip("32-bit x86 plugin cannot load into 64-bit winmac.exe".to_owned());
    }

    if host_arm64 {
        if pe.arm64ec_safe {
            return Compat::Ok;
        }
        if !force_arm64 {
            if pe.imports_winhttp {
                return Compat::Skip(
                    "imports winhttp.dll (crashes ARM64EC Wine in rpcrt4.dll/secur32.dll); switch Runtime to Rosetta 2 in WinMac.app or set WINMAC_MODS_FORCE_ARM64=1".to_owned(),
                );
            }
            if pe.arch == PeArch::X86_64 && KNOWN_X64_HOOK_MODS.contains(&lower_name.as_str()) {
                return Compat::Skip(
                    "x86_64 hook plugin writes x86_64 jmp bytes over ARM64EC code (0xc000001d); switch Runtime to Rosetta 2 in WinMac.app or set WINMAC_MODS_FORCE_ARM64=1".to_owned(),
                );
            }
        }
        if pe.arch == PeArch::X86_64 {
            return Compat::Warn(
                "x86_64 plugin under Native ARM64EC: data-patch mods may work, but hook-based mods require Rosetta 2"
                    .to_owned(),
            );
        }
        Compat::Ok
    } else {
        if matches!(pe.arch, PeArch::Arm64 | PeArch::Arm64Ec) {
            return Compat::Skip(format!(
                "{} plugin cannot load under x86_64 (Rosetta 2) winmac.exe; switch Runtime to Native ARM64",
                pe.arch.label()
            ));
        }
        Compat::Ok
    }
}

#[cfg(windows)]
fn load_library(path: &Path) -> Result<(), u32> {
    use std::os::windows::ffi::OsStrExt;
    const LOAD_WITH_ALTERED_SEARCH_PATH: u32 = 0x0000_0008;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LoadLibraryExW(
            name: *const u16,
            file: *mut std::ffi::c_void,
            flags: u32,
        ) -> *mut std::ffi::c_void;
        fn GetLastError() -> u32;
    }
    let wide: Vec<u16> = path.as_os_str().encode_wide().chain(std::iter::once(0)).collect();
    // SAFETY: NUL-terminated UTF-16 absolute path; LOAD_WITH_ALTERED_SEARCH_PATH lets
    // patched plugins resolve companion DLLs (e.g. wm_arm64_guard.dll, ViceHook.dll)
    // located in the same mods/ folder instead of failing with ERROR_MOD_NOT_FOUND (126).
    let handle = unsafe { LoadLibraryExW(wide.as_ptr(), std::ptr::null_mut(), LOAD_WITH_ALTERED_SEARCH_PATH) };
    if handle.is_null() {
        // SAFETY: plain query of this thread's last error.
        Err(unsafe { GetLastError() })
    } else {
        Ok(())
    }
}

#[cfg(not(windows))]
fn load_library(_path: &Path) -> Result<(), u32> {
    Err(0)
}

fn has_ext(path: &Path, ext: &str) -> bool {
    path.extension().is_some_and(|e| e.eq_ignore_ascii_case(ext))
}

fn load_folders(
    folders: Vec<Vec<PathBuf>>,
    mut inspect: impl FnMut(&Path) -> Option<PeInfo>,
    host_arm64: bool,
    force_arm64: bool,
    mut load: impl FnMut(&Path) -> Result<(), u32>,
    mut event: impl FnMut(ModEvent),
) {
    let lower = |p: &Path| p.file_name().map(|n| n.to_string_lossy().to_ascii_lowercase());
    let mut seen: HashSet<String> = HashSet::new();
    let mut load_one = |path: PathBuf,
                        inspect: &mut dyn FnMut(&Path) -> Option<PeInfo>,
                        load: &mut dyn FnMut(&Path) -> Result<(), u32>,
                        event: &mut dyn FnMut(ModEvent)| -> bool {
        match check_compat(&path, inspect(&path), host_arm64, force_arm64) {
            Compat::Skip(reason) => {
                event(ModEvent::Skipped(path, reason));
                return false;
            }
            Compat::Warn(reason) => {
                event(ModEvent::Warned(path.clone(), reason));
            }
            Compat::Ok => {}
        }
        match load(&path) {
            Ok(()) => {
                event(ModEvent::Loaded(path));
                true
            }
            Err(code) => {
                event(ModEvent::Failed(path, code));
                false
            }
        }
    };
    for mut files in folders {
        files.sort_by(|a, b| lower(a).cmp(&lower(b)).then_with(|| a.cmp(b)));
        // Pre-load runtime helper shims first (e.g. wm_arm64_guard.dll, wm_winhttp_stub.dll)
        // so patched .dll/.asi plugins and plugin hosts always find them already in memory.
        for path in &files {
            if let Some(name) = lower(path)
                && HELPER_SHIMS.contains(&name.as_str())
                && seen.insert(name)
            {
                match load(path) {
                    Ok(()) => tracing::info!(path = %path.display(), "mods: preloaded runtime shim"),
                    Err(code) => tracing::warn!(path = %path.display(), code, "mods: failed to preload runtime shim"),
                }
            }
        }
        let host = files
            .iter()
            .find(|p| lower(p).is_some_and(|n| ASI_HOSTS.contains(&n.as_str()) && !seen.contains(&n)))
            .cloned();
        let mut waiting: Vec<PathBuf> = Vec::new();
        let mut host_loaded = false;
        for path in files {
            let Some(name) = lower(&path) else { continue };
            if HELPER_SHIMS.contains(&name.as_str()) {
                continue;
            }
            if !seen.insert(name) {
                continue;
            }
            if host.is_some() && has_ext(&path, "asi") {
                waiting.push(path);
            } else if host.as_ref() == Some(&path) {
                host_loaded = load_one(path, &mut inspect, &mut load, &mut event);
            } else {
                load_one(path, &mut inspect, &mut load, &mut event);
            }
        }
        for asi in waiting {
            match &host {
                Some(host) if host_loaded => event(ModEvent::LeftToHost { asi, host: host.clone() }),
                _ => {
                    load_one(asi, &mut inspect, &mut load, &mut event);
                }
            }
        }
    }
}

fn mod_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(dir) = std::env::var_os("WINMAC_MODS_DIR").filter(|v| !v.is_empty()) {
        dirs.push(PathBuf::from(dir));
    }
    if std::env::var("WINMAC_MODS").is_ok_and(|v| matches!(v.trim(), "1" | "on" | "true"))
        && let Some(dir) = std::env::current_exe().ok().and_then(|exe| exe.parent().map(|d| d.join("mods")))
        && !dirs.contains(&dir)
    {
        dirs.push(dir);
    }
    dirs
}

fn discover_dir(dir: &Path) -> Option<Vec<PathBuf>> {
    let entries = std::fs::read_dir(dir).ok()?;
    let mut files = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_file() && (has_ext(&path, "dll") || has_ext(&path, "asi")) {
            files.push(path);
        }
    }
    Some(files)
}

/// Loads `.dll` and `.asi` plugins when `WINMAC_MODS=1` or `WINMAC_MODS_DIR` is set.
pub fn load_mods() {
    let dirs = mod_dirs();
    if dirs.is_empty() {
        return;
    }
    let arm64 = host_is_arm64();
    let force = force_arm64_mods();
    let folders: Vec<Vec<PathBuf>> = dirs.iter().filter_map(|dir| discover_dir(dir)).collect();
    load_folders(folders, inspect_pe_file, arm64, force, load_library, |ev| match ev {
        ModEvent::Loaded(path) => {
            println!("mod            loaded {}", path.display());
            tracing::info!(path = %path.display(), host_arm64 = arm64, "mods: loaded");
        }
        ModEvent::Warned(path, reason) => {
            println!("mod            warning {}: {reason}", path.display());
            tracing::warn!(path = %path.display(), %reason, "mods: compatibility warning");
        }
        ModEvent::Skipped(path, reason) => {
            println!("mod            skipped {}: {reason}", path.display());
            tracing::warn!(path = %path.display(), %reason, "mods: skipped incompatible plugin");
        }
        ModEvent::Failed(path, code) => {
            tracing::warn!(path = %path.display(), code, "mods: LoadLibraryW failed");
        }
        ModEvent::LeftToHost { asi, host } => {
            tracing::info!(
                asi = %asi.display(),
                host = %host.display(),
                "mods: deferred .asi to plugin host"
            );
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn synthetic_pe(machine: u16, import_dll: Option<&str>) -> Vec<u8> {
        let mut buf = vec![0u8; 0x600];
        buf[0..2].copy_from_slice(b"MZ");
        let pe_off = 0x80usize;
        buf[0x3C..0x40].copy_from_slice(&(pe_off as u32).to_le_bytes());
        buf[pe_off..pe_off + 4].copy_from_slice(b"PE\0\0");
        let coff = pe_off + 4;
        buf[coff..coff + 2].copy_from_slice(&machine.to_le_bytes());
        buf[coff + 2..coff + 4].copy_from_slice(&1u16.to_le_bytes()); // 1 section
        let opt_size: u16 = 0xF0; // PE32+ optional header with 16 data dirs
        buf[coff + 16..coff + 18].copy_from_slice(&opt_size.to_le_bytes());
        let opt = coff + 20;
        buf[opt..opt + 2].copy_from_slice(&0x20Bu16.to_le_bytes()); // PE32+
        if import_dll.is_some() {
            buf[opt + 120..opt + 124].copy_from_slice(&0x1000u32.to_le_bytes()); // import RVA
            buf[opt + 124..opt + 128].copy_from_slice(&40u32.to_le_bytes());
        }
        let sec = opt + opt_size as usize;
        buf[sec..sec + 6].copy_from_slice(b".rdata");
        buf[sec + 8..sec + 12].copy_from_slice(&0x200u32.to_le_bytes()); // VirtualSize
        buf[sec + 12..sec + 16].copy_from_slice(&0x1000u32.to_le_bytes()); // VirtualAddress
        buf[sec + 16..sec + 20].copy_from_slice(&0x200u32.to_le_bytes()); // SizeOfRawData
        buf[sec + 20..sec + 24].copy_from_slice(&0x400u32.to_le_bytes()); // PointerToRawData
        if let Some(dll) = import_dll {
            // Import descriptor at file offset 0x400 (RVA 0x1000), name at RVA 0x1040 (offset 0x440).
            buf[0x400 + 12..0x400 + 16].copy_from_slice(&0x1040u32.to_le_bytes());
            buf[0x400 + 16..0x400 + 20].copy_from_slice(&0x1080u32.to_le_bytes());
            let name = dll.as_bytes();
            buf[0x440..0x440 + name.len()].copy_from_slice(name);
            buf[0x440 + name.len()] = 0;
        }
        buf
    }

    #[test]
    fn inspect_pe_detects_arch_and_winhttp_import() {
        let x64_winhttp = synthetic_pe(0x8664, Some("WINHTTP.dll"));
        assert_eq!(
            inspect_pe(&x64_winhttp),
            Some(PeInfo { arch: PeArch::X86_64, imports_winhttp: true, arm64ec_safe: false })
        );
        let x64_clean = synthetic_pe(0x8664, Some("kernel32.dll"));
        assert_eq!(
            inspect_pe(&x64_clean),
            Some(PeInfo { arch: PeArch::X86_64, imports_winhttp: false, arm64ec_safe: false })
        );
        let arm64 = synthetic_pe(0xAA64, None);
        assert_eq!(
            inspect_pe(&arm64),
            Some(PeInfo { arch: PeArch::Arm64, imports_winhttp: false, arm64ec_safe: false })
        );
    }

    #[test]
    fn arm64ec_host_skips_x64_hooks_and_winhttp_but_warns_generic_x64() {
        let mut events = Vec::new();
        let f = vec![
            PathBuf::from("/m/vicehook.dll"),
            PathBuf::from("/m/kerosene.asi"),
            PathBuf::from("/m/vi_radio.dll"),
            PathBuf::from("/m/thai_loc.dll"),
        ];
        load_folders(
            vec![f],
            |p| {
                let winhttp = p.ends_with("vi_radio.dll");
                Some(PeInfo { arch: PeArch::X86_64, imports_winhttp: winhttp, arm64ec_safe: false })
            },
            true,
            false,
            |_| Ok(()),
            |e| events.push(e),
        );
        assert!(events.iter().any(|e| matches!(e, ModEvent::Skipped(p, _) if p.ends_with("vicehook.dll"))));
        assert!(events.iter().any(|e| matches!(e, ModEvent::Skipped(p, _) if p.ends_with("kerosene.asi"))));
        assert!(events.iter().any(|e| matches!(e, ModEvent::Skipped(p, _) if p.ends_with("vi_radio.dll"))));
        assert!(events.iter().any(|e| matches!(e, ModEvent::Warned(p, _) if p.ends_with("thai_loc.dll"))));
        assert!(events.iter().any(|e| matches!(e, ModEvent::Loaded(p) if p.ends_with("thai_loc.dll"))));
    }

    #[test]
    fn defers_asi_to_loaded_host_and_deduplicates_across_folders() {
        let f1 = vec![
            PathBuf::from("/a/alpha.asi"),
            PathBuf::from("/a/vicehook.dll"),
            PathBuf::from("/a/helper.dll"),
        ];
        let f2 = vec![PathBuf::from("/b/helper.dll"), PathBuf::from("/b/extra.asi")];
        let mut events = Vec::new();
        load_folders(vec![f1, f2], |_| None, false, false, |_| Ok(()), |e| events.push(e));
        assert_eq!(
            events,
            vec![
                ModEvent::Loaded(PathBuf::from("/a/helper.dll")),
                ModEvent::Loaded(PathBuf::from("/a/vicehook.dll")),
                ModEvent::LeftToHost {
                    asi: PathBuf::from("/a/alpha.asi"),
                    host: PathBuf::from("/a/vicehook.dll"),
                },
                ModEvent::Loaded(PathBuf::from("/b/extra.asi")),
            ]
        );
    }

    #[test]
    fn loads_asi_directly_when_host_fails() {
        let f1 = vec![PathBuf::from("/a/alpha.asi"), PathBuf::from("/a/vicehook.dll")];
        let mut events = Vec::new();
        load_folders(
            vec![f1],
            |_| None,
            false,
            false,
            |p| if p.ends_with("vicehook.dll") { Err(126) } else { Ok(()) },
            |e| events.push(e),
        );
        assert_eq!(
            events,
            vec![
                ModEvent::Failed(PathBuf::from("/a/vicehook.dll"), 126),
                ModEvent::Loaded(PathBuf::from("/a/alpha.asi")),
            ]
        );
    }

    fn unique_temp_dir(label: &str) -> PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "winmac-mods-test-{label}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&dir).expect("create temp test dir");
        dir
    }

    #[test]
    fn discovers_mixed_case_plugins_and_sorts_case_insensitively() {
        let dir = unique_temp_dir("discover");
        std::fs::write(dir.join("z_second.asi"), b"").unwrap();
        std::fs::write(dir.join("A_first.DLL"), b"").unwrap();
        std::fs::write(dir.join("m_middle.Asi"), b"").unwrap();
        std::fs::write(dir.join("notes.txt"), b"").unwrap();
        std::fs::write(dir.join("no_ext"), b"").unwrap();
        std::fs::create_dir(dir.join("nested")).unwrap();
        std::fs::write(dir.join("nested").join("ignored.asi"), b"").unwrap();

        let files = discover_dir(&dir).expect("existing directory");
        let mut loaded = Vec::new();
        load_folders(vec![files], |_| Ok(()), |ev| {
            if let ModEvent::Loaded(path) = ev {
                loaded.push(path.file_name().unwrap().to_string_lossy().into_owned());
            }
        });
        assert_eq!(loaded, vec!["A_first.DLL", "m_middle.Asi", "z_second.asi"]);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn defers_mixed_case_asi_to_mixed_case_host() {
        let dir = unique_temp_dir("mixed-host");
        std::fs::write(dir.join("Alpha.ASI"), b"").unwrap();
        std::fs::write(dir.join("ViceHook.DLL"), b"").unwrap();

        let files = discover_dir(&dir).expect("existing directory");
        let mut events = Vec::new();
        load_folders(vec![files], |_| Ok(()), |ev| events.push(ev));
        assert_eq!(
            events,
            vec![
                ModEvent::Loaded(dir.join("ViceHook.DLL")),
                ModEvent::LeftToHost {
                    asi: dir.join("Alpha.ASI"),
                    host: dir.join("ViceHook.DLL"),
                },
            ]
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn discover_dir_returns_none_for_missing_directory() {
        let missing = std::env::temp_dir().join("winmac-mods-definitely-missing-dir");
        assert_eq!(discover_dir(&missing), None);
    }
}
