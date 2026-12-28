// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI
import UniformTypeIdentifiers

struct ModPeInfo: Equatable {
    enum Arch: String {
        case x86_64 = "x86_64"
        case arm64 = "ARM64"
        case arm64ec = "ARM64EC"
        case x86 = "x86 (32-bit)"
        case unknown = "Unknown"
    }

    let arch: Arch
    let importsWinHttp: Bool
    let arm64ecSafe: Bool

    static let unknown = ModPeInfo(arch: .unknown, importsWinHttp: false, arm64ecSafe: false)

    static func inspect(url: URL) -> ModPeInfo {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              data.count >= 0x40, data[0] == 0x4D, data[1] == 0x5A else {
            return .unknown
        }
        func u16(_ off: Int) -> UInt16? {
            guard off >= 0, off + 2 <= data.count else { return nil }
            return UInt16(data[off]) | (UInt16(data[off + 1]) << 8)
        }
        func u32(_ off: Int) -> UInt32? {
            guard off >= 0, off + 4 <= data.count else { return nil }
            return UInt32(data[off])
                | (UInt32(data[off + 1]) << 8)
                | (UInt32(data[off + 2]) << 16)
                | (UInt32(data[off + 3]) << 24)
        }
        guard let peOff32 = u32(0x3C) else { return .unknown }
        let peOff = Int(peOff32)
        guard peOff + 24 <= data.count,
              data[peOff] == 0x50, data[peOff + 1] == 0x45,
              data[peOff + 2] == 0, data[peOff + 3] == 0,
              let machine = u16(peOff + 4),
              let numSections = u16(peOff + 6),
              let optSize = u16(peOff + 20) else {
            return .unknown
        }
        var arch: Arch
        switch machine {
        case 0x8664: arch = .x86_64
        case 0xAA64: arch = .arm64
        case 0xA641: arch = .arm64ec
        case 0x014C: arch = .x86
        default: arch = .unknown
        }

        let optOff = peOff + 24
        let secOff = optOff + Int(optSize)
        func rvaToOffset(_ rva: UInt32) -> Int? {
            for i in 0..<Int(numSections) {
                let s = secOff + i * 40
                guard let vSize = u32(s + 8), let vAddr = u32(s + 12),
                      let rSize = u32(s + 16), let rPtr = u32(s + 20) else { return nil }
                let span = max(vSize, rSize)
                if rva >= vAddr && rva < vAddr &+ span {
                    let delta = rva - vAddr
                    if delta < rSize { return Int(rPtr) + Int(delta) }
                }
            }
            return nil
        }

        var importsWinHttp = false
        var arm64ecSafe = false
        if let magic = u16(optOff) {
            let ddBase: Int? = (magic == 0x10B) ? 96 : (magic == 0x20B ? 112 : nil)
            if let ddBase {
                // DataDirectory[10]: LoadConfig CHPEMetadataPointer identifies ARM64EC PE32+ images.
                if magic == 0x20B && arch == .x86_64 && Int(optSize) >= ddBase + 10 * 8 + 8,
                   let lcRva = u32(optOff + ddBase + 10 * 8), lcRva != 0,
                   let lcOff = rvaToOffset(lcRva),
                   let lcSize = u32(lcOff), lcSize >= 0xD0 {
                    let lo = u32(lcOff + 0xC8) ?? 0
                    let hi = u32(lcOff + 0xCC) ?? 0
                    if lo != 0 || hi != 0 { arch = .arm64ec }
                }
                // DataDirectory[0]: Export Table (check for ARM64EC-safe marker export).
                if Int(optSize) >= ddBase + 8,
                   let expRva = u32(optOff + ddBase), expRva != 0,
                   let expOff = rvaToOffset(expRva),
                   let numNames = u32(expOff + 24),
                   let namesRva = u32(expOff + 32),
                   let namesOff = rvaToOffset(namesRva) {
                    for i in 0..<min(Int(numNames), 2048) {
                        guard let nameRva = u32(namesOff + i * 4),
                              let nameOff = rvaToOffset(nameRva), nameOff < data.count else { continue }
                        let limit = min(data.count, nameOff + 128)
                        var end = nameOff
                        while end < limit && data[end] != 0 { end += 1 }
                        if let name = String(bytes: data[nameOff..<end], encoding: .utf8),
                           (name == "vicehook_arm64ec_safe" || name == "winmac_arm64ec_safe") {
                            arm64ecSafe = true
                            break
                        }
                    }
                }
                // DataDirectory[1]: Import Table (check for winhttp.dll).
                let rel = ddBase + 8
                if Int(optSize) >= rel + 8,
                   let impRva = u32(optOff + rel), impRva != 0,
                   var desc = rvaToOffset(impRva) {
                    for _ in 0..<512 {
                        guard let nameRva = u32(desc + 12) else { break }
                        let origThunk = u32(desc) ?? 0
                        let firstThunk = u32(desc + 16) ?? 0
                        if nameRva == 0 && origThunk == 0 && firstThunk == 0 { break }
                        if nameRva != 0, let nameOff = rvaToOffset(nameRva), nameOff < data.count {
                            let limit = min(data.count, nameOff + 256)
                            var end = nameOff
                            while end < limit && data[end] != 0 { end += 1 }
                            if let name = String(bytes: data[nameOff..<end], encoding: .utf8),
                               name.lowercased() == "winhttp.dll" {
                                importsWinHttp = true
                                break
                            }
                        }
                        desc += 20
                    }
                }
            }
        }
        return ModPeInfo(arch: arch, importsWinHttp: importsWinHttp, arm64ecSafe: arm64ecSafe)
    }
}

