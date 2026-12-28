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

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static HMODULE g_self = NULL;
static CRITICAL_SECTION g_logLock;
static int g_logLockReady = 0;

static void guard_log_line(const char* msg) {
    if (!g_logLockReady) return;
    EnterCriticalSection(&g_logLock);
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
    }
    LeaveCriticalSection(&g_logLock);
}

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
            if (dir->VirtualAddress && dir->Size >= 0xD0) {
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

static int addr_is_arm64ec(LPCVOID addr, char* modNameOut, size_t modCap, uintptr_t* rvaOut) {
    if (!addr) return 0;
    MEMORY_BASIC_INFORMATION mbi;
    if (!VirtualQuery(addr, &mbi, sizeof(mbi)) || !mbi.AllocationBase) return 0;
    HMODULE mod = (HMODULE)mbi.AllocationBase;
    if (!module_is_arm64ec(mod)) return 0;
    if (rvaOut) *rvaOut = (uintptr_t)addr - (uintptr_t)mbi.AllocationBase;
    if (modNameOut && modCap > 0) {
        char full[MAX_PATH] = {0};
        DWORD len = GetModuleFileNameA(mod, full, MAX_PATH);
        const char* base = full;
        if (len > 0) {
            const char* s1 = strrchr(full, '\\');
            const char* s2 = strrchr(full, '/');
            if (s1 && s1 + 1 > base) base = s1 + 1;
            if (s2 && s2 + 1 > base) base = s2 + 1;
        } else {
            base = "<unknown>";
        }
        snprintf(modNameOut, modCap, "%s", base);
    }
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
        char modName[128] = {0};
        uintptr_t rva = 0;
        if (addr_is_arm64ec(lpAddress, modName, sizeof(modName), &rva)) {
            char msg[320];
            snprintf(msg, sizeof(msg),
                     "arm64_guard: blocked VirtualProtect on ARM64EC module %s+0x%llx (prevents 0xc000001d)",
                     modName, (unsigned long long)rva);
            guard_log_line(msg);
            SetLastError(ERROR_ACCESS_DENIED);
            return FALSE;
        }
    }
    return VirtualProtect(lpAddress, dwSize, flNewProtect, lpflOldProtect);
}

__declspec(dllexport) BOOL WINAPI SafeVirtualProtectEx(
    HANDLE hProcess, LPVOID lpAddress, SIZE_T dwSize, DWORD flNewProtect, PDWORD lpflOldProtect)
{
    if ((hProcess == GetCurrentProcess() || GetProcessId(hProcess) == GetCurrentProcessId()) &&
        protect_requests_write(flNewProtect))
    {
        char modName[128] = {0};
        uintptr_t rva = 0;
        if (addr_is_arm64ec(lpAddress, modName, sizeof(modName), &rva)) {
            char msg[320];
            snprintf(msg, sizeof(msg),
                     "arm64_guard: blocked VirtualProtectEx on ARM64EC module %s+0x%llx (prevents 0xc000001d)",
                     modName, (unsigned long long)rva);
            guard_log_line(msg);
            SetLastError(ERROR_ACCESS_DENIED);
            return FALSE;
        }
    }
    return VirtualProtectEx(hProcess, lpAddress, dwSize, flNewProtect, lpflOldProtect);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryA(LPCSTR lpLibFileName) {
    if (is_winhttp_name_a(lpLibFileName)) {
        guard_log_line("arm64_guard: redirected LoadLibraryA(winhttp.dll) -> wm_winhttp_stub.dll");
        return load_winhttp_stub();
    }
    return LoadLibraryA(lpLibFileName);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryW(LPCWSTR lpLibFileName) {
    if (is_winhttp_name_w(lpLibFileName)) {
        guard_log_line("arm64_guard: redirected LoadLibraryW(winhttp.dll) -> wm_winhttp_stub.dll");
        return load_winhttp_stub();
    }
    return LoadLibraryW(lpLibFileName);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryExA(LPCSTR lpLibFileName, HANDLE hFile, DWORD dwFlags) {
    if (is_winhttp_name_a(lpLibFileName)) {
        guard_log_line("arm64_guard: redirected LoadLibraryExA(winhttp.dll) -> wm_winhttp_stub.dll");
        return load_winhttp_stub();
    }
    return LoadLibraryExA(lpLibFileName, hFile, dwFlags);
}

__declspec(dllexport) HMODULE WINAPI SafeLoadLibraryExW(LPCWSTR lpLibFileName, HANDLE hFile, DWORD dwFlags) {
    if (is_winhttp_name_w(lpLibFileName)) {
        guard_log_line("arm64_guard: redirected LoadLibraryExW(winhttp.dll) -> wm_winhttp_stub.dll");
        return load_winhttp_stub();
    }
    return LoadLibraryExW(lpLibFileName, hFile, dwFlags);
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        g_self = hinst;
        DisableThreadLibraryCalls(hinst);
        InitializeCriticalSection(&g_logLock);
        g_logLockReady = 1;
        guard_log_line("arm64_guard: shim active (protecting ARM64EC Wine modules from x86_64 inline hooks)");
    } else if (reason == DLL_PROCESS_DETACH && g_logLockReady) {
        DeleteCriticalSection(&g_logLock);
        g_logLockReady = 0;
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
