// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI
import UniformTypeIdentifiers

let root = Bundle.main.bundleURL.deletingLastPathComponent()
let fm = FileManager.default
let logs = root.appendingPathComponent("bench-logs")
let shaderAdvice = """
WinMac translates shaders from the game’s shader pack before play, pre-warming Metal IR and standalone compute pipelines. The first scan can take a few minutes; later starts skip it when the pack and settings match.

To avoid in-game pipeline stutters altogether, use Settings → Speed and memory → Prepare all (or select All pipelines before launch) to prebuild the full Metal pipeline archive outside the game.
"""

enum LaunchStepID: Int, CaseIterable, Identifiable, Equatable {
    case runtime = 0
    case shaders = 1
    case mods = 2
    case metal = 3
    case title = 4
    case firstFrame = 5
    case windowLive = 6

    var id: Int { rawValue }

    var shortTitle: String {
        switch self {
        case .runtime: return "1. Wine"
        case .shaders: return "2. Prebuild"
        case .mods: return "3. Mods"
        case .metal: return "4. Metal & Cache"
        case .title: return "5. Title Boot"
        case .firstFrame: return "6. First Frame"
        case .windowLive: return "7. Window Open"
        }
    }
}

enum LaunchStepState: Equatable {
    case pending, active, done
}

struct LaunchSubStep: Identifiable, Equatable {
    let step: LaunchStepID
    var state: LaunchStepState = .pending
    var meta: String = ""
    var id: Int { step.rawValue }
}

struct LaunchProgress: Equatable {
    var fraction: Double = 0.0
    var stage: String = "Idle"
    var detail: String = ""
    var isLive: Bool = false
    var windowRevealed: Bool = false
    var backendReady: Bool = false
    var startedAt: Date?
    var elapsedSeconds: Int = 0
    var loadedMods: Int = 0
    var shardsDone: Int = 0
    var shardsTotal: Int = 0
    var pipesLeft: Int?
    var dstorageQueues: Int = 0
    var liveFps: Double?
    var liveGpuMs: Double?
    var liveRamGiB: Double?
    var thermalLevel: String?
    var pid: Int32?
    var activeTaskName: String = ""
    var recentLines: [String] = []
    var steps: [LaunchSubStep] = LaunchStepID.allCases.map { LaunchSubStep(step: $0) }

    var elapsedText: String {
        let m = elapsedSeconds / 60
        let sec = elapsedSeconds % 60
        return String(format: "%02d:%02d", m, sec)
    }

    var percentText: String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    private mutating func setStep(_ id: LaunchStepID, _ state: LaunchStepState, meta: String? = nil) {
        let idx = id.rawValue
        guard steps.indices.contains(idx) else { return }
        if state == .active || state == .done {
            // Mark earlier steps done if they were still active/pending.
            for prev in 0..<idx {
                if steps[prev].state != .done {
                    steps[prev].state = .done
                    if steps[prev].meta.isEmpty { steps[prev].meta = "Done" }
                }
            }
        }
        // Never regress a completed step back to pending/active unless reset.
        if steps[idx].state == .done && state != .done {
            if let meta, !meta.isEmpty { steps[idx].meta = meta }
            return
        }
        steps[idx].state = state
        if let meta { steps[idx].meta = meta }
    }

    mutating func resetForStart(setup: Bool, benchmarking: Bool, taskName: String = "", pid: Int32? = nil) {
        fraction = setup ? 0.06 : 0.04
        stage = setup ? "Starting setup…" : (benchmarking ? "Starting benchmark…" : "Starting Wine & runtime…")
        detail = setup ? "Checking tools and environment" : "Preparing Wine prefix and launch switches (game window waits until backend is ready)"
        isLive = false
        windowRevealed = false
        backendReady = false
        startedAt = Date()
        elapsedSeconds = 0
        loadedMods = 0
        shardsDone = 0
        shardsTotal = 0
        pipesLeft = nil
        dstorageQueues = 0
        liveFps = nil
        liveGpuMs = nil
        liveRamGiB = nil
        thermalLevel = nil
        self.pid = pid
        activeTaskName = taskName.isEmpty ? (setup ? "setup.sh" : benchmarking ? "benchmark.py" : "repro-native.sh") : taskName
        recentLines = []
        steps = LaunchStepID.allCases.map { LaunchSubStep(step: $0) }
        if !setup {
            steps[0].state = .active
            steps[0].meta = "Booting"
        }
    }

