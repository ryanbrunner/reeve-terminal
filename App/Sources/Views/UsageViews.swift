import ReeveKit
import SwiftUI

/// The header's usage meter: a subscription's two limits, or, paid by use,
/// what the cards have spent. Clicked, it opens the detail.
struct UsageMeter: View {
    enum Size {
        /// Both limits, each a bar and a number.
        case full
        /// Only the limit closest to running out.
        case single
        /// That limit's number, no bar.
        case number
    }

    @EnvironmentObject var board: Board
    let usage: UsageLedger
    let size: Size

    var body: some View {
        // Once a minute, so a limit that has reset reads as reset.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Button { board.showingUsage.toggle() } label: {
                label(at: context.date)
                    .font(.mono(11))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(limitReached(at: context.date) ? GlowTone.error.fill : Theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(limitReached(at: context.date) ? GlowTone.error.border : Theme.edgeStrong))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken(at: context.date))
            .popover(isPresented: $board.showingUsage, arrowEdge: .bottom) {
                UsageDetail(usage: usage, now: context.date)
                    .environmentObject(board)
            }
        }
    }

    private func limitReached(at now: Date) -> Bool {
        guard case .quota(let quota) = usage.mode else { return false }
        return [quota.session, quota.week, quota.spend].contains { $0?.tone(at: now) == .limit }
    }

    @ViewBuilder
    private func label(at now: Date) -> some View {
        switch usage.mode {
        case .unknown:
            HStack(spacing: 8) {
                Text("usage")
                Text("—")
            }
        case .spend:
            HStack(spacing: 8) {
                Text("today")
                Text(formatUSD(usage.today(now).total)).fontWeight(.medium).foregroundStyle(Theme.text)
                if size == .full {
                    Divider().frame(height: 12)
                    Text("\(formatUSD(usage.spendThisMonth(to: now))) mo")
                }
            }
        case .quota(let quota):
            let limits = [("5h", "Session", quota.session), ("wk", "Weekly", quota.week), ("spend", "Spend", quota.spend)].compactMap { short, name, w in w.map { (short, name, $0) } }
            if let hit = limits.first(where: { $0.2.tone(at: now) == .limit }) {
                // The reset time is the whole message.
                HStack(spacing: 8) {
                    Circle().fill(GlowTone.error.mark).frame(width: 6, height: 6)
                    if size != .number {
                        Text("\(hit.1) limit").fontWeight(.medium).foregroundStyle(GlowTone.error.mark)
                    }
                    if let resets = hit.2.resetsAt { Text("resets \(UsageFormat.reset(resets, now: now))") }
                }
            } else {
                let closest = limits.max { $0.2.used(at: now) < $1.2.used(at: now) }
                let shown = size == .full ? limits : closest.map { [$0] } ?? []
                HStack(spacing: 10) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, limit in
                        if index > 0 { Divider().frame(height: 12) }
                        QuotaLabel(short: limit.0, window: limit.2, now: now, bar: size != .number)
                    }
                    // Running low: say when it eases.
                    if size == .full, let low = limits.first(where: { $0.2.tone(at: now) == .low }), let resets = low.2.resetsAt {
                        Divider().frame(height: 12)
                        Text("resets \(UsageFormat.reset(resets, now: now))")
                    }
                }
            }
        }
    }

    private func spoken(at now: Date) -> String {
        switch usage.mode {
        case .unknown: return "Claude usage not available yet"
        case .spend: return "Claude spend today \(formatUSD(usage.today(now).total))"
        case .quota(let quota):
            let parts = [("session", quota.session), ("week", quota.week), ("spend limit", quota.spend)].compactMap { name, w in
                w.map { "\(name) \(Int($0.used(at: now).rounded())) percent" }
            }
            return "Claude usage: " + parts.joined(separator: ", ")
        }
    }
}

/// "5h ▬ 62%": a limit's name, its bar and how much of it is used.
private struct QuotaLabel: View {
    let short: String
    let window: QuotaWindow
    let now: Date
    var bar = true

    var body: some View {
        let used = window.used(at: now)
        HStack(spacing: 6) {
            Text(short)
            if bar { UsageBar(percent: used, tone: window.tone(at: now), width: 40, height: 4) }
            Text(UsageFormat.amount(window, used: used)).fontWeight(.medium).foregroundStyle(UsageFormat.text(window.tone(at: now)))
        }
    }
}

private struct UsageBar: View {
    let percent: Double
    let tone: UsageTone
    var width: CGFloat? = nil
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.edge)
                Rectangle().fill(UsageFormat.bar(tone))
                    .frame(width: geo.size.width * min(1, max(0, percent / 100)))
            }
            .clipShape(Capsule())
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

