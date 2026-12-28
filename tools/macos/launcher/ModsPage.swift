// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI
import UniformTypeIdentifiers

struct ModItem: Identifiable, Equatable {
    enum Kind: String {
        case asiHost = "ASI Host"
        case asi = "ASI"
        case dll = "DLL"
    }

    let url: URL
    let displayName: String
    let kind: Kind
    let enabled: Bool
    let size: Int64
    let modified: Date

    var id: String { url.path }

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
        return ModItem(url: url, displayName: baseName, kind: kind, enabled: enabled, size: size, modified: modified)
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
        .onAppear { reload() }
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
                            Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                        }.buttonStyle(QuickChip())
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
        Panel(spacing: 8) {
            Text("How mods work on WinMac").font(.headline)
            Text("• WinMac loads active **.dll** and **.asi** plugins directly from your mods folder (`WINMAC_MODS=1`, `WINMAC_MODS_DIR`) before starting the game.")
                .font(.callout).foregroundStyle(.secondary).wraps()
            Text("• If **vicehook.dll** is in the folder, it loads first and hosts the **.asi** plugins beside it automatically.")
                .font(.callout).foregroundStyle(.secondary).wraps()
            Text("• Turning a single plugin off renames it with `.disabled` (safe and reversible) while keeping its `.ini` config files intact.")
                .font(.callout).foregroundStyle(.secondary).wraps()
            Text("• Gameplay and script plugins work under Wine, while mods that hook Windows D3D12 graphics APIs directly do not run on the native Metal backend.")
                .font(.callout).foregroundStyle(.secondary).wraps()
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
