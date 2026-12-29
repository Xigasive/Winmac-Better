// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import Foundation

// MARK: - Built-in ARM64EC PE32+ Mod Patcher & Named Mod Pack Organizer

struct ModPatchResult {
    let redirectedFunctions: [String]
    let redirectedWinHttp: Bool
    let exportedSafeMarker: Bool
    let deployedShims: [String]
    let backupURL: URL
}

enum ModPatchError: LocalizedError {
    case invalidPE(String)
    case unsupportedArch(String)
    case noHeaderRoom
    case packedBinary
    case missingShim(String)
    case missingBackup
    case invalidPackName

    var errorDescription: String? {
        switch self {
        case .invalidPE(let m): return "Invalid PE binary: \(m)"
        case .unsupportedArch(let m): return "Unsupported architecture: \(m)"
        case .noHeaderRoom: return "Not enough PE header padding to append .wmac section."
        case .packedBinary: return "Binary appears packed or encrypted and cannot be safely IAT-patched."
        case .missingShim(let s): return "Bundled shim DLL missing: \(s). Rebuild WinMac.app with Build Launcher.command."
        case .missingBackup: return "No .orig.bak backup found for this mod."
        case .invalidPackName: return "Please enter a valid folder name for this mod."
        }
    }
}

/// One usable file discovered inside a downloaded/dropped mod folder.
struct DetectedModFile: Identifiable, Equatable {
    enum Kind: String {
        case binaryPlugin = "Plugin (.dll / .asi)"
        case luauScript = "Luau Script (.luau)"
        case luauLib = "Luau Library"
        case script = "Lua / JS Script"
        case config = "Config (.ini / .theme)"
        case dataFolder = "Data Folder"
    }

    var id: String { sourceURL.path }
    let sourceURL: URL
    let relativeSourcePath: String
    let destRelativePath: String // relative to mods/
    let kind: Kind
    let pe: ModPeInfo?
}

struct ScannedModPackage: Equatable {
    let sourceURL: URL
    let suggestedName: String
    let items: [DetectedModFile]
    let skippedDirs: [String]
    let notes: [String]
}

/// Persistent manifest stored at `mods/packs/<ModName>/pack.json`.
struct ModPackManifest: Codable, Equatable {
    var name: String
    var enabled: Bool
    var deployedPaths: [String] // relative to mods/
    var createdAt: Date
    var updatedAt: Date
    var notes: String?
}

struct ModPackInfo: Identifiable, Equatable {
    var id: String { folderURL.path }
    let name: String
    let folderURL: URL
    let manifest: ModPackManifest
    let binaryCount: Int
    let scriptCount: Int
    let patchedCount: Int
    let needsPatchCount: Int
    let hasBackups: Bool
}

enum ModPEPatcher {
    static let guardShimName = "wm_arm64_guard.dll"
    static let winhttpShimName = "wm_winhttp_stub.dll"
    static let helperShims: Set<String> = [guardShimName, winhttpShimName]

    private static let guardedFunctionMap: [String: String] = [
        "VirtualProtect": "SafeVirtualProtect",
        "VirtualProtectEx": "SafeVirtualProtectEx",
        "LoadLibraryA": "SafeLoadLibraryA",
        "LoadLibraryW": "SafeLoadLibraryW",
        "LoadLibraryExA": "SafeLoadLibraryExA",
        "LoadLibraryExW": "SafeLoadLibraryExW",
    ]

    private static func isGuardableHostDLL(_ lower: String) -> Bool {
        lower == "kernel32.dll"
            || lower == "kernelbase.dll"
            || lower.hasPrefix("api-ms-win-core-memory-")
            || lower.hasPrefix("api-ms-win-core-libraryloader-")
    }

    private struct SectionInfo {
        var name: String
        var virtSize: UInt32
        var virtAddr: UInt32
        var rawSize: UInt32
        var rawPtr: UInt32
        var characteristics: UInt32
    }

