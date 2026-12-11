// Cloak.app — a native front end for the `cloak` engine (/usr/local/bin/cloak).
// The app never touches the network or firewall itself: every action runs the
// engine, so the app and the command line always agree.
import SwiftUI
import AppKit

let enginePath = "/usr/local/bin/cloak"
let stateDir = "/var/run/cloak"
let confDir = "/etc/cloak"

// MARK: - Model

struct Location: Identifiable, Hashable {
    let id: String          // config name, or tor country code
    let title: String
    let country: String     // 2-letter code if known
    let rating: String      // fast | ok | slow | dead | ""
    let mbps: String
    let ms: String
    let extra: String
}

@MainActor
final class Engine: ObservableObject {
    @Published var mode = ""            // "", vpn, locked, panic, ghost
    @Published var ghost = false
    @Published var active = ""
    @Published var torExit = "any"
    @Published var watchdog = ""
    @Published var publicIP = "—"
    @Published var publicLoc = ""
    @Published var vpn: [Location] = []
    @Published var tor: [Location] = []
    @Published var busy: String? = nil
    @Published var log = ""
    @Published var installedVersion = ""
    @Published var missingDeps: [String] = []

    var bundledEngine: String? { Bundle.main.path(forResource: "cloak", ofType: nil) }
    var bundledVersion: String { bundledEngine.flatMap { versionOf($0) } ?? "" }
    var engineNeedsInstall: Bool { installedVersion.isEmpty || (!bundledVersion.isEmpty && installedVersion != bundledVersion) }

    private var timer: Timer?
    private var lastMode = "?"

    init() {
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    // MARK: reading state (files are world-readable; no password needed)
    func read(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func versionOf(_ path: String) -> String? {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8),
              let line = s.split(separator: "\n").first(where: { $0.hasPrefix("VERSION=") }) else { return nil }
        return line.replacingOccurrences(of: "VERSION=", with: "").replacingOccurrences(of: "\"", with: "")
    }

    func reload() {
        installedVersion = FileManager.default.fileExists(atPath: enginePath) ? (versionOf(enginePath) ?? "") : ""
        var missing: [String] = []
        for (tool, pkg) in [("wg-quick", "wireguard-tools"), ("tor", "tor")] {
            if !["/opt/homebrew/bin/", "/usr/local/bin/"].contains(where: { FileManager.default.fileExists(atPath: $0 + tool) }) { missing.append(pkg) }
        }
        missingDeps = missing

        mode = read("\(stateDir)/mode")
        ghost = read("\(stateDir)/ghost") == "1"
        active = read("\(stateDir)/active")
        watchdog = read("\(stateDir)/watchdog.kind")
        let settings = read("\(confDir)/settings").split(separator: "\n")
        torExit = settings.last(where: { $0.hasPrefix("tor_exit=") }).map { String($0.dropFirst(9)) } ?? "any"

        // speed results
        var speeds: [String: [String]] = [:]
        for line in read("\(confDir)/speeds").split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            if f.count >= 6 { speeds[f[0]] = f }
        }
        // VPN configs
        let files = (try? FileManager.default.contentsOfDirectory(atPath: confDir)) ?? []
        vpn = files.filter { $0.hasSuffix(".conf") }.map { String($0.dropLast(5)) }.sorted().map { name in
            let s = speeds["vpn:\(name)"] ?? []
            let cc = name.split(separator: "-").first.map { String($0).uppercased() } ?? ""
            return Location(id: name, title: name, country: cc,
                            rating: s.count > 3 ? s[3] : "", mbps: s.count > 1 ? s[1] : "", ms: s.count > 2 ? s[2] : "",
                            extra: s.count > 5 && !s[5].isEmpty ? "exit \(s[5])" : "")
        }
        // Tor exit countries
        var torFile = "\(confDir)/tor-exits"
        if read(torFile).isEmpty { torFile = NSTemporaryDirectory() + "cloak-tor-exits" }
        tor = read(torFile).split(separator: "\n").compactMap { line in
            let f = line.components(separatedBy: "\t"); guard f.count >= 3 else { return nil }
            let s = speeds["tor:\(f[0])"] ?? []
            return Location(id: f[0], title: f[1], country: f[0].uppercased(),
                            rating: s.count > 3 ? s[3] : "", mbps: s.count > 1 ? s[1] : "", ms: s.count > 2 ? s[2] : "",
                            extra: "\(f[2]) exits")
        }
        let key = "\(mode)|\(ghost)|\(active)|\(torExit)"
        if key != lastMode { lastMode = key; Task { await refreshIP() } }
    }

