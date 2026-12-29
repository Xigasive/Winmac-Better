#!/bin/bash
# WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
# Builds the two lightweight x86_64 Windows runtime shims used by WinMac's built-in
# ARM64EC Mod Patcher (wm_arm64_guard.dll and wm_winhttp_stub.dll).
set -euo pipefail

out_dir="${1:-target/mod-shims}"
script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
mkdir -p "$out_dir"

guard_dll="$out_dir/wm_arm64_guard.dll"
winhttp_dll="$out_dir/wm_winhttp_stub.dll"

# Skip recompilation when both DLLs are already newer than this script.
if [[ -f "$guard_dll" && -f "$winhttp_dll" && "$guard_dll" -nt "$0" && "$winhttp_dll" -nt "$0" ]]; then
    exit 0
fi

# Locate an x86_64 MinGW C compiler.
cc=""
for candidate in \
    "$repo_root/target/llvm-mingw/bin/x86_64-w64-mingw32-clang" \
    "$repo_root/target/llvm-mingw/bin/x86_64-w64-mingw32-gcc" \
    "/opt/homebrew/bin/x86_64-w64-mingw32-gcc" \
    "/usr/local/bin/x86_64-w64-mingw32-gcc"; do
    if [[ -x "$candidate" ]]; then
        cc="$candidate"
        break
    fi
done
if [[ -z "$cc" ]]; then
    cc="$(command -v x86_64-w64-mingw32-clang || command -v x86_64-w64-mingw32-gcc || true)"
fi
if [[ -z "$cc" ]]; then
    echo "build-mod-shims.sh: x86_64-w64-mingw32 compiler not found; skipping mod shim build." >&2
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/wm_arm64_guard.c" << 'EOF'
// WinMac ARM64EC-safe runtime guard shim.
// Blocks writable VirtualProtect on ARM64EC modules (CHPEMetadataPointer != 0)
// to prevent x86_64 inline hooks from overwriting ARM64 code (0xc000001d),
// while allowing VirtualProtect on pure x86_64 game modules and redirecting
// dynamic LoadLibrary("winhttp.dll") to wm_winhttp_stub.dll.
//
// CRITICAL DEADLOCK SAFETY:
// Hook engines such as MinHook call VirtualProtect() INSIDE Freeze(), while
// every other Windows thread in the process has been suspended via SuspendThread().
// Therefore SafeVirtualProtect / SafeVirtualProtectEx MUST NEVER acquire ANY
// user-mode lock (no LdrLockLoaderLock via GetModuleFileName, no CRT/heap locks
// via snprintf/malloc, no CriticalSection, no CreateFileW). All logging is
// pushed into a wait-free atomic ring buffer and flushed asynchronously by a
// background thread outside Freeze().

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum {
    GUARD_RING_CAP = 64,
    LOG_KIND_ACTIVE = 1,
    LOG_KIND_VP = 2,
    LOG_KIND_VPEX = 3,
    LOG_KIND_LL_A = 4,
    LOG_KIND_LL_W = 5,
    LOG_KIND_LLEX_A = 6,
    LOG_KIND_LLEX_W = 7
};

typedef struct {
    volatile LONG state; // 0=free, 3=writing, 1=ready, 2=reading
    LONG kind;
    uintptr_t modBase;
    uintptr_t rva;
} GuardLogEntry;

static HMODULE g_self = NULL;
static wchar_t g_logPath[MAX_PATH] = {0};
static GuardLogEntry g_ring[GUARD_RING_CAP];
static volatile LONG g_ringHead = 0;
static volatile LONG g_stopping = 0;
static HANDLE g_logThread = NULL;

// Wait-free, lock-free, SuspendThread-safe event enqueue.
static void guard_ring_push(LONG kind, uintptr_t modBase, uintptr_t rva) {
    ULONG idx = (ULONG)(InterlockedIncrement(&g_ringHead) - 1) % GUARD_RING_CAP;
    GuardLogEntry* e = &g_ring[idx];
    if (InterlockedCompareExchange(&e->state, 3, 0) == 0) {
        e->kind = kind;
        e->modBase = modBase;
        e->rva = rva;
        InterlockedExchange(&e->state, 1);
    }
}

