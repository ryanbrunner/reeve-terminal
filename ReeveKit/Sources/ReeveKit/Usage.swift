import Foundation

/// What a card's Claude Code tells its status line, as Reeve's status line
/// command posts it. Only the fields the usage meter reads.
///
/// `rate_limits` comes only to a Claude subscription, and only once a
/// response has come back; `cost` is the session's own running total, and
/// starts again at nothing with `/clear` or a fresh process.
public struct StatusLinePayload: Decodable, Sendable {
    public let sessionId: String?
    public let cost: Cost?
    public let rateLimits: RateLimits?

    public struct Cost: Decodable, Sendable {
        public let totalCostUsd: Double?
        enum CodingKeys: String, CodingKey { case totalCostUsd = "total_cost_usd" }
    }

    public struct RateLimits: Decodable, Sendable {
        public let fiveHour: Window?
        public let sevenDay: Window?
        /// A plan with a cap on spend rather than on use.
        public let spendLimit: Window?
        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
            case spendLimit = "spend_limit"
        }
    }

    public struct Window: Decodable, Sendable {
        public let usedPercentage: Double?
        /// Unix seconds.
        public let resetsAt: Double?
        /// `spend_limit` only.
        public let usedUsd: Double?
        public let limitUsd: Double?
        public let period: String?
        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
            case resetsAt = "resets_at"
            case usedUsd = "used_usd"
            case limitUsd = "limit_usd"
            case period
        }
    }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case cost
        case rateLimits = "rate_limits"
    }

    public static func decode(_ data: Data) throws -> StatusLinePayload {
        try JSONDecoder().decode(StatusLinePayload.self, from: data)
    }
}

/// One of a subscription's limits: how much of it is used, and when it starts over.
public struct QuotaWindow: Codable, Equatable, Sendable {
    public var usedPercentage: Double
    public var resetsAt: Date?
    /// A spend limit's dollars, and its period: `monthly`.
    public var usedUsd: Double?
    public var limitUsd: Double?
    public var period: String?

    public init(usedPercentage: Double, resetsAt: Date?, usedUsd: Double? = nil, limitUsd: Double? = nil, period: String? = nil) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
        self.usedUsd = usedUsd
        self.limitUsd = limitUsd
        self.period = period
    }

    /// As it stands at `now`: once it has reset, nothing is used.
    public func used(at now: Date) -> Double {
        if let resetsAt, resetsAt <= now { return 0 }
        return max(0, usedPercentage)
    }

    public func tone(at now: Date) -> UsageTone { UsageTone(percent: used(at: now)) }
}

/// How close a limit is: quiet, then amber from 80%, then red at the limit.
public enum UsageTone: Equatable, Sendable {
    case normal, low, limit

    public init(percent: Double) {
        switch percent {
        case 100...: self = .limit
        case 80...: self = .low
        default: self = .normal
        }
    }
}

/// What Reeve knows of the person's Claude usage, from their cards' status
/// lines: the subscription's two limits as last read, or, without a
/// subscription, what the cards have spent, by day and by card. Kept in
/// `usage.json`, so the meter has something to say before the next reading.
public struct UsageLedger: Codable, Equatable, Sendable {
    public struct Quota: Codable, Equatable, Sendable {
        public var session: QuotaWindow?
        public var week: QuotaWindow?
        public var spend: QuotaWindow?
        public var readAt: Date
    }

    /// A day's spend, in total and by card.
    public struct Day: Codable, Equatable, Sendable {
        public var total: Double = 0
        public var byCard: [UUID: Double] = [:]
    }

    /// Each session's running total as last heard, so only what it adds is counted.
    struct Seen: Codable, Equatable, Sendable {
        var cost: Double
        var at: Date
    }

    public private(set) var quota: Quota?
    /// By `yyyy-MM-dd`, in the person's own time zone.
    public private(set) var days: [String: Day] = [:]
    var sessions: [String: Seen] = [:]