    func refreshIP() async {
        let (_, out) = await run(["where"], admin: false)
        // "Sites see 1.2.3.4 in NL  (mode: vpn)"
        let parts = out.components(separatedBy: " ")
        if let i = parts.firstIndex(of: "see"), i + 3 < parts.count {
            publicIP = parts[i + 1]; publicLoc = parts[i + 3]
        } else { publicIP = "no internet"; publicLoc = "" }
    }

    // MARK: running the engine
    nonisolated func shell(_ path: String, _ args: [String]) async -> (Int32, String) {
        await withCheckedContinuation { cont in
            let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            p.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                cont.resume(returning: (proc.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
            do { try p.run() } catch { cont.resume(returning: (127, "\(error.localizedDescription)")) }
        }
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Admin actions: use a no-password sudo rule if present, else the macOS password dialog.
    func run(_ args: [String], admin: Bool, label: String? = nil) async -> (Int32, String) {
        if let label { busy = label }
        defer { if label != nil { busy = nil; reload() } }
        if !admin { return await shell(enginePath, args) }
        let (code, out) = await shell("/usr/bin/sudo", ["-n", enginePath] + args)
        if code == 0 || !out.contains("password is required") { return (code, out) }
        let cmd = ([enginePath] + args).map(Engine.quote).joined(separator: " ")
        let script = "do shell script \"\(cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")) 2>&1\" with administrator privileges"
        return await shell("/usr/bin/osascript", ["-e", script])
    }

    func act(_ args: [String], _ label: String) {
        Task {
            let (code, out) = await run(args, admin: true, label: label)
            log = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if code != 0 && log.isEmpty { log = "Failed (code \(code))" }
        }
    }

    func check(_ args: [String], _ label: String) {
        Task {
            let (_, out) = await run(args, admin: false, label: label)
            log = out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func installEngine() {
        guard let src = bundledEngine else { log = "This build has no bundled engine."; return }
        let res = (src as NSString).deletingLastPathComponent
        let installer = res + "/install.sh"
        let cmd = "mkdir -p /usr/local/bin /etc/cloak && install -m 755 -o root -g wheel \(Engine.quote(src)) /usr/local/bin/cloak && chmod 755 /etc/cloak && /bin/bash \(Engine.quote(installer)) --skip-brew --no-menu"
        Task {
            busy = "Installing engine…"
            let script = "do shell script \"\(cmd.replacingOccurrences(of: "\"", with: "\\\"")) 2>&1\" with administrator privileges"
            let (_, out) = await shell("/usr/bin/osascript", ["-e", script])
            log = out; busy = nil; reload()
        }
    }

    func importConfigs() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.init(filenameExtension: "conf")!]
        panel.message = "Choose WireGuard .conf files (Proton Free, Mullvad, WARP)"
        guard panel.runModal() == .OK else { return }
        act(["import"] + panel.urls.map(\.path), "Importing…")
    }
}

// MARK: - Look

// Rules learned the hard way on macOS 27 (keep them):
//  * Never name a helper like a View modifier (badge, overlay, border...): inside a
//    View it resolves to the modifier on the view itself and recurses forever.
//  * Keep views small and separate; no List (its row sizing crashed).
enum Theme {
    static let bgTop = Color(red: 0.055, green: 0.063, blue: 0.11)
    static let bgBottom = Color(red: 0.016, green: 0.02, blue: 0.045)
    static let panel = Color.white.opacity(0.045)
    static let stroke = Color.white.opacity(0.085)
    static let mint = Color(red: 0.36, green: 1.0, blue: 0.70)
    static let violet = Color(red: 0.71, green: 0.56, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.32)
    static let red = Color(red: 1.0, green: 0.38, blue: 0.42)
    static let text = Color.white.opacity(0.92)
    static let dim = Color.white.opacity(0.58)
    static let faint = Color.white.opacity(0.36)
}

