import AppKit
import SwiftUI

@main
struct ClaudeLimitsApp: App {
    @StateObject private var limits = Limits()
    @StateObject private var activity = Activity()

    var body: some Scene {
        MenuBarExtra {
            Panel(limits: limits, activity: activity)
        } label: {
            Image(nsImage: Meter.image(
                limits.accounts.map(\.highest),
                active: limits.accounts.map { activity.count($0) > 0 },
                phase: activity.phase
            ))
            Text(Self.summary(limits.accounts, activity: activity))
        }
        .menuBarExtraStyle(.window)
    }

    /// One number per service, the one that says how much room is left right now; the bars show every account.
    /// Claude: the account in use, else the one with the most room. ChatGPT: its fullest limit.
    static func summary(_ accounts: [Account], activity: Activity) -> String {
        var parts: [String] = []
        let claude = accounts.filter(\.isClaude)
        if !claude.isEmpty {
            let open = claude.filter { ($0.highest ?? 0) < 100 }
            let current = claude.first { activity.count($0) > 0 } ?? open.min { ($0.highest ?? 0) < ($1.highest ?? 0) }
            if let current {
                let free = open.count == claude.count ? "" : " (\(open.count)/\(claude.count) free)"
                parts.append("Claude \(percent(current.highest))\(free)")
            } else {
                parts.append("Claude full")
            }
        }
        if let openai = accounts.first(where: { $0.provider == "openai" }) {
            parts.append("GPT \(percent(openai.highest))")
        }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }

    private static func percent(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))%" } ?? "–"
    }
}

/// One small level bar per account, each filled to that account's highest limit. While OpenCode is using an account,
/// a band of light climbs its bar and the other accounts' bars dim.
enum Meter {
    static func image(_ levels: [Double?], active: [Bool] = [], phase: Double = 0) -> NSImage {
        let bars = max(levels.count, 1)
        let width: CGFloat = 5
        let gap: CGFloat = 2
        let height: CGFloat = 12
        let anyActive = active.contains(true)
        let size = NSSize(width: CGFloat(bars) * width + CGFloat(bars - 1) * gap, height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            for index in 0..<bars {
                let x = CGFloat(index) * (width + gap)
                let using = index < active.count && active[index]
                let strength: CGFloat = anyActive && !using ? 0.45 : 1
                NSColor.black.withAlphaComponent(0.3 * strength).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: width, height: height), xRadius: 1.5, yRadius: 1.5).fill()
                if index < levels.count, let level = levels[index] {
                    let filled = max(2, height * min(level, 100) / 100)
                    NSColor.black.withAlphaComponent(strength).setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: width, height: filled), xRadius: 1.5, yRadius: 1.5).fill()
                }
                guard using else { continue }
                // The band climbs the whole bar, over the empty track too, so it reads at any level.
                let band: CGFloat = 4
                let y = CGFloat(phase) * (height + band) - band
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: width, height: height), xRadius: 1.5, yRadius: 1.5).addClip()
                NSColor.black.withAlphaComponent(0.75).setFill()
                NSRect(x: x, y: y, width: width, height: band).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct Panel: View {
    @ObservedObject var limits: Limits
    @ObservedObject var activity: Activity

    private var claude: [Account] { limits.accounts.filter { $0.isClaude } }
    private var openai: [Account] { limits.accounts.filter { $0.provider == "openai" } }

    var body: some View {
        let pools = Pools.make(limits.accounts, history: limits.history)
        VStack(alignment: .leading, spacing: 14) {
            if let failure = limits.failure {
                Text(failure)
                    .foregroundStyle(Palette.dim)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !claude.isEmpty {
                Section(title: "Claude", detail: claude.count == 1 ? "1 account" : "\(claude.count) accounts") {
                    ForEach(pools.filter { $0.id.hasPrefix("claude:") }) { pool in
                        PoolRow(pool: pool, activity: activity)
                    }
                    AccountTable(accounts: claude, activity: activity)
                }
            }
            ForEach(openai) { account in
                Divider()
                Section(title: "ChatGPT", detail: account.email ?? "") {
                    if let error = account.error {
                        Text(error).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(pools.filter { pool in pool.shares.contains { $0.account.id == account.id } }) { pool in
                        PoolRow(pool: pool, activity: activity)
                    }
                    if let resets = account.resets, resets.count > 0 {
                        Text(AccountRow.held(resets)).font(.callout).foregroundStyle(Palette.dim)
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                Button("Refresh") { limits.refresh() }
                    .disabled(limits.loading)
                    .keyboardShortcut("r")
                if limits.loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 460)
        .background(Palette.surface)
        .onAppear { limits.refreshIfStale() }
    }
}

struct Section<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(detail).foregroundStyle(Palette.dim).lineLimit(1).truncationMode(.middle)
            }
            content
        }
    }
}

/// One pool: a bar with a segment per account, how many accounts are free, and when it runs out at this pace.
struct PoolRow: View {
    let pool: Pool
    @ObservedObject var activity: Activity

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(pool.title)
                    .lineLimit(1)
                    .frame(width: 84, alignment: .leading)
                HStack(spacing: 3) {
                    ForEach(Array(pool.shares.enumerated()), id: \.offset) { _, share in
                        Bar(percent: share.used, active: activity.count(share.account) > 0)
                            .help(share.account.name + " · \(Int(share.used.rounded()))%")
                    }
                }
                Text(pool.shares.count == 1 ? "\(Int(pool.shares[0].used.rounded()))%" : "\(pool.free)/\(pool.shares.count) free")
                    .monospacedDigit()
                    .foregroundStyle(pool.free == 0 ? Palette.full : Palette.dim)
                    .frame(width: 64, alignment: .trailing)
            }
            Text(Self.outlook(pool))
                .font(.callout)
                .foregroundStyle(Palette.dim)
                .padding(.leading, 94)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func outlook(_ pool: Pool) -> String {
        let projection = pool.projection
        let earliest = pool.shares.compactMap { $0.used >= 100 ? $0.resetsAt : nil }.min()
        if projection.outNow {
            return "Out now · back " + when(projection.back ?? earliest)
        }
        let pace = pool.pace ?? 0
        guard pace >= 0.05 else { return "Not used lately" }
        let rate = Self.rate(pace, accounts: pool.shares.count) + (pool.measured ? "" : " est.")
        if let out = projection.runsOut {
            return "Runs out " + when(out) + ", back " + when(projection.back) + " · " + rate
        }
        return "Lasts the week · " + rate
    }

    /// The pace in the pool's own terms: a share of one account, or of the single limit.
    private static func rate(_ pace: Double, accounts: Int) -> String {
        let daily = pace * 24
        if accounts > 1, daily >= 95 { return String(format: "%.1f accounts/day", daily / 100) }
        return "\(Int(daily.rounded()))%/day"
    }

    static func when(_ date: Date?) -> String {
        guard let date else { return "later" }
        let seconds = date.timeIntervalSinceNow
        if seconds <= 60 { return "now" }
        if seconds < 3600 { return "in \(Int(seconds / 60))m" }
        if seconds < 12 * 3600 { return "in \(Int(seconds / 3600))h \(Int(seconds.truncatingRemainder(dividingBy: 3600) / 60))m" }
        return date.formatted(.dateTime.weekday(.abbreviated).hour())
    }
}