    /// Resolves where `wm_arm64_guard.dll` and `wm_winhttp_stub.dll` live inside WinMac.app (or target/).
    static func bundledShimsDirectory(winmacRoot: URL? = nil) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("shims", isDirectory: true))
        }
        if let r = winmacRoot {
            candidates.append(r.appendingPathComponent("WinMac.app/Contents/Resources/shims", isDirectory: true))
            candidates.append(r.appendingPathComponent("target/mod-shims", isDirectory: true))
        }
        return candidates.first { dir in
            fm.fileExists(atPath: dir.appendingPathComponent(guardShimName).path)
                && fm.fileExists(atPath: dir.appendingPathComponent(winhttpShimName).path)
        }
    }

    static func backupsFolder(in modsDir: URL) -> URL {
        modsDir.appendingPathComponent("backups", isDirectory: true)
    }

    static func backupURL(for fileURL: URL, packFolder: URL? = nil) -> URL {
        let dir = packFolder.map { $0.appendingPathComponent("backups", isDirectory: true) }
            ?? backupsFolder(in: fileURL.deletingLastPathComponent())
        return dir.appendingPathComponent(fileURL.lastPathComponent + ".orig.bak")
    }

    static func findExistingBackup(for fileURL: URL, modsDir: URL) -> URL? {
        let fm = FileManager.default
        let fileName = fileURL.lastPathComponent
        let cleanName = fileName.hasSuffix(".disabled") ? String(fileName.dropLast(".disabled".count)) : fileName
        let bakName = cleanName + ".orig.bak"

        // 1. Check mods/packs/*/backups/<file>.orig.bak
        let packsDir = modsDir.appendingPathComponent("packs", isDirectory: true)
        if let packs = try? fm.contentsOfDirectory(at: packsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for p in packs {
                let candidate = p.appendingPathComponent("backups/\(bakName)")
                if fm.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        // 2. Check mods/backups/<file>.orig.bak
        let central = backupsFolder(in: modsDir).appendingPathComponent(bakName)
        if fm.fileExists(atPath: central.path) { return central }
        // 3. Legacy backup next to binary
        let legacy = modsDir.appendingPathComponent(bakName)
        if fm.fileExists(atPath: legacy.path) { return legacy }
        return nil
    }

    /// Moves any loose `*.orig.bak` sitting directly in `mods/` into `mods/backups/`.
    @discardableResult
    static func migrateLegacyBackups(in modsDir: URL) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: modsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return 0
        }
        let bDir = backupsFolder(in: modsDir)
        var moved = 0
        for u in entries where u.lastPathComponent.hasSuffix(".orig.bak") {
            try? fm.createDirectory(at: bDir, withIntermediateDirectories: true)
            let dst = bDir.appendingPathComponent(u.lastPathComponent)
            if fm.fileExists(atPath: dst.path) {
                try? fm.removeItem(at: u)
            } else {
                try? fm.moveItem(at: u, to: dst)
            }
            moved += 1
        }
        return moved
    }

    static func deployMissingShims(to modsDir: URL, shimsDir: URL) throws -> [String] {
        let fm = FileManager.default
        var copied: [String] = []
        for shim in [guardShimName, winhttpShimName] {
            let src = shimsDir.appendingPathComponent(shim)
            guard fm.fileExists(atPath: src.path) else { throw ModPatchError.missingShim(shim) }
            let dst = modsDir.appendingPathComponent(shim)
            if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
            try fm.copyItem(at: src, to: dst)
            copied.append(shim)
        }
        return copied
    }

    /// Auto-refreshes bundled shims already deployed in `mods/` when WinMac.app ships a newer build
    /// (for example the lock-free `wm_arm64_guard.dll` deadlock fix).
    static func syncBundledShimsIfPresent(in modsDir: URL, shimsDir: URL) {
        let fm = FileManager.default
        for shim in [guardShimName, winhttpShimName] {
            let src = shimsDir.appendingPathComponent(shim)
            let dst = modsDir.appendingPathComponent(shim)
            guard fm.fileExists(atPath: src.path), fm.fileExists(atPath: dst.path) else { continue }
            guard let srcData = try? Data(contentsOf: src),
                  let dstData = try? Data(contentsOf: dst),
                  srcData != dstData else { continue }
            try? fm.removeItem(at: dst)
            try? fm.copyItem(at: src, to: dst)
        }
    }

    // MARK: - Low-level LE helpers

    private static func u16(_ d: Data, _ off: Int) -> UInt16? {
        guard off >= 0, off + 2 <= d.count else { return nil }
        return UInt16(d[off]) | (UInt16(d[off + 1]) << 8)
    }

    private static func u32(_ d: Data, _ off: Int) -> UInt32? {
        guard off >= 0, off + 4 <= d.count else { return nil }
        return UInt32(d[off])
            | (UInt32(d[off + 1]) << 8)
            | (UInt32(d[off + 2]) << 16)
            | (UInt32(d[off + 3]) << 24)
    }

    private static func u64(_ d: Data, _ off: Int) -> UInt64? {
        guard let lo = u32(d, off), let hi = u32(d, off + 4) else { return nil }
        return UInt64(lo) | (UInt64(hi) << 32)
    }

    private static func writeU16(_ d: inout Data, _ off: Int, _ val: UInt16) {
        d[off] = UInt8(val & 0xFF)
        d[off + 1] = UInt8((val >> 8) & 0xFF)
    }

    private static func writeU32(_ d: inout Data, _ off: Int, _ val: UInt32) {
        d[off] = UInt8(val & 0xFF)
        d[off + 1] = UInt8((val >> 8) & 0xFF)
        d[off + 2] = UInt8((val >> 16) & 0xFF)
        d[off + 3] = UInt8((val >> 24) & 0xFF)
    }

    private static func appendU16(_ d: inout Data, _ val: UInt16) {
        var v = val.littleEndian
        d.append(Data(bytes: &v, count: 2))
    }

    private static func appendU32(_ d: inout Data, _ val: UInt32) {
        var v = val.littleEndian
        d.append(Data(bytes: &v, count: 4))
    }

    private static func appendU64(_ d: inout Data, _ val: UInt64) {
        var v = val.littleEndian
        d.append(Data(bytes: &v, count: 8))
    }

    private static func alignUp(_ value: UInt32, _ align: UInt32) -> UInt32 {
        guard align > 1 else { return value }
        return (value + align - 1) & ~(align - 1)
    }

    private static func readCString(_ d: Data, _ off: Int) -> String? {
        guard off >= 0, off < d.count else { return nil }
        var end = off
        let limit = min(d.count, off + 512)
        while end < limit && d[end] != 0 { end += 1 }
        return String(data: d[off..<end], encoding: .ascii)
    }

    private static func rvaToOffset(_ sections: [SectionInfo], _ rva: UInt32) -> Int? {
        for s in sections {
            let span = max(s.virtSize, s.rawSize)
            if rva >= s.virtAddr && rva < s.virtAddr &+ span {
                let delta = rva - s.virtAddr
                if delta < s.rawSize { return Int(s.rawPtr &+ delta) }
            }
        }
        return nil
    }

    private static func parseSections(_ data: Data, secTable: Int, count: Int) -> [SectionInfo] {
        var out: [SectionInfo] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let off = secTable + i * 40
            guard off + 40 <= data.count else { break }
            let nameBytes = data[off..<(off + 8)].prefix { $0 != 0 }
            let name = String(data: nameBytes, encoding: .ascii) ?? ""
            guard let vs = u32(data, off + 8),
                  let va = u32(data, off + 12),
                  let rs = u32(data, off + 16),
                  let rp = u32(data, off + 20),
                  let ch = u32(data, off + 36) else { break }
            out.append(SectionInfo(name: name, virtSize: vs, virtAddr: va, rawSize: rs, rawPtr: rp, characteristics: ch))
        }
        return out
    }

    // MARK: - PE32+ Binary Patch & Restore

    private struct RawImportDesc {
        var dllName: String
        var firstThunkRVA: UInt32
        var thunks: [UInt64]
    }

    private struct PlannedImportDesc {
        var dllName: String
        var firstThunkRVA: UInt32
        var entries: [PlannedThunk]
    }

    private enum PlannedThunk {
        case original(UInt64)
        case newName(String)
    }

    private struct ExistingExport {
        var name: String
        var funcRVA: UInt32
    }

    static func patch(fileURL: URL, shimsDir: URL, packFolder: URL? = nil) throws -> ModPatchResult {
        let info = ModPeInfo.inspect(url: fileURL)
        guard info.arch == .x86_64 else {
            throw ModPatchError.unsupportedArch("Only 64-bit x86_64 PE32+ binaries can be patched (found \(info.arch.rawValue)).")
        }

        var data = try Data(contentsOf: fileURL)
        guard data.count >= 0x40, data[0] == 0x4D, data[1] == 0x5A,
              let peOff32 = u32(data, 0x3C) else {
            throw ModPatchError.invalidPE("Missing MZ/PE header.")
        }
        let pe = Int(peOff32)
        let coff = pe + 4
        guard pe + 24 <= data.count,
              data[pe] == 0x50, data[pe + 1] == 0x45, data[pe + 2] == 0, data[pe + 3] == 0,
              let numSec = u16(data, coff + 2),
              let optSize = u16(data, coff + 16) else {
            throw ModPatchError.invalidPE("Truncated PE header.")
        }
        let opt = coff + 20
        guard u16(data, opt) == 0x20B else {
            throw ModPatchError.unsupportedArch("Only PE32+ (64-bit) binaries are supported.")
        }
        guard let secAlign = u32(data, opt + 32),
              let fileAlign = u32(data, opt + 36),
              let sizeOfHeaders = u32(data, opt + 60) else {
            throw ModPatchError.invalidPE("Missing alignment fields.")
        }
        let secTable = opt + Int(optSize)
        let sections = parseSections(data, secTable: secTable, count: Int(numSec))
        let looksPacked = sections.contains {
            let low = $0.name.lowercased()
            return low.hasPrefix("upx") || low.hasPrefix(".vmp") || low.contains("themida") || low.contains("enigma")
        }
        if looksPacked { throw ModPatchError.packedBinary }

        let newSecHeaderOff = secTable + Int(numSec) * 40
        guard newSecHeaderOff + 40 <= Int(sizeOfHeaders), newSecHeaderOff + 40 <= data.count else {
            throw ModPatchError.noHeaderRoom
        }

        let maxVAEnd = sections.map { $0.virtAddr &+ max($0.virtSize, $0.rawSize) }.max() ?? 0x1000
        let wmacVA = alignUp(maxVAEnd, secAlign)
        let wmacRawOff = alignUp(UInt32(data.count), fileAlign)
        let ddBase = opt + 112

        var rawDescs: [RawImportDesc] = []
        if let imRva = u32(data, ddBase + 8), imRva != 0,
           var descOff = rvaToOffset(sections, imRva) {
            for _ in 0..<512 {
                guard descOff + 20 <= data.count,
                      let origFT = u32(data, descOff),
                      let nameRva = u32(data, descOff + 12),
                      let firstFT = u32(data, descOff + 16) else { break }
                if origFT == 0 && nameRva == 0 && firstFT == 0 { break }
                let dllName = rvaToOffset(sections, nameRva).flatMap { readCString(data, $0) } ?? ""
                let iltRva = origFT != 0 ? origFT : firstFT
                var thunks: [UInt64] = []
                if var tOff = rvaToOffset(sections, iltRva) {
                    for _ in 0..<4096 {
                        guard let v = u64(data, tOff), v != 0 else { break }
                        thunks.append(v)
                        tOff += 8
                    }
                }
                rawDescs.append(RawImportDesc(dllName: dllName, firstThunkRVA: firstFT, thunks: thunks))
                descOff += 20
            }
        }

        var planned: [PlannedImportDesc] = []
        var redirectedFns: [String] = []
        var redirectedWinHttp = false
        var needsGuardShim = false
        let ordFlag: UInt64 = 1 << 63

        for desc in rawDescs {
            let low = desc.dllName.lowercased()
            if low == "winhttp.dll" || low == "winhttp" {
                redirectedWinHttp = true
                planned.append(PlannedImportDesc(
                    dllName: winhttpShimName,
                    firstThunkRVA: desc.firstThunkRVA,
                    entries: desc.thunks.map { .original($0) }
                ))
                continue
            }
            if !isGuardableHostDLL(low) || desc.thunks.isEmpty {
                planned.append(PlannedImportDesc(
                    dllName: desc.dllName,
                    firstThunkRVA: desc.firstThunkRVA,
                    entries: desc.thunks.map { .original($0) }
                ))
                continue
            }

            var currentDLL: String? = nil
            var currentStart = 0
            var currentEntries: [PlannedThunk] = []

            func flush() {
                guard let dll = currentDLL, !currentEntries.isEmpty else { return }
                planned.append(PlannedImportDesc(
                    dllName: dll,
                    firstThunkRVA: desc.firstThunkRVA &+ UInt32(currentStart * 8),
                    entries: currentEntries
                ))
                currentEntries.removeAll()
                currentDLL = nil
            }

            for (idx, rawThunk) in desc.thunks.enumerated() {
                var targetDLL = desc.dllName
                var item: PlannedThunk = .original(rawThunk)
                if (rawThunk & ordFlag) == 0 {
                    let hintRva = UInt32(rawThunk & 0xFFFF_FFFF)
                    if let hOff = rvaToOffset(sections, hintRva),
                       let fnName = readCString(data, hOff + 2),
                       let safeName = guardedFunctionMap[fnName] {
                        targetDLL = guardShimName
                        item = .newName(safeName)
                        needsGuardShim = true
                        if !redirectedFns.contains(fnName) { redirectedFns.append(fnName) }
                    }
                }
                if currentDLL != targetDLL {
                    flush()
                    currentDLL = targetDLL
                    currentStart = idx
                }
                currentEntries.append(item)
            }
            flush()
        }

        var wmac = Data()
        let safeStubRVA = wmacVA
        // x86_64: mov eax, 1 ; ret ; int3 ; int3
        wmac.append(contentsOf: [0xB8, 0x01, 0x00, 0x00, 0x00, 0xC3, 0xCC, 0xCC])

        func emitCString(_ s: String) -> UInt32 {
            let rva = wmacVA &+ UInt32(wmac.count)
            wmac.append(contentsOf: s.utf8)
            wmac.append(0)
            if wmac.count % 2 != 0 { wmac.append(0) }
            return rva
        }

        func emitHintName(_ name: String) -> UInt32 {
            if wmac.count % 2 != 0 { wmac.append(0) }
            let rva = wmacVA &+ UInt32(wmac.count)
            appendU16(&wmac, 0)
            wmac.append(contentsOf: name.utf8)
            wmac.append(0)
            if wmac.count % 2 != 0 { wmac.append(0) }
            return rva
        }

        func alignWmac(_ a: Int) {
            while wmac.count % a != 0 { wmac.append(0) }
        }

        // Redirect Delay-Load Imports [13] for winhttp.dll as well.
        if let dRva = u32(data, ddBase + 13 * 8), dRva != 0,
           var dOff = rvaToOffset(sections, dRva) {
            for _ in 0..<128 {
                guard dOff + 32 <= data.count,
                      let attrs = u32(data, dOff),
                      let nameRva = u32(data, dOff + 4) else { break }
                if attrs == 0 && nameRva == 0 { break }
                if let strOff = rvaToOffset(sections, nameRva), let dll = readCString(data, strOff) {
                    let low = dll.lowercased()
                    if low == "winhttp.dll" || low == "winhttp" {
                        let newNameRVA = emitCString(winhttpShimName)
                        writeU32(&data, dOff + 4, newNameRVA)
                        redirectedWinHttp = true
                    }
                }
                dOff += 32
            }
        }

        var newImportRVA: UInt32 = 0
        var newImportSize: UInt32 = 0
        if !planned.isEmpty {
            var dllNameRVAs: [String: UInt32] = [:]
            var iltRVAs: [UInt32] = []

            for desc in planned {
                if dllNameRVAs[desc.dllName] == nil {
                    dllNameRVAs[desc.dllName] = emitCString(desc.dllName)
                }
                var resolvedEntries: [UInt64] = []
                resolvedEntries.reserveCapacity(desc.entries.count)
                for entry in desc.entries {
                    switch entry {
                    case .original(let v): resolvedEntries.append(v)
                    case .newName(let fn): resolvedEntries.append(UInt64(emitHintName(fn)))
                    }
                }
                alignWmac(8)
                let iltRVA = wmacVA &+ UInt32(wmac.count)
                for v in resolvedEntries { appendU64(&wmac, v) }
                appendU64(&wmac, 0)
                iltRVAs.append(iltRVA)
            }

            alignWmac(4)
            newImportRVA = wmacVA &+ UInt32(wmac.count)
            for (idx, desc) in planned.enumerated() {
                appendU32(&wmac, iltRVAs[idx])
                appendU32(&wmac, 0)
                appendU32(&wmac, 0)
                appendU32(&wmac, dllNameRVAs[desc.dllName]!)
                appendU32(&wmac, desc.firstThunkRVA)
            }
            wmac.append(Data(count: 20))
            newImportSize = UInt32((planned.count + 1) * 20)
        }

        // Append winmac_arm64ec_safe export cleanly while preserving existing exports.
        var exportedSafeMarker = false
        let existingExRVA = u32(data, ddBase) ?? 0
        let existingExSize = u32(data, ddBase + 4) ?? 0
        var existingNamedExports: [ExistingExport] = []
        var existingExportDLLName = fileURL.lastPathComponent
        var preserveExistingExportsCleanly = true

        if existingExRVA != 0, let eo = rvaToOffset(sections, existingExRVA) {
            if let nrva = u32(data, eo + 12), let noff = rvaToOffset(sections, nrva),
               let s = readCString(data, noff), !s.isEmpty {
                existingExportDLLName = s
            }
            let numFuncs = Int(u32(data, eo + 20) ?? 0)
            let numNames = Int(u32(data, eo + 24) ?? 0)
            let funcsRVA = u32(data, eo + 28) ?? 0
            let namesRVA = u32(data, eo + 32) ?? 0
            let ordsRVA = u32(data, eo + 36) ?? 0

            if numFuncs == numNames,
               let fo = rvaToOffset(sections, funcsRVA),
               let no = rvaToOffset(sections, namesRVA),
               let oo = rvaToOffset(sections, ordsRVA) {
                for i in 0..<numNames {
                    guard let nrva = u32(data, no + i * 4),
                          let strOff = rvaToOffset(sections, nrva),
                          let name = readCString(data, strOff),
                          let ordIdx = u16(data, oo + i * 2),
                          let fnRVA = u32(data, fo + Int(ordIdx) * 4) else {
                        preserveExistingExportsCleanly = false
                        break
                    }
                    if fnRVA >= existingExRVA && fnRVA < existingExRVA &+ existingExSize {
                        preserveExistingExportsCleanly = false
                        break
                    }
                    existingNamedExports.append(ExistingExport(name: name, funcRVA: fnRVA))
                }
            } else {
                preserveExistingExportsCleanly = false
            }
        }

        if existingExRVA == 0 || preserveExistingExportsCleanly {
            if !existingNamedExports.contains(where: { $0.name == "winmac_arm64ec_safe" || $0.name == "vicehook_arm64ec_safe" }) {
                existingNamedExports.append(ExistingExport(name: "winmac_arm64ec_safe", funcRVA: safeStubRVA))
            }
            existingNamedExports.sort { $0.name < $1.name }

            let dllNameRVA = emitCString(existingExportDLLName)
            var nameRVAs: [UInt32] = []
            for ex in existingNamedExports { nameRVAs.append(emitCString(ex.name)) }

            alignWmac(4)
            let addrFuncsRVA = wmacVA &+ UInt32(wmac.count)
            for ex in existingNamedExports { appendU32(&wmac, ex.funcRVA) }

            let addrNamesRVA = wmacVA &+ UInt32(wmac.count)
            for nrva in nameRVAs { appendU32(&wmac, nrva) }

            let addrOrdsRVA = wmacVA &+ UInt32(wmac.count)
            for i in 0..<existingNamedExports.count { appendU16(&wmac, UInt16(i)) }

            alignWmac(4)
            let newExportRVA = wmacVA &+ UInt32(wmac.count)
            appendU32(&wmac, 0)
            appendU32(&wmac, 0)
            appendU16(&wmac, 0)
            appendU16(&wmac, 0)
            appendU32(&wmac, dllNameRVA)
            appendU32(&wmac, 1)
            appendU32(&wmac, UInt32(existingNamedExports.count))
            appendU32(&wmac, UInt32(existingNamedExports.count))
            appendU32(&wmac, addrFuncsRVA)
            appendU32(&wmac, addrNamesRVA)
            appendU32(&wmac, addrOrdsRVA)
            let newExportSize = UInt32(wmac.count) - (newExportRVA - wmacVA)

            writeU32(&data, ddBase, newExportRVA)
            writeU32(&data, ddBase + 4, newExportSize)
            exportedSafeMarker = true
        }

        let wmacVirtSize = UInt32(wmac.count)
        let wmacRawSize = alignUp(wmacVirtSize, fileAlign)
        while data.count < Int(wmacRawOff) { data.append(0) }
        data.append(wmac)
        while data.count < Int(wmacRawOff &+ wmacRawSize) { data.append(0) }

        let secName: [UInt8] = [0x2E, 0x77, 0x6D, 0x61, 0x63, 0x00, 0x00, 0x00] // ".wmac"
        for i in 0..<8 { data[newSecHeaderOff + i] = secName[i] }
        writeU32(&data, newSecHeaderOff + 8, wmacVirtSize)
        writeU32(&data, newSecHeaderOff + 12, wmacVA)
        writeU32(&data, newSecHeaderOff + 16, wmacRawSize)
        writeU32(&data, newSecHeaderOff + 20, wmacRawOff)
        writeU32(&data, newSecHeaderOff + 24, 0)
        writeU32(&data, newSecHeaderOff + 28, 0)
        writeU16(&data, newSecHeaderOff + 32, 0)
        writeU16(&data, newSecHeaderOff + 34, 0)
        writeU32(&data, newSecHeaderOff + 36, 0x6000_0020)

        writeU16(&data, coff + 2, numSec &+ 1)
        let newSizeOfImage = alignUp(wmacVA &+ max(wmacVirtSize, wmacRawSize), secAlign)
        writeU32(&data, opt + 56, newSizeOfImage)
        if newImportRVA != 0 {
            writeU32(&data, ddBase + 8, newImportRVA)
            writeU32(&data, ddBase + 12, newImportSize)
        }
        // Clear security cert & bound imports
        writeU32(&data, ddBase + 4 * 8, 0)
        writeU32(&data, ddBase + 4 * 8 + 4, 0)
        writeU32(&data, ddBase + 11 * 8, 0)
        writeU32(&data, ddBase + 11 * 8 + 4, 0)

        writeU32(&data, opt + 64, 0)
        writeU32(&data, opt + 64, computePEChecksum(data))

        let fm = FileManager.default
        let bak = backupURL(for: fileURL, packFolder: packFolder)
        try fm.createDirectory(at: bak.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: bak.path) {
            let legacy = fileURL.deletingLastPathComponent().appendingPathComponent(fileURL.lastPathComponent + ".orig.bak")
            if fm.fileExists(atPath: legacy.path) {
                try fm.moveItem(at: legacy, to: bak)
            } else {
                try fm.copyItem(at: fileURL, to: bak)
            }
        }
        try data.write(to: fileURL, options: .atomic)

        let destDir = fileURL.deletingLastPathComponent()
        var deployed: [String] = []
        let neededShims: [String] = (needsGuardShim ? [guardShimName] : []) + (redirectedWinHttp ? [winhttpShimName] : [])
        for shim in neededShims {
            let src = shimsDir.appendingPathComponent(shim)
            guard fm.fileExists(atPath: src.path) else { throw ModPatchError.missingShim(shim) }
            let dst = destDir.appendingPathComponent(shim)
            if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
            try fm.copyItem(at: src, to: dst)
            deployed.append(shim)
        }

        return ModPatchResult(
            redirectedFunctions: redirectedFns,
            redirectedWinHttp: redirectedWinHttp,
            exportedSafeMarker: exportedSafeMarker,
            deployedShims: deployed,
            backupURL: bak
        )
    }

    static func restore(fileURL: URL, modsDir: URL) throws {
        let fm = FileManager.default
        guard let src = findExistingBackup(for: fileURL, modsDir: modsDir) else {
            throw ModPatchError.missingBackup
        }
        let original = try Data(contentsOf: src)
        try original.write(to: fileURL, options: .atomic)
        try? fm.removeItem(at: src)
    }

    private static func computePEChecksum(_ data: Data) -> UInt32 {
        var sum: UInt64 = 0
        var i = 0
        let n = data.count
        while i + 1 < n {
            let word = UInt64(data[i]) | (UInt64(data[i + 1]) << 8)
            sum += word
            sum = (sum & 0xFFFF) + (sum >> 16)
            i += 2
        }
        if i < n {
            sum += UInt64(data[i])
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        sum = (sum & 0xFFFF) + (sum >> 16)
        return UInt32((sum & 0xFFFF) + UInt64(n))
    }
}