struct StateLook {
    let title: String
    let subtitle: String
    let color: Color
    let icon: String
}

extension Engine {
    var isOn: Bool { !mode.isEmpty }
    var look: StateLook {
        if ghost {
            return StateLook(title: "Ghost", subtitle: mode == "vpn" ? "VPN + Tor · four hops between you and the site" : "Tor only · three relays deep",
                             color: Theme.violet, icon: "eye.slash.fill")
        }
        switch mode {
        case "vpn": return StateLook(title: "Protected", subtitle: "Encrypted tunnel · kill switch armed", color: Theme.mint, icon: "lock.shield.fill")
        case "locked": return StateLook(title: "Locked", subtitle: "Internet blocked until you connect", color: Theme.amber, icon: "lock.fill")
        case "panic": return StateLook(title: "Panic", subtitle: "Every connection is cut", color: Theme.red, icon: "bolt.shield.fill")
        default: return StateLook(title: "Exposed", subtitle: "Sites can see your real address", color: Theme.red, icon: "shield.slash.fill")
        }
    }
}

func flag(_ cc: String) -> String {
    let up = cc.uppercased()
    guard up.count == 2, up.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return "🌐" }
    return up.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map { String($0) }.joined()
}

func countryName(_ cc: String) -> String {
    guard cc.count == 2 else { return "Anywhere" }
    return Locale.current.localizedString(forRegionCode: cc.uppercased()) ?? cc.uppercased()
}

struct CardBackground: View {
    var tint: Color? = nil
    var radius: CGFloat = 18
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.panel)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke((tint ?? Color.white).opacity(tint == nil ? 0.085 : 0.35), lineWidth: 1))
    }
}

struct GlowButtonStyle: ButtonStyle {
    let color: Color
    let filled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .bold, design: .rounded))
            .foregroundStyle(filled ? Color.black.opacity(0.85) : color)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(filled ? color : color.opacity(0.08)))
            .overlay(Capsule().stroke(color.opacity(filled ? 0 : 0.45), lineWidth: 1))
            .shadow(color: color.opacity(filled ? 0.45 : 0), radius: 16)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}

struct PillButtonStyle: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(configuration.isPressed ? 0.25 : 0.12)))
            .overlay(Capsule().stroke(color.opacity(0.4), lineWidth: 1))
            .contentShape(Capsule())
    }
}

// MARK: - Left column: status

struct Orb: View {
    let look: StateLook
    let active: Bool
    @State private var pulse = false
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .stroke(look.color.opacity(0.42 - Double(i) * 0.12), lineWidth: 1.2)
                    .frame(width: 118 + CGFloat(i) * 32, height: 118 + CGFloat(i) * 32)
                    .scaleEffect(active && pulse ? 1.07 : 0.97)
                    .opacity(active ? 1 : 0.35)
                    .animation(active ? .easeInOut(duration: 2.2).repeatForever(autoreverses: true).delay(Double(i) * 0.3) : .default, value: pulse)
            }
            Circle()
                .fill(RadialGradient(colors: [look.color.opacity(0.65), look.color.opacity(0.05)],
                                     center: .center, startRadius: 2, endRadius: 64))
                .frame(width: 112, height: 112)
                .shadow(color: look.color.opacity(0.55), radius: 28)
            Image(systemName: look.icon)
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(Color.white)
                .shadow(color: look.color, radius: 8)
        }
        .frame(width: 210, height: 200)
        .drawingGroup()
        .onAppear { pulse = true }
    }
}

struct IPChip: View {
    @ObservedObject var e: Engine
    var body: some View {
        HStack(spacing: 8) {
            Text(flag(e.publicLoc)).font(.system(size: 16))
            Text(e.publicIP).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.text)
                .textSelection(.enabled)
            if !e.publicLoc.isEmpty {
                Text(countryName(e.publicLoc)).font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        .help("The address websites see right now")
    }
}

struct RouteNode: View {
    let icon: String
    let label: String
    let on: Bool
    let color: Color
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle().fill(on ? color.opacity(0.16) : Color.white.opacity(0.04)).frame(width: 34, height: 34)
                Circle().stroke(on ? color.opacity(0.7) : Theme.stroke, lineWidth: 1).frame(width: 34, height: 34)
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? color : Theme.faint)
            }
            Text(label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(on ? Theme.dim : Theme.faint)
                .lineLimit(1).frame(width: 62)
        }
        .frame(width: 62)
    }
}