static void write_log_line(const char* msg) {
    if (!g_logPath[0]) return;
    HANDLE f = CreateFileW(g_logPath, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f != INVALID_HANDLE_VALUE) {
        SYSTEMTIME st;
        GetLocalTime(&st);
        char buf[768];
        int n = snprintf(buf, sizeof(buf), "[%02u:%02u:%02u.%03u] %s\r\n",
                         st.wHour, st.wMinute, st.wSecond, st.wMilliseconds, msg);
        if (n > 0) {
            DWORD written = 0;
            WriteFile(f, buf, (DWORD)n, &written, NULL);
        }
        CloseHandle(f);
    }
}

static void resolve_mod_basename(uintptr_t modBase, char* out, size_t cap) {
    char full[MAX_PATH] = {0};
    DWORD len = modBase ? GetModuleFileNameA((HMODULE)modBase, full, MAX_PATH) : 0;
    const char* base = full;
    if (len > 0) {
        const char* s1 = strrchr(full, '\\');
        const char* s2 = strrchr(full, '/');
        if (s1 && s1 + 1 > base) base = s1 + 1;
        if (s2 && s2 + 1 > base) base = s2 + 1;
    } else {
        base = "<unknown>";
    }
    snprintf(out, cap, "%s", base);
}

static void drain_ring_once(void) {
    for (int i = 0; i < GUARD_RING_CAP; i++) {
        GuardLogEntry* e = &g_ring[i];
        if (InterlockedCompareExchange(&e->state, 2, 1) != 1) continue;
        LONG kind = e->kind;
        uintptr_t modBase = e->modBase;
        uintptr_t rva = e->rva;
        InterlockedExchange(&e->state, 0);

        char msg[320];
        if (kind == LOG_KIND_ACTIVE) {
            write_log_line("arm64_guard: shim active (lock-free; protecting ARM64EC Wine modules from x86_64 inline hooks)");
        } else if (kind == LOG_KIND_VP || kind == LOG_KIND_VPEX) {
            char modName[128] = {0};
            resolve_mod_basename(modBase, modName, sizeof(modName));
            snprintf(msg, sizeof(msg),
                     "arm64_guard: blocked %s on ARM64EC module %s+0x%llx (prevents 0xc000001d)",
                     kind == LOG_KIND_VP ? "VirtualProtect" : "VirtualProtectEx",
                     modName, (unsigned long long)rva);
            write_log_line(msg);
        } else if (kind == LOG_KIND_LL_A) {
            write_log_line("arm64_guard: redirected LoadLibraryA(winhttp.dll) -> wm_winhttp_stub.dll");
        } else if (kind == LOG_KIND_LL_W) {
            write_log_line("arm64_guard: redirected LoadLibraryW(winhttp.dll) -> wm_winhttp_stub.dll");
        } else if (kind == LOG_KIND_LLEX_A) {
            write_log_line("arm64_guard: redirected LoadLibraryExA(winhttp.dll) -> wm_winhttp_stub.dll");
        } else if (kind == LOG_KIND_LLEX_W) {
            write_log_line("arm64_guard: redirected LoadLibraryExW(winhttp.dll) -> wm_winhttp_stub.dll");
        }
    }
}

static DWORD WINAPI guard_log_thread_proc(LPVOID param) {
    (void)param;
    while (!InterlockedCompareExchange(&g_stopping, 0, 0)) {
        drain_ring_once();
        Sleep(40);
    }
    drain_ring_once();
    return 0;
}

// Pure memory inspection of a mapped PE image — zero locks, zero syscalls.
static int module_is_arm64ec(HMODULE mod) {
    if (!mod) return 0;
    const uint8_t* base = (const uint8_t*)mod;
    const IMAGE_DOS_HEADER* dos = (const IMAGE_DOS_HEADER*)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return 0;
    if (dos->e_lfanew <= 0 || dos->e_lfanew > 0x100000) return 0;
    const IMAGE_NT_HEADERS* nt = (const IMAGE_NT_HEADERS*)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return 0;
    WORD m = nt->FileHeader.Machine;
    if (m == 0xAA64 || m == 0xA641) return 1;
    if (m == IMAGE_FILE_MACHINE_AMD64 && nt->OptionalHeader.Magic == IMAGE_NT_OPTIONAL_HDR64_MAGIC) {
        const IMAGE_NT_HEADERS64* nt64 = (const IMAGE_NT_HEADERS64*)nt;
        if (nt64->OptionalHeader.NumberOfRvaAndSizes > IMAGE_DIRECTORY_ENTRY_LOAD_CONFIG) {
            const IMAGE_DATA_DIRECTORY* dir =
                &nt64->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_LOAD_CONFIG];
            if (dir->VirtualAddress && dir->Size >= 0xD0 &&
                dir->VirtualAddress < nt64->OptionalHeader.SizeOfImage)
            {
                const uint8_t* lc = base + dir->VirtualAddress;
                uint32_t lcSize = *(const uint32_t*)lc;
                if (lcSize >= 0xD0) {
                    uint64_t chpe = *(const uint64_t*)(lc + 0xC8);
                    if (chpe != 0) return 1;
                }
            }
        }
    }
    return 0;
}