struct ModItem: Identifiable, Equatable {
    enum Kind: String {
        case asiHost = "ASI Host"
        case asi = "ASI"
        case dll = "DLL"
    }

    static let knownX64HookMods: Set<String> = ["vicehook.dll", "kerosene.asi"]

    let url: URL
    let displayName: String
    let kind: Kind
    let enabled: Bool
    let size: Int64
    let modified: Date
    let pe: ModPeInfo

    var id: String { url.path }

    var isKnownX64Hook: Bool {
        pe.arch == .x86_64 && !pe.arm64ecSafe && Self.knownX64HookMods.contains(displayName.lowercased())
    }

    var blocksOnArm64: Bool {
        pe.arch == .x86 || (!pe.arm64ecSafe && (pe.importsWinHttp || isKnownX64Hook))
    }

    var warnsOnArm64: Bool {
        pe.arch == .x86_64 && !pe.arm64ecSafe && !blocksOnArm64
    }

    var blocksOnRosetta: Bool {
        pe.arch == .arm64 || pe.arch == .arm64ec || pe.arch == .x86
    }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

struct ModFolderSnapshot: Equatable {
    var exists = false
    var plugins: [ModItem] = []
    var extras: [URL] = []

    var activeCount: Int { plugins.filter(\.enabled).count }
    var disabledCount: Int { plugins.filter { !$0.enabled }.count }

    static func scan(_ path: String) -> ModFolderSnapshot {
        guard !path.isEmpty else { return ModFolderSnapshot() }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return ModFolderSnapshot()
        }
        let folder = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []

        var plugins: [ModItem] = []
        var extras: [URL] = []
        for url in entries {
            let rv = try? url.resourceValues(forKeys: Set(keys))
            let isFile = rv?.isRegularFile ?? false
            let lower = url.lastPathComponent.lowercased()
            if isFile, let parsed = parsePlugin(url: url, lower: lower,
                                                size: Int64(rv?.fileSize ?? 0),
                                                modified: rv?.contentModificationDate ?? .distantPast) {
                plugins.append(parsed)
            } else {
                extras.append(url)
            }
        }
        plugins.sort { a, b in
            if (a.kind == .asiHost) != (b.kind == .asiHost) { return a.kind == .asiHost }
            if a.enabled != b.enabled { return a.enabled }
            return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
        }
        extras.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return ModFolderSnapshot(exists: true, plugins: plugins, extras: extras)
    }