    private static func stripANSI(_ s: String) -> String {
        guard s.contains("\u{1B}") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "\u{1B}" {
                let next = s.index(after: i)
                if next < s.endIndex && s[next] == "[" {
                    i = s.index(after: next)
                    while i < s.endIndex && s[i] != "m" { i = s.index(after: i) }
                    if i < s.endIndex { i = s.index(after: i) }
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    private mutating func recordLine(_ clean: String) {
        guard !clean.isEmpty,
              !clean.hasPrefix("warning:"),
              !clean.hasPrefix("|"),
              !clean.hasPrefix("= note:"),
              !clean.hasPrefix("= help:") else { return }
        let clipped = String(clean.prefix(140))
        if recentLines.last != clipped {
            recentLines.append(clipped)
            if recentLines.count > 6 {
                recentLines.removeFirst(recentLines.count - 6)
            }
        }
    }

    mutating func consume(newLines: String, setup: Bool) {
        let lines = newLines.components(separatedBy: .newlines)
        for raw in lines {
            let line = Self.stripANSI(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            recordLine(line)

            if setup {
                if line.contains("Installing") || line.contains("Downloading") {
                    if fraction < 0.35 { fraction = 0.35 }
                    stage = "Downloading / installing components…"
                    detail = String(line.prefix(96))
                } else if line.contains("Building") || line.contains("Compiling") {
                    if fraction < 0.65 { fraction = 0.65 }
                    stage = "Building components…"
                    detail = String(line.prefix(96))
                } else if line.contains("Finished") || line.contains("complete") || line.contains("installed") {
                    if fraction < 0.90 { fraction = 0.90 }
                    stage = "Finalizing setup…"
                    detail = String(line.prefix(96))
                }
                continue
            }

            if line.contains("thermal pressure level ") {
                if line.contains("level 0") { thermalLevel = "Cool" }
                else if line.contains("level 1") { thermalLevel = "Warm" }
                else if line.contains("level 2") { thermalLevel = "Hot (Throttling)" }
                else if line.contains("level 3") { thermalLevel = "Critical" }
            }

            if line.contains("Compiling ") && !isLive {
                fraction = max(fraction, 0.08)
                setStep(.runtime, .active, meta: "Building")
                stage = "Building WinMac binary…"
                detail = String(line.prefix(88))
            } else if line.contains("play-main-mac.sh:") || line.contains("switch set ") || line.contains("msync: up and running") {
                fraction = max(fraction, 0.12)
                setStep(.runtime, .done, meta: line.contains("msync") ? "msync ✓" : "Ready")
                stage = "Wine runtime ready"
                detail = line.contains("lighting:") ? line : "Wine runtime active — starting shader prebuild"
            } else if line.contains("Metal pipeline preparation log:") || line.contains("WINMAC_STAGE pipelines") {
                fraction = max(fraction, 0.15)
                setStep(.shaders, .active, meta: "Scanning")
                stage = "Pre-building Metal pipelines…"
                detail = "Scanning shader archive & pipeline cache before launching game"
            } else if line.contains("Shader preparation log:") || line.contains("shader cache dir=") {
                fraction = max(fraction, 0.16)
                setStep(.shaders, .active, meta: "Cache check")
                stage = "Checking shader cache…"
                detail = "Verifying translated shader IR"
            } else if line.contains(" of ") && line.contains(" containers (") {
                // Pre-pipeline progress: e.g. "shaders.rpf: 12000 of 26503 containers (45%)"
                if let lp = line.range(of: "("), let rp = line.range(of: "%)", range: lp.upperBound..<line.endIndex),
                   let pct = Double(line[lp.upperBound..<rp.lowerBound]) {
                    fraction = max(fraction, 0.16 + (pct / 100.0) * 0.12)
                    setStep(.shaders, .active, meta: "\(Int(pct))%")
                    stage = "Pre-building shaders (\(Int(pct))%)…"
                    detail = String(line.prefix(96))
                }
            } else if line.contains("Shader pack scan skipped") || line.contains("Shader preparation complete") || (line.contains("containers") && line.contains("already cached")) {
                fraction = max(fraction, 0.28)
                setStep(.shaders, .done, meta: line.contains("skipped") || line.contains("cached") ? "Cached ✓" : "Built ✓")
                stage = "Shader prebuild complete"
                detail = "Shader archive ready — loading mods and patches"
            } else if line.contains("mods: preloaded runtime shim") {
                fraction = max(fraction, 0.32)
                setStep(.mods, .active, meta: "Shims")
                stage = "Loading ARM64EC mod shims…"
                detail = "Preloading runtime protection shims"
            } else if line.contains("mods: loaded") || line.contains("mod            loaded") {
                if line.contains("mods: loaded") { loadedMods += 1 }
                fraction = max(fraction, 0.38)
                setStep(.mods, .active, meta: "\(max(loadedMods, 1)) loaded")
                stage = "Loading mods (\(max(loadedMods, 1)))…"
                detail = "\(max(loadedMods, 1)) plugin\(loadedMods == 1 ? "" : "s") loaded cleanly"
            } else if line.contains("WINMAC_BOOT_STAGE backend_start") {
                fraction = max(fraction, 0.42)
                setStep(.mods, .done, meta: loadedMods > 0 ? "\(loadedMods) mods" : "None")
                setStep(.metal, .active, meta: "Starting")
                stage = "Preparing Metal 4 backend…"
                detail = "Initializing GPU device & pipeline cache before opening game window"
            } else if line.contains("loading pipeline cache ") && line.contains(" shards") {
                // Parse e.g. "winmac_metal: loading pipeline cache 50/108 shards..."
                let nums = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if nums.count >= 2 {
                    shardsDone = nums[0]
                    shardsTotal = max(nums[1], 1)
                    let frac = Double(shardsDone) / Double(shardsTotal)
                    fraction = max(fraction, 0.44 + frac * 0.16)
                    setStep(.metal, .active, meta: "Shards \(shardsDone)/\(shardsTotal)")
                    stage = "Loading Metal cache (\(shardsDone)/\(shardsTotal) shards)…"
                    detail = "Parallel-loading Metal 4 binary archives before opening window"
                }
            } else if line.contains("Metal 4 command path active") {
                fraction = max(fraction, 0.62)
                setStep(.metal, .active, meta: "Metal 4 ✓")
                stage = "Metal 4 queue & workers ready…"
                detail = "Starting MSC shader workers and MetalFX scaler"
            } else if line.contains("MSC worker pool enabled") || line.contains("texture view pool 1") || line.contains("reusing prewarmed MetalFX") {
                fraction = max(fraction, 0.65)
                let meta = line.contains("MSC") ? "MSC pool" : line.contains("view pool") ? "ViewPool" : "MetalFX"
                setStep(.metal, .active, meta: meta)
                detail = String(line.prefix(96))
            } else if line.contains("WINMAC_BOOT_STAGE backend_ready") || line.contains("Metal device ready through the bridge") {
                backendReady = true
                fraction = max(fraction, 0.68)
                setStep(.metal, .done, meta: shardsTotal > 0 ? "\(shardsTotal) shards ✓" : "Ready ✓")
                stage = "Metal backend ready"
                detail = "GPU device, cache & Metal 4 ready — starting game executable"
            } else if line.contains("WINMAC_BOOT_STAGE title_start") {
                fraction = max(fraction, 0.72)
                setStep(.title, .active, meta: "Booting exe")
                stage = "Booting game executable…"
                detail = "Initializing title memory arena & DirectStorage (window stays hidden until ready)"
            } else if line.contains("WINMAC_PAGER_ARENA") || line.contains("dstorage: queue") || line.contains("GameInputCreate") {
                if line.contains("dstorage: queue") { dstorageQueues += 1 }
                fraction = max(fraction, 0.76)
                let meta = dstorageQueues > 0 ? "DS ×\(dstorageQueues)" : "Memory ✓"
                setStep(.title, .active, meta: meta)
                stage = "Initializing game storage & input…"
                detail = dstorageQueues > 0 ? "DirectStorage queues ready (\(dstorageQueues)) · loading startup archives" : "Title memory arena & input ready"
            } else if line.contains("WINMAC_DEFER_WINDOW:") {
                fraction = max(fraction, 0.80)
                setStep(.title, .done, meta: "Ready ✓")
                setStep(.firstFrame, .active, meta: "Window held")
                stage = "Preparing first rendered frame…"
                detail = "Window kept hidden until Metal attaches layer and renders first frame"
            } else if line.contains("frame presented") && line.contains("frame=1") {
                fraction = max(fraction, 0.88)
                setStep(.firstFrame, .active, meta: "Frame 1")
                stage = "Attaching Metal layer & compiling first frame…"
                detail = "Waiting for initial scene frame before revealing game window"
            } else if line.contains("Shaders ") && line.contains(" left") {
                let nums = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if nums.count >= 2 {
                    let left = nums[0], done = nums[1]
                    pipesLeft = left
                    let total = max(left + done, 1)
                    let shaderFrac = Double(done) / Double(total)
                    if !isLive {
                        fraction = max(fraction, 0.84 + shaderFrac * 0.10)
                        setStep(.firstFrame, .active, meta: "\(left) left")
                        stage = "Compiling initial shaders (\(done)/\(total))…"
                    }
                    detail = "\(left) shaders remaining · \(done) compiled"
                }
            } else if line.contains("WINMAC_BOOT_STAGE window_open") || line.contains("window revealed (WINMAC_DEFER_WINDOW)") {
                windowRevealed = true
                fraction = max(fraction, 0.96)
                setStep(.firstFrame, .done, meta: "Frame ✓")
                setStep(.windowLive, .active, meta: "Revealed ✓")
                stage = "Game window open"
                detail = "Backend and first frame ready — game window revealed"
            } else if line.contains("memory at periodic: device ") {
                if let r = line.range(of: "device ") {
                    let token = line[r.upperBound...].prefix { $0.isNumber || $0 == "." }
                    if let gib = Double(token), gib > 0 { liveRamGiB = gib }
                }
            } else if line.contains("metal frame summary") || line.contains("fps=") || line.contains("avg_fps=") {
                fraction = 1.0
                isLive = true
                windowRevealed = true
                setStep(.firstFrame, .done, meta: "Frame ✓")
                setStep(.windowLive, .done, meta: "Live")
                stage = "Game running"
                if let fpsRange = line.range(of: "fps=") {
                    let tail = line[fpsRange.upperBound...]
                    let token = tail.prefix { $0.isNumber || $0 == "." }
                    if let v = Double(token), v > 0, v < 500 { liveFps = v }
                }
                if let gpuRange = line.range(of: "gpu_ms=") {
                    let tail = line[gpuRange.upperBound...]
                    let token = tail.prefix { $0.isNumber || $0 == "." }
                    if let g = Double(token), g > 0, g < 5000 { liveGpuMs = g }
                }
                if let fps = liveFps {
                    let gpuPart = liveGpuMs.map { String(format: " · GPU %.1f ms", $0) } ?? ""
                    let ramPart = liveRamGiB.map { String(format: " · Metal %.1f GiB", $0) } ?? ""
                    let modPart = loadedMods > 0 ? " · \(loadedMods) mods" : ""
                    detail = String(format: "Live · %.1f fps%@%@%@", fps, gpuPart, ramPart, modPart)
                    steps[LaunchStepID.windowLive.rawValue].meta = String(format: "%.0f fps", fps)
                } else {
                    detail = loadedMods > 0 ? "Live in Metal · \(loadedMods) mods active" : "Live in native Metal"
                }
            }
        }
    }
}

@MainActor
final class Session: ObservableObject {
    private let defaults: UserDefaults
    private let persistQueue = DispatchQueue(label: "winmac.settings.persist", qos: .utility)
    let profile: LaunchProfile
    @Published var settings: Settings {
        didSet {
            let copy = settings
            let key = profile.key
            persistQueue.async { [weak self] in
                guard let data = try? JSONEncoder().encode(copy) else { return }
                Task { @MainActor [weak self] in
                    self?.defaults.set(data, forKey: key)
                }
            }
            if oldValue.modsDir != settings.modsDir || oldValue.modsEnabled != settings.modsEnabled {
                refreshModsAsync()
            }
            if oldValue.wineArm64 != settings.wineArm64 {
                refreshEnvironmentCacheAsync()
            }
        }
    }
    @Published var running = false
    @Published var stopping = false
    @Published var settingUp = false
    @Published var dmg: URL?
    @Published var arm64Dmg: URL?
    @Published var arm64Loader: URL?
    @Published var arm64Profile: URL?
    @Published var status = "Idle"
    @Published var output = ""
    @Published var error: String?
    @Published var log: URL?
    @Published var launchProgress = LaunchProgress()
    @Published private(set) var modSnapshot = ModFolderSnapshot()
    @Published private(set) var modPacks: [ModPackInfo] = []
    @Published private(set) var scanningMods = false
    @Published private(set) var cachedChecks: [(String, Bool)] = []
    @Published private(set) var cachedArm64Installed = false
    @Published private(set) var cachedArm64CrossArch = false
    @Published private(set) var cachedArm64Outdated = false
    @Published private(set) var cachedEngine: EngineInfo?
    @Published private(set) var cachedFsrInstalled = false
    @Published private(set) var cachedFsrReducedGrid = false
    @Published private(set) var sessionHistory: [SessionReport] = []
    private var recordedLog: URL?
    private var task: Process?
    private var temporary = false
    private var timer: Timer?
    private var lastLogReadOffset: UInt64 = 0
    private var isRefreshingLog = false
    private var userStopped = false
    private var modRefreshGeneration = 0
    private var tickCount = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        do {
            profile = try LaunchProfile(path: ProcessInfo.processInfo.environment["WM_LAUNCHER_PRESET"])
        } catch {
            FileHandle.standardError.write(Data("Cannot open launcher preset. Check its path and settings.\n".utf8))
            exit(EXIT_FAILURE)
        }
        settings = profile.restore(defaults.data(forKey: profile.key))
        var migrated = false
        // Heal stale WINMAC_PREBUILT=0 saved by earlier presets when a ready-built engine is installed.
        if EngineInfo.installed(root: root) != nil && settings.extra["WINMAC_PREBUILT"] == "0" {
            settings.extra.removeValue(forKey: "WINMAC_PREBUILT")
            migrated = true
        }
        // One-time migration for stale v0.1/v0.2 preset switches proven to hurt M1-M4 / 16 GB smoothness:
        // - WINMAC_METALFX_FG_MAX_GPU_MS=48 paused 85% of FG frames and caused pause/resume reset storms.
        // - WINMAC_METAL_ASYNC_REAP=1 worsened slow frames on 16 GB Macs.
        // - WINMAC_METALFX_FG_OWN=0 / FG_ALONE=0 forced slower Apple MetalFX FG instead of fast Metal 4 compute FG.
        // - WINMAC_MAPDATA_BUDGET=120 pushed 3x CPU map loading per frame during driving.
        // - WINMAC_METAL_F16_RNE=1 slowed shaders (upstream speed baseline uses 0).
        // - Dead switches removed from WinMac have zero code effect.
        let migrationKey = "winmacBetterSettingsMigration"
        let currentMigration = 1
        if defaults.integer(forKey: migrationKey) < currentMigration {
            let ramGB = Int(ProcessInfo.processInfo.physicalMemory >> 30)
            if settings.values["WINMAC_METALFX_FG_MAX_GPU_MS"] == "48" {
                settings.values.removeValue(forKey: "WINMAC_METALFX_FG_MAX_GPU_MS")
                migrated = true
            }
            if settings.extra["WINMAC_METALFX_FG_MAX_GPU_MS"] == "48" {
                settings.extra.removeValue(forKey: "WINMAC_METALFX_FG_MAX_GPU_MS")
                migrated = true
            }
            if ramGB <= 16 && settings.extra["WINMAC_METAL_ASYNC_REAP"] == "1" {
                settings.extra["WINMAC_METAL_ASYNC_REAP"] = "0"
                migrated = true
            }
            if settings.extra["WINMAC_METALFX_FG_OWN"] == "0" {
                settings.extra.removeValue(forKey: "WINMAC_METALFX_FG_OWN")
                migrated = true
            }
            if settings.extra["WINMAC_METALFX_FG_ALONE"] == "0" {
                settings.extra.removeValue(forKey: "WINMAC_METALFX_FG_ALONE")
                migrated = true
            }
            if settings.extra["WINMAC_MAPDATA_BUDGET"] == "120" {
                settings.extra.removeValue(forKey: "WINMAC_MAPDATA_BUDGET")
                migrated = true
            }
            if settings.extra["WINMAC_METAL_F16_RNE"] == "1" {
                settings.extra.removeValue(forKey: "WINMAC_METAL_F16_RNE")
                migrated = true
            }
            for deadKey in ["WINMAC_AUDIO_ECORES", "WINMAC_DSTORAGE_WORKERS_BOOST", "WINMAC_MALLOC_FLUSH_S", "WINMAC_THREAD_PRIORITY_CAP"] {
                if settings.extra.removeValue(forKey: deadKey) != nil {
                    migrated = true
                }
            }
            defaults.set(currentMigration, forKey: migrationKey)
        }
        if migrated, let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: profile.key)
        }
        // Bring the Wine prefixes' saves and controls into the saves folder before the Controls page reads them.
        if savesShared { SavesFolder.run(root: root, ["prepare"], environment: launchEnvironment) }
        savesFolder = SavesFolder.current(environment: launchEnvironment)
        // Synchronous lightweight initial check once on boot so needsSetup is accurate on first frame.
        cachedChecks = Self.computeChecks(root: root)
        cachedArm64Installed = Settings.arm64Installed(root: root)
        cachedArm64CrossArch = Settings.arm64CrossArchInstalled(root: root)
        cachedArm64Outdated = Settings.arm64WineOutdated(root: root)
        cachedEngine = EngineInfo.installed(root: root)
        cachedFsrInstalled = Settings.fsrInstalled(root: root, arm64: settings.wineArm64 && cachedArm64Installed)
        cachedFsrReducedGrid = Settings.fsrReducedGrid(root: root)
        readF10()
        loadSessionHistory()
        refreshModsAsync()
    }

    private nonisolated static func computeChecks(root: URL) -> [(String, Bool)] {
        let localFm = FileManager.default
        let list = [
            ("WinMac source folder", "setup.sh"),
            ("Launch scripts", "tools/macos/repro-native.sh"),
            ("CrossOver Wine", "target/wine-cx/bin/wine"),
            ("Game Porting Toolkit components", "target/wine-cx/lib/external/D3DMetal.framework"),
            ("Native Metal bridge", "target/metal/x86_64-windows/winmac_metal.dll")
        ]
        return list.map { ($0.0, localFm.fileExists(atPath: root.appendingPathComponent($0.1).path)) }
    }

    func refreshEnvironmentCacheAsync() {
        let currentRoot = root
        let wantArm64 = settings.wineArm64
        Task.detached(priority: .utility) {
            let chk = Session.computeChecks(root: currentRoot)
            let aInst = Settings.arm64Installed(root: currentRoot)
            let aCross = Settings.arm64CrossArchInstalled(root: currentRoot)
            let aOut = Settings.arm64WineOutdated(root: currentRoot)
            let eng = EngineInfo.installed(root: currentRoot)
            let fsr = Settings.fsrInstalled(root: currentRoot, arm64: wantArm64 && aInst)
            let fsrGrid = Settings.fsrReducedGrid(root: currentRoot)
            await MainActor.run {
                self.cachedChecks = chk
                if self.cachedArm64Installed != aInst { self.cachedArm64Installed = aInst }
                if self.cachedArm64CrossArch != aCross { self.cachedArm64CrossArch = aCross }
                if self.cachedArm64Outdated != aOut { self.cachedArm64Outdated = aOut }
                self.cachedEngine = eng
                if self.cachedFsrInstalled != fsr { self.cachedFsrInstalled = fsr }
                if self.cachedFsrReducedGrid != fsrGrid { self.cachedFsrReducedGrid = fsrGrid }
            }
        }
    }

    /// Scans the mods folder and named packs completely off the main thread so the UI never stutters.
    func refreshModsAsync() {
        let dirPath = settings.modsDir
        let currentRoot = root
        modRefreshGeneration &+= 1
        let gen = modRefreshGeneration
        scanningMods = true
        Task.detached(priority: .utility) {
            let snap = ModFolderSnapshot.scan(dirPath, winmacRoot: currentRoot)
            let packs: [ModPackInfo] = dirPath.isEmpty
                ? []
                : ModPackManager.listPacks(in: URL(fileURLWithPath: dirPath))
            await MainActor.run {
                guard gen == self.modRefreshGeneration else { return }
                if self.modSnapshot != snap { self.modSnapshot = snap }
                if self.modPacks != packs { self.modPacks = packs }
                self.scanningMods = false
            }
        }
    }

    var latestReport: SessionReport? { sessionHistory.last }
    var previousReport: SessionReport? { sessionHistory.count >= 2 ? sessionHistory[sessionHistory.count - 2] : nil }

    func loadSessionHistory() {
        let dir = logs
        let loaded = SessionHistory.load(in: dir)
        if !loaded.isEmpty {
            sessionHistory = loaded
        } else if settings.trackSessionFps {
            scanPastLogs()
        }
    }

    func scanPastLogs() {
        let dir = logs
        Task.detached(priority: .utility) {
            let scanned = SessionHistory.scanLogs(in: dir, limit: 8)
            await MainActor.run {
                self.sessionHistory = scanned
            }
        }
    }

    private func recordSessionReportIfEnabled(from file: URL?) {
        guard settings.trackSessionFps, let file, file != recordedLog else { return }
        recordedLog = file
        let dir = logs
        Task.detached(priority: .utility) {
            guard let report = SessionReport.parse(file: file) else { return }
            let updated = SessionHistory.record(report, in: dir)
            await MainActor.run {
                self.sessionHistory = updated
            }
        }
    }

    // MARK: Choices made in the game

    /// What is saved with F10 (settings.ini), without the entries at default.
    @Published private(set) var f10: [String: String] = [:]
    /// What `clearF10` took out, for Undo.
    @Published private(set) var f10Cleared: [String: String] = [:]

    /// Only the shared saves folder is looked at: elsewhere the app does not know which file the game reads.
    private var f10File: URL? { savesShared ? F10.file(in: savesFolder) : nil }

    func readF10() {
        let now = f10File.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(F10.read) ?? [:]
        if now != f10 { f10 = now }
    }

    /// Puts these choices back to default, so that the settings of the app count. Every other line of the file stays.
    func clearF10(_ list: [F10Win]) {
        let old = f10.filter { entry in list.contains { $0.key == entry.key } }
        if writeF10(old.mapValues { _ in "default" }) { f10Cleared.merge(old) { _, new in new } }
    }

    func undoF10() { if writeF10(f10Cleared) { f10Cleared = [:] } }
    func forgetF10() { f10Cleared = [:] }

    private func writeF10(_ values: [String: String]) -> Bool {
        // The game keeps its own copy of the choices while it runs.
        guard !running, let file = f10File?.resolvingSymlinksInPath() else { return false }
        do {
            try F10.setting(String(contentsOf: file, encoding: .utf8), values).write(to: file, atomically: true, encoding: .utf8)
        } catch {
            self.error = "The choices saved in the game could not be changed.\n\n" + error.localizedDescription
            return false
        }
        readF10()
        return true
    }

    /// The saved choices that the game takes in place of these settings.
    func f10Wins(over other: Settings? = nil) -> [F10Win] { F10.wins(f10, over: other ?? settings, in: .app) }

    @Published var savesFolder = SavesFolder.current()
    private var launchEnvironment: [String: String] { settings.process(root: root).environment ?? [:] }
    /// False when WINMAC_SAVES_FOLDER=0, WINMAC_DATA_DIR or data_dir in winmac.toml keep saves elsewhere.
    var savesShared: Bool { SavesFolder.used(by: launchEnvironment, root: root) }
    var savesDefault: Bool {
        savesFolder.resolvingSymlinksInPath() == SavesFolder.defaultFolder(environment: launchEnvironment).resolvingSymlinksInPath()
    }

    /// Copies the saves folder into one the player picks (tools/macos/saves-folder.sh set) and uses it from then on.
    func chooseSavesFolder() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Your saves, in-game settings and controls are copied here. The current folder is left as it is."
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        moveSaves(["set", url.path])
    }