    public init() {}

    public enum Mode: Equatable, Sendable {
        /// Nothing heard yet.
        case unknown
        /// A subscription: its limits.
        case quota(Quota)
        /// Paid by use: what the cards have spent.
        case spend
    }

    /// A subscription, once one has been heard of; else spend, once there is some.
    public var mode: Mode {
        if let quota { return .quota(quota) }
        return days.isEmpty ? .unknown : .spend
    }

    /// Takes in one status line report from a card's session.
    public mutating func record(_ payload: StatusLinePayload, cardId: UUID, at now: Date = Date(), calendar: Calendar = .current) {
        if let limits = payload.rateLimits {
            func window(_ w: StatusLinePayload.Window?) -> QuotaWindow? {
                guard let w, let used = w.usedPercentage else { return nil }
                return QuotaWindow(usedPercentage: used, resetsAt: w.resetsAt.map { Date(timeIntervalSince1970: $0) },
                                   usedUsd: w.usedUsd, limitUsd: w.limitUsd, period: w.period)
            }
            let session = window(limits.fiveHour), week = window(limits.sevenDay), spend = window(limits.spendLimit)
            if session != nil || week != nil || spend != nil {
                quota = Quota(session: session, week: week, spend: spend, readAt: now)
                // A plan's limits are what it is measured by: nothing to add up.
                return
            }
        }
        guard let session = payload.sessionId, let total = payload.cost?.totalCostUsd else { return }
        // A session picked up again in a new process starts its total over.
        let before = sessions[session].map { $0.cost <= total ? $0.cost : 0 } ?? 0
        sessions[session] = Seen(cost: total, at: now)
        let added = total - before
        guard added > 0 else { return }
        let key = Self.dayKey(now, calendar)
        days[key, default: Day()].total += added
        days[key, default: Day()].byCard[cardId, default: 0] += added
        prune(now: now, calendar: calendar)
    }

    /// Spend over the `count` days to `now`, today included.
    public func spend(days count: Int, to now: Date = Date(), calendar: Calendar = .current) -> Double {
        (0..<count).reduce(0) { sum, back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { return sum }
            return sum + (days[Self.dayKey(day, calendar)]?.total ?? 0)
        }
    }

    public func spendThisMonth(to now: Date = Date(), calendar: Calendar = .current) -> Double {
        let month = calendar.dateComponents([.year, .month], from: now)
        return days.reduce(0) { sum, entry in
            guard let date = Self.date(entry.key, calendar),
                  calendar.dateComponents([.year, .month], from: date) == month else { return sum }
            return sum + entry.value.total
        }
    }

    public func today(_ now: Date = Date(), calendar: Calendar = .current) -> Day {
        days[Self.dayKey(now, calendar)] ?? Day()
    }

    /// Keeps the days a month view needs, and sessions heard from this week.
    private mutating func prune(now: Date, calendar: Calendar) {
        guard let cutoff = calendar.date(byAdding: .day, value: -40, to: now) else { return }
        days = days.filter { key, _ in Self.date(key, calendar).map { $0 >= cutoff } ?? false }
        let staleSession = now.addingTimeInterval(-7 * 24 * 3600)
        sessions = sessions.filter { $0.value.at >= staleSession }
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String, _ calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func url(in dataDir: URL) -> URL {
        dataDir.appendingPathComponent("usage.json")
    }

    public static func load(dataDir: URL) -> UsageLedger {
        guard let data = try? Data(contentsOf: url(in: dataDir)) else { return UsageLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(UsageLedger.self, from: data)) ?? UsageLedger()
    }

    public func save(dataDir: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: Self.url(in: dataDir), options: .atomic)
    }
}

/// Money as the board shows it: three decimals under ten dollars, as a run's
/// cost is, then cents.
public func formatUSD(_ amount: Double) -> String {
    amount < 10 ? String(format: "$%.3f", amount) : String(format: "$%.2f", amount)
}