    private static func parsePlugin(url: URL, lower: String, size: Int64, modified: Date) -> ModItem? {
        let disabledSuffix = ".disabled"
        let enabled = !lower.hasSuffix(disabledSuffix)
        let baseName = enabled
            ? url.lastPathComponent
            : String(url.lastPathComponent.dropLast(disabledSuffix.count))
        let baseLower = baseName.lowercased()
        if baseLower == "wm_arm64_guard.dll" || baseLower == "wm_winhttp_stub.dll" {
            return nil
        }
        let kind: ModItem.Kind
        if baseLower == "vicehook.dll" {
            kind = .asiHost
        } else if baseLower.hasSuffix(".asi") {
            kind = .asi
        } else if baseLower.hasSuffix(".dll") {
            kind = .dll
        } else {
            return nil
        }
        return ModItem(
            url: url,
            displayName: baseName,
            kind: kind,
            enabled: enabled,
            size: size,
            modified: modified,
            pe: ModPeInfo.inspect(url: url)
        )
    }

    static func toggle(_ item: ModItem, to enable: Bool) throws {
        guard item.enabled != enable else { return }
        let targetName = enable ? item.displayName : item.displayName + ".disabled"
        let destination = item.url.deletingLastPathComponent().appendingPathComponent(targetName)
        if FileManager.default.fileExists(atPath: destination.path) {
            throw NSError(domain: "WinMacMods", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "A file named \(targetName) already exists in the mods folder."])
        }
        try FileManager.default.moveItem(at: item.url, to: destination)
    }
}

struct ModsPage: View {
    @ObservedObject var s: Session
    @State private var snapshot = ModFolderSnapshot()
    @State private var filter = "all"
    @State private var search = ""
    @State private var note: String?
    @State private var isError = false
    @State private var dropping = false
    @State private var showExtras = false

    private var filteredPlugins: [ModItem] {
        snapshot.plugins.filter { item in
            let matchesTab = filter == "all" || (filter == "active" && item.enabled) || (filter == "disabled" && !item.enabled)
            let matchesSearch = search.isEmpty || item.displayName.localizedCaseInsensitiveContains(search)
            return matchesTab && matchesSearch
        }
    }