    func resetSavesFolder() {
        guard !running else { return }
        moveSaves(["reset"])
    }

    private func moveSaves(_ arguments: [String]) {
        if let problem = SavesFolder.run(root: root, arguments, environment: launchEnvironment) {
            error = "Your saves stay where they were.\n\n" + problem
        }
        savesFolder = SavesFolder.current(environment: launchEnvironment)
        f10Cleared = [:]
        readF10()
    }

    var checks: [(String, Bool)] { cachedChecks }

    var arm64Installed: Bool { cachedArm64Installed }
    var arm64CrossArch: Bool { cachedArm64CrossArch }
    var arm64Outdated: Bool { cachedArm64Outdated }

    /// The engine under Rosetta, whichever Wine the settings name.
    var engineReady: Bool { !engineOutdated && !checks.contains { !$0.1 } }
    var needsSetup: Bool { settings.wineArm64 ? !arm64Installed : !engineReady }

    /// The ready-built engine, or nil for one built from source.
    var engine: EngineInfo? { cachedEngine }
    /// A ready-built engine belongs to one release of Winmac-Better: an in-app update prompts to update the engine too.
    var engineOutdated: Bool {
        guard let engine, let info = Bundle.main.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String else { return false }
        let display = (info["CFBundleDisplayName"] as? String) ?? ""
        return engine.version != version || (!display.isEmpty && engine.fork != display)
    }
    @Published var installingEngine = false
    @Published var benchmarking = false
    @Published var engineFailure: String?

