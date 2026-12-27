// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI

struct SettingsPage: View {
    @ObservedObject var s: Session
    let open: (Page) -> Void
    /// The option whose explanation shows. The launcher keeps it while another page is open.
    @Binding var selection: String?
    @State private var tab = SettingsTab.picture
    @State private var search = ""
    @State private var onlyChanged = false
    @State private var tuneNote: String?
    @State private var tuneUndo: Settings?
    @AppStorage("settingsInspector") private var inspector = true

    private var allVisibleOptions: [Option] {
        let active = Set(s.settings.active.map(\.id))
        let base = search.isEmpty ? tab.options : SettingsTab.allCases.flatMap(\.options)
        return base.filter { option in
            let available = active.contains(option.id) || option.id == selection || !(compute + hybrid).contains { $0.id == option.id }
            guard available else { return false }
            if onlyChanged && s.settings.values[option.id] == nil { return false }
            if !search.isEmpty {
                let info = Catalogue.app[option.id]
                let hay = "\(option.name) \(option.id) \(option.hint) \(info?.summary ?? "")"
                return search.split(separator: " ").allSatisfy { hay.localizedCaseInsensitiveContains($0) }
            }
            return true
        }
    }

    private var shown: [Option] { allVisibleOptions }

    private var totalChanged: Int {
        SettingsTab.allCases.flatMap(\.options).filter { s.settings.values[$0.id] != nil }.count
    }

    private func changedCount(in section: SettingsTab) -> Int {
        section.options.filter { s.settings.values[$0.id] != nil }.count
    }

    private func icon(for section: SettingsTab) -> String {
        switch section {
        case .picture: "display"
        case .world: "globe.americas"
        case .effects: "sparkles"
        case .speed: "bolt.fill"
        case .game: "gamecontroller"
        }
    }