/// Every Claude account on one line each, with its limits in fixed columns so they compare down the list.
struct AccountTable: View {
    let accounts: [Account]
    @ObservedObject var activity: Activity

    var body: some View {
        let columns = Self.columns(accounts)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Account").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(columns, id: \.id) { column in
                    Text(column.title).frame(width: 66, alignment: .leading)
                }
                Text("Resets").frame(width: 58, alignment: .trailing)
            }
            .font(.caption)
            .foregroundStyle(Palette.dim)
            ForEach(accounts) { account in
                AccountRow(account: account, columns: columns, requests: activity.count(account))
            }
        }
        .padding(.top, 4)
    }

    struct Column {
        let id: String
        let title: String
    }

    /// All models, then each model family, then the 5-hour limit, when any account has it.
    static func columns(_ accounts: [Account]) -> [Column] {
        let ids = Set(accounts.flatMap { $0.limits.map { $0.id } })
        var columns = [Column(id: "seven_day", title: "Weekly")]
        for id in ids.filter({ $0.hasPrefix("model:") }).sorted() {
            columns.append(Column(id: id, title: String(id.dropFirst("model:".count))))
        }
        if ids.contains("five_hour") { columns.append(Column(id: "five_hour", title: "5-hour")) }
        return columns
    }
}