    /// Plays a scene with the settings of the app (tools/macos/benchmark.py), which closes the game itself.
    func startBenchmark(scene: URL, name: String) {
        guard !running else { return }
        if let issue = settings.problem(root: root) { error = issue; return }
        if needsSetup { error = "Missing components. See Setup for what is left to do."; return }
        // Apple's Python comes with the command line tools; without them this path only offers to install them.
        let tools = Process()
        tools.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        tools.arguments = ["-p"]
        tools.standardOutput = FileHandle.nullDevice
        tools.standardError = FileHandle.nullDevice
        guard (try? tools.run()) != nil else { return }
        tools.waitUntilExit()
        guard tools.terminationStatus == 0 else {
            error = "Benchmarks need Apple’s command line tools, for the Python in them. Run xcode-select --install in Terminal, then try again."
            return
        }
        benchmarking = true
        benchmarkStopped = false
        run(settings.benchmarkProcess(root: root, scene: scene, name: name), setup: false)
        if !running { benchmarking = false }
    }

    /// The runner closes the game when it is asked to stop, as at the end of a scene.
    func stopBenchmark() {
        guard benchmarking else { return }
        benchmarkStopped = true
        task?.interrupt()
    }
    private(set) var benchmarkStopped = false

    /// Installs the ready-built engine (tools/macos/install-engine.sh). Its log is kept in bench-logs like setup's.
    func installEngine(dmg: URL?, replace: Bool) {
        guard !running else { return }
        engineFailure = nil
        installingEngine = true
        run(Settings.engineProcess(root: root, dmg: dmg, replace: replace), setup: true)
        if !running { installingEngine = false }
    }