// Lock-free check: uses only NtQueryVirtualMemory (VirtualQuery) + direct PE header reads.
static int addr_is_arm64ec_lockfree(LPCVOID addr, uintptr_t* baseOut, uintptr_t* rvaOut) {
    if (!addr) return 0;
    MEMORY_BASIC_INFORMATION mbi;
    if (!VirtualQuery(addr, &mbi, sizeof(mbi))) return 0;
    if (mbi.State != MEM_COMMIT || mbi.Type != MEM_IMAGE || !mbi.AllocationBase) return 0;
    if (!module_is_arm64ec((HMODULE)mbi.AllocationBase)) return 0;
    if (baseOut) *baseOut = (uintptr_t)mbi.AllocationBase;
    if (rvaOut) *rvaOut = (uintptr_t)addr - (uintptr_t)mbi.AllocationBase;
    return 1;
}

static int protect_requests_write(DWORD prot) {
    DWORD p = prot & 0xFF;
    return p == PAGE_READWRITE || p == PAGE_WRITECOPY ||
           p == PAGE_EXECUTE_READWRITE || p == PAGE_EXECUTE_WRITECOPY;
}

static int is_winhttp_name_a(const char* name) {
    if (!name) return 0;
    const char* base = name;
    for (const char* p = name; *p; p++) {
        if (*p == '\\' || *p == '/') base = p + 1;
    }
    return _stricmp(base, "winhttp.dll") == 0 || _stricmp(base, "winhttp") == 0;
}

static int is_winhttp_name_w(const wchar_t* name) {
    if (!name) return 0;
    const wchar_t* base = name;
    for (const wchar_t* p = name; *p; p++) {
        if (*p == L'\\' || *p == L'/') base = p + 1;
    }
    return _wcsicmp(base, L"winhttp.dll") == 0 || _wcsicmp(base, L"winhttp") == 0;
}

static HMODULE load_winhttp_stub(void) {
    wchar_t path[MAX_PATH] = {0};
    if (g_self && GetModuleFileNameW(g_self, path, MAX_PATH) > 0) {
        wchar_t* slash = wcsrchr(path, L'\\');
        if (slash) {
            wcscpy(slash + 1, L"wm_winhttp_stub.dll");
            HMODULE h = LoadLibraryW(path);
            if (h) return h;
        }
    }
    return LoadLibraryW(L"wm_winhttp_stub.dll");
}

__declspec(dllexport) int winmac_arm64ec_safe(void) { return 1; }

__declspec(dllexport) BOOL WINAPI SafeVirtualProtect(
    LPVOID lpAddress, SIZE_T dwSize, DWORD flNewProtect, PDWORD lpflOldProtect)
{
    if (protect_requests_write(flNewProtect)) {
        uintptr_t modBase = 0;
        uintptr_t rva = 0;
        if (addr_is_arm64ec_lockfree(lpAddress, &modBase, &rva)) {
            guard_ring_push(LOG_KIND_VP, modBase, rva);
            SetLastError(ERROR_ACCESS_DENIED);
            return FALSE;
        }
    }
    return VirtualProtect(lpAddress, dwSize, flNewProtect, lpflOldProtect);
}