    var body: some View {
        SidePanel(title: "Explanation", shown: $inspector, width: 290) { page } side: {
            Explanation(s: s, option: shown.first { $0.id == selection } ?? shown.first)
        }
        .toolbar {
            ToolbarItem {
                Button { inspector.toggle() } label: { Label("Explanation", systemImage: "sidebar.right") }
                    .help(inspector ? "Hide the explanation" : "Show the explanation")
            }
        }
        .onAppear {
            if let selection, let holding = SettingsTab.holding(selection) { tab = holding }
            else { selection = shown.first?.id }
        }
        .onChange(of: tab) { if !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id } }
    }

    private var page: some View {
        PageBody {
            F10Note(s: s, wins: s.f10Wins().filter { !ConfigMapping.personal.contains($0.id) })
            quickTuneBar
            if search.isEmpty && tab == .picture { FramePath(settings: s.settings) }
            if search.isEmpty {
                sectionBar
            } else {
                HStack {
                    Text("Searching all sections · \(shown.count) match\(shown.count == 1 ? "" : "es")")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear search") { search = "" }.buttonStyle(.link)
                }
            }
            if shown.isEmpty {
                Panel {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                        Text(onlyChanged ? "No changed settings in this view." : "No setting matches “\(search)”.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if onlyChanged { Button("Show all") { onlyChanged = false } }
                        if !search.isEmpty { Button("Clear search") { search = "" } }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(shown) { option in
                        if option.id != shown.first?.id { Divider().padding(.leading, 16) }
                        OptionRow(s: s, option: option, selected: selection == option.id,
                                  sectionBadge: search.isEmpty ? nil : SettingsTab.holding(option.id)?.rawValue) {
                            selection = option.id; inspector = true
                        }
                    }
                }.card().clipShape(RoundedRectangle(cornerRadius: 14))
            }
            if search.isEmpty { extras }
        }
    }

    private var quickTuneBar: some View {
        Panel(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars").foregroundStyle(mint)
                Text("Quick Tune").font(.headline)
                if totalChanged > 0 { Tag("\(totalChanged) changed", color: mint) }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search settings…", text: $search)
                        .textFieldStyle(.plain)
                        .frame(width: 170)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
                Toggle("Changed only", isOn: $onlyChanged).toggleStyle(.checkbox).fixedSize()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        var switches: [String: String?] = [
                            "WINMAC_SET": "16gb",
                            "WINMAC_PREBUILT": "0",
                            "WINMAC_METAL_GOVERNOR": "1",
                            "WINMAC_METAL_GOVERNOR_GB": nil,
                            "WINMAC_METAL_ASYNC_REAP": "0",
                            "WINMAC_METAL_EVICT_IDLE_WRAPS": "1",
                            "WINMAC_METAL_ALIAS_LAZY": "1",
                            "WINMAC_METAL_TEX_HEAP_CACHE": "1",
                            "WINMAC_METAL_TEX_MIP_DROP": "1",
                            "WINMAC_METAL_BUF_HEAP_MB": "32",
                            "WINMAC_METAL_RELEASE_BATCH": "1",
                            "WINMAC_IDLE_TEXTURE_MEMORY": "60",
                            "WINMAC_UPLOAD_ASSIST": "1",
                            "WINMAC_UPLOAD_ASSIST_UNTRIED": "1",
                            "WINMAC_DSTORAGE_STORE": "bcpack",
                            "WINMAC_KEPT_MIPS_HEADROOM": "384",
                            "WINMAC_NATIVE_ATOMICS": "1",
                            "WINMAC_STREAM_BUDGET": nil,
                            "WINMAC_MAPDATA_BUDGET": "80",
                            "WINMAC_DSTORAGE_MEMCACHE_MB": "128",
                            "WINMAC_KEPT_MIPS_MB": "224",
                            "WINMAC_ELASTIC_CUT_MB": "512",
                            "WINMAC_FIDELITYFX_METALFX": "temporal",
                            "WINMAC_METALFX_FG": "0",
                            "WINMAC_LOW_LATENCY": "1",
                            "WINMAC_STEER_RAMP": "0",
                            "RAYS": "0",
                            "WINMAC_AMBIENT": "1",
                            "WINMAC_DEPTH_OF_FIELD": "0",
                            "WINMAC_HEAT_HAZE": "0",
                            "WINMAC_OUTPUT": "1280x720",
                            "WINMAC_UPSCALER_MODE": "50%",
                            "WINMAC_METAL_RETINA": "0",
                            "WINMAC_CROWD_DENSITY": "0.2",
                            "WINMAC_TRAFFIC_DENSITY": "0.2",
                            "WINMAC_DRAW_SCALE": "0.5",
                            "WINMAC_NO_YIELD_TO_ZERO": "1",
                        ]
                        if Settings.arm64Supported && s.arm64Installed && s.arm64CrossArch {
                            switches[wineRuntime.id] = "arm64-crossarch"
                        }
                        applyTune("16 GB Low-RAM + Low-Lag (v0.1.20 ARM64EC)", switches, enableLog: true)
                    } label: {
                        Label("16 GB Low-RAM", systemImage: "memorychip.fill")
                    }.buttonStyle(QuickChip()).disabled(s.running)
                        .help("v0.1.20 Native ARM64EC low-RAM + low-lag: batch release, upload assist, bcpack disk cache, idle texture trim, headroom mip cache, FG off, Low-Latency pacing, instant steering, 50% 720p and session logging")

                    Button { applyTune("Air / 16 GB Smooth", [
                        "WINMAC_OUTPUT": "1280x720", "RAYS": "0", "WINMAC_UPSCALER_MODE": "quality",
                        "WINMAC_FIDELITYFX_METALFX": "temporal", "WINMAC_SET": "16gb", "WINMAC_METAL_RETINA": "0",
                        "WINMAC_CROWD_DENSITY": "0.2", "WINMAC_TRAFFIC_DENSITY": "0.2", "WINMAC_DRAW_SCALE": "0.5",
                        "WINMAC_NO_YIELD_TO_ZERO": "1", "WINMAC_METAL_TEX_MIP_DROP": nil
                    ], clearLowRamExtras: true) } label: {
                        Label("Air / 16 GB Smooth", systemImage: "leaf.fill")
                    }.buttonStyle(QuickChip()).disabled(s.running)
                        .help("720p, MetalFX temporal, no rays, 16 GB memory preset, Retina off and lighter streets")

                    Button { applyTune("1080p Smooth", [
                        "WINMAC_OUTPUT": "1920x1080", "RAYS": "0", "WINMAC_UPSCALER_MODE": nil,
                        "WINMAC_FIDELITYFX_METALFX": "temporal", "WINMAC_NO_YIELD_TO_ZERO": "1",
                        "WINMAC_METAL_TEX_MIP_DROP": nil
                    ], clearLowRamExtras: true) } label: {
                        Label("1080p Smooth", systemImage: "gauge.with.dots.needle.67percent")
                    }.buttonStyle(QuickChip()).disabled(s.running)
                        .help("1080p Balanced (58%), MetalFX temporal and no rays")

                    Button { applyTune("1080p Hardware Rays", [
                        "WINMAC_OUTPUT": "1920x1080", "RAYS": "1", "WINMAC_UPSCALER_MODE": nil,
                        "WINMAC_NO_YIELD_TO_ZERO": "1", "WINMAC_METAL_TEX_MIP_DROP": nil
                    ], clearLowRamExtras: true) } label: {
                        Label("1080p Hardware Rays", systemImage: "sun.max.fill")
                    }.buttonStyle(QuickChip()).disabled(s.running)
                        .help("1080p Balanced (58%) with Metal hardware ray tracing")

                    if changedCount(in: tab) > 0 && search.isEmpty {
                        Button { resetSection(tab) } label: {
                            Label("Reset \(tab.rawValue)", systemImage: "arrow.uturn.backward")
                        }.buttonStyle(QuickChip()).disabled(s.running)
                    }
                }
            }
            if let tuneNote {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(mint)
                    Text(tuneNote).font(.callout).foregroundStyle(mint)
                    Spacer()
                    if let prev = tuneUndo {
                        Button("Undo") {
                            s.settings = prev
                            tuneUndo = nil
                            self.tuneNote = nil
                        }.disabled(s.running)
                    }
                    Button("OK") { self.tuneNote = nil; tuneUndo = nil }.buttonStyle(.link)
                }
            }
        }
    }

    private var sectionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SettingsTab.allCases) { section in
                    let count = changedCount(in: section)
                    Button { tab = section } label: {
                        HStack(spacing: 6) {
                            Image(systemName: icon(for: section))
                            Text(section.rawValue)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.caption2.weight(.bold)).monospacedDigit()
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(tab == section ? onMint.opacity(0.2) : mint.opacity(0.18), in: Capsule())
                            }
                        }
                    }.buttonStyle(QuickChip(active: tab == section))
                }
            }
        }
    }

    private static let lowRamExtraKeys = [
        "WINMAC_PREBUILT", "WINMAC_METAL_GOVERNOR_GB", "WINMAC_METAL_ASYNC_REAP", "WINMAC_METAL_EVICT_IDLE_WRAPS",
        "WINMAC_METAL_ALIAS_LAZY", "WINMAC_METAL_TEX_HEAP_CACHE", "WINMAC_METAL_BUF_HEAP_MB", "WINMAC_METAL_RELEASE_BATCH",
        "WINMAC_IDLE_TEXTURE_MEMORY", "WINMAC_UPLOAD_ASSIST", "WINMAC_UPLOAD_ASSIST_UNTRIED", "WINMAC_DSTORAGE_STORE",
        "WINMAC_KEPT_MIPS_HEADROOM", "WINMAC_NATIVE_ATOMICS",
        "WINMAC_STREAM_BUDGET", "WINMAC_MAPDATA_BUDGET", "WINMAC_AMBIENT",
        "WINMAC_METALFX_FG", "WINMAC_LOW_LATENCY", "WINMAC_STEER_RAMP", "WINMAC_DEPTH_OF_FIELD", "WINMAC_HEAT_HAZE",
        "WINMAC_DSTORAGE_MEMCACHE_MB", "WINMAC_KEPT_MIPS_MB", "WINMAC_ELASTIC_CUT_MB",
    ]

    private func applyTune(_ name: String, _ changes: [String: String?], enableLog: Bool = false, clearLowRamExtras: Bool = false) {
        tuneUndo = s.settings
        if clearLowRamExtras {
            for key in Self.lowRamExtraKeys { s.settings.choose(key, nil) }
        }
        for (key, value) in changes {
            s.settings.choose(key, value)
        }
        if MacHardware.ramGB <= 16 && changes["WINMAC_SET"] == nil {
            s.settings.choose("WINMAC_SET", "16gb")
        }
        if enableLog { s.settings.keepLog = true }
        tuneNote = enableLog
            ? "Applied “\(name)” and turned on session logging (bench-logs) for memory analysis."
            : "Applied “\(name)”."
    }

    private func resetSection(_ section: SettingsTab) {
        tuneUndo = s.settings
        for option in section.options {
            s.settings.choose(option.id, nil)
        }
        tuneNote = "Reset \(section.rawValue) back to defaults."
    }

    @ViewBuilder private var extras: some View {
        switch tab {
        case .picture:
            if s.settings.values["RAYS"] == "1", s.settings.ignoredOverrides.contains(where: { s.settings.extra[$0] != nil }) {
                note("Hardware rays leaves out some of your extra switches for tracing and replacement shaders.")
            }
        case .effects:
            note("Turning an effect off leaves it out of the shaders that make it. The next start prepares those few shaders again.")
        case .speed:
            Panel {
                Text("Prepare shaders now").font(.headline)
                Text("The game makes most shaders while you play, which can stutter in new places. Preparing them first avoids that. All takes much longer than Recent, which covers what you met in earlier sessions. Your settings stay as they are.")
                    .foregroundStyle(.secondary).wraps()
                HStack {
                    Button("Prepare recent") { s.start(prepareRecent: true); if s.running { open(.log) } }
                    Button("Prepare all") { s.start(prewarmMode: "pipelines"); if s.running { open(.log) } }
                }.disabled(s.running || s.needsSetup || s.settings.exe.isEmpty)
            }
        case .game:
            Panel {
                Toggle(isOn: $s.settings.keepLog) {
                    Text("Keep a log of each session")
                    Text("Saved in bench-logs in the WinMac folder. Turn it on to look into a crash.").foregroundStyle(.secondary)
                }.toggleStyle(.switch)
            }
        case .world: EmptyView()
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary).wraps() }
}