// MARK: - Per-Mod Named Folder Manager (`mods/packs/<ModName>/`)

enum ModPackManager {
    private static let ignoredScanDirs: Set<String> = [
        "source", "src", "tests", "test", "screenshots", "screenshot", "desktop",
        "docs", "doc", ".git", ".github", "build", "build-mingw", "obj",
        "examples", "example", "templates", "template", "sdk",
        "installer", "vscode", "backups", "packs", "disabled"
    ]

    private static let ignoredTemplateFiles: Set<String> = [
        "manifest.ini", "fake-game.lua", "test.lua", "spawn-car.js"
    ]

    static func packsDirectory(in modsDir: URL) -> URL {
        modsDir.appendingPathComponent("packs", isDirectory: true)
    }

    /// Produces a clean, readable folder name (e.g. "rtz-polyzones-in-game-interaction-zone_1798315307" -> "RTZ-PolyZones").
    static func cleanFolderName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip trailing numeric Nexus/archive timestamps like `_1798315307_134303` or `-0`
        if let re = try? NSRegularExpression(pattern: #"[_-]\d{4,}([_-]\d+)*$"#) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        // Strip file extensions if a single file name was passed
        for ext in [".dll", ".asi", ".zip", ".7z", ".rar"] where s.lowercased().hasSuffix(ext) {
            s = String(s.dropLast(ext.count))
        }
        // Keep safe filesystem characters
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filtered = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        let collapsed = filtered
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
        if collapsed.isEmpty { return "Imported-Mod" }
        return String(collapsed.prefix(48))
    }