struct RouteLink: View {
    let on: Bool
    let color: Color
    var body: some View {
        Capsule().fill(on ? color.opacity(0.75) : Color.white.opacity(0.08))
            .frame(height: 2).frame(maxWidth: .infinity)
            .shadow(color: on ? color : .clear, radius: 3)
            .padding(.bottom, 16)
    }
}

struct RouteView: View {
    @ObservedObject var e: Engine
    var body: some View {
        let vpnOn = e.mode == "vpn"
        let flowing = e.isOn && e.mode != "locked" && e.mode != "panic"
        HStack(spacing: 0) {
            RouteNode(icon: "laptopcomputer", label: "You", on: true, color: Theme.text)
            RouteLink(on: flowing && (vpnOn || e.ghost), color: e.look.color)
            RouteNode(icon: "lock.fill", label: vpnOn ? e.active : "VPN", on: vpnOn, color: Theme.mint)
            RouteLink(on: flowing && e.ghost, color: Theme.violet)
            RouteNode(icon: "point.3.connected.trianglepath.dotted",
                      label: e.ghost ? "Tor · \(e.torExit.uppercased())" : "Tor", on: e.ghost, color: Theme.violet)
            RouteLink(on: flowing || !e.isOn, color: e.isOn ? e.look.color : Theme.red)
            RouteNode(icon: "globe", label: "Web", on: true, color: Theme.text)
        }
    }
}

struct PowerControls: View {
    @ObservedObject var e: Engine
    var body: some View {
        VStack(spacing: 8) {
            if e.mode.isEmpty {
                Button { e.act(["up"], "Connecting…") } label: { Label("Connect", systemImage: "power") }
                    .buttonStyle(GlowButtonStyle(color: Theme.mint, filled: true))
                    .disabled(e.vpn.isEmpty || e.busy != nil)
            } else if e.mode == "locked" || e.mode == "panic" {
                Button { e.act(["up"], "Reconnecting…") } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    .buttonStyle(GlowButtonStyle(color: Theme.mint, filled: true))
                    .disabled(e.busy != nil)
                Button { e.act(["off"], "Turning off…") } label: { Text("Turn off (normal internet)") }
                    .buttonStyle(GlowButtonStyle(color: Theme.dim, filled: false))
            } else {
                Button { e.act(["off"], "Turning off…") } label: { Label("Turn off", systemImage: "power") }
                    .buttonStyle(GlowButtonStyle(color: e.look.color, filled: false))
                    .disabled(e.busy != nil)
            }
        }
    }
}

struct HeroPanel: View {
    @ObservedObject var e: Engine
    var body: some View {
        let look = e.look
        VStack(spacing: 12) {
            Orb(look: look, active: e.isOn)
            Text(look.title.uppercased())
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .tracking(6)
                .foregroundStyle(look.color)
                .shadow(color: look.color.opacity(0.5), radius: 10)
            Text(look.subtitle).font(.system(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            IPChip(e: e)
            RouteView(e: e).padding(.top, 8)
            PowerControls(e: e).padding(.top, 4)
            if !e.watchdog.isEmpty {
                Text("Watchdog: \(e.watchdog)").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.faint)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(CardBackground(tint: look.color))
    }
}

struct GhostCard: View {
    @ObservedObject var e: Engine
    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Theme.violet.opacity(e.ghost ? 0.22 : 0.08)).frame(width: 34, height: 34)
                Image(systemName: "eye.slash.fill").foregroundStyle(Theme.violet)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Ghost mode").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(e.ghost ? "Exit: \(e.torExit == "any" ? "any country" : countryName(e.torExit))" : "Send everything through Tor")
                    .font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { e.ghost }, set: { on in
                e.act(["ghost", on ? "on" : "off"], on ? "Starting Tor (up to a minute)…" : "Leaving Tor…") }))
                .toggleStyle(.switch).tint(Theme.violet).labelsHidden()
                .disabled(e.busy != nil)
        }
        .padding(14)
        .background(CardBackground(tint: e.ghost ? Theme.violet : nil, radius: 14))
    }
}

