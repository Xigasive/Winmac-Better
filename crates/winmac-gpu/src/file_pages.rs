// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 bobaknabe (adapted from earlier GPL-3.0-or-later projects; see NOTICE)
//! mac (`WINMAC_FILE_CACHE_LEAN`, off unless set): files nobody reads twice do not stay in macOS's file cache.
//!
//! macOS sets a part of its memory aside for the pages of files. While they hold less than 10/27 of what is neither wired
//! nor the compressor's (`vm.vm_page_filecache_min`), it makes room with programs' pages alone: those go into the
//! compressor and, being in use, come out of it again. Streamed game archives read at high speed fill 1.1 to 1.7 GiB of
//! file cache that pushes live program memory into the compressor and swap on 16 GB Macs.
//!
//! `WINMAC_FILE_CACHE_LEAN=1` bypasses the macOS file cache (`F_NOCACHE`) for DirectStorage streamed files (`reads`) and
//! periodically drops cached pages of Metal binary pipeline archives (`drop`, every 30 s). `reads`, `drop`, and `log`
//! can also be passed individually as a comma-separated list.

use std::sync::OnceLock;

/// What the switch asks for.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Plan {
    /// The title's streamed files are read past the cache.
    reads: bool,
    /// The pages of our own pipeline archive files go, every [`ROUND`].
    drop: bool,
    /// They are counted, every [`ROUND`].
    log: bool,
}

/// The plan `value` names; `Err` is the word of it that means nothing.
fn parse(value: &str) -> Result<Plan, &str> {
    let mut plan = Plan::default();
    for word in value.split(',').map(str::trim) {
        match word {
            "" | "0" => {}
            "1" => (plan.reads, plan.drop) = (true, true),
            "reads" => plan.reads = true,
            "drop" => plan.drop = true,
            "log" => plan.log = true,
            other => return Err(other),
        }
    }
    Ok(plan)
}

fn plan() -> Plan {
    static PLAN: OnceLock<Plan> = OnceLock::new();
    *PLAN.get_or_init(|| {
        let value = std::env::var("WINMAC_FILE_CACHE_LEAN").unwrap_or_default();
        let plan = parse(&value).unwrap_or_else(|word| {
            tracing::warn!(word, "WINMAC_FILE_CACHE_LEAN: neither 1, reads, drop nor log; nothing is done");
            Plan::default()
        });
        if plan != Plan::default() {
            tracing::info!(
                target: "winmac_gpu::metal",
                reads = plan.reads,
                drop = plan.drop,
                log = plan.log,
                "WINMAC_FILE_CACHE_LEAN: files in macOS's cache"
            );
        }
        plan
    })
}

#[cfg(windows)]
pub use windows::streamed;

#[cfg(not(windows))]
pub fn streamed(_file: &std::fs::File) {}

#[cfg(windows)]
mod windows {
    use std::ffi::c_void;
    use std::fs::File;
    use std::os::windows::io::AsRawHandle;
    use std::sync::{Once, OnceLock};
    use std::time::{Duration, Instant};

    use windows_sys::Win32::System::LibraryLoader::{GetModuleHandleA, GetProcAddress};

    use super::{Plan, plan};

    /// What the bridge does with a file's pages (`file_pages` in `metal-bridge.sh`): reads leave none from now on; those
    /// that are there go; they are counted; the file is one of those every round is for.
    pub(super) const PAST: u64 = 1;
    pub(super) const DROP: u64 = 2;
    pub(super) const COUNT: u64 = 4;
    pub(super) const KEEP: u64 = 8;

    /// How often read-only pipeline archives are dropped from macOS's file cache.
    const ROUND: Duration = Duration::from_secs(60);