    /// Scans a downloaded mod folder (or single file) and picks all usable plugins, scripts, and configs.
    static func scanPackage(at url: URL) -> ScannedModPackage {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        guard exists else {
            return ScannedModPackage(sourceURL: url, suggestedName: cleanFolderName(url.lastPathComponent), items: [], skippedDirs: [], notes: [])
        }
        if !isDir.boolValue {
            let name = url.lastPathComponent
            let ext = url.pathExtension.lowercased()
            var items: [DetectedModFile] = []
            if (ext == "dll" || ext == "asi") && !ModPEPatcher.helperShims.contains(name.lowercased()) {
                items.append(DetectedModFile(sourceURL: url, relativeSourcePath: name, destRelativePath: name, kind: .binaryPlugin, pe: ModPeInfo.inspect(url: url)))
            } else if ext == "luau" {
                items.append(DetectedModFile(sourceURL: url, relativeSourcePath: name, destRelativePath: "scripts/\(name)", kind: .luauScript, pe: nil))
            } else if ext == "lua" || ext == "js" {
                items.append(DetectedModFile(sourceURL: url, relativeSourcePath: name, destRelativePath: "scripts/\(name)", kind: .script, pe: nil))
            }
            return ScannedModPackage(sourceURL: url, suggestedName: cleanFolderName(url.deletingPathExtension().lastPathComponent), items: items, skippedDirs: [], notes: [])
        }

        var items: [DetectedModFile] = []
        var skipped = Set<String>()
        var notes: [String] = []
        let rootPath = url.standardizedFileURL.path

        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let fileURL as URL in en {
                let name = fileURL.lastPathComponent
                let low = name.lowercased()
                let vals = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if vals?.isDirectory == true {
                    if ignoredScanDirs.contains(low) {
                        skipped.insert(name)
                        en.skipDescendants()
                    }
                    continue
                }
                guard vals?.isRegularFile == true else { continue }
                let rel = fileURL.standardizedFileURL.path.replacingOccurrences(of: rootPath + "/", with: "")
                let relLow = rel.lowercased()
                let ext = fileURL.pathExtension.lowercased()

                if (ext == "dll" || ext == "asi") && !ModPEPatcher.helperShims.contains(low) {
                    let pe = ModPeInfo.inspect(url: fileURL)
                    // Skip non-PE or corrupted binaries so broken files aren't deployed into mods/.
                    guard pe.arch != .unknown else { continue }
                    items.append(DetectedModFile(
                        sourceURL: fileURL, relativeSourcePath: rel, destRelativePath: name,
                        kind: .binaryPlugin, pe: pe
                    ))
                } else if ext == "luau" {
                    guard !ignoredTemplateFiles.contains(low) else { continue }
                    let isLib = relLow.contains("/lib/") || relLow.hasPrefix("lib/")
                    let destRel = isLib ? "scripts/lib/\(name)" : "scripts/\(name)"
                    items.append(DetectedModFile(
                        sourceURL: fileURL, relativeSourcePath: rel, destRelativePath: destRel,
                        kind: isLib ? .luauLib : .luauScript, pe: nil
                    ))
                } else if ext == "lua" || ext == "js" {
                    if relLow.contains("example") || ignoredTemplateFiles.contains(low) || low.hasSuffix(".d.lua") { continue }
                    let destRel: String
                    if let r = relLow.range(of: "scripts/") {
                        destRel = String(rel[r.lowerBound...])
                    } else {
                        destRel = "scripts/\(name)"
                    }
                    items.append(DetectedModFile(
                        sourceURL: fileURL, relativeSourcePath: rel, destRelativePath: destRel,
                        kind: .script, pe: nil
                    ))
                } else if (ext == "ini" || ext == "theme") && !low.contains("desktop") && !ignoredTemplateFiles.contains(low) {
                    items.append(DetectedModFile(
                        sourceURL: fileURL, relativeSourcePath: rel, destRelativePath: name,
                        kind: .config, pe: nil
                    ))
                }
            }
        }