struct ToolTile: View {
    let icon: String
    let label: String
    let color: Color
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(color)
                Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hover ? 0.08 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(hover ? color.opacity(0.5) : Theme.stroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct ToolGrid: View {
    @ObservedObject var e: Engine
    let tab: Int
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ToolTile(icon: "drop.triangle", label: "Leak test", color: Theme.mint) { e.check(["test"], "Testing for leaks…") }
                ToolTile(icon: "speedometer", label: "Speed test", color: Theme.amber) {
                    e.act(tab == 0 ? ["speedtest", "vpn"] : ["speedtest", "tor"], "Speed testing (a few minutes)…")
                }
                ToolTile(icon: "location.magnifyingglass", label: "Where am I", color: Theme.text) { e.check(["where"], "Checking…") }
            }
            HStack(spacing: 8) {
                ToolTile(icon: "theatermasks", label: "Scrub ID", color: Theme.violet) { e.act(["scrub"], "Scrubbing identity…") }
                ToolTile(icon: "square.and.arrow.down", label: "Import", color: Theme.text) { e.importConfigs() }
                ToolTile(icon: "bolt.fill", label: "Panic", color: Theme.red) { e.act(["panic"], "Cutting everything…") }
            }
        }
    }
}

// MARK: - Right column: locations

struct SpeedMeter: View {
    let rating: String
    let mbps: String
    var level: Int {
        switch rating { case "fast": return 4; case "ok": return 3; case "slow": return 1; default: return 0 }
    }
    var color: Color {
        switch rating { case "fast": return Theme.mint; case "ok": return Theme.amber; case "slow", "dead": return Theme.red; default: return Theme.faint }
    }
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 1) {
                Text(rating.isEmpty ? "UNTESTED" : rating.uppercased())
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded)).tracking(1).foregroundStyle(color)
                if !mbps.isEmpty && rating != "dead" {
                    Text("\(mbps) Mbps").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.faint)
                }
            }
            .frame(width: 70, alignment: .trailing)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(i < level ? color : Color.white.opacity(0.12))
                        .frame(width: 4, height: CGFloat(5 + i * 4))
                }
            }
            .frame(height: 18, alignment: .bottom)
        }
    }
}

struct LocationCard: View {
    let loc: Location
    let subtitle: String
    let current: Bool
    let tint: Color
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            Text(flag(loc.country)).font(.system(size: 24)).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(loc.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 8)
            SpeedMeter(rating: loc.rating, mbps: loc.mbps)
            ZStack {
                if current {
                    HStack(spacing: 5) {
                        Circle().fill(tint).frame(width: 6, height: 6).shadow(color: tint, radius: 4)
                        Text("LIVE").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1).foregroundStyle(tint)
                    }
                } else {
                    Button("Connect", action: action).buttonStyle(PillButtonStyle(color: tint)).opacity(hover ? 1 : 0.6)
                }
            }
            .frame(width: 76)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(current ? tint.opacity(0.10) : Color.white.opacity(hover ? 0.06 : 0.025)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(current ? tint.opacity(0.55) : (hover ? Color.white.opacity(0.14) : Theme.stroke), lineWidth: 1))
        .onHover { hover = $0 }
    }
}

struct Row: Identifiable {
    let loc: Location
    let subtitle: String
    let current: Bool
    let action: () -> Void
    var id: String { loc.id }
}