    /// The title streams from `file` from now on: called before its first read. What an earlier run left of it goes too, as
    /// nothing would push it out. When `reads` (`F_NOCACHE`) is on, the file is NOT added to the periodic `KEEP` list so
    /// large `.rpf` archives are never repeatedly `msync`'d every round (which previously caused 400–1650 ms VM stalls).
    pub fn streamed(file: &File) {
        let plan = plan();
        if plan == Plan::default() {
            return;
        }
        static ROUNDS: Once = Once::new();
        ROUNDS.call_once(|| {
            if plan.drop || plan.log {
                let _ = std::thread::Builder::new().name("winmac file pages".into()).spawn(move || rounds(plan));
            }
        });
        let what = if plan.reads {
            PAST | DROP
        } else if plan.drop {
            DROP | KEEP
        } else {
            0
        };
        if what != 0 && pages(file, what).is_none() {
            tracing::warn!(?file, "WINMAC_FILE_CACHE_LEAN: this file stays in macOS's cache");
        }
    }

    /// Does `what` with the pages macOS keeps of `file`: the bytes that were there and those that are left, of this file with
    /// [`COUNT`], else of all files. `None` without the bridge, or where a step failed.
    pub(super) fn pages(file: &File, what: u64) -> Option<(u64, u64)> {
        crate::metal::made()?.file_pages(descriptor(file)?, what)
    }

    /// A macOS descriptor of the open file behind a Wine handle; whoever gets it closes it.
    fn descriptor(file: &File) -> Option<i32> {
        type HandleToFd = unsafe extern "C" fn(*mut c_void, u32, *mut i32, *mut u32) -> i32;
        static TO_FD: OnceLock<Option<HandleToFd>> = OnceLock::new();
        let to_fd = (*TO_FD.get_or_init(|| {
            // SAFETY: ntdll is always loaded, and the type is that of Wine's export (`wine/server.h`).
            unsafe {
                let ntdll = GetModuleHandleA(c"ntdll.dll".as_ptr().cast());
                GetProcAddress(ntdll, c"wine_server_handle_to_fd".as_ptr().cast())
                    .map(|f| std::mem::transmute::<unsafe extern "system" fn() -> isize, HandleToFd>(f))
            }
        }))?;
        const FILE_READ_DATA: u32 = 1;
        let (mut fd, mut options) = (-1, 0);
        // SAFETY: a live handle, and two words of ours.
        let status = unsafe { to_fd(file.as_raw_handle(), FILE_READ_DATA, &mut fd, &mut options) };
        (status == 0 && fd >= 0).then_some(fd)
    }

    fn rounds(plan: Plan) {
        let what = if plan.drop { DROP } else { 0 } | if plan.log { COUNT } else { 0 };
        loop {
            std::thread::sleep(ROUND);
            let began = Instant::now();
            let Some((files, there, left)) = crate::metal::made().and_then(|m| m.kept_files(what)) else {
                continue;
            };
            let us = began.elapsed().as_micros() as u64;
            let (there, left) = (there >> 20, left >> 20);
            if plan.log {
                tracing::info!(
                    target: "winmac_gpu::metal",
                    files,
                    there_mib = there,
                    left_mib = left,
                    us,
                    "file pages: the archives' in macOS's cache"
                );
            } else {
                tracing::info!(
                    target: "winmac_gpu::metal",
                    files,
                    there_mib = there,
                    left_mib = left,
                    us,
                    "file pages: macOS's cache before ours went and after"
                );
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_switch_is_off_unset_and_takes_a_list() {
        let plan = |reads, drop, log| Ok(Plan { reads, drop, log });
        assert_eq!(parse(""), plan(false, false, false));
        assert_eq!(parse("0"), plan(false, false, false));
        assert_eq!(parse("1"), plan(true, true, false));
        assert_eq!(parse("log"), plan(false, false, true));
        assert_eq!(parse(" reads , log"), plan(true, false, true));
        assert_eq!(parse("drop"), plan(false, true, false));
        assert_eq!(parse("1,log"), plan(true, true, true));
        assert_eq!(parse("reads,all"), Err("all"));
    }
}
