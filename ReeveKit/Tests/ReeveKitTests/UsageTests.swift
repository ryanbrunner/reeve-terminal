import Foundation
import Testing
@testable import ReeveKit

private let toronto: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Toronto")!
    return calendar
}()

private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    toronto.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

private func payload(_ json: String) throws -> StatusLinePayload {
    try StatusLinePayload.decode(Data(json.utf8))
}

private func spent(_ session: String, _ cost: Double) throws -> StatusLinePayload {
    try payload(#"{"session_id":"\#(session)","cost":{"total_cost_usd":\#(cost)}}"#)
}

@Suite struct UsageTests {
    let card = UUID()
    let other = UUID()

    @Test func aSubscriptionReportsItsLimits() throws {
        var ledger = UsageLedger()
        let now = at(2026, 12, 2)
        ledger.record(try payload("""
            {"session_id":"a","cost":{"total_cost_usd":3.2},
             "rate_limits":{"five_hour":{"used_percentage":62.5,"resets_at":1796227200},
                            "seven_day":{"used_percentage":38,"resets_at":1796400000}}}
            """), cardId: card, at: now, calendar: toronto)
        guard case .quota(let quota) = ledger.mode else { Issue.record("not quota: \(ledger.mode)"); return }
        #expect(quota.session == QuotaWindow(usedPercentage: 62.5, resetsAt: Date(timeIntervalSince1970: 1796227200)))
        #expect(quota.week?.usedPercentage == 38)
        #expect(quota.readAt == now)
        // A subscription's cost is notional, so nothing is counted as spent.
        #expect(ledger.days.isEmpty)
    }

    @Test func aSpendLimitIsALimit() throws {
        var ledger = UsageLedger()
        ledger.record(try payload("""
            {"session_id":"a","cost":{"total_cost_usd":3.2},
             "rate_limits":{"spend_limit":{"used_percentage":62.8,"resets_at":1796227200,"used_usd":314.12,"limit_usd":500,"period":"monthly"}}}
            """), cardId: card, at: at(2026, 12, 2), calendar: toronto)
        guard case .quota(let quota) = ledger.mode else { Issue.record("not quota: \(ledger.mode)"); return }
        #expect(quota.session == nil && quota.week == nil)
        #expect(quota.spend?.usedUsd == 314.12)
        #expect(quota.spend?.limitUsd == 500)
        #expect(quota.spend?.period == "monthly")
        #expect(ledger.days.isEmpty)
    }

    @Test func emptyLimitsStillCountSpend() throws {
        var ledger = UsageLedger()
        ledger.record(try payload(#"{"session_id":"a","cost":{"total_cost_usd":0.5},"rate_limits":{}}"#), cardId: card, at: at(2026, 12, 2), calendar: toronto)
        #expect(ledger.mode == .spend)
    }

    @Test func nothingHeardIsUnknown() throws {
        var ledger = UsageLedger()
        #expect(ledger.mode == .unknown)
        // Before the first reply: no limits, no cost.
        ledger.record(try payload(#"{"session_id":"a","cost":{"total_cost_usd":0}}"#), cardId: card, at: at(2026, 12, 2), calendar: toronto)
        #expect(ledger.mode == .unknown)
    }

    @Test func spendCountsWhatEachSessionAdds() throws {
        var ledger = UsageLedger()
        let now = at(2026, 12, 2)
        ledger.record(try spent("a", 1.0), cardId: card, at: now, calendar: toronto)
        ledger.record(try spent("a", 1.5), cardId: card, at: now, calendar: toronto)
        ledger.record(try spent("a", 1.5), cardId: card, at: now, calendar: toronto)
        ledger.record(try spent("b", 0.25), cardId: other, at: now, calendar: toronto)
        #expect(ledger.mode == .spend)
        let today = ledger.today(now, calendar: toronto)
        #expect(today.total == 1.75)
        #expect(today.byCard == [card: 1.5, other: 0.25])
    }

    @Test func aSessionStartedOverCountsFromNothing() throws {
        var ledger = UsageLedger()
        let now = at(2026, 12, 2)
        ledger.record(try spent("a", 2.0), cardId: card, at: now, calendar: toronto)
        // Resumed in a new process: its total starts again.
        ledger.record(try spent("a", 0.5), cardId: card, at: now, calendar: toronto)
        #expect(ledger.today(now, calendar: toronto).total == 2.5)
    }

    @Test func spendIsByDayWeekAndMonth() throws {
        var ledger = UsageLedger()
        ledger.record(try spent("a", 1), cardId: card, at: at(2026, 11, 20), calendar: toronto)
        ledger.record(try spent("b", 2), cardId: card, at: at(2026, 11, 30), calendar: toronto)
        ledger.record(try spent("c", 4), cardId: card, at: at(2026, 12, 1), calendar: toronto)
        ledger.record(try spent("d", 8), cardId: card, at: at(2026, 12, 2), calendar: toronto)
        let now = at(2026, 12, 2, 18)
        #expect(ledger.today(now, calendar: toronto).total == 8)
        #expect(ledger.spend(days: 7, to: now, calendar: toronto) == 14)
        #expect(ledger.spendThisMonth(to: now, calendar: toronto) == 12)
    }

    @Test func oldDaysAreDropped() throws {
        var ledger = UsageLedger()
        ledger.record(try spent("a", 1), cardId: card, at: at(2026, 9, 1), calendar: toronto)
        ledger.record(try spent("b", 1), cardId: card, at: at(2026, 12, 2), calendar: toronto)
        #expect(ledger.days.keys.sorted() == ["2026-12-02"])
        #expect(ledger.sessions.keys.sorted() == ["b"])
    }

    @Test func aLimitThatHasResetIsUnused() {
        let resets = at(2026, 12, 2, 15)
        let window = QuotaWindow(usedPercentage: 91, resetsAt: resets)
        #expect(window.used(at: at(2026, 12, 2, 14)) == 91)
        #expect(window.tone(at: at(2026, 12, 2, 14)) == .low)
        #expect(window.used(at: at(2026, 12, 2, 16)) == 0)
        #expect(window.tone(at: at(2026, 12, 2, 16)) == .normal)
    }

    @Test func tones() {
        #expect(UsageTone(percent: 0) == .normal)
        #expect(UsageTone(percent: 79.9) == .normal)
        #expect(UsageTone(percent: 80) == .low)
        #expect(UsageTone(percent: 100) == .limit)
        #expect(UsageTone(percent: 112) == .limit)
    }

    @Test func roundTrips() throws {
        var ledger = UsageLedger()
        ledger.record(try spent("a", 1.25), cardId: card, at: at(2026, 12, 2), calendar: toronto)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        ledger.save(dataDir: dir)
        #expect(UsageLedger.load(dataDir: dir) == ledger)
    }

    @Test func money() {
        #expect(formatUSD(0.042) == "$0.042")
        #expect(formatUSD(4.2181) == "$4.218")
        #expect(formatUSD(118.4) == "$118.40")
    }

    @Test func theStatusLineReportsAndRunsTheirs() throws {
        let settings = try JSONSerialization.jsonObject(with: Data(Launch.hookSettings().utf8)) as! [String: Any]
        let line = settings["statusLine"] as! [String: Any]
        #expect(line["type"] as? String == "command")
        let command = line["command"] as! String
        #expect(command.contains("/statusline/$REEVE_CARD_ID"))
        #expect(command.contains("$REEVE_USER_STATUSLINE"))
    }

    @Test func theirStatusLineIsTheNearestSettings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home"), project = root.appendingPathComponent("project")
        defer { try? FileManager.default.removeItem(at: root) }
        for dir in [home, project] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        }
        #expect(Launch.userStatusLine(cwd: project.path, home: home.path) == nil)
        try Data(#"{"statusLine":{"type":"command","command":"mine"}}"#.utf8).write(to: home.appendingPathComponent(".claude/settings.json"))
        #expect(Launch.userStatusLine(cwd: project.path, home: home.path) == "mine")
        try Data(#"{"statusLine":{"type":"command","command":"project"}}"#.utf8).write(to: project.appendingPathComponent(".claude/settings.json"))
        #expect(Launch.userStatusLine(cwd: project.path, home: home.path) == "project")
    }
}