struct AccountRow: View {
    let account: Account
    let columns: [AccountTable.Column]
    /// Requests OpenCode is running on this account right now.
    let requests: Int
    @State private var confirming = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(requests > 0 ? Color.accentColor : Color.clear)
                        .frame(width: 6, height: 6)
                    Text(account.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(requests > 0 ? "In use · \(requests) request\(requests == 1 ? "" : "s")" : (account.plan ?? ""))
                ForEach(columns, id: \.id) { column in
                    let limit = account.limits.first { $0.id == column.id }
                    HStack(spacing: 5) {
                        Bar(percent: limit?.percent ?? 0, active: requests > 0 && limit != nil)
                            .frame(width: 26)
                            .opacity(limit == nil ? 0 : 1)
                        Text(limit.map { "\(Int($0.percent.rounded()))%" } ?? "–")
                            .monospacedDigit()
                            .font(.callout)
                            .foregroundStyle(limit.map { $0.percent >= 100 } == true ? Palette.dim : Color.primary)
                    }
                    .frame(width: 66, alignment: .leading)
                    .help(limit?.resetsAt.map { "Resets " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
                }
                Text(Self.next(account).map(Self.short) ?? "")
                    .font(.callout)
                    .foregroundStyle(Palette.dim)
                    .monospacedDigit()
                    .frame(width: 58, alignment: .trailing)
            }
            if let error = account.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Palette.dim)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if account.resettable != nil {
                if confirming {
                    // Claude Code uses the reset as soon as the command runs, so the question is asked here.
                    Text("Claude Code opens in Terminal and uses this account's limit reset right away, if it has one.")
                        .font(.callout)
                        .foregroundStyle(Palette.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Reset now") {
                            confirming = false
                            problem = Reset.open(account)
                        }
                        Button("Cancel") { confirming = false }
                    }
                } else {
                    Button("Reset 5-hour limit…") { confirming = true }.controlSize(.small)
                }
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// When the account is next of use: the latest reset among the limits it is at, else its next reset.
    static func next(_ account: Account) -> Date? {
        let blocked = account.limits.filter { $0.percent >= 100 }.compactMap { $0.resetsAt }
        if let back = blocked.max() { return back }
        return account.limits.compactMap { $0.resetsAt }.min()
    }

    static func short(_ date: Date) -> String {
        let minutes = Int(date.timeIntervalSinceNow / 60)
        if minutes <= 0 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h \(minutes % 60)m" }
        return "\(hours / 24)d \(hours % 24)h"
    }

    static func held(_ resets: Resets) -> String {
        let count = resets.count == 1 ? "1 limit reset held" : "\(resets.count) limit resets held"
        guard let date = resets.firstExpires else { return count }
        return "\(count) · first expires \(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }
}

struct Bar: View {
    let percent: Double
    /// OpenCode is using this bar's account, so a band of light travels along it.
    var active = false

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(color).frame(width: percent > 0 ? max(4, box.size.width * min(percent, 100) / 100) : 0)
            }
            .modifier(Sweep(active: active, size: box.size))
        }
        .frame(height: 6)
    }

    /// Orange from 80%, and red once the limit is reached and the plugin skips the account.
    private var color: Color {
        if percent >= 100 { return Palette.full }
        if percent >= 80 { return Palette.warn }
        return .primary
    }
}

/// Applying a limit reset is Claude Code's own /limit-reset command, which only runs in its terminal interface.
enum Reset {
    /// Opens Claude Code in Terminal on one account and runs /limit-reset there.
    /// - Returns: What went wrong, or nil once Terminal was asked to open.
    static func open(_ account: Account) -> String? {
        let claude = UserDefaults.standard.string(forKey: "claude")
            ?? Bundle.main.object(forInfoDictionaryKey: "ClaudePath") as? String
        guard let claude else { return "Claude Code's path is not set. Rebuild with menubar/build.sh." }
        let quote = { (text: String) in "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        do {
            // Claude Code asks once whether it trusts the folder it starts in, so start it in one that holds only this script.
            let folder = try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Claude Limits")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let script = folder.appendingPathComponent("Reset 5-hour limit.command")
            var lines = ["#!/bin/zsh", "cd \(quote(folder.path))"]
            if let dir = account.dir { lines.append("export CLAUDE_CONFIG_DIR=\(quote(dir))") }
            lines.append("exec \(quote(claude)) /limit-reset")
            try (lines.joined(separator: "\n") + "\n").write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return NSWorkspace.shared.open(script) ? nil : "Could not open Terminal."
        } catch {
            return error.localizedDescription
        }
    }
}


/// Runs the Sweep.metal shader over a bar while it is active, and nothing otherwise.
struct Sweep: ViewModifier {
    let active: Bool
    let size: CGSize
    private static let start = Date()
    static let library: ShaderLibrary? = {
        let url = ProcessInfo.processInfo.environment["CLAUDE_LIMITS_METALLIB"].map(URL.init(fileURLWithPath:))
            ?? Bundle.main.url(forResource: "default", withExtension: "metallib")
        return url.map { ShaderLibrary(url: $0) }
    }()

    func body(content: Content) -> some View {
        if active, let library = Self.library {
            TimelineView(.animation) { context in
                content.colorEffect(
                    library.sweep(
                        .float2(size),
                        .float(context.date.timeIntervalSince(Self.start)),
                        .color(.accentColor)
                    )
                )
            }
        } else {
            content
        }
    }
}

/// Colors chosen for contrast on the panel's dark surface: dim text is about 9:1, the empty track is visible, and a
/// full limit is a muted red that reads as done instead of an alarm repeated on every row.
enum Palette {
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.98, alpha: 1)
    })
    static let dim = Color.primary.opacity(0.72)
    static let track = Color.primary.opacity(0.16)
    static let full = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.93, green: 0.42, blue: 0.40, alpha: 1)
            : NSColor(red: 0.75, green: 0.18, blue: 0.16, alpha: 1)
    })
    static let warn = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.96, green: 0.69, blue: 0.34, alpha: 1)
            : NSColor(red: 0.70, green: 0.42, blue: 0.05, alpha: 1)
    })
}