/// One option: what it is, its menu, and a way back to its default.
struct OptionRow: View {
    @ObservedObject var s: Session
    let option: Option
    var selected = false
    var sectionBadge: String? = nil
    var select: (() -> Void)?

    private var hint: String {
        switch option.id {
        case "RAYS": s.settings.lightingHint
        case "WINMAC_CONSOLE": s.settings.consoleHint
        case upscaler.id: s.settings.upscalerHint(fsrInstalled: s.fsrInstalled)
        case wineRuntime.id: s.settings.runtimeHint(arm64Installed: s.arm64Installed, crossArch: s.arm64CrossArch, outdated: s.arm64Outdated)
        default: option.hint
        }
    }

    var body: some View {
        let reason = s.settings.inactiveReason(option.id)
        let modified = s.settings.values[option.id] != nil
        HStack(spacing: 10) {
            if select != nil {
                Capsule()
                    .fill(modified ? mint : Color.clear)
                    .frame(width: 3, height: 24)
            }
            // Only the words choose the row. A gesture around the menu and the button could take their clicks.
            if let select {
                Button(action: select) { words(reason).contentShape(Rectangle()) }.buttonStyle(.plain)
                    .accessibilityHint("Explains this option")
            } else { words(reason) }
            if modified {
                Button { set(nil) } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).help("Back to the default")
                    .accessibilityLabel("Set \(option.name) back to its default")
            }
            OptionPicker(s: s, option: option) { select?() }.frame(width: 230, alignment: .trailing).disabled(reason != nil)
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
        .background(selected ? mint.opacity(0.13) : .clear)
        .help(option.id)
    }

