// WinMac by sahib453 and the WinMac contributors, https://github.com/sahib453/WinMac. GPL-3.0-or-later, credit required: see NOTICE.
import SwiftUI

private let appDisplayName = (Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String) ?? "Winmac-Better.V.0.2"

@main
struct WinMacApp: App {
    @StateObject private var session = Session()
    @StateObject private var updater = Updater()
    var body: some Scene {
        Window(appDisplayName, id: "main") {
            Launcher(s: session, updater: updater)
                .onAppear { if !session.profile.isolated { updater.check() } }
                .frame(minWidth: 640, minHeight: 540)
                .tint(mint)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    session.forceResetIfDead()
                    session.readF10()
                    session.refreshEnvironmentCacheAsync()
                    session.refreshModsAsync()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in session.cleanUp() }
        }
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Button(updater.checking ? "Checking for Updates…" : "Check for Updates…") {
                    updater.check(manual: true)
                    NSApp.windows.first { $0.title == appDisplayName }?.makeKeyAndOrderFront(nil)
                }.disabled(updater.checking || updater.installing)
            }
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case play = "Play", settings = "Settings", controls = "Controls", mods = "Mods", configs = "Configs", benchmarks = "Benchmarks"
    case setup = "Setup", switches = "All switches", log = "Log", help = "Help"
    var id: String { rawValue }
    static let library: [Page] = [.play, .mods, .benchmarks]
    // All customization categories (Picture, World, Effects, Speed, Controls, Switches) live in Settings!
    static let configure: [Page] = [.settings, .configs]
    static let system: [Page] = [.setup, .log, .help]
    var icon: String {
        switch self {
        case .play: "play.circle.fill"
        case .settings: "slider.horizontal.3"
        case .controls: "gamecontroller.fill"
        case .mods: "puzzlepiece.extension.fill"
        case .configs: "square.grid.2x2.fill"
        case .benchmarks: "gauge.with.dots.needle.50percent"
        case .setup: "arrow.down.circle.fill"
        case .switches: "switch.2"
        case .log: "terminal.fill"
        case .help: "questionmark.circle.fill"
        }
    }
    var subtitle: String {
        switch self {
        case .play: "Launch, monitor readiness and pick a performance goal."
        case .settings: "All customization in one place — presets, display, lighting, speed, controls & switches, each explained before you change it."
        case .controls: "Keyboard, mouse and DualSense controller bindings."
        case .mods: "Manage .dll and .asi plugins from a single folder."
        case .configs: "Save, compare and apply shared player setups."
        case .benchmarks: "Measure frame rate, hitching and memory over time."
        case .setup: "Install or update the engine, game files and optional components."
        case .switches: "Advanced low-level launch switches for fine tuning."
        case .log: "Live session output and crash diagnostics."
        case .help: "Guides, shortcuts and troubleshooting."
        }
    }
}

struct Launcher: View {
    @ObservedObject var s: Session
    @ObservedObject var updater: Updater
    @State private var page: Page? = .play
    @State private var option: String?
    @State private var reset = false
    @State private var copied = false
    @State private var firstVisit = true
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var autoCollapsedSidebar = false

