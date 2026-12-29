// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable {
    case picture = "Picture"
    case world = "World & Lighting"
    case effects = "Effects"
    case speed = "Speed & Memory"
    case controls = "Controls"
    case game = "Session & HUD"
    case switches = "All Switches"
    var id: String { rawValue }

    var tab: SettingsTab? {
        switch self {
        case .picture: .picture
        case .world: .world
        case .effects: .effects
        case .speed: .speed
        case .game: .game
        case .controls, .switches: nil
        }
    }

    var icon: String {
        switch self {
        case .picture: "display"
        case .world: "globe.americas"
        case .effects: "sparkles"
        case .speed: "bolt.fill"
        case .controls: "gamecontroller.fill"
        case .game: "gauge.with.dots.needle.50percent"
        case .switches: "switch.2"
        }
    }

    var guideTitle: String {
        switch self {
        case .picture: "Display, Upscaling & Frame Generation"
        case .world: "World Detail, Traffic & Crowds"
        case .effects: "Post-Processing & Screen Effects"
        case .speed: "Runtime, Memory, Shaders & SSD Cache"
        case .controls: "Keyboard, Mouse, Gamepad & Auto Mod-Key Blocking"
        case .game: "In-Game HUD, FPS Tracker & Session Logs"
        case .switches: "Advanced Low-Level Switches"
        }
    }

    var guideBody: String {
        switch self {
        case .picture:
            "Controls resolution, lighting mode (RAYS), MetalFX upscaling, and 2x/3x Frame Generation. Tip for beginners: lowering Output Size (e.g. 1280×720) and keeping Lighting on Stand-in (RAYS=0) gives the biggest real FPS boost on fanless MacBook Airs."
        case .world:
            "Controls how many pedestrians, vehicles, and distant world details the CPU and GPU draw. Lowering these reduces CPU heat and helps keep frame rate steady while driving fast."
        case .effects:
            "Optional camera effects (Depth of Field, Vignette, Dark Edges, Heat Haze). Turning an effect off strips it out of the shaders to save GPU work — the next launch will re-prepare those few shaders once."
        case .speed:
            "Controls Wine runtime (Rosetta 2 vs Native ARM64EC), 16 GB low-RAM protection, shader pre-building, and the fast DirectStorage SSD texture cache. Keep the 16 GB preset ON for 16 GB Macs."
        case .controls:
            "Configure keyboard, mouse, and DualSense controller feedback. Good news for mod users: WinMac now automatically pauses game input ONLY while a mod menu (such as ViceMenu or ViceConsole) is open, then restores normal controls the instant you close it."
        case .game:
            "Controls the native Metal FPS/RAM/Temp overlay, automatic FPS comparison after each run, and raw session logs for troubleshooting."
        case .switches:
            "Every low-level WinMac environment switch in one searchable list. Beginners usually do not need to change these — pick a Quick Preset above instead."
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var s: Session
    let open: (Page) -> Void
    /// The option whose explanation shows. The launcher keeps it while another page is open.
    @Binding var selection: String?
    @State var category = SettingsCategory.picture
    @State private var search = ""
    @State private var onlyChanged = false
    @State private var tuneNote: String?
    @State private var tuneUndo: Settings?
    @State private var cacheRefresh = 0
    @AppStorage("settingsInspector") private var inspector = false

    private var allVisibleOptions: [Option] {
        let active = Set(s.settings.active.map(\.id))
        let base: [Option]
        if !search.isEmpty {
            base = SettingsTab.allCases.flatMap(\.options) + inputOptions
        } else if let tab = category.tab {
            base = tab.options
        } else if category == .controls {
            base = inputOptions
        } else {
            base = []
        }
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
        (SettingsTab.allCases.flatMap(\.options) + inputOptions).filter { s.settings.values[$0.id] != nil }.count
    }

    private func changedCount(in cat: SettingsCategory) -> Int {
        if let tab = cat.tab {
            return tab.options.filter { s.settings.values[$0.id] != nil }.count
        }
        if cat == .controls {
            return inputOptions.filter { s.settings.values[$0.id] != nil }.count
        }
        if cat == .switches {
            return s.settings.extra.count
        }
        return 0
    }

    var body: some View {
        Group {
            if category == .switches && search.isEmpty {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        sectionBar
                        categoryGuideCard(category)
                    }
                    .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 10)
                    SwitchesPage(s: s) { key in
                        if let holding = SettingsTab.holding(key),
                           let cat = SettingsCategory.allCases.first(where: { $0.tab == holding }) {
                            option_select(key, in: cat)
                        } else {
                            category = .controls
                        }
                    }
                }
            } else {
                SidePanel(title: "Detailed Info", shown: $inspector, width: 290) { page } side: {
                    Explanation(s: s, option: shown.first { $0.id == selection } ?? shown.first)
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { inspector.toggle() } label: { Label("Details", systemImage: "sidebar.right") }
                    .help(inspector ? "Hide chip benchmarks & technical details" : "Show chip benchmarks & technical details")
            }
        }
        .onAppear {
            if let selection, let holding = SettingsTab.holding(selection),
               let cat = SettingsCategory.allCases.first(where: { $0.tab == holding }) {
                category = cat
            } else if selection == nil {
                selection = shown.first?.id
            }
        }
        .onChange(of: category) {
            if !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id }
        }
    }

    private func option_select(_ key: String, in cat: SettingsCategory) {
        selection = key
        category = cat
    }

    private var page: some View {
        PageBody {
            F10Note(s: s, wins: s.f10Wins().filter { !ConfigMapping.personal.contains($0.id) })
            quickTuneBar
            if search.isEmpty {
                sectionBar
                categoryGuideCard(category)
            } else {
                HStack {
                    Text("Searching all categories · \(shown.count) match\(shown.count == 1 ? "" : "es")")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear search") { search = "" }.buttonStyle(.link)
                }
            }
            if search.isEmpty && category == .picture { FramePath(settings: s.settings) }
            if search.isEmpty && category == .speed { dstorageCacheCard }
            if search.isEmpty && category == .controls {
                Controls(settings: s.settings)
                Panel(spacing: 0) {
                    ForEach(shown) { opt in
                        if opt.id != shown.first?.id { Divider() }
                        OptionRow(s: s, option: opt, selected: selection == opt.id) {
                            selection = opt.id
                        }.padding(.horizontal, -16)
                        if opt.id == "WINMAC_KEYMAP" {
                            Divider()
                            DualSenseControls(settings: $s.settings, seed: s.profile.seed).padding(.vertical, 10)
                        }
                    }
                }
            } else if shown.isEmpty {
                Panel {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                        Text(onlyChanged ? "No changed settings in this category." : "No setting matches “\(search)”.")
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
                                  sectionBadge: search.isEmpty ? nil : (SettingsTab.holding(option.id)?.rawValue ?? "Controls")) {
                            selection = option.id
                        }
                    }
                }.card().clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if search.isEmpty { extras }
        }
    }

    private func categoryGuideCard(_ cat: SettingsCategory) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(mint.opacity(0.15))
                    .frame(width: 34, height: 34)
                Image(systemName: cat.icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(mint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(cat.guideTitle).font(.subheadline.weight(.bold)).foregroundStyle(.white)
                Text(cat.guideBody).font(.callout).foregroundStyle(.secondary).wraps()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(mint.opacity(0.07), in: shape)
        .overlay(shape.strokeBorder(mint.opacity(0.22), lineWidth: 1))
    }

    private var quickTuneBar: some View {
        Panel(spacing: 14) {
            // Top bar: Title + search + filter (responsive so nothing ever collides)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    quickTuneTitle
                    Spacer(minLength: 10)
                    searchBox.frame(width: 220)
                    Toggle("Changed only", isOn: $onlyChanged).toggleStyle(.checkbox).fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    quickTuneTitle
                    HStack(spacing: 12) {
                        searchBox
                        Toggle("Changed only", isOn: $onlyChanged).toggleStyle(.checkbox).fixedSize()
                    }
                }
            }

            // Responsive adaptive preset cards for Apple Silicon M1–M5 Macs (2 cols on normal/wide, 1 col on narrow)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                let chipLabel = MacHardware.chipName.isEmpty ? "Apple Silicon" : MacHardware.chipName
                let fam = MacHardware.familyNumber ?? 9
                let ram = MacHardware.ramGB
                let hasMacOS26 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
                let autoSub = "\(chipLabel) · \(ram) GB" + (ram <= 16 ? " · Anti-swap + Low Latency" : (fam >= 10 ? " · 1080p + FG + Anti-Lag" : " · 1080p MetalFX + Anti-Lag"))

                presetCard(
                    title: "Auto-Optimize (\(chipLabel))",
                    subtitle: autoSub,
                    icon: "sparkles",
                    badge: "Recommended",
                    accent: steamGreenTop
                ) {
                    var switches: [String: String?] = [
                        "WINMAC_MIMALLOC_FAST_PURGE": "1",
                        "WINMAC_INPUT_CMD_GUARD": "1",
                        "WINMAC_ANTI_LAG": "1",
                        "WINMAC_INPUT_FRESH": "1",
                        "WINMAC_METAL_EVICT_IDLE_WRAPS": "1",
                        "WINMAC_METAL_ALIAS_LAZY": "1",
                        "WINMAC_METAL_TEX_HEAP_CACHE": "1",
                        "WINMAC_METAL_RELEASE_BATCH": "1",
                        "WINMAC_UPLOAD_ASSIST": "1",
                        "WINMAC_UPLOAD_ASSIST_UNTRIED": "1",
                        "WINMAC_LOW_LATENCY": "balanced",
                        "WINMAC_STEER_RAMP": "0",
                        "WINMAC_METAL_RETINA": "0",
                        "WINMAC_NO_YIELD_TO_ZERO": "1",
                    ]

                    // Upscaler: M1–M4 favor MetalFX temporal (lower GPU cost); M5 can use FSR 4 if installed.
                    if fam >= 10 && s.fsrInstalled {
                        switches["WINMAC_FIDELITYFX_METALFX"] = "fsr4-lite"
                    } else {
                        switches["WINMAC_FIDELITYFX_METALFX"] = "temporal"
                    }

                    // Frame generation (macOS 26+ only). Custom Metal 4 compute FG (FG_OWN=1 + FG_ALONE=1)
                    // is 1.6-1.9 ms faster on GPU and uses ~52 MiB less VRAM than Apple MetalFX FG on M3/M4/M5.
                    let useCustomFg = fam >= 9
                    if hasMacOS26 {
                        switches["WINMAC_METALFX_FG"] = "1"
                        switches["WINMAC_METALFX_FG_OWN"] = useCustomFg ? "1" : "0"
                        switches["WINMAC_METALFX_FG_ALONE"] = useCustomFg ? "1" : "0"
                        switches["WINMAC_METALFX_FG_MAX_GPU_MS"] = nil
                    } else {
                        switches["WINMAC_METALFX_FG"] = "0"
                        switches["WINMAC_METALFX_FG_OWN"] = "0"
                        switches["WINMAC_METALFX_FG_ALONE"] = "0"
                        switches["WINMAC_METALFX_FG_MAX_GPU_MS"] = nil
                    }
                    switches["WINMAC_TEXTURE_BACK_EVERY"] = (ram <= 16 || fam <= 9) ? "4" : "2"

                    // Lossless GPU & CPU thermal optimizations (Barnes-Hut ambient, 2x2 wire resolve, cool Air sleep)
                    switches["WINMAC_METAL_AMBIENT_SMOOTH"] = "1"
                    switches["WINMAC_METAL_AMBIENT_BH"] = "1"
                    switches["WINMAC_METAL_AMBIENT_HOLD_EARLY"] = "1"
                    switches["WINMAC_WIRE_OVERLAY_STEADY_2X2"] = "1"
                    switches["WINMAC_METAL_FAST_RGB9E5"] = "1"
                    switches["WINMAC_FENCE_SLEEP"] = "1"
                    switches["WINMAC_VIEW_QUICK"] = "1"
                    switches["WINMAC_MAP_FOLD"] = "1"
                    switches["WINMAC_READ_AHEAD_OFF"] = "movies.rpf"

                    // Memory & resolution tier by installed RAM + GPU family (M1–M5).
                    if ram <= 16 {
                        switches["WINMAC_SET"] = "16gb"
                        switches["WINMAC_FILE_CACHE_LEAN"] = "1"
                        switches["WINMAC_METAL_GOVERNOR"] = "1"
                        switches["WINMAC_METAL_GOVERNOR_GB"] = nil
                        switches["WINMAC_METAL_ASYNC_REAP"] = "0"
                        switches["WINMAC_METAL_TEX_MIP_DROP"] = "1"
                        switches["WINMAC_DIRECT_TEXTURES"] = "0"
                        switches["WINMAC_METAL_BUF_HEAP_MB"] = "64"
                        switches["WINMAC_IDLE_TEXTURE_MEMORY"] = "60"
                        switches["WINMAC_DSTORAGE_STORE"] = "bcpack"
                        switches["WINMAC_DSTORAGE_MEMCACHE_MB"] = "128"
                        switches["WINMAC_DSTORAGE_MEMCACHE_ZLIB"] = "0"
                        switches["WINMAC_DSTORAGE_MEMCACHE_ZLIB_MB"] = nil
                        switches["WINMAC_KEPT_MIPS_HEADROOM"] = "0"
                        switches["WINMAC_NATIVE_ATOMICS"] = "0"
                        switches["WINMAC_STREAM_BUDGET"] = nil
                        switches["WINMAC_MAPDATA_BUDGET"] = nil
                        switches["WINMAC_METAL_F16_RNE"] = nil
                        switches["WINMAC_KEPT_MIPS_MB"] = "320"
                        switches["WINMAC_ELASTIC_CUT_MB"] = "512"
                        switches["WINMAC_OUTPUT"] = "1280x720"
                        switches["WINMAC_UPSCALER_MODE"] = nil
                        switches["RAYS"] = "0"
                        switches["WINMAC_AMBIENT"] = "estimate"
                        switches["WINMAC_METAL_AMBIENT_FAST_TRIG"] = "1"
                        switches["WINMAC_DEPTH_OF_FIELD"] = "0"
                        switches["WINMAC_HEAT_HAZE"] = "0"
                        switches["WINMAC_CROWD_DENSITY"] = "0.2"
                        switches["WINMAC_TRAFFIC_DENSITY"] = "0.2"
                        switches["WINMAC_DRAW_SCALE"] = "0.5"
                    } else {
                        switches["WINMAC_SET"] = nil
                        switches["WINMAC_FILE_CACHE_LEAN"] = "0"
                        switches["WINMAC_METAL_GOVERNOR"] = nil
                        switches["WINMAC_METAL_TEX_MIP_DROP"] = nil
                        switches["WINMAC_CROWD_DENSITY"] = nil
                        switches["WINMAC_TRAFFIC_DENSITY"] = nil
                        switches["WINMAC_DRAW_SCALE"] = nil
                        switches["WINMAC_DEPTH_OF_FIELD"] = nil
                        switches["WINMAC_HEAT_HAZE"] = nil
                        switches["WINMAC_UPSCALER_MODE"] = nil
                        // M1/M2 (family 7–8) benefit from 720p/936p and stand-in lighting; M3–M5 24 GB+ run 1080p smoothly.
                        if fam <= 8 {
                            switches["WINMAC_OUTPUT"] = ram >= 32 ? "1664x936" : "1280x720"
                            switches["RAYS"] = "0"
                        } else if fam >= 10 {
                            switches["WINMAC_OUTPUT"] = "1920x1080"
                            switches["RAYS"] = "compute"
                        } else {
                            switches["WINMAC_OUTPUT"] = MacHardware.fanless ? "1664x936" : "1920x1080"
                            switches["RAYS"] = "0"
                        }
                    }

                    if Settings.arm64Supported && s.arm64Installed && s.arm64CrossArch {
                        switches[wineRuntime.id] = "arm64-crossarch"
                    }
                    applyTune("Auto-Optimize (\(chipLabel), \(ram) GB)", switches, enableLog: true, clearLowRamExtras: true)
                }

                presetCard(
                    title: "16 GB Low-RAM Smooth (M1–M5)",
                    subtitle: "720p · Anti-swap · Lean SSD cache · Low latency",
                    icon: "memorychip.fill",
                    badge: ram <= 16 ? "16 GB Safe" : nil,
                    accent: mint
                ) {
                    var switches: [String: String?] = [
                        "WINMAC_SET": "16gb",
                        "WINMAC_FILE_CACHE_LEAN": "1",
                        "WINMAC_MIMALLOC_FAST_PURGE": "1",
                        "WINMAC_INPUT_CMD_GUARD": "1",
                        "WINMAC_ANTI_LAG": "1",
                        "WINMAC_INPUT_FRESH": "1",
                        "WINMAC_METAL_GOVERNOR": "1",
                        "WINMAC_METAL_EVICT_IDLE_WRAPS": "1",
                        "WINMAC_METAL_ALIAS_LAZY": "1",
                        "WINMAC_METAL_TEX_HEAP_CACHE": "1",
                        "WINMAC_METAL_TEX_MIP_DROP": "1",
                        "WINMAC_DIRECT_TEXTURES": "0",
                        "WINMAC_METAL_BUF_HEAP_MB": "64",
                        "WINMAC_METAL_RELEASE_BATCH": "1",
                        "WINMAC_IDLE_TEXTURE_MEMORY": "60",
                        "WINMAC_DSTORAGE_STORE": "bcpack",
                        "WINMAC_DSTORAGE_MEMCACHE_MB": "128",
                        "WINMAC_DSTORAGE_MEMCACHE_ZLIB": "0",
                        "WINMAC_MAPDATA_BUDGET": nil,
                        "WINMAC_METAL_F16_RNE": nil,
                        "WINMAC_KEPT_MIPS_MB": "320",
                        "WINMAC_ELASTIC_CUT_MB": "512",
                        "WINMAC_FIDELITYFX_METALFX": "temporal",
                        "WINMAC_LOW_LATENCY": "balanced",
                        "WINMAC_METALFX_FG_MAX_GPU_MS": nil,
                        "WINMAC_TEXTURE_BACK_EVERY": "4",
                        "WINMAC_STEER_RAMP": "0",
                        "RAYS": "0",
                        "WINMAC_AMBIENT": "estimate",
                        "WINMAC_METAL_AMBIENT_SMOOTH": "1",
                        "WINMAC_METAL_AMBIENT_BH": "1",
                        "WINMAC_METAL_AMBIENT_HOLD_EARLY": "1",
                        "WINMAC_METAL_AMBIENT_FAST_TRIG": "1",
                        "WINMAC_WIRE_OVERLAY_STEADY_2X2": "1",
                        "WINMAC_METAL_FAST_RGB9E5": "1",
                        "WINMAC_FENCE_SLEEP": "1",
                        "WINMAC_VIEW_QUICK": "1",
                        "WINMAC_MAP_FOLD": "1",
                        "WINMAC_READ_AHEAD_OFF": "movies.rpf",
                        "WINMAC_METAL_ASYNC_REAP": "0",
                        "WINMAC_DEPTH_OF_FIELD": "0",
                        "WINMAC_HEAT_HAZE": "0",
                        "WINMAC_OUTPUT": "1280x720",
                        "WINMAC_METAL_RETINA": "0",
                        "WINMAC_CROWD_DENSITY": "0.2",
                        "WINMAC_TRAFFIC_DENSITY": "0.2",
                        "WINMAC_DRAW_SCALE": "0.5",
                        "WINMAC_NO_YIELD_TO_ZERO": "1",
                    ]
                    if hasMacOS26 {
                        switches["WINMAC_METALFX_FG"] = "1"
                        switches["WINMAC_METALFX_FG_OWN"] = fam >= 9 ? "1" : "0"
                        switches["WINMAC_METALFX_FG_ALONE"] = fam >= 9 ? "1" : "0"
                    }
                    applyTune("16 GB Low-RAM Smooth (M1–M5)", switches, enableLog: true, clearLowRamExtras: true)
                }

                presetCard(
                    title: "1080p Balanced (24 GB+)",
                    subtitle: "1080p Balanced (58%) · MetalFX · Anti-Lag",
                    icon: "gauge.with.dots.needle.67percent",
                    accent: mint
                ) {
                    var switches: [String: String?] = [
                        "WINMAC_OUTPUT": "1920x1080", "RAYS": "0", "WINMAC_UPSCALER_MODE": nil,
                        "WINMAC_FIDELITYFX_METALFX": "temporal", "WINMAC_ANTI_LAG": "1",
                        "WINMAC_INPUT_FRESH": "1", "WINMAC_MIMALLOC_FAST_PURGE": "1",
                        "WINMAC_INPUT_CMD_GUARD": "1", "WINMAC_NO_YIELD_TO_ZERO": "1",
                        "WINMAC_METAL_TEX_MIP_DROP": nil, "WINMAC_METAL_RETINA": "0",
                    ]
                    if hasMacOS26 && fam >= 9 {
                        switches["WINMAC_METALFX_FG"] = "1"
                        switches["WINMAC_METALFX_FG_OWN"] = "1"
                    }
                    applyTune("1080p Balanced (24 GB+)", switches, clearLowRamExtras: true)
                }

                presetCard(
                    title: "Smooth 30+ FPS · Enhanced Ambient (M3/M4)",
                    subtitle: "RAYS=0 · Smooth Barnes-Hut ambient · Unlocked 60 FPS · Cool Air CPU",
                    icon: "sparkles.tv.fill",
                    badge: ram <= 16 ? "Best on Air" : nil,
                    accent: steamGreenTop
                ) {
                    var switches: [String: String?] = [
                        "RAYS": "0",
                        "WINMAC_OUTPUT": ram <= 16 ? "1280x720" : "1920x1080",
                        "WINMAC_UPSCALER_MODE": nil,
                        "WINMAC_FIDELITYFX_METALFX": "temporal",
                        "WINMAC_METAL_RETINA": "0",
                        "WINMAC_FRAME_RATE": "60",
                        "WINMAC_LOW_LATENCY": "balanced",
                        "WINMAC_ANTI_LAG": "1",
                        "WINMAC_INPUT_FRESH": "1",
                        "WINMAC_NO_YIELD_TO_ZERO": "1",
                        "WINMAC_STEER_RAMP": "0",
                        // Enhanced non-RT ambient lighting: Barnes-Hut (3.87x on M4) + tiled smooth shade (11x less grain)
                        "WINMAC_AMBIENT": "estimate",
                        "WINMAC_METAL_AMBIENT_SMOOTH": "1",
                        "WINMAC_METAL_AMBIENT_BH": "1",
                        "WINMAC_METAL_AMBIENT_HOLD_EARLY": "1",
                        "WINMAC_METAL_AMBIENT_FAST_TRIG": "1",
                        "WINMAC_AMBIENT_NOISE_MOVES": "1",
                        // Lossless GPU & shader optimizations
                        "WINMAC_METAL_TILE_KINDS": "1",
                        "WINMAC_WIRE_OVERLAY_STEADY_2X2": "1",
                        "WINMAC_METAL_FAST_RGB9E5": "1",
                        "WINMAC_MTL4_EARLY_COMMIT": "2",
                        "WINMAC_NO_LOOP_DISCARD": "1",
                        "WINMAC_COUNTED_LOOPS": "1",
                        "WINMAC_JOIN_READS": "2",
                        "WINMAC_MEET_TOGETHER": "1",
                        "WINMAC_SHADER_CLEAN_PASSES": "479",
                        // Cool fanless Air CPU + external SSD read-ahead fix
                        "WINMAC_FENCE_SLEEP": "1",
                        "WINMAC_VIEW_QUICK": "1",
                        "WINMAC_MAP_FOLD": "1",
                        "WINMAC_READ_AHEAD_OFF": "movies.rpf",
                        // Keep RT_LANE off
                        "WINMAC_METAL_RT_ASIDE": "0",
                        "WINMAC_METAL_EVENT_RELAY": "0",
                        "WINMAC_METAL_RT_LANE": "0",
                        "WINMAC_METAL_FRAME_OVERLAP": "0",
                    ]
                    if hasMacOS26 {
                        let useCustomFg = fam >= 9
                        switches["WINMAC_METALFX_FG"] = "1"
                        switches["WINMAC_METALFX_FG_PROJECT"] = "1"
                        switches["WINMAC_METALFX_FG_SETTLE"] = "1"
                        switches["WINMAC_METALFX_FG_OWN"] = useCustomFg ? "1" : "0"
                        switches["WINMAC_METALFX_FG_ALONE"] = useCustomFg ? "1" : "0"
                        switches["WINMAC_METALFX_FG_MAX_GPU_MS"] = nil
                    }
                    if ram <= 16 {
                        switches["WINMAC_SET"] = "16gb"
                        switches["WINMAC_FILE_CACHE_LEAN"] = "1"
                        switches["WINMAC_MIMALLOC_FAST_PURGE"] = "1"
                        switches["WINMAC_METAL_GOVERNOR"] = "1"
                        switches["WINMAC_METAL_ASYNC_REAP"] = "0"
                        switches["WINMAC_METAL_TEX_MIP_DROP"] = "1"
                        switches["WINMAC_DIRECT_TEXTURES"] = "0"
                        switches["WINMAC_METAL_BUF_HEAP_MB"] = "64"
                        switches["WINMAC_METAL_RELEASE_BATCH"] = "1"
                        switches["WINMAC_IDLE_TEXTURE_MEMORY"] = "60"
                        switches["WINMAC_DSTORAGE_STORE"] = "bcpack"
                        switches["WINMAC_DSTORAGE_MEMCACHE_MB"] = "128"
                        switches["WINMAC_DSTORAGE_MEMCACHE_ZLIB"] = "0"
                        switches["WINMAC_MAPDATA_BUDGET"] = nil
                        switches["WINMAC_METAL_F16_RNE"] = nil
                    }
                    if Settings.arm64Supported && s.arm64Installed && s.arm64CrossArch {
                        switches[wineRuntime.id] = "arm64-crossarch"
                    }
                    applyTune("Smooth 30+ FPS · Enhanced Ambient (M3/M4)", switches, enableLog: true, clearLowRamExtras: true)
                }

                presetCard(
                    title: "RT Lite Lossless Boost (M3/M4)",
                    subtitle: "RT Lite · Top Refit 120 · Early-Z · Superopt · Cool Air CPU · SSD fix",
                    icon: "bolt.shield.fill",
                    badge: fam == 9 ? "RT Real FPS" : nil,
                    accent: warning
                ) {
                    var switches: [String: String?] = [
                        "RAYS": "lite",
                        "WINMAC_OUTPUT": ram <= 16 ? "1280x720" : "1920x1080",
                        "WINMAC_UPSCALER_MODE": nil,
                        "WINMAC_FIDELITYFX_METALFX": "temporal",
                        "WINMAC_METAL_RETINA": "0",
                        "WINMAC_LOW_LATENCY": "balanced",
                        "WINMAC_ANTI_LAG": "1",
                        "WINMAC_INPUT_FRESH": "1",
                        "WINMAC_NO_YIELD_TO_ZERO": "1",
                        "WINMAC_STEER_RAMP": "0",
                        // Dedicated RT build queue only on 32 GB+ (stalls driving bursts on 16 GB 10-core Air)
                        "WINMAC_METAL_RT_ASIDE": ram >= 32 ? "1" : "0",
                        "WINMAC_METAL_EVENT_RELAY": ram >= 32 ? "1" : "0",
                        "WINMAC_METAL_RT_LANE": ram >= 32 ? "1" : "0",
                        "WINMAC_METAL_FRAME_OVERLAP": ram >= 32 ? "1" : "0",
                        "WINMAC_METAL_RT_TOP_REFIT": "120",
                        "WINMAC_METAL_RT_TOP_REFIT_NEW": "64",
                        "WINMAC_METAL_RT_STREAM_OPT": "1",
                        "WINMAC_METAL_RT_TOP_ONCE": "1",
                        "WINMAC_METAL_TILE_KINDS": "1",
                        "WINMAC_WIRE_OVERLAY_STEADY_2X2": "1",
                        "WINMAC_METAL_FAST_RGB9E5": "1",
                        "WINMAC_MTL4_EARLY_COMMIT": "2",
                        // Lossless shader optimizations (Early-Z, loop/read fusion, M3/M4 light & bit opts, SUPEROPT)
                        "WINMAC_OWN_LIGHTS": "2",
                        "WINMAC_SHADER_BITS": "1",
                        "WINMAC_CUBE_DIRECT": "1",
                        "WINMAC_TYPED_ONE": "1",
                        "WINMAC_SLOT_NULLS": "1",
                        "WINMAC_NO_LOOP_DISCARD": "1",
                        "WINMAC_COUNTED_LOOPS": "1",
                        "WINMAC_JOIN_READS": "2",
                        "WINMAC_MEET_TOGETHER": "1",
                        "WINMAC_SHADER_CLEAN_PASSES": "479",
                        // Lower CPU heat on fanless Air + eliminate external SSD read-ahead pauses
                        "WINMAC_FENCE_SLEEP": "1",
                        "WINMAC_VIEW_QUICK": "1",
                        "WINMAC_MAP_FOLD": "1",
                        "WINMAC_READ_AHEAD_OFF": "movies.rpf",
                    ]
                    if hasMacOS26 {
                        let useCustomFg = fam >= 9
                        switches["WINMAC_METALFX_FG"] = "1"
                        switches["WINMAC_METALFX_FG_PROJECT"] = "1"
                        switches["WINMAC_METALFX_FG_SETTLE"] = "1"
                        switches["WINMAC_METALFX_FG_OWN"] = useCustomFg ? "1" : "0"
                        switches["WINMAC_METALFX_FG_ALONE"] = useCustomFg ? "1" : "0"
                        switches["WINMAC_METALFX_FG_MAX_GPU_MS"] = nil
                    }
                    if ram <= 16 {
                        switches["WINMAC_SET"] = "16gb"
                        switches["WINMAC_FILE_CACHE_LEAN"] = "1"
                        switches["WINMAC_MIMALLOC_FAST_PURGE"] = "1"
                        switches["WINMAC_METAL_GOVERNOR"] = "1"
                        switches["WINMAC_METAL_ASYNC_REAP"] = "0"
                        switches["WINMAC_METAL_TEX_MIP_DROP"] = "1"
                        switches["WINMAC_DIRECT_TEXTURES"] = "0"
                        switches["WINMAC_METAL_BUF_HEAP_MB"] = "64"
                        switches["WINMAC_METAL_RELEASE_BATCH"] = "1"
                        switches["WINMAC_IDLE_TEXTURE_MEMORY"] = "60"
                        switches["WINMAC_DSTORAGE_STORE"] = "bcpack"
                        switches["WINMAC_DSTORAGE_MEMCACHE_MB"] = "128"
                        switches["WINMAC_DSTORAGE_MEMCACHE_ZLIB"] = "0"
                        switches["WINMAC_MAPDATA_BUDGET"] = nil
                        switches["WINMAC_METAL_F16_RNE"] = nil
                    }
                    if Settings.arm64Supported && s.arm64Installed && s.arm64CrossArch {
                        switches[wineRuntime.id] = "arm64-crossarch"
                    }
                    applyTune("RT Lite Lossless Boost (M3/M4)", switches, enableLog: true, clearLowRamExtras: true)
                }

                presetCard(
                    title: fam >= 9 ? "1080p Ray Traced (M3–M5)" : "720p Compute Rays (M1–M2)",
                    subtitle: fam >= 9 ? "1080p Balanced · Metal hardware ray tracing" : "M1/M2 uses compute rays (no hardware RT cores)",
                    icon: "sun.max.fill",
                    accent: warning
                ) {
                    applyTune(fam >= 9 ? "1080p Hardware Rays (M3–M5)" : "720p Compute Rays (M1–M2)", [
                        "WINMAC_OUTPUT": fam >= 9 ? "1920x1080" : "1280x720",
                        "RAYS": fam >= 9 ? "1" : "compute",
                        "WINMAC_UPSCALER_MODE": nil,
                        "WINMAC_FIDELITYFX_METALFX": "temporal",
                        "WINMAC_ANTI_LAG": "1",
                        "WINMAC_INPUT_FRESH": "1",
                        "WINMAC_NO_YIELD_TO_ZERO": "1",
                        "WINMAC_METAL_TEX_MIP_DROP": nil,
                    ], clearLowRamExtras: true)
                }
            }

            if let tuneNote {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(mint)
                    Text(tuneNote).font(.callout).foregroundStyle(mint).wraps()
                    Spacer(minLength: 8)
                    if let prev = tuneUndo {
                        Button("Undo") {
                            s.settings = prev
                            tuneUndo = nil
                            self.tuneNote = nil
                        }.disabled(s.running)
                    }
                    Button("OK") { self.tuneNote = nil; tuneUndo = nil }.buttonStyle(.link)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
    }

    private var quickTuneTitle: some View {
        HStack(spacing: 8) {
            Image(systemName: "wand.and.stars").foregroundStyle(mint)
            Text("Quick Presets").font(.headline)
            if totalChanged > 0 { Tag("\(totalChanged) changed", color: mint) }
        }
    }

    private var searchBox: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search settings…", text: $search)
                .textFieldStyle(.plain)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(steamSurfaceHigh.opacity(0.75), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func presetCard(title: String, subtitle: String, icon: String, badge: String? = nil, accent: Color, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(accent.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: icon).font(.callout.weight(.semibold)).foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                        if let badge { Tag(badge, color: accent) }
                    }
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(steamSurfaceHigh.opacity(0.55), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain).disabled(s.running)
    }

    private var sectionBar: some View {
        HStack(alignment: .center, spacing: 10) {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(SettingsCategory.allCases) { cat in
                    let count = changedCount(in: cat)
                    Button { category = cat } label: {
                        HStack(spacing: 6) {
                            Image(systemName: cat.icon)
                            Text(cat.rawValue)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.caption2.weight(.bold)).monospacedDigit()
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(category == cat ? Color.white.opacity(0.22) : mint.opacity(0.20), in: Capsule())
                            }
                        }
                    }.buttonStyle(QuickChip(active: category == cat))
                }
            }
            Spacer(minLength: 6)
            if changedCount(in: category) > 0 && search.isEmpty && category != .switches {
                Button { resetCategory(category) } label: {
                    Label("Reset category", systemImage: "arrow.uturn.backward")
                }.buttonStyle(QuickChip()).disabled(s.running)
            }
        }
    }

    private static let lowRamExtraKeys = [
        "WINMAC_PREBUILT", "WINMAC_FSR4", "WINMAC_FRAME_RATE",
        "WINMAC_FILE_CACHE_LEAN", "WINMAC_MIMALLOC_FAST_PURGE", "WINMAC_INPUT_CMD_GUARD", "WINMAC_ANTI_LAG", "WINMAC_INPUT_FRESH", "WINMAC_NO_YIELD_TO_ZERO",
        "WINMAC_METAL_GOVERNOR_GB", "WINMAC_METAL_ASYNC_REAP", "WINMAC_METAL_EVICT_IDLE_WRAPS",
        "WINMAC_METAL_ALIAS_LAZY", "WINMAC_METAL_TEX_HEAP_CACHE", "WINMAC_DIRECT_TEXTURES", "WINMAC_METAL_BUF_HEAP_MB", "WINMAC_METAL_RELEASE_BATCH",
        "WINMAC_IDLE_TEXTURE_MEMORY", "WINMAC_UPLOAD_ASSIST", "WINMAC_UPLOAD_ASSIST_UNTRIED", "WINMAC_DSTORAGE_STORE",
        "WINMAC_KEPT_MIPS_HEADROOM", "WINMAC_NATIVE_ATOMICS",
        "WINMAC_STREAM_BUDGET", "WINMAC_MAPDATA_BUDGET",
        "WINMAC_AMBIENT", "WINMAC_AMBIENT_NOISE_MOVES", "WINMAC_METAL_AMBIENT_SMOOTH", "WINMAC_METAL_AMBIENT_BH", "WINMAC_METAL_AMBIENT_HOLD_EARLY", "WINMAC_METAL_AMBIENT_FAST_TRIG",
        "WINMAC_METALFX_FG", "WINMAC_METALFX_FG_OWN", "WINMAC_METALFX_FG_ALONE", "WINMAC_METALFX_FG_PROJECT", "WINMAC_METALFX_FG_SETTLE",
        "WINMAC_METAL_RT_ASIDE", "WINMAC_METAL_EVENT_RELAY", "WINMAC_METAL_RT_LANE", "WINMAC_METAL_FRAME_OVERLAP",
        "WINMAC_METAL_RT_TOP_REFIT", "WINMAC_METAL_RT_TOP_REFIT_NEW", "WINMAC_METAL_RT_STREAM_OPT", "WINMAC_METAL_RT_TOP_ONCE",
        "WINMAC_METAL_TILE_KINDS", "WINMAC_WIRE_OVERLAY_STEADY_2X2", "WINMAC_METAL_FAST_RGB9E5", "WINMAC_MTL4_EARLY_COMMIT",
        "WINMAC_OWN_LIGHTS", "WINMAC_SHADER_BITS", "WINMAC_CUBE_DIRECT", "WINMAC_TYPED_ONE", "WINMAC_SLOT_NULLS",
        "WINMAC_NO_LOOP_DISCARD", "WINMAC_COUNTED_LOOPS", "WINMAC_JOIN_READS", "WINMAC_MEET_TOGETHER", "WINMAC_SHADER_CLEAN_PASSES",
        "WINMAC_FENCE_SLEEP", "WINMAC_VIEW_QUICK", "WINMAC_MAP_FOLD", "WINMAC_READ_AHEAD_OFF",
        "WINMAC_LOW_LATENCY", "WINMAC_STEER_RAMP", "WINMAC_DEPTH_OF_FIELD", "WINMAC_HEAT_HAZE",
        "WINMAC_DSTORAGE_MEMCACHE_MB", "WINMAC_DSTORAGE_MEMCACHE_ZLIB", "WINMAC_DSTORAGE_MEMCACHE_ZLIB_MB", "WINMAC_KEPT_MIPS_MB", "WINMAC_ELASTIC_CUT_MB", "WINMAC_RELEASE_COPIES",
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

    private func resetCategory(_ cat: SettingsCategory) {
        tuneUndo = s.settings
        if let tab = cat.tab {
            for option in tab.options { s.settings.choose(option.id, nil) }
        } else if cat == .controls {
            for option in inputOptions { s.settings.choose(option.id, nil) }
        }
        tuneNote = "Reset \(cat.rawValue) back to defaults."
    }

    @ViewBuilder private var extras: some View {
        switch category {
        case .picture:
            if s.settings.hardwareRays, s.settings.ignoredOverrides.contains(where: { s.settings.extra[$0] != nil }) {
                note("This lighting mode leaves out some of your extra switches for tracing and replacement shaders.")
            }
        case .effects:
            note("Turning an effect off leaves it out of the shaders that make it. The next start prepares those few shaders again.")
        case .speed:
            Panel(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "flame.fill").font(.title3).foregroundStyle(mint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prepare shaders & clean pipeline cache").font(.headline)
                        Text("Pre-building shaders avoids in-game stutter. If startup ever slows down on “loading pipeline cache”, clearing old .metallib shards removes bloated multi-GB archives while keeping all translated IR files.")
                            .font(.callout).foregroundStyle(.secondary).wraps()
                    }
                }
                let shardStats = Self.metalShardStats()
                if shardStats.count > 0 {
                    HStack(spacing: 8) {
                        Tag("\(shardStats.count) .metallib shards", color: shardStats.count > 80 ? warning : mint)
                        Tag(ByteCountFormatter.string(fromByteCount: shardStats.bytes, countStyle: .file),
                            color: shardStats.bytes > 2_000_000_000 ? warning : .secondary)
                        if shardStats.count > 80 {
                            Text("Many shards can slow startup on USB SSDs.")
                                .font(.caption).foregroundStyle(warning)
                        }
                        Spacer()
                    }
                }
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Button("Prepare recent") { s.start(prepareRecent: true); if s.running { open(.log) } }
                        .buttonStyle(QuickChip())
                    Button("Prepare all") { s.start(prewarmMode: "pipelines"); if s.running { open(.log) } }
                        .buttonStyle(QuickChip())
                    if shardStats.count > 0 {
                        Button {
                            let removed = Self.clearMetalPipelineShards()
                            cacheRefresh += 1
                            tuneNote = "Cleared \(removed.count) old .metallib shard(s) (\(ByteCountFormatter.string(fromByteCount: removed.bytes, countStyle: .file))) while keeping all translated IR files."
                        } label: {
                            Label("Clear Old Shards (Keep IR)", systemImage: "trash")
                        }
                        .buttonStyle(QuickChip())
                        .help("Deletes bloated pipelines-*.metallib files across Wine prefixes while keeping the ir/ shader folder intact")
                    }
                }.disabled(s.running || s.needsSetup || s.settings.exe.isEmpty)
            }
        case .game:
            Panel(spacing: 12) {
                Toggle(isOn: $s.settings.trackSessionFps) {
                    Text("Compare FPS & memory after each run")
                    Text("Automatically measures average FPS, hitches and peak Metal RAM when the game exits, compares against the previous run, and saves to bench-logs/fps-comparison.log.")
                        .foregroundStyle(.secondary).wraps()
                }.toggleStyle(.switch)
                Divider()
                Toggle(isOn: $s.settings.keepLog) {
                    Text("Keep full raw log of each session")
                    Text("Saved in bench-logs in the WinMac folder. Turn it on to look into a crash.").foregroundStyle(.secondary)
                }.toggleStyle(.switch)
            }
        case .world, .controls, .switches: EmptyView()
        }
    }

    private var dstorageCacheCard: some View {
        let _ = cacheRefresh
        let customDir = s.settings.dstorageStoreDir
        let macDefault = Settings.defaultMacDStorageStoreDir
        let isMacSSD = customDir == macDefault
        let activePath = customDir.isEmpty ? "Default (inside Wine prefix on the WinMac drive)" : customDir
        let bytes = customDir.isEmpty ? 0 : Settings.dstorageCacheBytes(at: customDir)
        let sizeText = bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : "Empty"
        let modeText = s.settings.chosen("WINMAC_DSTORAGE_STORE") ?? "off"

        return Panel(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive.fill").font(.title3).foregroundStyle(mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DirectStorage Texture Cache Location").font(.headline)
                    Text("Stores unpacked textures (`bcpack`, ~700 MB–1.5 GB) on a faster drive so map & asset loading does not fight your external USB SSD. Compiled shaders stay untouched.")
                        .font(.callout).foregroundStyle(.secondary).wraps()
                }
                Spacer(minLength: 8)
                Tag(isMacSSD ? "Mac Internal SSD" : customDir.isEmpty ? "Default" : "Custom Folder",
                    color: customDir.isEmpty ? .secondary : mint)
                if !customDir.isEmpty {
                    Tag(sizeText, color: bytes > 0 ? steamGreenTop : .secondary)
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "folder.fill").foregroundStyle(mint.opacity(0.85))
                Text(activePath)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(customDir.isEmpty ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Text("Mode: \(modeText)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))

            FlowLayout(spacing: 8, lineSpacing: 8) {
                Button {
                    try? FileManager.default.createDirectory(atPath: macDefault, withIntermediateDirectories: true)
                    s.settings.dstorageStoreDir = macDefault
                    let curMode = s.settings.chosen("WINMAC_DSTORAGE_STORE")
                    if curMode == nil || curMode == "0" {
                        s.settings.choose("WINMAC_DSTORAGE_STORE", "bcpack")
                    }
                    cacheRefresh += 1
                    tuneNote = "DirectStorage cache set to Mac Internal SSD (~/Library/Caches/WinMac/dstorage-store) with bcpack mode."
                } label: {
                    Label("Use Mac Internal SSD", systemImage: "bolt.fill")
                }.buttonStyle(QuickChip(active: isMacSSD)).disabled(s.running)

                Button {
                    s.choose("dstorage")
                    cacheRefresh += 1
                } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                }.buttonStyle(QuickChip()).disabled(s.running)

                if !customDir.isEmpty {
                    Button {
                        try? FileManager.default.createDirectory(atPath: customDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(URL(fileURLWithPath: customDir))
                    } label: {
                        Label("Reveal", systemImage: "arrow.up.forward.square")
                    }.buttonStyle(QuickChip())

                    Button {
                        let fm = FileManager.default
                        for name in ["data.bin", "index.bin"] {
                            try? fm.removeItem(atPath: (customDir as NSString).appendingPathComponent(name))
                        }
                        cacheRefresh += 1
                        tuneNote = "Cleared DirectStorage cache files in \(customDir)."
                    } label: {
                        Label("Clear Cache", systemImage: "trash")
                    }.buttonStyle(QuickChip()).disabled(s.running || bytes == 0)

                    Button {
                        s.settings.dstorageStoreDir = ""
                        cacheRefresh += 1
                        tuneNote = "Reset DirectStorage cache location back to default."
                    } label: {
                        Label("Reset Default", systemImage: "arrow.uturn.backward")
                    }.buttonStyle(QuickChip()).disabled(s.running)
                }
            }
        }
    }

    private static func metalShardURLs() -> [URL] {
        let localFm = FileManager.default
        let prefixes = ["wineprefix-play", "wineprefix-arm64-play", "wineprefix-arm64-play-crossarch"]
        var out: [URL] = []
        for pref in prefixes {
            let usersDir = root.appendingPathComponent("target/\(pref)/drive_c/users")
            guard let users = try? localFm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for u in users {
                let metalDir = u.appendingPathComponent("AppData/Local/winmac/cache/metal")
                guard let caches = try? localFm.contentsOfDirectory(at: metalDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for c in caches {
                    guard let files = try? localFm.contentsOfDirectory(at: c, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
                    for f in files where f.lastPathComponent.hasPrefix("pipelines") && f.pathExtension == "metallib" {
                        out.append(f)
                    }
                }
            }
        }
        return out
    }

    private static func metalShardStats() -> (count: Int, bytes: Int64) {
        let urls = metalShardURLs()
        var total: Int64 = 0
        for u in urls {
            if let sz = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(sz)
            }
        }
        return (urls.count, total)
    }

    private static func clearMetalPipelineShards() -> (count: Int, bytes: Int64) {
        let urls = metalShardURLs()
        var count = 0
        var bytes: Int64 = 0
        let localFm = FileManager.default
        for u in urls {
            let sz = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if (try? localFm.removeItem(at: u)) != nil {
                count += 1
                bytes += sz
            }
        }
        return (count, bytes)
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
        let labelView: AnyView = {
            if let select {
                return AnyView(
                    Button(action: select) { words(reason).contentShape(Rectangle()) }.buttonStyle(.plain)
                        .accessibilityHint("Explains this option")
                )
            }
            return AnyView(words(reason))
        }()
        let trailingControls = HStack(spacing: 8) {
            if modified {
                Button { set(nil) } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).help("Back to the default")
                    .accessibilityLabel("Set \(option.name) back to its default")
            }
            OptionPicker(s: s, option: option) { select?() }.frame(minWidth: 160, maxWidth: 210, alignment: .trailing).disabled(reason != nil)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                if select != nil {
                    Capsule()
                        .fill(modified ? mint : Color.clear)
                        .frame(width: 3, height: 24)
                }
                labelView.frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
                trailingControls
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if select != nil {
                        Capsule()
                            .fill(modified ? mint : Color.clear)
                            .frame(width: 3, height: 20)
                    }
                    labelView
                }
                HStack {
                    Spacer(minLength: 0)
                    trailingControls
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52)
        .background(selected ? mint.opacity(0.13) : .clear)
        .help(option.id)
    }

    private func words(_ reason: String?) -> some View {
        let modified = s.settings.values[option.id] != nil
        let description: String = {
            if !hint.isEmpty { return hint }
            if let info = Catalogue.app[option.id] {
                return info.summary.isEmpty ? info.gist : info.summary
            }
            return ""
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Text(option.name).fontWeight(.semibold).foregroundStyle(.white)
                if modified { Tag("Custom", color: mint) }
                if let sectionBadge { Tag(sectionBadge) }
            }
            if let reason {
                Text(reason).font(.callout).foregroundStyle(warning).wraps()
            } else if !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .wraps()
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
