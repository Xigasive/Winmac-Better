// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import GameController
import SwiftUI

struct PlayPage: View {
    @ObservedObject var s: Session
    let open: (Page) -> Void
    @AppStorage("shaderAdviceSeen") private var adviceSeen = false
    @AppStorage("hdrAdviceSeen") private var hdrSeen = false
    @State private var hdrAdvice = false
    @State private var hdrScreen = false
    @State private var advice = false
    @State private var preparePrompt = false
    @State private var kept: String?
    @State private var apps: [OpenApp] = []
    @State private var showApps = false
    @State private var controllers = 0

    private let ram = MacHardware.ramGB
    private var recommended: (goal: Goal, why: String) {
        Goal.recommended(chips: Catalogue.app.chips, family: MacHardware.familyNumber, ram: ram, fanless: MacHardware.fanless)
    }

    var body: some View {
        PageBody {
            hero.alert(HDRAdvice.title, isPresented: $hdrAdvice) {
                Button("Turn on HDR") { answerHDR(true, thenPlay: true) }
                Button("Play without HDR") { answerHDR(false, thenPlay: true) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(HDRAdvice.text + "\n\n" + HDRAdvice.later) }
            if s.running { launchProgressCard }
            statusStrip
            if Settings.frameGeneration { frameGenQuickCard }
            sessionCompareCard
            if wantsHDR { hdrCard }
            goals
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    checks.frame(maxWidth: .infinity, alignment: .topLeading)
                    tips.frame(maxWidth: .infinity, alignment: .topLeading)
                }
                VStack(alignment: .leading, spacing: 16) {
                    checks
                    tips
                }
            }
        }
        .task { await look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await look() } }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in count() }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in count() }
        .alert("Before the first start", isPresented: $advice) {
            Button("Cancel", role: .cancel) {}
            Button("Prepare & Play") { adviceSeen = true; s.start(prewarmMode: "full") }
        } message: { Text(shaderAdvice) }
        .alert("Prepare Pipelines Before Play", isPresented: $preparePrompt) {
            Button("Prepare & Play") { s.start(prewarmMode: "full") }
            Button("Skip & Play Now") { s.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("WinMac prepares Metal shader pipelines before every launch so the game runs smoother with fewer stutters and steadier FPS.\n\nAlready-cached pipelines are skipped automatically — only missing or updated ones are built before the game opens.")
        }
        .sheet(isPresented: $showApps) { OpenAppsSheet(apps: apps) { Task { await look() } } }
    }

    private func count() { controllers = GCController.controllers().count }

    private func look() async {
        count()
        hdrScreen = NSScreen.screens.contains { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
        let list = OpenApps.running()
        apps = await Task.detached { OpenApps.large(list) }.value
    }

    private var game: String {
        s.settings.exe.isEmpty ? "Choose your game"
            : URL(fileURLWithPath: s.settings.exe).deletingPathExtension().lastPathComponent
    }

    private func play() {
        if s.running { open(.log) }
        else if s.needsSetup { open(.setup) }
        else if s.settings.exe.isEmpty { s.choose("exe") }
        else if let issue = s.settings.problem(root: root) { s.error = issue }
        else if wantsHDR { hdrAdvice = true }
        else if !adviceSeen { advice = true }
        else if s.settings.chosen("WINMAC_PREWARM") == "0" { s.start() }
        else { preparePrompt = true }
    }

    /// HDR is offered until the player has answered, or has chosen about HDR in Settings or in the game.
    private var wantsHDR: Bool {
        !hdrSeen && !s.running && !s.needsSetup && !s.settings.exe.isEmpty
            && HDRAdvice.wanted(s.settings, f10: s.f10, chips: Catalogue.app.chips, family: MacHardware.familyNumber, screen: hdrScreen)
    }

    private func answerHDR(_ on: Bool, thenPlay: Bool = false) {
        hdrSeen = true
        if on { s.settings.choose("WINMAC_HDR", "1") }
        // The next question can only show once this one has closed.
        if thenPlay { DispatchQueue.main.async { play() } }
    }

    private var hdrCard: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "sun.max.fill").font(.title2).foregroundStyle(mint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(HDRAdvice.title).font(.headline)
                Text(HDRAdvice.text).wraps()
                Text(HDRAdvice.later).font(.callout).foregroundStyle(.secondary).wraps()
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 8) {
                Button("Turn on HDR") { answerHDR(true) }.buttonStyle(.borderedProminent).tint(mint)
                Button("No, thanks") { answerHDR(false) }.buttonStyle(.link)
            }.fixedSize()
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(mint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var sessionCompareCard: some View {
        let on = s.settings.trackSessionFps
        let latest = s.latestReport
        let prev = s.previousReport
        return Panel(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(on ? mint : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Session FPS Tracker").font(.headline)
                    Text(on ? "Compares average FPS, hitches and peak Metal RAM after each run against the previous session."
                         : "Paused. Turn on to automatically compare FPS after every run.")
                        .font(.caption).foregroundStyle(.secondary).wraps()
                }
                Spacer(minLength: 8)
                if on {
                    Button { s.scanPastLogs() } label: {
                        Label("Scan Logs", systemImage: "arrow.clockwise")
                    }.buttonStyle(QuickChip()).disabled(s.running)
                    let cmpLog = SessionHistory.logFile(in: logs)
                    if FileManager.default.fileExists(atPath: cmpLog.path) {
                        Button { NSWorkspace.shared.open(cmpLog) } label: {
                            Label("Report Log", systemImage: "doc.text")
                        }.buttonStyle(QuickChip())
                    }
                }
                Toggle("Track FPS", isOn: $s.settings.trackSessionFps)
                    .toggleStyle(.switch).labelsHidden()
                    .help("Turn automatic post-session FPS comparison on or off")
            }

            if on, let latest {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                    let fpsDelta = prev.map { latest.avgFps - $0.avgFps }
                    compareMetric(
                        title: "Average FPS",
                        value: String(format: "%.1f fps", latest.avgFps),
                        detail: String(format: "min %.1f · max %.1f · GPU %.1f ms", latest.minFps, latest.maxFps, latest.avgGpuMs),
                        deltaText: fpsDelta.map { String(format: "%+.1f fps %@", $0, $0 >= 0 ? "↑" : "↓") },
                        deltaGood: (fpsDelta ?? 0) >= 0
                    )

                    let hitchDelta = prev.map { latest.hitches - $0.hitches }
                    compareMetric(
                        title: "Hitches (>100 ms)",
                        value: "\(latest.hitches)",
                        detail: String(format: "worst frame %.0f ms · %d frames", latest.worstFrameMs, latest.frames),
                        deltaText: hitchDelta.map { String(format: "%+d %@", $0, $0 <= 0 ? "↓" : "↑") },
                        deltaGood: (hitchDelta ?? 0) <= 0
                    )

                    let ramDelta = prev.map { latest.peakMetalGiB - $0.peakMetalGiB }
                    compareMetric(
                        title: "Peak Metal RAM",
                        value: String(format: "%.2f GiB", latest.peakMetalGiB),
                        detail: latest.fileCacheSavedMiB > 0
                            ? "macOS file cache freed: -\(latest.fileCacheSavedMiB) MiB"
                            : "Target working set: 11.84 GiB",
                        deltaText: ramDelta.map { String(format: "%+.2f GiB %@", $0, $0 <= 0 ? "↓" : "↑") },
                        deltaGood: (ramDelta ?? 0) <= 0
                    )

                    let evictDelta = prev.map { latest.evictionPasses - $0.evictionPasses }
                    compareMetric(
                        title: "Governor Evictions",
                        value: "\(latest.evictionPasses) passes",
                        detail: latest.evictionPasses == 0 ? "Zero memory thrashing" : "Lower is smoother (0 ideal)",
                        deltaText: evictDelta.map { String(format: "%+d %@", $0, $0 <= 0 ? "↓" : "↑") },
                        deltaGood: (evictDelta ?? 0) <= 0
                    )
                }
                HStack(spacing: 8) {
                    Text("Latest: \(latest.logName)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if let prev {
                        Text("· vs \(prev.logName)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
            } else if on {
                Text("No completed gameplay sessions recorded yet. Play a session or click Scan Logs to compare past runs.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func compareMetric(title: String, value: String, detail: String, deltaText: String?, deltaGood: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let deltaText {
                    Tag(deltaText, color: deltaGood ? steamGreenTop : warning)
                }
            }
            Text(value).font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.white)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.22), in: shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var launchProgressCard: some View {
        let lp = s.launchProgress
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((s.stopping ? warning : lp.isLive ? steamGreenTop : steamBlue).opacity(0.18))
                        .frame(width: 36, height: 36)
                    Image(systemName: s.stopping ? "stop.circle.fill" : lp.isLive ? "checkmark.circle.fill" : "bolt.horizontal.circle.fill")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(s.stopping ? warning : lp.isLive ? steamGreenTop : mint)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(lp.stage).font(.headline).foregroundStyle(.white)
                        Tag(s.stopping ? "STOPPING" : lp.isLive ? "LIVE" : lp.percentText,
                            color: s.stopping ? warning : lp.isLive ? steamGreenTop : mint)
                        if let pid = lp.pid {
                            Tag("PID \(pid)", color: .secondary)
                        }
                        if let thermal = lp.thermalLevel {
                            Tag("Thermal: \(thermal)", color: thermal.contains("Hot") || thermal.contains("Critical") ? warning : steamGreenTop)
                        }
                    }
                    Text(lp.detail.isEmpty ? "Running \(lp.activeTaskName)…" : lp.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Text(lp.elapsedText)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(mint)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.black.opacity(0.28), in: Capsule())
                Button { open(.log) } label: {
                    Label("Full Log", systemImage: "terminal.fill")
                }.buttonStyle(QuickChip())
                Button { s.stopGame() } label: {
                    Label(s.stopping ? "Stopping…" : "Stop", systemImage: "stop.fill")
                }
                .buttonStyle(QuickChip(active: false))
                .foregroundStyle(.red)
                .disabled(s.stopping)
                .help("Force-stop the running game, pre-pipeline, and Wine processes")
            }

            // Smooth animated progress bar
            GeometryReader { geo in
                let clamped = min(max(lp.fraction, 0.04), 1.0)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(LinearGradient(
                            colors: s.stopping ? [warning, .red] : lp.isLive ? [steamGreenTop, mint] : [steamBlue, mint],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        .frame(width: max(12, geo.size.width * clamped))
                        .animation(.easeInOut(duration: 0.35), value: clamped)
                }
            }
            .frame(height: 8)

            // 7-stage real-time visual sub-step pipeline (tracks actual backend + deferred window sequence)
            FlowLayout(spacing: 8, lineSpacing: 6) {
                ForEach(lp.steps) { item in
                    launchStepPill(
                        item.step.shortTitle,
                        meta: item.meta,
                        done: item.state == .done,
                        active: item.state == .active
                    )
                }
            }

            if !lp.isLive && !lp.windowRevealed && !s.stopping {
                HStack(spacing: 7) {
                    Image(systemName: lp.backendReady ? "macwindow.badge.plus" : "cpu")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(mint)
                    Text(lp.backendReady
                         ? "Backend ready — game window will open automatically as soon as the first frame renders."
                         : "Preparing Metal 4 backend & pipeline cache first — game window opens automatically when ready.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            // Live mini process log so the user sees what the app is doing in real time
            if !lp.recentLines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("LIVE PROCESS ACTIVITY (\(lp.activeTaskName))")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(mint.opacity(0.85))
                        Spacer()
                        if let fps = lp.liveFps {
                            Text(
                                String(format: "%.1f FPS", fps)
                                + (lp.liveGpuMs.map { String(format: " · GPU %.1f ms", $0) } ?? "")
                                + (lp.liveRamGiB.map { String(format: " · %.1f GiB", $0) } ?? "")
                            )
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(steamGreenTop)
                        }
                    }
                    ForEach(Array(lp.recentLines.suffix(4).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            }
        }
        .padding(16)
        .background(steamSurface.opacity(0.90), in: shape)
        .overlay(shape.strokeBorder((s.stopping ? warning : lp.isLive ? steamGreenTop : mint).opacity(0.35), lineWidth: 1))
    }

    private func launchStepPill(_ label: String, meta: String = "", done: Bool, active: Bool = false) -> some View {
        HStack(spacing: 5) {
            if active {
                ProgressView().controlSize(.mini).scaleEffect(0.75)
            } else {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.caption2)
                    .foregroundStyle(done ? steamGreenTop : .secondary.opacity(0.6))
            }
            Text(label)
                .font(.caption2.weight(done || active ? .semibold : .regular))
                .foregroundStyle(active ? mint : done ? .white : .secondary)
            if !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(active ? .white : done ? steamGreenTop.opacity(0.9) : .secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.black.opacity(0.26), in: Capsule())
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background((active ? mint.opacity(0.16) : done ? steamGreenTop.opacity(0.12) : Color.white.opacity(0.04)), in: Capsule())
        .overlay(Capsule().strokeBorder(active ? mint.opacity(0.40) : Color.clear, lineWidth: 0.8))
    }

    private var statusStrip: some View {
        let runtimeName = s.settings.arm64Translator != nil ? "ARM64EC" : "Rosetta"
        let outSize = (s.settings.chosen("WINMAC_OUTPUT") ?? "1920x1080").replacingOccurrences(of: "x", with: "×")
        let cacheActive = !s.settings.dstorageStoreDir.isEmpty
        let cacheMode = s.settings.chosen("WINMAC_DSTORAGE_STORE") ?? "off"
        let cacheDetail = cacheActive ? "Custom SSD · \(cacheMode)" : "Default · \(cacheMode)"
        let modSnap = s.modSnapshot
        let modsDetail = s.settings.modsEnabled
            ? (modSnap.exists ? "\(modSnap.activeCount) active" + (s.modPacks.isEmpty ? "" : " · \(s.modPacks.count) folders") : "Folder missing")
            : "Off"

        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
            statusTile(icon: "cpu.fill", title: "Runtime & Output",
                       value: "\(runtimeName) · \(outSize)",
                       accent: mint) { open(.settings) }
            statusTile(icon: "internaldrive.fill", title: "Texture Cache",
                       value: cacheDetail,
                       accent: cacheActive ? steamGreenTop : .secondary) { open(.settings) }
            statusTile(icon: "puzzlepiece.extension.fill", title: "Mods Loader",
                       value: modsDetail,
                       accent: s.settings.modsEnabled ? mint : .secondary) { open(.mods) }
        }
    }

    private var frameGenQuickCard: some View {
        let blocked = s.settings.blocked("WINMAC_METALFX_FG")
        let fgOff = s.settings.chosen("WINMAC_METALFX_FG") == "0"
        let fg3 = !fgOff && s.settings.chosen("WINMAC_METALFX_FG_FACTOR") == "3"
        let currentMode = fgOff ? "off" : (fg3 ? "3" : "2")

        let fgInfo = HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill((fgOff ? Color.secondary : (fg3 ? warning : mint)).opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: fg3 ? "sparkles.rectangle.stack.fill" : "film.stack.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(fgOff ? .secondary : (fg3 ? warning : mint))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Frame Generation").font(.headline)
                    Tag(fgOff ? "Off" : (fg3 ? "3x Experimental" : "2x"), color: fgOff ? .secondary : (fg3 ? warning : mint))
                }
                if let blocked {
                    Text(blocked).font(.caption).foregroundStyle(warning).wraps()
                } else if fg3 {
                    Text("Makes 2 frames between every 2 real ones (e.g. 30 → 90 fps). Measured on M5 Pro only (untested on M1–M4); best on 120 Hz+ displays; adds ~10 ms latency. Automatically enables FG project + settle.")
                        .font(.caption).foregroundStyle(.secondary).wraps()
                } else if fgOff {
                    Text("Off — lowest input latency, shows only rendered frames.")
                        .font(.caption).foregroundStyle(.secondary).wraps()
                } else {
                    Text("2x — adds 1 generated frame between every 2 real ones (default). Switch to 3x to test triple-frame interpolation on Metal 4.")
                        .font(.caption).foregroundStyle(.secondary).wraps()
                }
            }
        }
        let fgButtons = HStack(spacing: 6) {
            Button("Off") {
                s.settings.choose("WINMAC_METALFX_FG", "0")
                s.settings.choose("WINMAC_METALFX_FG_FACTOR", nil)
            }.buttonStyle(QuickChip(active: currentMode == "off"))
            Button("2x") {
                s.settings.choose("WINMAC_METALFX_FG", "1")
                s.settings.choose("WINMAC_METALFX_FG_FACTOR", nil)
            }.buttonStyle(QuickChip(active: currentMode == "2"))
            Button("3x") {
                s.settings.choose("WINMAC_METALFX_FG", "1")
                s.settings.choose("WINMAC_METALFX_FG_FACTOR", "3")
            }.buttonStyle(QuickChip(active: currentMode == "3"))
        }
        .disabled(s.running || blocked != nil)

        return Panel(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    fgInfo
                    Spacer(minLength: 8)
                    fgButtons
                }
                VStack(alignment: .leading, spacing: 10) {
                    fgInfo
                    fgButtons
                }
            }
        }
    }

    private func statusTile(icon: String, title: String, value: String, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(accent.opacity(0.16))
                        .frame(width: 38, height: 38)
                    Image(systemName: icon).font(.callout.weight(.semibold)).foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Text(value).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .card()
        }
        .buttonStyle(.plain)
    }

    private var hero: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let isPlayAction = !s.running && !s.needsSetup && !s.settings.exe.isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                Tag((Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String) ?? "Winmac-Better.V.0.2", color: mint)
                if s.settings.arm64Translator != nil {
                    Tag("ARM64EC Native", color: steamGreenTop)
                }
                if s.settings.chosen("WINMAC_DIRECT_TEXTURES") == "1" {
                    Tag("Zero-Copy RAM", color: mint)
                }
                if !s.settings.dstorageStoreDir.isEmpty {
                    Tag("Fast SSD Cache", color: steamGreenTop)
                }
                if s.settings.chosen("WINMAC_PREWARM") != "0" {
                    Tag("Pre-Pipeline On", color: mint)
                }
                if s.settings.modsEnabled {
                    let count = s.modSnapshot.activeCount
                    Tag(count > 0 ? "Mods: \(count)" : "Mods On", color: .white)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 6) {
                Text(game).font(.system(size: 34, weight: .heavy, design: .rounded)).lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
                Text(s.running ? s.status : s.needsSetup ? "Finish the setup first. It is a one-time job."
                     : s.settings.exe.isEmpty ? "WinMac plays a copy of the game that you own."
                     : "Ready to play with \(Goal.current(s.settings).map { "“\($0.name)”" } ?? "your custom tune").")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.84))
                    .wraps()
            }
            // Steam-style frosted action bar at the foot of the library hero.
            FlowLayout(spacing: 10, lineSpacing: 10) {
                if isPlayAction {
                    Button(action: play) {
                        Label("PLAY", systemImage: "play.fill")
                    }.buttonStyle(SteamPlayButton()).keyboardShortcut(.return, modifiers: .command)
                } else {
                    Button(action: play) {
                        Label(s.running ? "View log" : s.needsSetup ? "Set up WinMac" : "Choose .exe",
                              systemImage: s.running ? "text.alignleft" : s.needsSetup ? "arrow.down.circle" : "folder.fill")
                    }.buttonStyle(Primary()).keyboardShortcut(.return, modifiers: .command)
                }
                if s.running {
                    Button { s.stopGame() } label: {
                        Label(s.stopping ? "Stopping…" : "Stop Game", systemImage: "stop.fill")
                    }
                    .buttonStyle(SteamGlassButton())
                    .foregroundStyle(.red)
                    .disabled(s.stopping)
                    .help("Stop the running game, pre-pipeline, and Wine server cleanly")
                } else if !s.settings.exe.isEmpty {
                    Button("Change game…") { s.choose("exe") }.buttonStyle(SteamGlassButton())
                }
                Button { open(.settings) } label: {
                    Label("Tune Settings", systemImage: "slider.horizontal.3")
                }.buttonStyle(SteamGlassButton())
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        }
        .environment(\.colorScheme, .dark)
        .padding(24).frame(maxWidth: .infinity, minHeight: 248, alignment: .leading)
        .background(Skyline())
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.38), radius: 18, x: 0, y: 10)
    }

    private var goals: some View {
        let current = Goal.current(s.settings)
        let pick = recommended
        let own = ConfigFacts.own(s.settings, in: .app)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Heading("Performance Goals")
                Spacer()
                Button("Fine-tune in Settings →") { open(.settings) }.buttonStyle(.link)
            }
            if current == nil { ownCard(own) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                ForEach(Goal.all) { goal in
                    let on = goal == current
                    let small = ram < goal.minGB
                    Button { choose(goal, current: current) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(goal.name).font(.headline).foregroundStyle(.white)
                                Spacer(minLength: 4)
                                if on {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(mint)
                                } else if goal == pick.goal {
                                    Tag("Recommended", color: mint)
                                } else if small {
                                    Tag("Needs \(goal.minGB) GB", color: warning)
                                }
                            }
                            Text(goal.detail).font(.callout).foregroundStyle(.secondary).wraps()
                            Spacer(minLength: 0)
                            if on && goal == pick.goal {
                                Tag("Active · Recommended", color: steamGreenTop)
                            } else if on {
                                Tag("Active", color: mint)
                            }
                        }
                        .padding(16).frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
                        .contentShape(Rectangle()).card(selected: on)
                    }
                    .buttonStyle(.plain).disabled(s.running || small).opacity(small ? 0.58 : 1)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            // A goal decides nine settings. What the player changed besides them stays, and is said here.
            if let current, !own.others.isEmpty {
                HStack(spacing: 8) {
                    Tag(own.others.count == 1 ? "1 setting of your own" : "\(own.others.count) settings of your own", color: mint)
                    Text("on top of \(current.name): \(Self.names(own.others))").font(.callout).lineLimit(1).truncationMode(.tail)
                }.help(own.others.map(\.name).joined(separator: ", "))
            }
            F10Note(s: s, wins: s.f10Wins().filter { !ConfigMapping.personal.contains($0.id) })
            Text(kept ?? pick.why).font(.callout).foregroundStyle(.secondary).wraps()
        }
    }

    private static func names(_ list: [SettingChange]) -> String {
        list.prefix(3).map(\.name).joined(separator: ", ") + (list.count > 3 ? " and \(list.count - 3) more" : "")
    }

    /// Shown, as chosen, while the settings are none of the goals: else nothing here would say what the game runs with.
    private func ownCard(_ own: (goal: [SettingChange], others: [SettingChange])) -> some View {
        let all = own.goal + own.others
        return Button { open(.settings) } label: {
            HStack(spacing: 14) {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(mint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Your own settings").font(.headline)
                        Tag("In use", color: mint)
                    }
                    Text(ConfigTitle.of(ConfigMapping.switches(from: s.settings))).font(.callout)
                    if !all.isEmpty {
                        Text((all.count == 1 ? "1 setting is" : "\(all.count) settings are") + " not at the default: " + Self.names(all))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Text("Change").foregroundStyle(mint)
                Image(systemName: "chevron.right").foregroundStyle(mint).accessibilityHidden(true)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).card(selected: true)
        }
        .buttonStyle(.plain).help(all.map { "\($0.name): \($0.to)" }.joined(separator: "\n")).accessibilityAddTraits(.isSelected)
    }

    /// Choosing a goal replaces nine settings. A mix of the player's own is kept under Configs first.
    private func choose(_ goal: Goal, current: Goal?) {
        guard goal != current else { return }
        let own = current == nil && Goal.managed.contains { s.settings.values[$0] != nil }
        if own { SavedConfigs().add(SavedConfig(name: "Before \(goal.name)", from: s.settings, backup: true)) }
        s.settings = goal.apply(to: s.settings, ram: ram)
        kept = own ? "Your own settings are kept in Configs → My configs as “Before \(goal.name)”." : nil
    }

    private func check(_ text: String, good: Bool = true, symbol: String? = nil) -> some View {
        Label {
            Text(text).wraps()
        } icon: {
            Image(systemName: symbol ?? (good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")).foregroundStyle(good ? mint : warning)
        }
    }

    private var checks: some View {
        Panel(spacing: 10) {
            Text("Before you play").font(.headline)
            if s.needsSetup {
                check("The engine is not installed yet", good: false)
            } else {
                check("The engine is ready")
                check(s.fsrInstalled ? "FSR 4 upscaler is installed" : "MetalFX upscales. FSR 4 is an optional part",
                      symbol: s.fsrInstalled ? nil : "info.circle")
            }
            check(controllers == 0 ? "No controller connected. Keyboard and mouse work" : controllers == 1 ? "Controller connected" : "\(controllers) controllers connected",
                  symbol: controllers == 0 ? "keyboard" : nil)
            if s.settings.modsEnabled {
                let snap = ModFolderSnapshot.scan(s.settings.modsDir)
                HStack(spacing: 8) {
                    check(snap.exists
                          ? "Mods enabled (\(snap.activeCount) plugin\(snap.activeCount == 1 ? "" : "s") active)"
                          : "Mods enabled, but the selected folder is missing",
                          good: snap.exists, symbol: snap.exists ? "puzzlepiece.extension.fill" : nil)
                    Spacer(minLength: 4)
                    Button("Manage") { open(.mods) }.buttonStyle(.link)
                }
            }
            // While the game runs it is itself the largest of them.
            if !s.running, let largest = apps.first {
                check(apps.count == 1 ? "\(largest.name) uses \(largest.size) of memory"
                      : "\(apps.count) open apps use \(OpenApp(id: 0, name: "", bytes: apps.map(\.bytes).reduce(0, +)).size) of memory", good: false)
                Button("Review open apps…") { showApps = true }
            }
        }
    }

    private var tips: some View {
        Panel(spacing: 10) {
            Text("In the game").font(.headline)
            if s.settings.values["WINMAC_SETTINGS_MENU"] != "0" { tip("F10", "Quick settings. On a MacBook, fn + F10") }
            tip("F6", "Frees the mouse. Click the window to catch it again")
            tip("View + Menu", "Quick settings on a controller")
            Text("Quit from the game’s own menu, or close its window.").font(.callout).foregroundStyle(.secondary).wraps()
        }
    }

    private func tip(_ key: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Tag(key, color: .primary)
            Text(text).font(.callout).wraps()
        }
    }
}

private struct OpenAppsSheet: View {
    let apps: [OpenApp]
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make room for the game").font(.title2.bold())
            Text(MacHardware.ramGB <= 16
                 ? "The game needs most of this Mac’s \(MacHardware.ramGB) GB. Quit what you do not need. Each app can still ask you to save."
                 : "These apps use more than 1 GB each. Quit what you do not need. Each app can still ask you to save.")
                .foregroundStyle(.secondary).wraps()
            if apps.isEmpty { Text("No large apps are open now.") }
            ForEach(apps) { app in
                HStack {
                    Text(app.name)
                    Spacer()
                    Text(app.size).monospacedDigit().foregroundStyle(.secondary)
                    Button("Quit") {
                        OpenApps.quit(app)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: refresh)
                    }.accessibilityLabel("Quit \(app.name)")
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(minWidth: 340, idealWidth: 440, maxWidth: 500)
    }
}