__declspec(dllexport) BOOL WINAPI SafeVirtualProtectEx(
    HANDLE hProcess, LPVOID lpAddress, SIZE_T dwSize, DWORD flNewProtect, PDWORD lpflOldProtect)
{
    if (protect_requests_write(flNewProtect) &&
        (hProcess == GetCurrentProcess() || GetProcessId(hProcess) == GetCurrentProcessId()))
    {
        uintptr_t modBase = 0;
        uintptr_t rva = 0;
        if (addr_is_arm64ec_lockfree(lpAddress, &modBase, &rva)) {
            guard_ring_push(LOG_KIND_VPEX, modBase, rva);
            SetLastError(ERROR_ACCESS_DENIED);
            return FALSE;
        }
    }
    return VirtualProtectEx(hProcess, lpAddress, dwSize, flNewProtect, lpflOldProtect);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryA(LPCSTR lpLibFileName) {
    if (is_winhttp_name_a(lpLibFileName)) {
        guard_ring_push(LOG_KIND_LL_A, 0, 0);
        return load_winhttp_stub();
    }
    return LoadLibraryA(lpLibFileName);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryW(LPCWSTR lpLibFileName) {
    if (is_winhttp_name_w(lpLibFileName)) {
        guard_ring_push(LOG_KIND_LL_W, 0, 0);
        return load_winhttp_stub();
    }
    return LoadLibraryW(lpLibFileName);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryExA(LPCSTR lpLibFileName, HANDLE hFile, DWORD dwFlags) {
    if (is_winhttp_name_a(lpLibFileName)) {
        guard_ring_push(LOG_KIND_LLEX_A, 0, 0);
        return load_winhttp_stub();
    }
    return LoadLibraryExA(lpLibFileName, hFile, dwFlags);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryExW(LPCWSTR lpLibFileName, HANDLE hFile, DWORD dwFlags) {
    if (is_winhttp_name_w(lpLibFileName)) {
        guard_ring_push(LOG_KIND_LLEX_W, 0, 0);
        return load_winhttp_stub();
    }
    return LoadLibraryExW(lpLibFileName, hFile, dwFlags);
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        g_self = hinst;
        DisableThreadLibraryCalls(hinst);
        wchar_t path[MAX_PATH] = {0};
        if (GetModuleFileNameW(hinst, path, MAX_PATH) > 0) {
            wchar_t* slash = wcsrchr(path, L'\\');
            if (slash && (size_t)(slash - path) + 18 < MAX_PATH) {
                wcscpy(slash + 1, L"arm64_guard.log");
                wcscpy(g_logPath, path);
            }
        }
        guard_ring_push(LOG_KIND_ACTIVE, 0, 0);
        g_logThread = CreateThread(NULL, 65536, guard_log_thread_proc, NULL, 0, NULL);
    } else if (reason == DLL_PROCESS_DETACH) {
        InterlockedExchange(&g_stopping, 1);
        if (g_logThread) {
            CloseHandle(g_logThread);
            g_logThread = NULL;
        }
    }
    return TRUE;
}
EOF

cat > "$tmp/wm_winhttp_stub.c" << 'EOF'
// WinMac offline-safe WinHTTP shim for ARM64EC Wine.
// Replaces static or dynamic winhttp.dll imports so plugins avoid the ARM64EC Wine
// rpcrt4.dll -> secur32.dll.AcquireCredentialsHandleW crash.

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>

#define WM_ERROR_WINHTTP_CANNOT_CONNECT 12029

static HMODULE g_self = NULL;
static volatile LONG g_loggedOnce = 0;

static void stub_log_once(void) {
    if (InterlockedExchange(&g_loggedOnce, 1) != 0) return;
    wchar_t path[MAX_PATH] = {0};
    if (g_self && GetModuleFileNameW(g_self, path, MAX_PATH) > 0) {
        wchar_t* slash = wcsrchr(path, L'\\');
        if (slash) {
            wcscpy(slash + 1, L"arm64_guard.log");
            HANDLE f = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                   NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
            if (f != INVALID_HANDLE_VALUE) {
                SYSTEMTIME st;
                GetLocalTime(&st);
                char buf[256];
                int n = snprintf(buf, sizeof(buf),
                                 "[%02u:%02u:%02u.%03u] winhttp_stub: intercepted WinHttp call (prevented ARM64EC rpcrt4/secur32 crash)\r\n",
                                 st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);
                if (n > 0) {
                    DWORD written = 0;
                    WriteFile(f, buf, (DWORD)n, &written, NULL);
                }
                CloseHandle(f);
            }
        }
    }
}

__declspec(dllexport) int winmac_arm64ec_safe(void) { return 1; }

__declspec(dllexport) void* WINAPI WinHttpOpen(LPCWSTR a, DWORD b, LPCWSTR c, LPCWSTR d, DWORD e) {
    (void)a; (void)b; (void)c; (void)d; (void)e;
    stub_log_once();
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return NULL;
}

__declspec(dllexport) BOOL WINAPI WinHttpCloseHandle(void* h) { (void)h; return TRUE; }
__declspec(dllexport) BOOL WINAPI WinHttpCheckPlatform(void) { return TRUE; }

__declspec(dllexport) void* WINAPI WinHttpConnect(void* a, LPCWSTR b, WORD c, DWORD d) {
    (void)a; (void)b; (void)c; (void)d;
    stub_log_once();
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return NULL;
}

__declspec(dllexport) void* WINAPI WinHttpOpenRequest(void* a, LPCWSTR b, LPCWSTR c, LPCWSTR d, LPCWSTR e, LPCWSTR* f, DWORD g) {
    (void)a; (void)b; (void)c; (void)d; (void)e; (void)f; (void)g;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return NULL;
}

__declspec(dllexport) BOOL WINAPI WinHttpSendRequest(void* a, LPCWSTR b, DWORD c, void* d, DWORD e, DWORD f, DWORD_PTR g) {
    (void)a; (void)b; (void)c; (void)d; (void)e; (void)f; (void)g;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpReceiveResponse(void* a, void* b) {
    (void)a; (void)b;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpQueryDataAvailable(void* a, LPDWORD b) {
    (void)a;
    if (b) *b = 0;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpReadData(void* a, void* b, DWORD c, LPDWORD d) {
    (void)a; (void)b; (void)c;
    if (d) *d = 0;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpWriteData(void* a, const void* b, DWORD c, LPDWORD d) {
    (void)a; (void)b; (void)c;
    if (d) *d = 0;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpQueryHeaders(void* a, DWORD b, LPCWSTR c, void* d, LPDWORD e, LPDWORD f) {
    (void)a; (void)b; (void)c; (void)d; (void)e; (void)f;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpAddRequestHeaders(void* a, LPCWSTR b, DWORD c, DWORD d) {
    (void)a; (void)b; (void)c; (void)d;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpSetOption(void* a, DWORD b, void* c, DWORD d) {
    (void)a; (void)b; (void)c; (void)d;
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpQueryOption(void* a, DWORD b, void* c, LPDWORD d) {
    (void)a; (void)b; (void)c; (void)d;
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpSetTimeouts(void* a, int b, int c, int d, int e) {
    (void)a; (void)b; (void)c; (void)d; (void)e;
    return TRUE;
}

__declspec(dllexport) BOOL WINAPI WinHttpCrackUrl(LPCWSTR a, DWORD b, DWORD c, void* d) {
    (void)a; (void)b; (void)c; (void)d;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpCreateUrl(void* a, DWORD b, LPWSTR c, LPDWORD d) {
    (void)a; (void)b; (void)c; (void)d;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpGetIEProxyConfigForCurrentUser(void* a) {
    (void)a;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpGetDefaultProxyConfiguration(void* a) {
    (void)a;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpSetDefaultProxyConfiguration(void* a) {
    (void)a;
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpGetProxyForUrl(void* a, LPCWSTR b, void* c, void* d) {
    (void)a; (void)b; (void)c; (void)d;
    SetLastError(WM_ERROR_WINHTTP_CANNOT_CONNECT);
    return FALSE;
}

__declspec(dllexport) void* WINAPI WinHttpSetStatusCallback(void* a, void* b, DWORD c, DWORD_PTR d) {
    (void)a; (void)b; (void)c; (void)d;
    return NULL;
}

__declspec(dllexport) BOOL WINAPI WinHttpSetCredentials(void* a, DWORD b, DWORD c, LPCWSTR d, LPCWSTR e, void* f) {
    (void)a; (void)b; (void)c; (void)d; (void)e; (void)f;
    return FALSE;
}

__declspec(dllexport) BOOL WINAPI WinHttpQueryAuthSchemes(void* a, LPDWORD b, LPDWORD c, LPDWORD d) {
    (void)a; (void)b; (void)c; (void)d;
    return FALSE;
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        g_self = hinst;
        DisableThreadLibraryCalls(hinst);
    }
    return TRUE;
}
EOF

"$cc" -O2 -shared -s -Wall -Wextra "$tmp/wm_arm64_guard.c" -o "$guard_dll" -lkernel32
"$cc" -O2 -shared -s -Wall -Wextra "$tmp/wm_winhttp_stub.c" -o "$winhttp_dll" -lkernel32
echo "Built ARM64EC mod shims in $out_dir"