    func choose(_ kind: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = kind == "folder" || kind == "mods" || kind == "dstorage"
        panel.canChooseFiles = !panel.canChooseDirectories
        if kind == "dstorage" {
            panel.canCreateDirectories = true
        }
        if kind == "loader" {
            panel.allowedContentTypes = [.applicationBundle, .zip]
            panel.treatsFilePackagesAsDirectories = false
        } else if panel.canChooseFiles {
            let ext = kind == "arm64dmg" ? "dmg" : kind
            panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        }
        if kind == "mods" {
            panel.prompt = "Use Mods Folder"
            panel.message = "Choose the folder containing your .dll and .asi mod plugins."
        } else if kind == "dstorage" {
            panel.prompt = "Use Cache Folder"
            panel.message = "Choose a folder (for example on your Mac's internal SSD) to keep the DirectStorage texture cache."
        }
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        switch kind {
        case "dmg": dmg = url
        case "arm64dmg": arm64Dmg = url
        case "loader": arm64Loader = url
        case "provisionprofile": arm64Profile = url
        case "folder": settings.folder = url.path
        case "mods":
            settings.modsDir = url.path
            settings.modsEnabled = true
        case "dstorage":
            settings.dstorageStoreDir = url.path
            let curMode = settings.chosen("WINMAC_DSTORAGE_STORE")
            if curMode == nil || curMode == "0" {
                settings.choose("WINMAC_DSTORAGE_STORE", "bcpack")
            }
        case "toml": settings.profile = url.path
        default:
            settings.exe = url.path
            settings.folder = url.deletingLastPathComponent().path
        }
    }