    private func words(_ reason: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Text(option.name).fontWeight(.medium)
                if let sectionBadge { Tag(sectionBadge) }
            }
            if let reason {
                Text(reason).font(.callout).foregroundStyle(warning).wraps()
            } else if select == nil {
                // Controls has no explanation beside the list, so it shows the whole hint.
                let text = hint.isEmpty ? Catalogue.app[option.id]?.summary ?? "" : hint
                if !text.isEmpty { Text(text).font(.callout).foregroundStyle(.secondary).wraps() }
            } else if let info = Catalogue.app[option.id] {
                Text(info.gist).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
        }.padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func set(_ value: String?) {
        s.settings.choose(option.id, value)
        select?()
    }
}

/// The menu of an option, the same in Settings, Controls and All switches.
struct OptionPicker: View {
    @ObservedObject var s: Session
    let option: Option
    var changed: () -> Void = {}

    var body: some View {
        let isUpscaler = option.id == upscaler.id
        let fsr = !isUpscaler || s.fsrInstalled
        let grid = !isUpscaler || s.fsrReducedGrid
        return Picker(option.name, selection: Binding(
            get: { s.settings.values[option.id] }, set: { s.settings.choose(option.id, $0); changed() })) {
            Text(isUpscaler ? s.settings.upscalerDefault(fsrInstalled: fsr)
                 : PadOptions.byKey[option.id] != nil ? s.settings.padDefault(option) : defaultLabel).tag(nil as String?)
            ForEach(isUpscaler ? s.settings.upscalerChoices : option.id == "WINMAC_CONSOLE" ? s.settings.consoleChoices : option.choices, id: \.0) { value, label in
                Text(option.id == wineRuntime.id
                     ? s.settings.runtimeLabel(value, label, arm64Installed: s.arm64Installed, crossArch: s.arm64CrossArch)
                     : s.settings.upscalerLabel(value, label, fsrInstalled: fsr, reducedGrid: grid))
                    .tag(Optional(value))
                    .disabled((option.id == "WINMAC_OUTPUT" && !s.settings.supportsOutput(value))
                              || (!fsr && value.hasPrefix("fsr4-"))
                              || (!grid && Settings.needsReducedGrid(value))
                              || (option.id == wineRuntime.id && (!s.arm64Installed || (value == "arm64-crossarch" && !s.arm64CrossArch))))
            }
        }.labelsHidden()
    }