        if items.contains(where: { $0.kind == .luauScript || $0.kind == .luauLib }) {
            notes.append("Includes .luau scripts — installed into mods/scripts/ (requires ViceLuau.asi + ViceHook.dll).")
        }
        if items.contains(where: { $0.pe?.exportsVisePlugin == true }) {
            notes.append("Includes a VISE .asi plugin — hosted automatically by ViceHook.dll.")
        }
        items.sort { a, b in
            if a.kind.rawValue != b.kind.rawValue { return a.kind.rawValue < b.kind.rawValue }
            return a.relativeSourcePath < b.relativeSourcePath
        }
        return ScannedModPackage(
            sourceURL: url,
            suggestedName: cleanFolderName(url.lastPathComponent),
            items: items,
            skippedDirs: skipped.sorted(),
            notes: notes
        )
    }

    /// Lists all named mod folders under `mods/packs/<ModName>/`.
    static func listPacks(in modsDir: URL) -> [ModPackInfo] {
        let fm = FileManager.default
        let pDir = packsDirectory(in: modsDir)
        guard let entries = try? fm.contentsOfDirectory(
            at: pDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var out: [ModPackInfo] = []

        for folder in entries {
            let isDir = (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let manifestURL = folder.appendingPathComponent("pack.json")
            guard let raw = try? Data(contentsOf: manifestURL),
                  let manifest = try? dec.decode(ModPackManifest.self, from: raw) else { continue }

            var binaryCount = 0
            var scriptCount = 0
            var patchedCount = 0
            var needsPatchCount = 0
            for rel in manifest.deployedPaths {
                let low = rel.lowercased()
                if low.hasSuffix(".dll") || low.hasSuffix(".asi") {
                    binaryCount += 1
                    let activeURL = modsDir.appendingPathComponent(rel)
                    let disabledURL = modsDir.appendingPathComponent(rel + ".disabled")
                    let inspectURL = fm.fileExists(atPath: activeURL.path) ? activeURL : disabledURL
                    if fm.fileExists(atPath: inspectURL.path) {
                        let pe = ModPeInfo.inspect(url: inspectURL)
                        if pe.patchedWmac || pe.arm64ecSafe || pe.arch == .arm64 || pe.arch == .arm64ec {
                            patchedCount += 1
                        } else if pe.arch == .x86_64 {
                            needsPatchCount += 1
                        }
                    }
                } else if low.hasSuffix(".luau") || low.hasSuffix(".lua") || low.hasSuffix(".js") {
                    scriptCount += 1
                }
            }
            let bakDir = folder.appendingPathComponent("backups")
            let hasBackups = ((try? fm.contentsOfDirectory(atPath: bakDir.path)) ?? []).contains { $0.hasSuffix(".orig.bak") }
            out.append(ModPackInfo(
                name: manifest.name,
                folderURL: folder,
                manifest: manifest,
                binaryCount: binaryCount,
                scriptCount: scriptCount,
                patchedCount: patchedCount,
                needsPatchCount: needsPatchCount,
                hasBackups: hasBackups
            ))
        }
        out.sort { a, b in
            if a.name.lowercased() == "vicehook" { return true }
            if b.name.lowercased() == "vicehook" { return false }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return out
    }

    private static func saveManifest(_ manifest: ModPackManifest, in packFolder: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(manifest)
        try data.write(to: packFolder.appendingPathComponent("pack.json"), options: .atomic)
    }

    /// Installs a scanned package into `mods/packs/<CleanName>/`, deploys runtime files into `mods/`, and optionally patches x86_64 binaries.
    static func installPackage(
        _ scan: ScannedModPackage,
        as packName: String,
        into modsDir: URL,
        autoPatch: Bool,
        shimsDir: URL?
    ) throws -> (pack: ModPackInfo, patched: Int) {
        let clean = cleanFolderName(packName)
        guard !clean.isEmpty else { throw ModPatchError.invalidPackName }

        let fm = FileManager.default
        let packFolder = packsDirectory(in: modsDir).appendingPathComponent(clean, isDirectory: true)
        let filesFolder = packFolder.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: filesFolder, withIntermediateDirectories: true)

        var deployedPaths: [String] = []
        var patchedCount = 0
        var skippedNotes: [String] = []

        // Detect whether ViceMenu or script payloads exist so idle/duplicate runtimes aren't deployed into active mods/.
        let scanBinaryNames = Set(scan.items.filter { $0.kind == .binaryPlugin }.map { $0.destRelativePath.lowercased() })
        let hasViceMenu = scanBinaryNames.contains("vicemenu.asi")
            || fm.fileExists(atPath: modsDir.appendingPathComponent("ViceMenu.asi").path)
        let scriptsDir = modsDir.appendingPathComponent("scripts")
        let existingScripts = ((try? fm.contentsOfDirectory(atPath: scriptsDir.path)) ?? []).map { $0.lowercased() }
        let hasLuauPayload = scan.items.contains { $0.kind == .luauScript || $0.kind == .luauLib }
            || existingScripts.contains { $0.hasSuffix(".luau") }
        let hasJsPayload = scan.items.contains { $0.destRelativePath.lowercased().hasSuffix(".js") }
            || existingScripts.contains { $0.hasSuffix(".js") && !ignoredTemplateFiles.contains($0) }

        for item in scan.items {
            // 1. Store an organized backup copy inside mods/packs/<CleanName>/files/
            let storeDest = filesFolder.appendingPathComponent(item.destRelativePath)
            try fm.createDirectory(at: storeDest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: storeDest.path) { try? fm.removeItem(at: storeDest) }
            try fm.copyItem(at: item.sourceURL, to: storeDest)

            // Skip deploying redundant/idle script hosts to active mods/ so they don't add script-thread overhead.
            let destLow = item.destRelativePath.lowercased()
            if item.kind == .binaryPlugin {
                if destLow == "vicelua.asi" && hasViceMenu {
                    skippedNotes.append("Skipped ViceLua.asi (ViceMenu already runs Lua mods)")
                    continue
                }
                if destLow == "viceluau.asi" && !hasLuauPayload {
                    skippedNotes.append("Kept ViceLuau.asi archived (no .luau scripts installed)")
                    continue
                }
                if destLow == "vicejs.asi" && !hasJsPayload {
                    skippedNotes.append("Kept ViceJS.asi archived (no .js scripts installed)")
                    continue
                }
                if destLow == "vicemodsdk.asi" {
                    skippedNotes.append("Kept ViceModSdk.asi archived (enable manually if you install an SDK mod)")
                    continue
                }
            }

            // 2. Deploy to runtime location inside mods/
            let runtimeDest = modsDir.appendingPathComponent(item.destRelativePath)
            try fm.createDirectory(at: runtimeDest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: runtimeDest.path) { try? fm.removeItem(at: runtimeDest) }
            try fm.copyItem(at: item.sourceURL, to: runtimeDest)

            // 3. Auto-patch x86_64 binaries when requested; remove broken/unpatchable binaries cleanly.
            if autoPatch, item.kind == .binaryPlugin, let shimsDir {
                let pe = ModPeInfo.inspect(url: runtimeDest)
                if pe.arch == .unknown {
                    try? fm.removeItem(at: runtimeDest)
                    skippedNotes.append("Removed invalid binary \(item.destRelativePath)")
                    continue
                }
                if pe.arch == .x86_64 && (!pe.arm64ecSafe || pe.importsWinHttp) {
                    if (try? ModPEPatcher.patch(fileURL: runtimeDest, shimsDir: shimsDir, packFolder: packFolder)) != nil {
                        patchedCount += 1
                    }
                }
            }

            if !deployedPaths.contains(item.destRelativePath) {
                deployedPaths.append(item.destRelativePath)
            }
        }

        // Disable ViceHook GitHub update polling automatically to avoid startup stutter & WinHttp stub hits.
        if deployedPaths.contains(where: { $0.lowercased() == "vicehook.dll" }) {
            ensureViceHookOfflineConfig(in: modsDir)
        }

        let allNotes = scan.notes + skippedNotes
        let now = Date()
        let manifest = ModPackManifest(
            name: clean,
            enabled: true,
            deployedPaths: deployedPaths.sorted(),
            createdAt: now,
            updatedAt: now,
            notes: allNotes.isEmpty ? nil : allNotes.joined(separator: " · ")
        )
        try saveManifest(manifest, in: packFolder)

        let listed = listPacks(in: modsDir).first { $0.name == clean }
            ?? ModPackInfo(name: clean, folderURL: packFolder, manifest: manifest, binaryCount: 0, scriptCount: 0, patchedCount: patchedCount, needsPatchCount: 0, hasBackups: false)
        return (listed, patchedCount)
    }

    /// Sets `[updates] check=0` in `mods/ViceHook.ini` so ViceHook does not stall startup probing GitHub.
    static func ensureViceHookOfflineConfig(in modsDir: URL) {
        let ini = modsDir.appendingPathComponent("ViceHook.ini")
        let fm = FileManager.default
        if let text = try? String(contentsOf: ini, encoding: .utf8) {
            if text.contains("check=1") {
                let updated = text.replacingOccurrences(of: "check=1", with: "check=0")
                try? Data(updated.utf8).write(to: ini, options: .atomic)
            }
        } else if fm.fileExists(atPath: modsDir.appendingPathComponent("ViceHook.dll").path) {
            try? Data("[updates]\ncheck=0\n".utf8).write(to: ini, options: .atomic)
        }
    }

    /// Moves idle, redundant, or failed plugins out of active `mods/` into `mods/disabled/` so they never slow down the game.
    static func prunePlugins(_ names: [String], in modsDir: URL) -> [String] {
        let fm = FileManager.default
        let archiveDir = modsDir.appendingPathComponent("disabled", isDirectory: true)
        var moved: [String] = []
        for name in names {
            let src = modsDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            try? fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
            let dst = archiveDir.appendingPathComponent(name)
            if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
            if (try? fm.moveItem(at: src, to: dst)) != nil {
                moved.append(name)
            }
        }
        ensureViceHookOfflineConfig(in: modsDir)
        return moved
    }

    /// Groups existing loose files in `mods/` into cleanly named folders under `mods/packs/<ModName>/`
    /// and moves loose `.orig.bak` backups neatly into each pack's `backups/` folder.
    static func organizeExistingLooseMods(in modsDir: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: packsDirectory(in: modsDir), withIntermediateDirectories: true)

        let existingPacks = listPacks(in: modsDir)
        var alreadyTracked = Set<String>()
        for p in existingPacks {
            for rel in p.manifest.deployedPaths { alreadyTracked.insert(rel.lowercased()) }
        }

        let topEntries = (try? fm.contentsOfDirectory(
            at: modsDir, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []

        // Group rules for well-known suites & prefixes
        let viceHookFiles: Set<String> = [
            "vicehook.dll", "vicemenu.asi", "vicelua.asi", "viceluau.asi",
            "vicejs.asi", "vicemodsdk.asi", "manifest.ini"
        ]
        let viceHookScripts: Set<String> = [
            "debugdraw.lua", "fake-game.lua", "hudkit.lua", "main.lua", "mission.lua",
            "natives.lua", "nav.lua", "npc.lua", "spawn-car.js", "test.lua", "vh.d.lua", "vh.lua"
        ]

        var buckets: [String: [String]] = [:] // PackName -> [relative paths inside mods/]

        func assign(_ pack: String, _ rel: String) {
            guard !alreadyTracked.contains(rel.lowercased()) else { return }
            buckets[pack, default: []].append(rel)
            alreadyTracked.insert(rel.lowercased())
        }

        // 1. Classify top-level binaries & configs
        for u in topEntries {
            let name = u.lastPathComponent
            let low = name.lowercased()
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            if ModPEPatcher.helperShims.contains(low) || low.hasSuffix(".log") || low.hasSuffix(".orig.bak") {
                continue
            }
            let cleanName = low.hasSuffix(".disabled") ? String(name.dropLast(".disabled".count)) : name
            let cleanLow = cleanName.lowercased()

            if viceHookFiles.contains(cleanLow) {
                assign("ViceHook", cleanName)
            } else if cleanLow.contains("thai") {
                assign("GTA6-Thai-Mod", cleanName)
            } else if cleanLow.hasPrefix("vicerpf") {
                assign("ViceRPF-Mods", cleanName)
            } else if cleanLow.hasPrefix("rtz-") || cleanLow.hasPrefix("rtz_") {
                assign("RTZ-PolyZones", cleanName)
            } else if cleanLow.hasSuffix(".dll") || cleanLow.hasSuffix(".asi") {
                assign(cleanFolderName(cleanName), cleanName)
            }
        }

        // 2. Classify loose scripts in mods/scripts/
        let scriptsDir = modsDir.appendingPathComponent("scripts")
        if let scripts = try? fm.contentsOfDirectory(at: scriptsDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for u in scripts {
                let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isFile else { continue }
                let name = u.lastPathComponent
                let low = name.lowercased()
                let rel = "scripts/\(name)"
                if viceHookScripts.contains(low) {
                    assign("ViceHook", rel)
                } else if low.hasPrefix("rtz") || low.contains("polyzone") {
                    assign("RTZ-PolyZones", rel)
                } else if low.hasSuffix(".luau") || low.hasSuffix(".lua") || low.hasSuffix(".js") {
                    assign(cleanFolderName(u.deletingPathExtension().lastPathComponent), rel)
                }
            }
        }

        // 3. Create/update each named pack folder and move matching .orig.bak backups into it
        var packsTouched = 0
        for (packName, rels) in buckets where !rels.isEmpty {
            let packFolder = packsDirectory(in: modsDir).appendingPathComponent(packName, isDirectory: true)
            let filesFolder = packFolder.appendingPathComponent("files", isDirectory: true)
            let bakFolder = packFolder.appendingPathComponent("backups", isDirectory: true)
            try fm.createDirectory(at: filesFolder, withIntermediateDirectories: true)

            for rel in rels {
                let srcActive = modsDir.appendingPathComponent(rel)
                let srcDisabled = modsDir.appendingPathComponent(rel + ".disabled")
                let src = fm.fileExists(atPath: srcActive.path) ? srcActive : srcDisabled
                if fm.fileExists(atPath: src.path) {
                    let mirror = filesFolder.appendingPathComponent(rel)
                    try fm.createDirectory(at: mirror.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: mirror.path) {
                        try? fm.copyItem(at: src, to: mirror)
                    }
                }
                // Move matching .orig.bak from mods/ or mods/backups/ into pack's backups/
                let baseName = URL(fileURLWithPath: rel).lastPathComponent
                let bakName = baseName + ".orig.bak"
                for bakSrc in [
                    modsDir.appendingPathComponent(bakName),
                    ModPEPatcher.backupsFolder(in: modsDir).appendingPathComponent(bakName)
                ] where fm.fileExists(atPath: bakSrc.path) {
                    try fm.createDirectory(at: bakFolder, withIntermediateDirectories: true)
                    let bakDst = bakFolder.appendingPathComponent(bakName)
                    if fm.fileExists(atPath: bakDst.path) {
                        try? fm.removeItem(at: bakSrc)
                    } else {
                        try? fm.moveItem(at: bakSrc, to: bakDst)
                    }
                }
            }

            let manifestURL = packFolder.appendingPathComponent("pack.json")
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let now = Date()
            var manifest: ModPackManifest
            if let raw = try? Data(contentsOf: manifestURL), var existing = try? dec.decode(ModPackManifest.self, from: raw) {
                let merged = Set(existing.deployedPaths).union(rels)
                existing.deployedPaths = merged.sorted()
                existing.updatedAt = now
                manifest = existing
            } else {
                manifest = ModPackManifest(
                    name: packName,
                    enabled: true,
                    deployedPaths: rels.sorted(),
                    createdAt: now,
                    updatedAt: now,
                    notes: "Organized from mods/ folder."
                )
            }
            try saveManifest(manifest, in: packFolder)
            packsTouched += 1
        }

        // Sweep any remaining loose .orig.bak files into mods/backups/
        ModPEPatcher.migrateLegacyBackups(in: modsDir)
        return packsTouched
    }

    /// Toggles every deployed plugin/script belonging to a named pack ON or OFF cleanly.
    static func togglePack(_ pack: ModPackInfo, enabled: Bool, in modsDir: URL) throws {
        let fm = FileManager.default
        for rel in pack.manifest.deployedPaths {
            let activeURL = modsDir.appendingPathComponent(rel)
            let disabledURL = modsDir.appendingPathComponent(rel + ".disabled")
            if enabled {
                if !fm.fileExists(atPath: activeURL.path) && fm.fileExists(atPath: disabledURL.path) {
                    try fm.moveItem(at: disabledURL, to: activeURL)
                }
            } else {
                if fm.fileExists(atPath: activeURL.path) && !fm.fileExists(atPath: disabledURL.path) {
                    try fm.moveItem(at: activeURL, to: disabledURL)
                }
            }
        }
        var updated = pack.manifest
        updated.enabled = enabled
        updated.updatedAt = Date()
        try saveManifest(updated, in: pack.folderURL)
    }

    /// Patches all x86_64 binaries belonging to a named pack.
    static func patchPack(_ pack: ModPackInfo, in modsDir: URL, shimsDir: URL) throws -> Int {
        let fm = FileManager.default
        var patched = 0
        for rel in pack.manifest.deployedPaths {
            let low = rel.lowercased()
            guard low.hasSuffix(".dll") || low.hasSuffix(".asi") else { continue }
            let target = modsDir.appendingPathComponent(rel)
            guard fm.fileExists(atPath: target.path) else { continue }
            let pe = ModPeInfo.inspect(url: target)
            if pe.arch == .x86_64 && (!pe.arm64ecSafe || pe.importsWinHttp) {
                _ = try ModPEPatcher.patch(fileURL: target, shimsDir: shimsDir, packFolder: pack.folderURL)
                patched += 1
            }
        }
        return patched
    }

    /// Removes a named pack cleanly: deletes its deployed runtime files AND its `mods/packs/<Name>/` folder.
    static func removePack(_ pack: ModPackInfo, in modsDir: URL) throws {
        let fm = FileManager.default
        for rel in pack.manifest.deployedPaths {
            let activeURL = modsDir.appendingPathComponent(rel)
            let disabledURL = modsDir.appendingPathComponent(rel + ".disabled")
            if fm.fileExists(atPath: activeURL.path) { try? fm.removeItem(at: activeURL) }
            if fm.fileExists(atPath: disabledURL.path) { try? fm.removeItem(at: disabledURL) }
        }
        try fm.removeItem(at: pack.folderURL)
    }
}