    var body: some View {
        PageBody {
            headerCard
            runtimeCard
            if let note {
                HStack(spacing: 10) {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? warning : mint)
                    Text(note).wraps()
                    Spacer()
                    Button("OK") { self.note = nil }
                }
                .padding(12)
                .background((isError ? warning : mint).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            if !s.settings.modsDir.isEmpty {
                pluginsCard
                if !snapshot.extras.isEmpty {
                    extrasCard
                }
            }
            compatibilityCard
        }
        .onAppear {
            ensureDefaultModsFolder()
            reload()
        }
        .onChange(of: s.settings.modsDir) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func reload() {
        snapshot = ModFolderSnapshot.scan(s.settings.modsDir)
    }

    private func notify(_ text: String, error: Bool = false) {
        note = text
        isError = error
    }

    private var localModsFolder: URL? {
        let candidate = root.appendingPathComponent("mods")
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir) && isDir.boolValue ? candidate : nil
    }

    private var modPatcherAppURL: URL? {
        let candidates = [
            root.appendingPathComponent("WinMacModPatcher.app"),
            root.deletingLastPathComponent().appendingPathComponent("WinMacModPatcher.app"),
            URL(fileURLWithPath: "/Volumes/PortableSSD/WinMacModPatcher/WinMacModPatcher.app"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Creates `<WinMac>/mods` automatically if missing and links it when no mods folder is set yet.
    private func ensureDefaultModsFolder() {
        guard s.settings.modsDir.isEmpty else { return }
        let candidate = root.appendingPathComponent("mods")
        let fm = FileManager.default
        if !fm.fileExists(atPath: candidate.path) {
            try? fm.createDirectory(at: candidate, withIntermediateDirectories: true)
        }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
            s.settings.modsDir = candidate.path
        }
    }

    private var usingArm64Runtime: Bool {
        s.settings.arm64Translator != nil || s.settings.extra["WINMAC_WINE_ARM64"] == "1"
    }

    private var activeArm64Blockers: [ModItem] {
        snapshot.plugins.filter { $0.enabled && $0.blocksOnArm64 }
    }

    private var activeArm64Warnings: [ModItem] {
        snapshot.plugins.filter { $0.enabled && $0.warnsOnArm64 }
    }

    private var activeRosettaBlockers: [ModItem] {
        snapshot.plugins.filter { $0.enabled && $0.blocksOnRosetta }
    }

    private var runtimeCard: some View {
        let arm64Ready = Settings.arm64Supported && Settings.arm64Installed(root: root)
        return Panel(spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Wine Runtime").font(.headline)
                        Tag(usingArm64Runtime ? "Native ARM64EC" : "Rosetta 2 (x86_64)",
                            color: usingArm64Runtime ? .accentColor : mint)
                    }
                    Text(usingArm64Runtime
                         ? "Runs native arm64ec winmac.exe. x86_64 hook mods (ViceHook, Kerosene) and winhttp.dll mods require Rosetta 2."
                         : "Recommended safe default for x86_64 .dll / .asi hook mods and winhttp.dll plugins.")
                        .font(.callout).foregroundStyle(.secondary).wraps()
                }
                Spacer()
                HStack(spacing: 6) {
                    Button("Rosetta 2 (Safe)") {
                        s.settings.values.removeValue(forKey: wineRuntime.id)
                        s.settings.extra.removeValue(forKey: "WINMAC_WINE_ARM64")
                        notify("Switched runtime to Rosetta 2 (x86_64 — safe for hook & winhttp.dll mods).")
                    }
                    .buttonStyle(QuickChip(active: !usingArm64Runtime))
                    .disabled(s.running)

                    if arm64Ready {
                        Button("Native ARM64") {
                            let mode = Settings.arm64CrossArchInstalled(root: root) ? "arm64-crossarch" : "arm64-fex"
                            s.settings.values[wineRuntime.id] = mode
                            notify("Switched runtime to Native ARM64 (\(mode)).")
                        }
                        .buttonStyle(QuickChip(active: usingArm64Runtime))
                        .disabled(s.running)
                    }
                }
            }

            if s.settings.modsEnabled && usingArm64Runtime && !activeArm64Blockers.isEmpty {
                let names = activeArm64Blockers.map(\.displayName).joined(separator: ", ")
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(warning).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Incompatible with Native ARM64EC: \(names)").fontWeight(.semibold)
                        Text("x86_64 host-hook mods crash ARM64EC with 0xc000001d (ILLEGAL_INSTRUCTION), and winhttp.dll plugins crash ARM64EC Wine. WinMac will skip these on ARM64EC — switch to Rosetta 2 to load them.")
                            .font(.callout).foregroundStyle(.secondary).wraps()
                    }
                    Spacer()
                    Button("Switch to Rosetta 2") {
                        s.settings.values.removeValue(forKey: wineRuntime.id)
                        s.settings.extra.removeValue(forKey: "WINMAC_WINE_ARM64")
                        notify("Switched runtime to Rosetta 2 so your x86_64 mods can load safely.")
                    }.buttonStyle(QuickChip(active: true)).disabled(s.running)
                }
                .padding(10)
                .background(warning.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            } else if s.settings.modsEnabled && usingArm64Runtime && !activeArm64Warnings.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill").foregroundStyle(warning).padding(.top, 2)
                    Text("You have \(activeArm64Warnings.count) x86_64 plugin(s) enabled under Native ARM64EC. Data-patch mods may work, but hook-based plugins should use Rosetta 2.")
                        .font(.callout).foregroundStyle(.secondary).wraps()
                    Spacer()
                }
                .padding(10)
                .background(warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            } else if s.settings.modsEnabled && !usingArm64Runtime && !activeRosettaBlockers.isEmpty {
                let names = activeRosettaBlockers.map(\.displayName).joined(separator: ", ")
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(warning).padding(.top, 2)
                    Text("ARM64/incompatible plugin(s) detected under Rosetta 2: \(names). Switch to Native ARM64 or disable them.")
                        .font(.callout).foregroundStyle(.secondary).wraps()
                    Spacer()
                }
                .padding(10)
                .background(warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: Cards

    private var headerCard: some View {
        Panel(spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(s.settings.modsEnabled ? mint.opacity(0.16) : Color.primary.opacity(0.07))
                        .frame(width: 46, height: 46)
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.title2)
                        .foregroundStyle(s.settings.modsEnabled ? mint : .secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Mods Loader").font(.title3.bold())
                        if s.settings.modsEnabled {
                            Tag(snapshot.exists ? "\(snapshot.activeCount) active" : "Enabled", color: mint)
                            if snapshot.disabledCount > 0 {
                                Tag("\(snapshot.disabledCount) off")
                            }
                        } else {
                            Tag("Off")
                        }
                    }
                    Text("Load .dll and .asi plugins from your mods folder when launching the game.")
                        .font(.callout).foregroundStyle(.secondary).wraps()
                }
                Spacer()
                Toggle("Enable Mods", isOn: $s.settings.modsEnabled)
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(s.running)
                    .help(s.running ? "Quit the game before changing mods." : "Turn mod loading on or off for the next launch")
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(mint.opacity(0.85))
                    Text(s.settings.modsDir.isEmpty ? "No mods folder selected" : s.settings.modsDir)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(s.settings.modsDir.isEmpty ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(s.settings.modsDir)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))

                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Button(s.settings.modsDir.isEmpty ? "Choose Folder…" : "Change Folder…") {
                        s.choose("mods")
                        reload()
                    }.buttonStyle(QuickChip(active: true)).disabled(s.running)
                    if !s.settings.modsDir.isEmpty {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: s.settings.modsDir))
                        } label: {
                            Label("Open mods/ in Finder", systemImage: "arrow.up.forward.square")
                        }.buttonStyle(QuickChip())
                        if let patcher = modPatcherAppURL {
                            Button {
                                NSWorkspace.shared.open(patcher)
                            } label: {
                                Label("Open ARM64 Mod Patcher", systemImage: "wand.and.stars")
                            }.buttonStyle(QuickChip())
                        }
                        Button { reload() } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }.buttonStyle(QuickChip())
                        Button {
                            s.settings.modsDir = ""
                            s.settings.modsEnabled = false
                            reload()
                        } label: {
                            Label("Clear", systemImage: "xmark.circle")
                        }.buttonStyle(QuickChip()).disabled(s.running)
                    } else {
                        Button {
                            ensureDefaultModsFolder()
                            reload()
                            if !s.settings.modsDir.isEmpty {
                                notify("Created and linked mods/ folder beside WinMac.app.")
                            }
                        } label: {
                            Label("Create & Link mods/", systemImage: "folder.badge.plus")
                        }.buttonStyle(QuickChip()).disabled(s.running)
                    }
                }
            }

            if s.settings.modsDir.isEmpty, let local = localModsFolder {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(mint)
                    Text("Found `mods/` in your WinMac folder.").font(.callout)
                    Spacer()
                    Button("Use this mods folder") {
                        s.settings.modsDir = local.path
                        s.settings.modsEnabled = true
                        reload()
                        notify("Linked mods folder: \(local.lastPathComponent)")
                    }.buttonStyle(QuickChip(active: true)).disabled(s.running)
                }
                .padding(10)
                .background(mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }

            if s.settings.modsDir.isEmpty || dropping {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.doc.fill").font(.title3).foregroundStyle(dropping ? mint : .secondary)
                    Text(s.settings.modsDir.isEmpty
                         ? "Drop your mods folder here"
                         : "Drop a folder to switch, or drop .dll / .asi files to add them")
                        .font(.callout).foregroundStyle(dropping ? mint : .secondary)
                }
                .padding(16).frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(dropping ? AnyShapeStyle(mint) : AnyShapeStyle(.separator),
                                      style: StrokeStyle(lineWidth: 1.4, dash: [6, 5]))
                )
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            handleDrop(urls)
        } isTargeted: { dropping = $0 }
    }

    private var pluginsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Heading("Plugins (.dll / .asi)")
                Spacer()
                if !snapshot.plugins.isEmpty {
                    TextField("Filter plugins…", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                    Picker("Filter", selection: $filter) {
                        Text("All (\(snapshot.plugins.count))").tag("all")
                        Text("Active (\(snapshot.activeCount))").tag("active")
                        Text("Off (\(snapshot.disabledCount))").tag("disabled")
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }

            if !snapshot.exists {
                Panel {
                    Label("This mods folder does not exist or cannot be read. Choose another folder or turn Mods off.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(warning).wraps()
                }
            } else if snapshot.plugins.isEmpty {
                Panel {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No .dll or .asi plugins found directly inside this folder.").fontWeight(.medium)
                        Text("Place .dll / .asi plugin files at the top level of your mods folder, or drag and drop them onto the panel above. Click Refresh after adding files.")
                            .font(.callout).foregroundStyle(.secondary).wraps()
                    }
                }
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text(s.settings.modsEnabled
                             ? "Active plugins load automatically when the game starts."
                             : "Mods are currently turned off. Flip the master switch above to load active plugins.")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Enable all") { setAll(enabled: true) }
                            .disabled(s.running || snapshot.disabledCount == 0)
                        Button("Disable all") { setAll(enabled: false) }
                            .disabled(s.running || snapshot.activeCount == 0)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)

                    Divider()

                    if filteredPlugins.isEmpty {
                        Text("No plugins match the current filter.")
                            .foregroundStyle(.secondary)
                            .padding(18)
                    } else {
                        ForEach(filteredPlugins) { item in
                            if item.id != filteredPlugins.first?.id { Divider().padding(.leading, 16) }
                            pluginRow(item)
                        }
                    }
                }
                .card()
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func pluginRow(_ item: ModItem) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(item.enabled && s.settings.modsEnabled ? mint : Color.secondary.opacity(0.35))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(item.displayName)
                        .fontWeight(.medium)
                        .foregroundStyle(item.enabled ? .primary : .secondary)
                    Tag(item.kind.rawValue, color: item.kind == .asiHost ? mint : .secondary)
                    if item.pe.arch != .unknown {
                        Tag(item.pe.arch.rawValue, color: .secondary)
                    }
                    if item.pe.arm64ecSafe {
                        Tag("ARM64EC Safe", color: mint)
                    }
                    if item.pe.importsWinHttp && !item.pe.arm64ecSafe {
                        Tag("winhttp.dll", color: warning)
                    }
                    if item.enabled && usingArm64Runtime && item.blocksOnArm64 {
                        Tag("Needs Rosetta 2", color: warning)
                    } else if item.enabled && !usingArm64Runtime && item.blocksOnRosetta {
                        Tag("Needs ARM64", color: warning)
                    }
                    if !item.enabled { Tag("Disabled", color: warning) }
                }
                Text("\(item.sizeText) · Updated \(item.modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            .accessibilityLabel("Show \(item.displayName) in Finder")

            Toggle(item.displayName, isOn: Binding(
                get: { item.enabled },
                set: { next in
                    do {
                        try ModFolderSnapshot.toggle(item, to: next)
                        reload()
                    } catch {
                        notify(error.localizedDescription, error: true)
                    }
                }
            ))
            .toggleStyle(.switch).labelsHidden()
            .disabled(s.running)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .opacity(item.enabled ? 1 : 0.72)
    }

    private var extrasCard: some View {
        Panel(spacing: 10) {
            DisclosureGroup(isExpanded: $showExtras) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(snapshot.extras, id: \.path) { url in
                        HStack(spacing: 8) {
                            Image(systemName: url.hasDirectoryPath ? "folder.fill" : "doc.text")
                                .foregroundStyle(.secondary).frame(width: 16)
                            Text(url.lastPathComponent).font(.callout)
                            Spacer()
                            Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                .buttonStyle(.link).font(.callout)
                        }
                    }
                }.padding(.top, 8)
            } label: {
                HStack {
                    Text("Config files & other items in folder").font(.headline)
                    Spacer()
                    Text("\(snapshot.extras.count) items").font(.callout).foregroundStyle(.secondary)
                }
            }
            .tint(mint)
        }
    }

    private var compatibilityCard: some View {
        Panel(spacing: 10) {
            HStack {
                Label("How to Use Mods on WinMac (Step-by-Step Guide)", systemImage: "book.pages.fill")
                    .font(.headline)
                    .foregroundStyle(mint)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Adding & organizing mods").font(.subheadline.weight(.semibold))
                Text("• WinMac automatically creates and links the **mods/** folder beside WinMac.app. Click **Open mods/ in Finder** (or drag & drop **.dll** / **.asi** files onto the panel above), then turn on the master switch.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                Text("• If **ViceHook.dll** is in **mods/**, it loads first and automatically hosts **.asi** plugins (such as **ViceMenu.asi**) and Lua/JS scripts inside **mods/scripts/**.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                Text("• Toggling any plugin off renames it with `.disabled` (safe and reversible) without touching its `.ini` settings.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 6) {
                Text("2. Native ARM64 vs Rosetta 2 compatibility").font(.subheadline.weight(.semibold))
                Text("• **ARM64EC Safe (green badge):** Data-patch mods, Lua/JS scripts, and patched builds (using **WinMacModPatcher.app** or ARM64EC-safe builds) run directly under **Native ARM64** with zero crashes.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                Text("• **x86_64 hook & winhttp.dll plugins:** Unpatched plugins that inline-hook Wine DLLs (`0xc000001d`) or call `winhttp.dll` are safely skipped under Native ARM64. Either patch them with **WinMacModPatcher.app** (keeps backup `.orig.bak`) or switch **Wine Runtime → Rosetta 2 (Safe)** above.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                Text("• **Overlays on Metal:** Mods using WinMac's native Metal overlay API (`winmac_overlay_*`, such as ViceMenu) render directly over Metal 3 and Metal 4. Standalone D3D12/DXGI ImGui overlays require `WINMAC_GPU=d3d12`.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 6) {
                Text("3. In-game keys & troubleshooting").font(.subheadline.weight(.semibold))
                Text("• Wait until the game finishes loading into active gameplay before pressing mod hotkeys. For **ViceMenu**, press **fn + F4** (or **RB + D-pad Right** on a controller); press **~** (left of 1) for the console.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                Text("• WinMac's native input blocking (`winmac_input_set_mod_block`) keeps menu keys, mouse clicks, and Xbox/DualSense navigation buttons from leaking into the game while a mod menu is open.")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                Text("• If a plugin does not appear, check **mods/ViceHook.log** and **mods/arm64_guard.log** (or the session log in `bench-logs/`).")
                    .font(.callout).foregroundStyle(.secondary).wraps()
            }
        }
    }

    // MARK: Actions

    private func setAll(enabled: Bool) {
        var changed = 0
        var lastError: String?
        for item in snapshot.plugins where item.enabled != enabled {
            do {
                try ModFolderSnapshot.toggle(item, to: enabled)
                changed += 1
            } catch {
                lastError = error.localizedDescription
            }
        }
        reload()
        if let lastError {
            notify(lastError, error: true)
        } else if changed > 0 {
            notify(enabled ? "Enabled \(changed) plugins." : "Disabled \(changed) plugins.")
        }
    }

    private func handleDrop(_ urls: [URL]) -> Bool {
        guard !s.running, let first = urls.first else { return false }
        var isDir: ObjCBool = false
        if urls.count == 1, FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
            s.settings.modsDir = first.resolvingSymlinksInPath().path
            s.settings.modsEnabled = true
            reload()
            notify("Linked mods folder: \(first.lastPathComponent)")
            return true
        }
        guard !s.settings.modsDir.isEmpty else {
            notify("Choose or drop a mods folder first before dropping plugin files.", error: true)
            return false
        }
        let destDir = URL(fileURLWithPath: s.settings.modsDir)
        var copied = 0
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard ["dll", "asi", "ini", "cfg", "json", "txt"].contains(ext) else { continue }
            let dest = destDir.appendingPathComponent(url.lastPathComponent)
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: url, to: dest)
                copied += 1
            } catch {
                notify("Could not copy \(url.lastPathComponent): \(error.localizedDescription)", error: true)
            }
        }
        if copied > 0 {
            reload()
            notify("Added \(copied) file\(copied == 1 ? "" : "s") to your mods folder.")
            return true
        }
        return false
    }
}