/// The popover: each limit with when it resets, or the spend by period and by card.
private struct UsageDetail: View {
    @EnvironmentObject var board: Board
    let usage: UsageLedger
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionLabel(text: usage.mode == .spend ? "Claude spend" : "Claude usage")
                Spacer()
                if usage.mode == .spend { Chip(text: "API") }
            }
            switch usage.mode {
            case .unknown:
                Text("Reeve reads usage from your cards' Claude sessions. It shows up here after a card's first reply.")
                    .font(.geist(13))
                    .foregroundStyle(Theme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            case .quota(let quota):
                if let session = quota.session { limit("Current session", session) }
                if let week = quota.week { limit("This week", week) }
                if let spend = quota.spend { limit(spend.period.map { "Spend limit · \($0)" } ?? "Spend limit", spend) }
                footer(running: true, updated: quota.readAt)
            case .spend:
                spend
                footer(running: false, updated: nil)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(Theme.panel)
    }

    private func limit(_ name: String, _ window: QuotaWindow) -> some View {
        let used = window.used(at: now)
        let tone = window.tone(at: now)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.geist(13)).foregroundStyle(Theme.text)
                Spacer()
                Text(window.limitUsd != nil ? UsageFormat.amount(window, used: used) : "\(Int(used.rounded()))% used").font(.mono(12, .medium)).foregroundStyle(UsageFormat.text(tone))
            }
            UsageBar(percent: used, tone: tone, height: 6)
            if let resets = window.resetsAt, resets > now {
                Text("Resets \(UsageFormat.reset(resets, now: now)) · in \(UsageFormat.countdown(resets.timeIntervalSince(now)))")
                    .font(.mono(11)).foregroundStyle(Theme.muted)
            }
        }
    }

    private var spend: some View {
        let today = usage.today(now)
        let ranked = today.byCard.sorted { $0.value > $1.value }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                figure("Today", today.total)
                figure("7 days", usage.spend(days: 7, to: now))
                figure("This month", usage.spendThisMonth(to: now))
            }
            if !ranked.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Today by card")
                    ForEach(ranked.prefix(3), id: \.key) { id, cost in
                        HStack(spacing: 8) {
                            Text(title(id)).font(.geist(13)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 8)
                            Text(formatUSD(cost)).font(.mono(11)).foregroundStyle(Theme.muted)
                        }
                    }
                    if ranked.count > 3 {
                        HStack {
                            Text("\(ranked.count - 3) more").font(.geist(13)).foregroundStyle(Theme.muted)
                            Spacer()
                            Text(formatUSD(ranked.dropFirst(3).reduce(0) { $0 + $1.value })).font(.mono(11)).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .padding(.top, 12)
                .overlay(alignment: .top) { Rectangle().fill(Theme.edge).frame(height: 1) }
            }
        }
    }

    private func figure(_ label: String, _ amount: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.mono(11)).foregroundStyle(Theme.muted)
            Text(formatUSD(amount)).font(.mono(14, .medium)).foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func title(_ id: UUID) -> String {
        if let card = board.cards.first(where: { $0.id == id }) ?? board.archive.first(where: { $0.id == id }) {
            return board.displayTitle(card)
        }
        return "Other sessions"
    }

    private func footer(running: Bool, updated: Date?) -> some View {
        HStack {
            if running {
                let count = board.cards.filter { $0.activity == .running }.count
                Text(count == 1 ? "1 card running now" : "\(count) cards running now")
            } else {
                Text("Spent by Reeve's cards")
            }
            Spacer()
            if let updated { Text("Updated \(UsageFormat.ago(now.timeIntervalSince(updated)))") }
        }
        .font(.mono(11))
        .foregroundStyle(Theme.muted)
        .padding(.top, 10)
        .overlay(alignment: .top) { Rectangle().fill(Theme.edge).frame(height: 1) }
    }
}

enum UsageFormat {
    static func bar(_ tone: UsageTone) -> Color {
        switch tone {
        case .normal: Theme.slate300
        case .low: GlowTone.input.mark
        case .limit: GlowTone.error.mark
        }
    }

    static func text(_ tone: UsageTone) -> Color {
        tone == .normal ? Theme.text : bar(tone)
    }

    /// "62%", or for a spend limit "$314.12 / $500".
    static func amount(_ window: QuotaWindow, used: Double) -> String {
        guard let limit = window.limitUsd else { return "\(Int(used.rounded()))%" }
        let spent = used == 0 ? 0 : window.usedUsd ?? limit * used / 100
        return "\(formatUSD(spent)) / \(limit.rounded() == limit ? "$\(Int(limit))" : formatUSD(limit))"
    }

    /// "3:40 PM" today, else "Mon 9:00 AM".
    static func reset(_ date: Date, now: Date) -> String {
        let style = Date.FormatStyle(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) || date.timeIntervalSince(now) < 12 * 3600 {
            return date.formatted(style)
        }
        return date.formatted(.dateTime.weekday(.abbreviated)) + " " + date.formatted(style)
    }

    /// "2 h 12 min", "3 d 4 h".
    static func countdown(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(interval / 60))
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h \(minutes % 60) min" }
        return "\(hours / 24) d \(hours % 24) h"
    }

    static func ago(_ interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        return hours < 24 ? "\(hours) h ago" : "\(hours / 24) d ago"
    }
}
