import Foundation

/// Which accounts OpenCode is sending requests to right now. The Claude Agent plugin writes one file per OpenCode
/// process, listing its running requests per account folder.
@MainActor
final class Activity: ObservableObject {
    /// Running requests by account folder; the usual login is ~/.claude.
    @Published private(set) var requests: [String: Int] = [:]
    /// Moves while requests run, for the menu bar's animation. 0 to 1.
    @Published private(set) var phase: Double = 0

    private let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/opencode-claude-agent/activity")
    private var animation: Timer?

    init() {
        read()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in self.read() }
        }
    }

    var any: Bool { !requests.isEmpty }

    /// Only Claude accounts are counted: the plugin sees no other provider's requests.
    func count(_ account: Account) -> Int { account.isClaude ? requests[Self.key(account)] ?? 0 : 0 }

    static func key(_ account: Account) -> String {
        account.dir ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
    }

    private func read() {
        var total: [String: Int] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data)
            else { continue }
            // A process that stopped without cleaning up leaves its file behind.
            guard kill(entry.pid, 0) == 0 || errno == EPERM else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            for (dir, count) in entry.accounts where count > 0 { total[dir, default: 0] += count }
        }
        if total != requests { requests = total }
        animate(!total.isEmpty)
    }

    private func animate(_ on: Bool) {
        if !on {
            animation?.invalidate()
            animation = nil
            if phase != 0 { phase = 0 }
            return
        }
        guard animation == nil else { return }
        animation = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { _ in
            Task { @MainActor in self.phase = (self.phase + 1.0 / 24).truncatingRemainder(dividingBy: 1) }
        }
    }

    private struct Entry: Decodable {
        let pid: Int32
        let accounts: [String: Int]
    }
}