    var body: some View {
        GeometryReader { winGeo in
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 214, max: 260)
            } detail: {
                detail
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            update
                            liveProcessBanner
                        }
                    }
                    .navigationTitle((page ?? .play).rawValue)
                    .navigationSubtitle((page ?? .play).subtitle)
                    .toolbar {
                        ToolbarItem {
                            Button {
                                updater.check(manual: true)
                            } label: {
                                Label(updater.checking ? "Checking…" : "Check Updates", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(updater.checking || updater.installing || s.running)
                            .help("Check GitHub for a newer Winmac-Better release")
                        }
                        if [.play, .settings, .controls, .switches].contains(page) {
                            ToolbarItem {
                                Button("Reset all") { reset = true }.help("Put every launch option back to its default")
                            }
                        }
                    }
            }
            .onChange(of: winGeo.size.width) { _, newWidth in
                if newWidth < 840 && !autoCollapsedSidebar {
                    autoCollapsedSidebar = true
                    columnVisibility = .detailOnly
                } else if newWidth >= 980 && autoCollapsedSidebar {
                    autoCollapsedSidebar = false
                    columnVisibility = .all
                }
            }
        }
        .onAppear {
            if firstVisit && s.needsSetup { page = .setup }
            firstVisit = false
        }
        .disabled(updater.installing)
        .alert("WinMac Updates", isPresented: Binding(get: { updater.notice != nil }, set: { if !$0 { updater.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(updater.notice ?? "") }
        .alert("WinMac", isPresented: Binding(get: { s.error != nil }, set: { if !$0 { s.error = nil } })) {
            Button("View log") { page = .log }
            Button("OK", role: .cancel) {}
        } message: { Text(s.error ?? "") }
        .alert("Reset all launch options?", isPresented: $reset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { s.settings = s.profile.reset(s.settings) }
        } message: { Text("Settings, Controls and All switches go back to their defaults. Your game, its folder and your F10 choices stay.") }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $page) {
            Section("Library") { ForEach(Page.library, id: \.self) { item($0) } }
            Section("Configure") { ForEach(Page.configure, id: \.self) { item($0) } }
            Section("System") {
                ForEach(Page.system, id: \.self) { item($0) }
                link("Community", "person.2.fill", "https://fluxer.gg/z1ZmC3sG")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(steamSidebar)
        .safeAreaInset(edge: .top, spacing: 0) { brandHeader }
        .safeAreaInset(edge: .bottom, spacing: 0) { mac }
    }

    private var brandHeader: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [steamBlue, Color(red: 0.08, green: 0.38, blue: 0.72)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 34, height: 34)
                    .shadow(color: steamBlue.opacity(0.35), radius: 7, x: 0, y: 2)
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(appDisplayName).font(.headline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                }
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                    Text("Based on WinMac v\(version) · ARM64 Metal").font(.caption2.weight(.medium)).foregroundStyle(mint.opacity(0.85))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.horizontal, 12)
        }
    }

    private func item(_ page: Page) -> some View {
        Label(page.rawValue, systemImage: page.icon)
            .badge(page == .setup && s.needsSetup ? Text("!")
                   : page == .mods && s.settings.modsEnabled ? Text("On")
                   : page == .log && s.running ? Text(s.settingUp ? "Setup" : s.benchmarking ? "Bench" : "Live") : nil)
            .tag(page as Page?)
    }

    private func link(_ name: String, _ icon: String, _ address: String) -> some View {
        Link(destination: URL(string: address)!) { Label(name, systemImage: icon) }.buttonStyle(.plain)
    }

    private var mac: some View {
        let dotColor: Color = s.running ? (s.launchProgress.isLive ? steamGreenTop : steamBlue) : s.needsSetup ? warning : steamGreenTop
        let statusLabel = s.running ? (s.launchProgress.isLive ? "Live · \(s.launchProgress.elapsedText)" : "\(s.launchProgress.percentText) Launching") : s.needsSetup ? "Setup Needed" : "Ready"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                    .shadow(color: dotColor.opacity(0.75), radius: 4)
                Text(statusLabel).font(.caption.weight(.bold)).foregroundStyle(dotColor).lineLimit(1)
                Spacer()
                Text("\(MacHardware.ramGB) GB").font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(mint)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(mint.opacity(0.14), in: Capsule())
            }
            if s.running {
                ProgressView(value: min(max(s.launchProgress.fraction, 0.04), 1.0))
                    .progressViewStyle(.linear)
                    .tint(s.launchProgress.isLive ? steamGreenTop : mint)
                    .padding(.vertical, 1)
            }
            Text(MacHardware.chipName.isEmpty ? "Apple Silicon Mac" : MacHardware.chipName)
                .font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            Text(MacHardware.kind.isEmpty ? "macOS \(MacHardware.macOS)" : "\(MacHardware.kind) · macOS \(MacHardware.macOS)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(steamSurface.opacity(0.84), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
        .padding(10)
    }

    // MARK: Pages

    @ViewBuilder private var detail: some View {
        switch page ?? .play {
        case .play: PlayPage(s: s) { page = $0 }
        case .settings: SettingsPage(s: s, open: { page = $0 }, selection: $option)
        case .controls:
            PageBody {
                if s.profile.isolated { Label("Separate profile", systemImage: "person.crop.circle").foregroundStyle(mint) }
                F10Note(s: s, wins: s.f10Wins().filter { ConfigMapping.personal.contains($0.id) })
                Controls(settings: s.settings)
                Panel(spacing: 0) {
                    let shown = inputOptions.filter { opt in s.settings.active.contains { $0.id == opt.id } }
                    ForEach(shown) { opt in
                        if opt.id != shown.first?.id { Divider() }
                        OptionRow(s: s, option: opt).padding(.horizontal, -16)
                        if opt.id == "WINMAC_KEYMAP" {
                            Divider()
                            DualSenseControls(settings: $s.settings, seed: s.profile.seed).padding(.vertical, 10)
                        }
                    }
                }
            }
        case .mods: ModsPage(s: s)
        case .configs: ConfigsPage(s: s)
        case .benchmarks: BenchmarksPage(s: s) { page = $0 }
        case .setup: PageBody { system }
        case .switches:
            SwitchesPage(s: s) { key in
                if SettingsTab.holding(key) != nil { option = key; page = .settings } else { page = .controls }
            }
        case .log: PageBody { session }
        case .help: PageBody { help }
        }
    }

    @ViewBuilder private var liveProcessBanner: some View {
        if s.running && page != .play {
            let lp = s.launchProgress
            HStack(spacing: 12) {
                if s.stopping {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().fill(lp.isLive ? steamGreenTop : mint).frame(width: 8, height: 8)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(lp.stage).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                        Tag(s.stopping ? "STOPPING" : lp.isLive ? "LIVE" : lp.percentText,
                            color: s.stopping ? warning : lp.isLive ? steamGreenTop : mint)
                        if let pid = lp.pid {
                            Text("PID \(pid) · \(lp.elapsedText)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        if let activeStep = lp.steps.first(where: { $0.state == .active }) {
                            Tag(activeStep.meta.isEmpty ? activeStep.step.shortTitle : "\(activeStep.step.shortTitle) · \(activeStep.meta)", color: mint)
                        }
                    }
                    if let last = lp.recentLines.last ?? (lp.detail.isEmpty ? nil : lp.detail) {
                        Text(last)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                if page != .log {
                    Button { page = .log } label: {
                        Label("Log", systemImage: "terminal.fill")
                    }.buttonStyle(QuickChip())
                }
                Button { s.stopGame() } label: {
                    Label(s.stopping ? "Stopping…" : "Stop", systemImage: "stop.fill")
                }
                .buttonStyle(QuickChip())
                .foregroundStyle(.red)
                .disabled(s.stopping)
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(Color.black.opacity(0.45))
            .overlay(alignment: .bottom) {
                Rectangle().fill((lp.isLive ? steamGreenTop : mint).opacity(0.28)).frame(height: 1)
            }
        }
    }

    @ViewBuilder private var update: some View {
        if let release = updater.available {
            HStack {
                if updater.installing {
                    ProgressView().controlSize(.small)
                    Text(release.mirror == nil ? "Installing \(release.tag_name)… Keep WinMac open."
                         : "Building \(release.tag_name) from the mirror (a few minutes)… Keep WinMac open.")
                    Spacer()
                } else {
                    Text("WinMac \(release.tag_name) is available.").bold()
                    if release.mirror != nil {
                        Text("From the mirror, as GitHub didn’t answer.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if release.mirror == nil {
                        Link("Release notes", destination: URL(string: "https://github.com/Xigasive/Winmac-Better/releases/latest")!)
                    }
                    Button("Later") { updater.available = nil }
                    Button("Update & Restart") { updater.install() }
                        .disabled(s.profile.isolated || s.running || updater.checking)
                        .help("Finish setup or stop the game before updating.")
                }
            }.padding(.horizontal, 20).padding(.vertical, 10).background(mint.opacity(0.15)).background(.bar)
        }
    }

    func path(_ label: String, _ value: String, _ kind: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).bold()
                Text(value.isEmpty ? "None selected" : value).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(value)
            }
            Spacer()
            if kind == "toml" && !value.isEmpty { Button("Clear") { s.settings.profile = "" } }
            Button("Choose…") { s.choose(kind) }
        }
    }

    var system: some View {
        Group {
            SetupSteps(s: s) { page = $0 }
            // First the one engine that every player needs.
            if !s.needsSetup || s.settings.wineArm64 {
                Heading("Optional parts")
                SetupGuide(s: s, part: .extras) { page = .log }
            }
            Heading("Files")
            Panel {
                path("Game executable", s.settings.exe, "exe")
                path("Game folder", s.settings.folder, "folder")
                path("Optional title profile", s.settings.profile, "toml")
                Text("Choosing an executable sets the game folder to its parent. For nested executables, choose the game’s root folder separately.").foregroundStyle(.secondary)
            }
            Heading("Saves")
            Panel {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Saves folder").bold()
                        Text(s.savesFolder.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(s.savesFolder.path)
                    }
                    Spacer()
                    Button("Show in Finder") {
                        try? fm.createDirectory(at: s.savesFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(s.savesFolder)
                    }
                    if !s.savesDefault { Button("Use default") { s.resetSavesFolder() }.disabled(s.running) }
                    Button("Change…") { s.chooseSavesFolder() }.disabled(s.running)
                }
                Text(s.savesShared
                     ? "Saves, in-game settings and controls, shared by Rosetta 2 and Native ARM64 Wine. Changing the folder copies everything into the new one and leaves the old one as it is; when two copies differ, the newest saves are used and the other copy goes to Backups in the folder."
                     : "WINMAC_DATA_DIR, WINMAC_SAVES_FOLDER=0 or data_dir in winmac.toml keeps saves elsewhere, so this folder is not used.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var session: some View {
        Group {
            Panel(spacing: 12) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(s.status).font(.title3.bold())
                            if s.running {
                                Tag(s.stopping ? "STOPPING" : s.launchProgress.isLive ? "LIVE" : s.launchProgress.percentText,
                                    color: s.stopping ? warning : s.launchProgress.isLive ? steamGreenTop : mint)
                                if let pid = s.launchProgress.pid {
                                    Tag("PID \(pid)", color: .secondary)
                                }
                                Text(s.launchProgress.elapsedText)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(mint)
                            }
                        }
                        Text(s.running
                             ? "Active process: \(s.launchProgress.activeTaskName) — \(s.launchProgress.detail)"
                             : s.settingUp ? "Keep WinMac open during setup. When setup completes, return to Play and choose your game."
                             : "Quit from the game menu or press Stop. The live session output appears below.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if s.running {
                        Button { s.stopGame() } label: {
                            Label(s.stopping ? "Stopping…" : "Stop Game", systemImage: "stop.fill")
                        }
                        .buttonStyle(QuickChip())
                        .foregroundStyle(.red)
                        .disabled(s.stopping)
                    }
                    if let log = s.log {
                        Button("Show log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                    }
                }
                if s.running {
                    ProgressView(value: min(max(s.launchProgress.fraction, 0.04), 1.0))
                        .progressViewStyle(.linear)
                        .tint(s.launchProgress.isLive ? steamGreenTop : mint)
                }
                ScrollView {
                    Text(s.output.isEmpty ? "Waiting for process output…" : String(s.output.suffix(6000)))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 280, maxHeight: 460)
                .padding(10)
                .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if s.profile.isolated {
                Panel { Text("Separate launch profile. Use Play here to keep the wrapper’s Wine environment and permissions.") }
            } else {
                Heading("Next launch from the WinMac folder")
                Panel {
                    Text(s.settings.command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(s.settings.command, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    }.disabled(s.settings.exe.isEmpty)
                }
            }
        }
    }

    func openFile(_ name: String) {
        NSWorkspace.shared.open(root.appendingPathComponent(name))
    }

    var help: some View {
        Group {
            Heading("The first start")
            Panel { Text(shaderAdvice).lineSpacing(3).wraps() }
            Heading("When something is wrong")
            Panel {
                Text("**The window stays black.** Look at Setup for missing parts, then turn off Retina resolution under Settings → Picture.").wraps()
                Text("**The game stops.** Turn on “Keep a log of each session” under Settings → While you play, and play again. The log says more.").wraps()
                Text("**It runs slowly.** Choose a calmer goal on Play, or lower Render quality under Settings → Picture.").wraps()
                HStack {
                    Button("Mac guide") { openFile("docs/macos.md") }
                    Button("Tuning guide") { openFile("docs/tuning.md") }
                    Button("Open the log") { page = .log }
                }
            }
            Heading("Credits & Acknowledgements")
            Panel {
                Text("**\(appDisplayName)** is a community fork built on top of **WinMac** by **sahib453** and the **WinMac contributors**.")
                    .wraps()
                Text("A huge thank you to **sahib453** and all **WinMac contributors** for making the native Metal backend, ARM64EC runtime, and macOS compatibility layer possible! Licensed under GPL-3.0-or-later (see NOTICE).")
                    .font(.callout).foregroundStyle(.secondary).wraps()
                HStack(spacing: 10) {
                    Link("Original WinMac on GitHub ↗", destination: URL(string: "https://github.com/sahib453/WinMac")!)
                    Button("Open NOTICE") { openFile("NOTICE") }
                }
            }
            Heading("Community")
            Panel {
                Text("Ask questions, share results and follow development with other players on the WinMac community server on Fluxer.").wraps()
                Link("Join the community on Fluxer", destination: URL(string: "https://fluxer.gg/z1ZmC3sG")!)
            }
        }
    }
}
