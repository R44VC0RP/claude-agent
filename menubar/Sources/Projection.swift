import Foundation

/// A group of limits that run out together: every Claude account's weekly limit for all models, or for one model
/// family such as Fable, or one ChatGPT window. Each account adds its own share.
struct Pool: Identifiable {
    struct Share {
        let account: Account
        /// Percent used of the limit that stops this account first, 0 to 100.
        let used: Double
        let resetsAt: Date?
    }

    let id: String
    let title: String
    let shares: [Share]
    /// Percent per hour across the whole pool, and whether it was measured or only estimated.
    let pace: Double?
    let measured: Bool
    let projection: Projection

    var left: Double { shares.reduce(0) { $0 + max(0, 100 - $1.used) } }
    var free: Int { shares.filter { $0.used < 100 }.count }
}

/// When a pool runs out at its current pace, given each account's resets.
struct Projection {
    /// When every account in the pool is at its limit, if that happens within a week.
    let runsOut: Date?
    /// When the first account comes back after that.
    let back: Date?
    /// The pool is out right now.
    let outNow: Bool
}

@MainActor
enum Pools {
    static let week: TimeInterval = 7 * 24 * 3600

    /// The pools to show: Claude's weekly limits for all models and for each model family, then each ChatGPT window.
    static func make(_ accounts: [Account], history: History) -> [Pool] {
        let claude = accounts.filter { $0.isClaude && $0.error == nil }
        var pools: [Pool] = []
        if !claude.isEmpty {
            let ids = Set(claude.flatMap { $0.limits.map { $0.id } })
            let families = ids.filter { $0.hasPrefix("model:") || $0 == "seven_day_opus" || $0 == "seven_day_sonnet" }
            for id in ["seven_day"] + families.sorted() {
                let named = claude.lazy.flatMap { $0.limits }.first { $0.id == id }
                let title = id == "seven_day" ? "All models" : (named.map { $0.label.replacingOccurrences(of: "Weekly ", with: "") } ?? id)
                let shares = claude.map { account -> Pool.Share in
                    let all = account.limits.first { $0.id == "seven_day" }
                    let own = id == "seven_day" ? all : account.limits.first { $0.id == id }
                    // A model family also stops when the account's limit for all models is reached.
                    let used = max(own?.percent ?? 0, all?.percent ?? 0)
                    let reset = [own?.resetsAt, all?.resetsAt].compactMap { $0 }.max()
                    return Pool.Share(account: account, used: used, resetsAt: reset)
                }
                pools.append(pool(id: "claude:" + id, title: title, shares: shares, limitID: id, accounts: claude, history: history))
            }
        }
        for account in accounts where account.provider == "openai" && account.error == nil {
            for limit in account.limits {
                let share = Pool.Share(account: account, used: limit.percent, resetsAt: limit.resetsAt)
                pools.append(pool(id: limit.id, title: limit.label, shares: [share], limitID: limit.id, accounts: [account], history: history))
            }
        }
        return pools
    }

    private static func pool(id: String, title: String, shares: [Pool.Share], limitID: String, accounts: [Account], history: History) -> Pool {
        let measured = history.pace(limitID: limitID, accounts: accounts.map { $0.id })
        let pace = measured ?? estimate(shares)
        return Pool(id: id, title: title, shares: shares, pace: pace, measured: measured != nil, projection: project(shares, pace: pace ?? 0))
    }

    /// Until there is an hour of history, each account's average since its window started.
    private static func estimate(_ shares: [Pool.Share]) -> Double? {
        let now = Date()
        let rates = shares.compactMap { share -> Double? in
            guard let reset = share.resetsAt else { return nil }
            let elapsed = (week - reset.timeIntervalSince(now)) / 3600
            return elapsed > 1 ? share.used / elapsed : nil
        }
        return rates.isEmpty ? nil : rates.reduce(0, +)
    }

    /// Steps through the coming week, using the account that resets first, as rotation would ideally do.
    static func project(_ shares: [Pool.Share], pace: Double, now: Date = Date()) -> Projection {
        var accounts = shares.map { (left: max(0, 100 - $0.used), reset: $0.resetsAt) }
        let outNow = accounts.allSatisfy { $0.left <= 0 }
        let step: TimeInterval = 15 * 60
        var time = now
        var runsOut: Date? = outNow ? now : nil
        // Run out within the week, and come back within the week after that.
        while time < now.addingTimeInterval(2 * week) {
            time = time.addingTimeInterval(step)
            for index in accounts.indices {
                guard let reset = accounts[index].reset, reset <= time else { continue }
                accounts[index].left = 100
                accounts[index].reset = reset.addingTimeInterval(week)
            }
            if let out = runsOut {
                if accounts.contains(where: { $0.left > 0 }) { return Projection(runsOut: out, back: time, outNow: outNow) }
                continue
            }
            var need = pace * step / 3600
            let order = accounts.indices.sorted { (accounts[$0].reset ?? .distantFuture) < (accounts[$1].reset ?? .distantFuture) }
            for index in order where need > 0 {
                let take = min(need, accounts[index].left)
                accounts[index].left -= take
                need -= take
            }
            if need > 0, time <= now.addingTimeInterval(week) { runsOut = time }
        }
        return Projection(runsOut: runsOut, back: nil, outNow: outNow)
    }
}

/// Every refresh's limits, kept for a day, to measure how fast each pool is being used.
@MainActor
final class History {
    private struct Sample: Codable {
        let at: Date
        /// "account|limit" to percent used and reset time.
        let values: [String: Value]
    }

    private struct Value: Codable {
        let percent: Double
        let resetsAt: Date?
    }

    private let file: URL
    private var samples: [Sample] = []

    init() {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude Limits")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("history.json")
        if let data = try? Data(contentsOf: file) {
            samples = (try? JSONDecoder().decode([Sample].self, from: data)) ?? []
        }
    }

    func record(_ accounts: [Account]) {
        var values: [String: Value] = [:]
        for account in accounts where account.error == nil {
            for limit in account.limits {
                values[account.id + "|" + limit.id] = Value(percent: limit.percent, resetsAt: limit.resetsAt)
            }
        }
        guard !values.isEmpty else { return }
        let now = Date()
        samples.append(Sample(at: now, values: values))
        samples.removeAll { now.timeIntervalSince($0.at) > 24 * 3600 }
        if let data = try? JSONEncoder().encode(samples) { try? data.write(to: file, options: .atomic) }
    }

    /// Percent per hour used across these accounts in the last six hours, counting only rises within one window so a
    /// reset does not count as use. Nil with less than an hour of samples.
    func pace(limitID: String, accounts: [String]) -> Double? {
        let now = Date()
        let recent = samples.filter { now.timeIntervalSince($0.at) <= 6 * 3600 }
        guard let first = recent.first, let last = recent.last else { return nil }
        let span = last.at.timeIntervalSince(first.at) / 3600
        guard span >= 1 else { return nil }
        var used = 0.0
        for (previous, next) in zip(recent, recent.dropFirst()) {
            for account in accounts {
                let key = account + "|" + limitID
                guard let a = previous.values[key], let b = next.values[key], a.resetsAt == b.resetsAt else { continue }
                used += max(0, b.percent - a.percent)
            }
        }
        return used / span
    }
}