    func refresh(forceSync: Bool = false) {
        forceResetIfDead()
        if running, let startedAt = launchProgress.startedAt {
            let secs = max(0, Int(Date().timeIntervalSince(startedAt)))
            if launchProgress.elapsedSeconds != secs {
                launchProgress.elapsedSeconds = secs
            }
            // Gently advance initial boot bar only before real stage markers arrive
            if !launchProgress.isLive && !settingUp && launchProgress.fraction < 0.10 {
                launchProgress.fraction = min(0.10, launchProgress.fraction + 0.005)
            }
        }
        guard let logFile = log else { return }
        if !forceSync && isRefreshingLog { return }
        isRefreshingLog = true
        let prevOffset = lastLogReadOffset
        let isSetup = settingUp

        if forceSync {
            let result = Self.readLogSnapshot(file: logFile, fromOffset: prevOffset)
            isRefreshingLog = false
            applyLogSnapshot(result, isSetup: isSetup)
            return
        }

        Task.detached(priority: .utility) {
            let result = Session.readLogSnapshot(file: logFile, fromOffset: prevOffset)
            await MainActor.run {
                self.isRefreshingLog = false
                self.applyLogSnapshot(result, isSetup: isSetup)
            }
        }
    }

    private nonisolated static func readLogSnapshot(file: URL, fromOffset: UInt64) -> (tail: String?, delta: String, newOffset: UInt64) {
        guard let fh = try? FileHandle(forReadingFrom: file) else { return (nil, "", fromOffset) }
        defer { try? fh.close() }
        guard let end = try? fh.seekToEnd() else { return (nil, "", fromOffset) }
        if end == fromOffset { return (nil, "", end) }

        var delta = ""
        if end > fromOffset {
            let readStart = (end - fromOffset > 65536) ? (end - 65536) : fromOffset
            try? fh.seek(toOffset: readStart)
            if let chunk = try? fh.read(upToCount: Int(min(end - readStart, 65536))) {
                delta = String(decoding: chunk, as: UTF8.self)
            }
        }

        let tailStart: UInt64 = end > 12000 ? end - 12000 : 0
        try? fh.seek(toOffset: tailStart)
        let tailData = try? fh.read(upToCount: 12000)
        let tail = tailData.map { String(decoding: $0, as: UTF8.self) }
        return (tail, delta, end)
    }

