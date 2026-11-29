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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let failure = limits.failure {
                Text(failure)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(limits.accounts) { account in
                AccountView(account: account, requests: activity.count(account))
                Divider()
            }
            HStack(spacing: 12) {
                Button("Refresh") { limits.refresh() }
                    .disabled(limits.loading)
                    .keyboardShortcut("r")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 380)
        .onAppear { limits.refreshIfStale() }
    }
}

struct AccountView: View {
    let account: Account
    /// Requests OpenCode is running on this account right now.
    let requests: Int
    @State private var confirming = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(account.name)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if requests > 0 {
                    Text(requests == 1 ? "In use · 1 request" : "In use · \(requests) requests")
                } else if let plan = account.plan {
                    Text(plan).foregroundStyle(.secondary)
                }
            }
            if let error = account.error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !account.limits.isEmpty {
                // Fixed columns, so the bars line up across accounts and compare at a glance.
                ForEach(account.limits) { limit in
                    HStack(spacing: 10) {
                        Text(limit.label)
                            .lineLimit(1)
                            .frame(width: 96, alignment: .leading)
                        Bar(percent: limit.percent, active: requests > 0)
                        Text("\(Int(limit.percent.rounded()))%")
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                        Text(limit.resetsAt.map(Self.resets) ?? "")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: 108, alignment: .leading)
                            .help(limit.resetsAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    }
                }
            }
            if let resets = account.resets, resets.count > 0 {
                Text(Self.held(resets))
                    .foregroundStyle(.secondary)
            }
            if account.resettable != nil {
                if confirming {
                    // Claude Code uses the reset as soon as the command runs, so the question is asked here.
                    Text("Claude Code opens in Terminal and uses this account's limit reset right away, if it has one.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Reset now") {
                            confirming = false
                            problem = Reset.open(account)
                        }
                        Button("Cancel") { confirming = false }
                    }
                } else {
                    Button("Reset 5-hour limit…") { confirming = true }
                }
            }
            if let problem {
                Text(problem)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func held(_ resets: Resets) -> String {
        let count = resets.count == 1 ? "1 limit reset held" : "\(resets.count) limit resets held"
        guard let date = resets.firstExpires else { return count }
        return "\(count) · first expires \(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }

    private static func resets(_ date: Date) -> String {
        let minutes = Int(date.timeIntervalSinceNow / 60)
        if minutes <= 0 { return "resets now" }
        if minutes < 60 { return "resets in \(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "resets in \(hours)h \(minutes % 60)m" }
        return "resets in \(hours / 24)d \(hours % 24)h"
    }
}

struct Bar: View {
    let percent: Double
    /// OpenCode is using this bar's account, so a band of light travels along it.
    var active = false

    var body: some View {
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: percent > 0 ? max(4, box.size.width * min(percent, 100) / 100) : 0)
            }
            .modifier(Sweep(active: active, size: box.size))
        }
        .frame(height: 6)
    }

    /// Orange from 80%, and red once the limit is reached and the plugin skips the account.
    private var color: Color {
        if percent >= 100 { return .red }
        if percent >= 80 { return .orange }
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