struct SegmentButton: View {
    let title: String
    let icon: String
    let count: Int
    let selected: Bool
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .bold))
                Text(title).font(.system(size: 12, weight: .bold, design: .rounded))
                Text("\(count)").font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.white.opacity(selected ? 0.18 : 0.06)))
            }
            .foregroundStyle(selected ? Color.black.opacity(0.85) : Theme.dim)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(selected ? tint : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct LocationsHeader: View {
    @ObservedObject var e: Engine
    @Binding var tab: Int
    @Binding var filter: String
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                SegmentButton(title: "VPN", icon: "lock.fill", count: e.vpn.count, selected: tab == 0, tint: Theme.mint) { tab = 0 }
                SegmentButton(title: "Tor", icon: "eye.slash.fill", count: e.tor.count, selected: tab == 1, tint: Theme.violet) { tab = 1 }
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.faint)
                TextField("Search", text: $filter).textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(width: 180)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        }
    }
}

struct LocationList: View {
    let rows: [Row]
    let empty: String
    let tint: Color
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(rows) { r in
                    LocationCard(loc: r.loc, subtitle: r.subtitle, current: r.current, tint: tint, action: r.action)
                }
            }
            .padding(.vertical, 2)
            if rows.isEmpty {
                Text(empty).font(.system(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center).padding(30)
            }
        }
        .scrollIndicators(.never)
    }
}

struct LocationsPanel: View {
    @ObservedObject var e: Engine
    @Binding var tab: Int
    @State private var filter = ""

    var rows: [Row] {
        let q = filter.lowercased()
        func match(_ l: Location) -> Bool {
            q.isEmpty || l.title.lowercased().contains(q) || l.id.lowercased().contains(q) || countryName(l.country).lowercased().contains(q)
        }
        if tab == 0 {
            return e.vpn.filter(match).map { loc in
                let sub = [countryName(loc.country), loc.extra].filter { !$0.isEmpty }.joined(separator: " · ")
                return Row(loc: loc, subtitle: sub, current: loc.id == e.active && e.mode == "vpn") {
                    e.act(["up", loc.id], "Connecting to \(loc.id)…")
                }
            }
        }
        let any = Location(id: "any", title: "Any country", country: "", rating: "", mbps: "", ms: "", extra: "")
        return ([any] + e.tor.filter(match)).map { loc in
            let sub = loc.id == "any" ? "Tor picks the exit: the most anonymous choice" : "\(loc.extra) · code \(loc.id.uppercased())"
            return Row(loc: loc, subtitle: sub, current: e.ghost && e.torExit == loc.id) {
                e.act(["ghost", "on", loc.id], "Tor exit → \(loc.id == "any" ? "any country" : countryName(loc.id))…")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LocationsHeader(e: e, tab: $tab, filter: $filter)
            LocationList(rows: rows,
                         empty: tab == 0
                            ? "No VPN locations yet.\nClick Import and choose your Proton Free .conf files."
                            : "No Tor country list yet.\nTurn ghost mode on once, or run: cloak locations --refresh",
                         tint: tab == 0 ? Theme.mint : Theme.violet)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardBackground())
    }
}

// MARK: - Activity console and setup banner

struct ActivityConsole: View {
    @ObservedObject var e: Engine
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(e.busy == nil ? Theme.faint : Theme.amber).frame(width: 6, height: 6)
                Text(e.busy ?? "ACTIVITY").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
                    .foregroundStyle(e.busy == nil ? Theme.faint : Theme.amber)
                if e.busy != nil { ProgressView().controlSize(.mini) }
                Spacer()
                if !e.log.isEmpty && e.busy == nil {
                    Button("Clear") { e.log = "" }.buttonStyle(.plain).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                }
            }
            ScrollView {
                Text(e.log.isEmpty ? "Ready. Pick a location, or press Connect for the fastest one." : e.log)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(e.log.isEmpty ? Theme.faint : Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 74)
        }
        .padding(12)
        .background(CardBackground(radius: 14))
    }
}

struct SetupBanner: View {
    @ObservedObject var e: Engine
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !e.missingDeps.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
                    Text("Missing free components. In Terminal run:  brew install " + e.missingDeps.joined(separator: " "))
                        .font(.system(size: 12)).foregroundStyle(Theme.text).textSelection(.enabled)
                }
            }
            if e.engineNeedsInstall {
                HStack(spacing: 10) {
                    Image(systemName: "shippingbox.fill").foregroundStyle(Theme.amber)
                    Text(e.installedVersion.isEmpty ? "The cloak engine is not installed yet."
                         : "Engine " + e.installedVersion + " is installed. This app includes " + e.bundledVersion + ".")
                        .font(.system(size: 12)).foregroundStyle(Theme.text)
                    Spacer()
                    Button(e.installedVersion.isEmpty ? "Install engine" : "Update engine") { e.installEngine() }
                        .buttonStyle(PillButtonStyle(color: Theme.amber))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.amber.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.amber.opacity(0.35), lineWidth: 1))
    }
}