    /// "Default" says nothing; the catalogue knows the value behind it.
    private var defaultLabel: String {
        guard option.defaultLabel == "Default", let info = Catalogue.app[option.id] else { return option.defaultLabel }
        let value = info.defaultValue(family: MacHardware.familyNumber)
        guard !["unset", "unknown"].contains(value) else { return "Default" }
        let label = option.choices.first { $0.0 == value || (Double($0.0) != nil && Double($0.0) == Double(value)) }?.1 ?? info.label(value)
        return "\(label) (default)"
    }
}

/// Says which choices saved in the game beat the settings of the app, and takes them back.
struct F10Note: View {
    @ObservedObject var s: Session
    let wins: [F10Win]

    var body: some View {
        if !wins.isEmpty {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(warning).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(wins.count == 1 ? "1 choice you made in the game with F10 is used instead"
                         : "\(wins.count) choices you made in the game with F10 are used instead").fontWeight(.semibold).wraps()
                    ForEach(wins) { win in
                        Text("\(win.name): \(win.chosen), not \(win.asked)").font(.callout).foregroundStyle(.secondary).wraps()
                    }
                }
                Spacer(minLength: 8)
                Button(wins.count == 1 ? "Clear it" : "Clear them") { s.clearF10(wins) }.disabled(s.running)
                    .help(s.running ? "Quit the game first." : "The game then uses the settings of WinMac. Your other F10 choices stay.")
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(warning.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        } else if !s.f10Cleared.isEmpty {
            HStack {
                Text("Cleared. The game uses the settings of WinMac from the next start.").wraps()
                Spacer(minLength: 8)
                Button("Undo") { s.undoF10() }.disabled(s.running)
                Button("OK") { s.forgetF10() }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// What the selected option does, beside the list.
private struct Explanation: View {
    @ObservedObject var s: Session
    let option: Option?

    private var live: String? {
        switch option?.id {
        case "RAYS": s.settings.lightingHint
        case "WINMAC_CONSOLE": s.settings.consoleHint
        case upscaler.id: s.settings.upscalerHint(fsrInstalled: s.fsrInstalled)
        case wineRuntime.id: s.settings.runtimeHint(arm64Installed: s.arm64Installed, crossArch: s.arm64CrossArch, outdated: s.arm64Outdated)
        default: option.flatMap { $0.hint.isEmpty ? nil : $0.hint }
        }
    }

    var body: some View {
        ScrollView {
            if let option {
                VStack(alignment: .leading, spacing: 14) {
                    Text(option.name).font(.title3.bold())
                    if let info = Catalogue.app[option.id] {
                        // The option's own text says more about its choices, and changes with the state of this Mac.
                        Text(live ?? info.summary).wraps()
                        Divider()
                        SwitchFacts(info: info)
                    } else if let live { Text(live).wraps() }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The facts about a switch, the same in Settings and All switches.
struct SwitchFacts: View {
    let info: SwitchInfo
    /// The last list of shared configs this Mac loaded. Read once: the page is about explaining, not about news.
    private static let shared = ConfigCache.load()

    private var others: String? {
        let top = ConfigFacts.popular(info.key, in: Self.shared, catalogue: .app).prefix(3)
        guard let first = top.first, top.count > 1 || first.value != ConfigFacts.standard else { return nil }
        return top.map { "\($0.value): \($0.count)" }.joined(separator: ", ") + " of \(Self.shared.count) configs"
    }

    var body: some View {
        let mine = MacHardware.familyNumber
        VStack(alignment: .leading, spacing: 9) {
            Fact("Default", info.label(info.defaultValue(family: mine)))
            if let needs = info.needs { Fact("Needs", needs) }
            Fact("Status", info.status.label)
            if let others { Fact("Others use", others) }
        }
        // On a line of its own: a name broken with a hyphen could be copied wrongly.
        Text(info.key).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
        Text("Tested on").font(.headline)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Catalogue.app.chips.families) { family in
                let result = info.tested?[String(family.family)]
                HStack(spacing: 8) {
                    Image(systemName: result == nil ? "circle.dashed" : "checkmark.circle.fill")
                        .foregroundStyle(result == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(mint)).accessibilityHidden(true)
                    Text(family.label + (family.family == mine ? " (this Mac)" : ""))
                    Spacer()
                    Text(result == "measured" ? "Measured" : result == "played" ? "Played" : "No result").foregroundStyle(.secondary)
                }.font(.callout).accessibilityElement(children: .combine)
            }
        }
        if let effect = info.effect {
            Text("Result").font(.headline)
            Text(effect).font(.callout).textSelection(.enabled).wraps()
        }
    }
}

/// How large the game draws, and how large the picture becomes, to scale.
private struct FramePath: View {
    let settings: Settings

    var body: some View {
        let size = Self.output(settings)
        let drawn = Self.drawn(settings)
        let screen = Self.screen
        let fit = min(210 / screen.width, 130 / screen.height)
        HStack(spacing: 26) {
            ZStack(alignment: .bottomLeading) {
                frame(screen, fit, .secondary, fill: 0)
                frame(CGSize(width: min(size.width, screen.width), height: min(size.height, screen.height)), fit, mint, fill: 0.12)
                frame(drawn, fit, mint, fill: 0.9)
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                let facts = [("The game draws", "About " + text(drawn)), ("Upscaled to", text(size)), ("Your display", text(screen))]
                // Side by side where they fit, else below each other.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 30) { ForEach(facts, id: \.0) { fact($0.0, $0.1).fixedSize() } }
                    VStack(alignment: .leading, spacing: 6) { ForEach(facts, id: \.0) { fact($0.0, $0.1).fixedSize() } }
                }
                Text(String(format: "%.1f million pixels are drawn for each frame. Fewer pixels means more frames per second.",
                            drawn.width * drawn.height / 1_000_000))
                    .font(.callout).foregroundStyle(.secondary).wraps()
            }
            Spacer(minLength: 0)
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private func text(_ size: CGSize) -> String { "\(Int(size.width)) × \(Int(size.height))" }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }

    private func frame(_ size: CGSize, _ fit: CGFloat, _ color: Color, fill: Double) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(color.opacity(fill))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 1))
            .frame(width: size.width * fit, height: size.height * fit)
    }

    static var screen: CGSize {
        guard let main = NSScreen.main else { return CGSize(width: 2560, height: 1600) }
        return CGSize(width: main.frame.width * main.backingScaleFactor, height: main.frame.height * main.backingScaleFactor)
    }

    static func output(_ settings: Settings) -> CGSize {
        let parts = (settings.values["WINMAC_OUTPUT"] ?? "1920x1080").split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : CGSize(width: 1920, height: 1080)
    }

    /// Near the engine's own size, which moves it to a 16-pixel grid and past a few sizes that draw wrongly.
    static func drawn(_ settings: Settings) -> CGSize {
        let mode = settings.values["WINMAC_UPSCALER_MODE"] ?? "balanced"
        let scale = mode == "quality" ? 2.0 / 3 : mode.hasSuffix("%") ? (Double(mode.dropLast()) ?? 58) / 100 : 0.58
        let full = output(settings)
        return CGSize(width: (full.width * scale / 16).rounded() * 16, height: (full.height * scale / 16).rounded() * 16)
    }
}