    private func applyLogSnapshot(_ snap: (tail: String?, delta: String, newOffset: UInt64), isSetup: Bool) {
        if snap.newOffset != lastLogReadOffset {
            lastLogReadOffset = snap.newOffset
        }
        if !snap.delta.isEmpty {
            var nextProgress = launchProgress
            nextProgress.consume(newLines: snap.delta, setup: isSetup)
            if nextProgress != launchProgress {
                launchProgress = nextProgress
                if !isSetup && running {
                    status = nextProgress.isLive ? "Playing" : nextProgress.stage
                }
            }
        }
        if let tail = snap.tail, output != tail {
            output = tail
        }
    }

    func cleanUp() {
        if temporary, !running, let log { try? fm.removeItem(at: log) }
    }

    /// Actually stops the running game, pre-pipeline, setup, or Wine server cleanly,
    /// escalating to SIGKILL / wineserver -k9 if processes ignore SIGTERM.
    func stopGame() {
        guard running, !stopping else { return }
        stopping = true
        userStopped = true
        status = "Stopping…"
        launchProgress.stage = "Stopping processes…"
        launchProgress.detail = "Terminating launcher script, pre-pipeline, and Wine server"

        let proc = task
        let pid = proc?.processIdentifier
        let isSetup = settingUp
        let currentRoot = root
        let homeDir = NSHomeDirectory()

        Task.detached(priority: .userInitiated) {
            func runSilent(_ path: String, _ args: [String], env: [String: String]? = nil) {
                guard FileManager.default.isExecutableFile(atPath: path) else { return }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                if let env {
                    var merged = ProcessInfo.processInfo.environment
                    for (k, v) in env { merged[k] = v }
                    p.environment = merged
                }
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
            }

            func killWineServers(force: Bool) {
                let flag = force ? "-k9" : "-k"
                let prefixes = [
                    currentRoot.appendingPathComponent("target/wineprefix-play").path,
                    currentRoot.appendingPathComponent("target/wineprefix-arm64-play").path,
                    currentRoot.appendingPathComponent("target/wineprefix-arm64-play-crossarch").path,
                ]
                let servers = [
                    currentRoot.appendingPathComponent("target/wine-cx/bin/wineserver").path,
                    currentRoot.appendingPathComponent("target/wine-arm64/bin/wineserver").path,
                    "\(homeDir)/Library/Caches/winmac-macos-arm64/target/wine-arm64/bin/wineserver",
                ]
                for server in servers where FileManager.default.isExecutableFile(atPath: server) {
                    for prefix in prefixes where FileManager.default.fileExists(atPath: prefix) {
                        runSilent(server, [flag], env: ["WINEPREFIX": prefix])
                    }
                }
            }

            // 1. Politely stop child processes + launcher shell + Wine servers.
            if let pid, pid > 0 {
                runSilent("/usr/bin/pkill", ["-TERM", "-P", "\(pid)"])
            }
            proc?.terminate()
            if !isSetup {
                killWineServers(force: false)
                runSilent("/usr/bin/pkill", ["-TERM", "-f", "target/(release|engine/release)/winmac|winmac-msc-worker"])
            }

            // 2. Wait up to 2.0 s for graceful exit.
            for _ in 0..<10 {
                if proc?.isRunning != true { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }

            // 3. Escalate if still alive so Stop ALWAYS stops the game.
            if proc?.isRunning == true {
                if let pid, pid > 0 {
                    runSilent("/usr/bin/pkill", ["-KILL", "-P", "\(pid)"])
                    kill(pid, SIGKILL)
                }
                if !isSetup {
                    killWineServers(force: true)
                    runSilent("/usr/bin/pkill", ["-KILL", "-f", "winmac\\.exe|game_scarlett|winmac-msc-worker"])
                }
                for _ in 0..<10 {
                    if proc?.isRunning != true { break }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }

            await MainActor.run {
                self.stopping = false
                if self.running {
                    self.timer?.invalidate()
                    self.timer = nil
                    self.refresh(forceSync: true)
                    let wasPlay = !self.settingUp && !self.benchmarking && !self.installingEngine
                    let finishedLog = self.log
                    self.running = false
                    self.settingUp = false
                    self.benchmarking = false
                    self.installingEngine = false
                    self.task = nil
                    self.status = "Stopped"
                    self.launchProgress.stage = "Stopped"
                    self.launchProgress.detail = "Game and Wine stopped cleanly"
                    self.launchProgress.isLive = false
                    self.readF10()
                    self.refreshEnvironmentCacheAsync()
                    self.refreshModsAsync()
                    if wasPlay { self.recordSessionReportIfEnabled(from: finishedLog) }
                }
            }
        }
    }

    /// Clears the running flag when the process is no longer alive (e.g. after a Wine crash that skipped the
    /// termination handler). Safe to call at any time.
    func forceResetIfDead() {
        guard running else { return }
        if let task, task.isRunning { return }
        timer?.invalidate()
        timer = nil
        running = false
        let wasPlay = !settingUp && !benchmarking && !installingEngine
        let finishedLog = log
        settingUp = false
        benchmarking = false
        installingEngine = false
        self.task = nil
        status = "Stopped"
        readF10()
        refreshEnvironmentCacheAsync()
        refreshModsAsync()
        if wasPlay { recordSessionReportIfEnabled(from: finishedLog) }
    }

    /// For the Wine that plays. While the native one is chosen but not there, that is the engine's.
    var fsrInstalled: Bool { cachedFsrInstalled }
    var fsrReducedGrid: Bool { cachedFsrReducedGrid }

    func start(prepareRecent: Bool = false, prewarmMode: String? = nil) {
        guard !running else { return }
        if let issue = settings.problem(root: root) { error = issue; return }
        if needsSetup { error = "Missing components. See Setup for what is left to do."; return }
        if settings.modsEnabled, let shimsDir = ModPEPatcher.bundledShimsDirectory(winmacRoot: root) {
            let modsDir = settings.modsDir.isEmpty
                ? root.appendingPathComponent("mods", isDirectory: true)
                : URL(fileURLWithPath: settings.modsDir, isDirectory: true)
            ModPEPatcher.syncBundledShimsIfPresent(in: modsDir, shimsDir: shimsDir)
        }
        run(settings.process(root: root, prepareRecent: prepareRecent, prewarmMode: prewarmMode), setup: false)
    }

    func setup() {
        guard !running else { return }
        run(Settings.setupProcess(root: root, dmg: dmg), setup: true)
    }

    /// The optional FSR 4 upscaler, from the Setup page. Its log is kept in bench-logs like setup's.
    func installFSR() {
        guard !running else { return }
        run(Settings.fsrProcess(root: root), setup: true)
    }

    /// The optional Native ARM64 Wine runtime, from the Setup page. Its log is kept in bench-logs like setup's.
    func installARM64() {
        guard !running else { return }
        run(Settings.arm64SetupProcess(root: root, dmg: arm64Dmg ?? dmg, signedLoader: arm64Loader, profile: arm64Profile), setup: true)
    }

    private func run(_ p: Process, setup: Bool) {
        cleanUp()
        do {
            temporary = !setup && !settings.keepLog
            let dir = temporary ? fm.temporaryDirectory : logs
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("winmac-\(UUID().uuidString).log")
            try Data().write(to: file, options: .withoutOverwriting)
            log = file
            lastLogReadOffset = 0
            tickCount = 0
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            p.standardOutput = writer
            p.standardError = writer
            p.standardInput = FileHandle.nullDevice
            p.terminationHandler = { [weak self] proc in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.timer?.invalidate()
                    self.timer = nil
                    self.refresh(forceSync: true)
                    self.running = false
                    self.readF10()
                    self.task = nil
                    self.settingUp = false
                    self.refreshEnvironmentCacheAsync()
                    self.refreshModsAsync()
                    if self.benchmarking {
                        self.benchmarking = false
                        // The Benchmarks page shows the result, or why there is none.
                        self.status = proc.terminationStatus == 0 ? "Benchmark finished" : "Benchmark without a score"
                        return
                    }
                    if self.installingEngine {
                        self.installingEngine = false
                        // Said in the step itself, where the button to try again is.
                        self.engineFailure = proc.terminationStatus == 0 ? nil
                            : EngineProgress.failure(log: self.output) ?? "The engine could not be installed. The log says more."
                        self.status = proc.terminationStatus == 0 ? "Engine installed" : "Engine not installed"
                        return
                    }
                    let stoppedByUser = self.userStopped
                    self.userStopped = false
                    self.stopping = false
                    self.status = stoppedByUser ? "Stopped"
                        : proc.terminationStatus == 0 ? (setup ? "Setup complete" : "Session ended")
                        : "Exit code \(proc.terminationStatus)"
                    if !setup { self.recordSessionReportIfEnabled(from: file) }
                    if proc.terminationStatus != 0 && !stoppedByUser {
                        let tail = self.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? ((try? String(contentsOf: file, encoding: .utf8)) ?? "")
                            : self.output
                        let snippet = tail.split(whereSeparator: \.isNewline).suffix(8).joined(separator: "\n")
                        self.error = "WinMac stopped (exit code \(proc.terminationStatus)). Open Log for full details.\n\n" + String(snippet.suffix(600))
                    }
                }
            }
            userStopped = false
            stopping = false
            try p.run()
            task = p
            output = ""
            running = true
            settingUp = setup
            let taskLabel = p.arguments?.first.map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? p.executableURL?.lastPathComponent ?? "winmac"
            launchProgress.resetForStart(setup: setup, benchmarking: benchmarking, taskName: taskLabel, pid: p.processIdentifier)
            status = setup ? "Setting up" : launchProgress.stage
            // Poll every 1s during startup for smooth Progress Bar; throttle log reads to every 3s once live.
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.running else { return }
                    self.tickCount &+= 1
                    if self.launchProgress.isLive {
                        if let startedAt = self.launchProgress.startedAt {
                            let secs = max(0, Int(Date().timeIntervalSince(startedAt)))
                            if self.launchProgress.elapsedSeconds != secs {
                                self.launchProgress.elapsedSeconds = secs
                            }
                        }
                        if self.tickCount % 3 == 0 {
                            self.refresh()
                        }
                    } else {
                        self.refresh()
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