struct BannerSlot: View {
    @ObservedObject var e: Engine
    var body: some View {
        if e.engineNeedsInstall || !e.missingDeps.isEmpty { AnyView(SetupBanner(e: e)) } else { AnyView(EmptyView()) }
    }
}

struct TitleStrip: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill").foregroundStyle(Theme.mint)
            Text("CLOAK").font(.system(size: 13, weight: .heavy, design: .rounded)).tracking(5).foregroundStyle(Theme.text)
            Spacer()
        }
        .padding(.leading, 70)   // room for the window buttons
        .frame(height: 28)
    }
}

struct LeftColumn: View {
    @ObservedObject var e: Engine
    let tab: Int
    var body: some View {
        VStack(spacing: 12) {
            HeroPanel(e: e)
            GhostCard(e: e)
            ToolGrid(e: e, tab: tab)
            Spacer(minLength: 0)
        }
        .frame(width: 330)
    }
}

struct MainView: View {
    @ObservedObject var e: Engine
    @State private var tab = 0
    var body: some View {
        VStack(spacing: 12) {
            TitleStrip()
            BannerSlot(e: e)
            HStack(alignment: .top, spacing: 14) {
                LeftColumn(e: e, tab: tab)
                VStack(spacing: 12) {
                    LocationsPanel(e: e, tab: $tab)
                    ActivityConsole(e: e)
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 6)
        .background(LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }
}

struct MenuContent: View {
    @ObservedObject var e: Engine
    let open: () -> Void
    var body: some View {
        Text(e.mode == "vpn" ? "Protected via \(e.active)" : (e.mode.isEmpty ? "Not protected" : "Mode: \(e.mode)"))
        Text("Sites see \(e.publicIP) \(e.publicLoc)")
        Divider()
        Button("Open Cloak") { open() }
        if e.mode.isEmpty { Button("Connect (last location)") { e.act(["up"], "Connecting…") } }
        Menu("VPN location") {
            ForEach(e.vpn) { l in Button("\(flag(l.country))  \(l.title)  \(l.rating)") { e.act(["up", l.id], "Connecting…") } }
        }
        Button(e.ghost ? "Ghost mode off" : "Ghost mode on (Tor)") { e.act(["ghost", e.ghost ? "off" : "on"], "Tor…") }
        Divider()
        Button("Panic: cut everything") { e.act(["panic"], "Panic") }
        Button("Turn cloak off") { e.act(["off"], "Off") }
        Divider()
        Button("Quit Cloak app") { NSApp.terminate(nil) }
    }
}

// The main window is created directly with AppKit (NSWindow + NSHostingView).
// SwiftUI's own Window scene crashed on macOS 27 when it built the window from an
// "open" Apple event, and it did not show the window at launch.
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static var engine: Engine!
    var window: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @MainActor func showMainWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 740),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Cloak"
            w.isReleasedWhenClosed = false
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(red: 0.03, green: 0.035, blue: 0.07, alpha: 1)
            w.contentMinSize = NSSize(width: 900, height: 700)
            w.contentView = NSHostingView(rootView: MainView(e: AppDelegate.engine))
            w.center()
            w.setFrameAutosaveName("CloakMain2")
            w.delegate = self
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct CloakApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var engine: Engine

    init() {
        let e = Engine()
        AppDelegate.engine = e
        _engine = StateObject(wrappedValue: e)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(e: engine, open: { (NSApp.delegate as? AppDelegate)?.showMainWindow() })
        } label: {
            Image(systemName: engine.ghost ? "eye.slash.fill" : (engine.mode == "vpn" ? "lock.shield.fill" : (engine.mode.isEmpty ? "shield.slash" : "xmark.shield.fill")))
        }
    }
}
