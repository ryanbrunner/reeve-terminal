import ReeveKit
import SwiftUI

/// A steward opened in place of the board: the bar above its terminal, naming its
/// lane and saying what it is doing or needs.
struct StewardHeader: View {
    @EnvironmentObject var board: Board
    let card: Card
    let lane: Lane

    var body: some View {
        let reading = board.stewardReading(lane)
        let paused = lane.managed?.paused == true
        HStack(spacing: 10) {
            Button {
                board.dismissOpenCard()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text("Board").font(.geist(13, .medium))
                    Text("⌘B").font(.mono(11)).foregroundStyle(Theme.muted)
                }
                .foregroundStyle(Theme.textSoft)
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("Back to the board (⌘B). The steward keeps running.")
            Text("◆").font(.system(size: 10)).foregroundStyle(Theme.sky500)
            Text(lane.name)
                .font(.geist(13, .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            SectionLabel(text: "Steward")
            if let reading {
                Text(reading.line)
                    .font(.geist(12))
                    .foregroundStyle(reading.state == .needsYou ? Theme.amber100.opacity(0.85) : Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(paused ? "Resume" : "Pause") { board.setPaused(lane.id, !paused) }
                .buttonStyle(SecondaryButtonStyle(height: 24))
                .help(paused ? "Let the steward file and start cards again, and tell it what happened meanwhile"
                    : "Its cards keep running, but it files and starts nothing until you resume it")
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Theme.panel)
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Rectangle().fill(Theme.edge).frame(height: 1)
                if card.activity == .running { RunningRail() }
            }
        }
    }
}

/// Beside the steward's terminal: the lane's brief. The goal and when it's
/// done, the plan with each step's card, what the steward did and why, and
/// the rules it keeps.
struct StewardPanel: View {
    @EnvironmentObject var board: Board
    let lane: Lane

    var body: some View {
        if let managed = lane.managed {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    section("Goal", edit: true) {
                        Text(managed.goal)
                            .font(.geist(13))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        SectionLabel(text: managed.ongoing ? "Ongoing" : "Done when").padding(.top, 4)
                        Text(managed.doneWhen ?? "No finish line: Reeve keeps the goal true")
                            .font(.geist(13))
                            .foregroundStyle(Theme.textSoft)
                            .fixedSize(horizontal: false, vertical: true)
                        if managed.goalMet {
                            Label("Reeve says the goal is met", systemImage: "checkmark")
                                .font(.geist(12))
                                .foregroundStyle(GlowTone.review.mark)
                        }
                    }
                    plan(managed)
                    section("What Reeve did") {
                        if managed.log.isEmpty {
                            Text("Nothing yet").font(.geist(12)).foregroundStyle(Theme.muted)
                        }
                        ForEach(Array(managed.log.prefix(20).enumerated()), id: \.offset) { _, entry in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(entry.at, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                                    .font(.mono(10))
                                    .foregroundStyle(Theme.muted)
                                    .frame(width: 52, alignment: .leading)
                                Text(entry.text)
                                    .font(.geist(12))
                                    .foregroundStyle(Theme.textSoft)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    section("Rules", edit: true) {
                        VStack(alignment: .leading, spacing: 4) {
                            rule(managed.autonomy == .propose ? "New cards go to Backlog for you to approve" : "Reeve starts its own cards")
                            if managed.drives {
                                rule("Drives its cards: answers their questions, approves their plans, pushes them on")
                            }
                            rule("At most \(managed.limit) card\(managed.limit == 1 ? "" : "s") in Design, Planning or In Progress at once")
                            rule("Wakes when " + wakes(managed))
                            rule(managed.ongoing ? "Keeps going: the goal never finishes" : "Stops and tells you once done holds")
                        }
                    }
                }
                .padding(12)
            }
            .background(Theme.ink)
        }
    }

    private func plan(_ managed: Steward) -> some View {
        let proposals = board.cards(inLane: lane.id).filter { $0.proposed == true }
        return section("Plan", note: "Reeve keeps this") {
            if managed.plan.isEmpty {
                Text("No plan yet").font(.geist(12)).foregroundStyle(Theme.muted)
            }
            ForEach(Array(managed.plan.enumerated()), id: \.offset) { index, step in
                PlanStepRow(index: index, step: step)
            }
            if !proposals.isEmpty {
                HStack(spacing: 6) {
                    Button("Approve \(proposals.count) card\(proposals.count == 1 ? "" : "s")") {
                        for card in proposals { board.approve(card.id) }
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 26))
                    .help("Let the steward start them as the lane has room")
                }
                .padding(.top, 4)
            }
        }
    }

    private func wakes(_ managed: Steward) -> String {
        let words = managed.wakeOn.map { wake -> String in
            switch wake {
            case .turnEnded: "a card ends a turn"
            case .merged: "a card merges"
            case .mainMerged: "anything merges to main"
            }
        }
        return words.isEmpty ? "you message it" : ListFormatter.localizedString(byJoining: words)
    }

    private func rule(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("·").foregroundStyle(Theme.muted)
            Text(text).font(.geist(12)).foregroundStyle(Theme.textSoft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section<Content: View>(_ title: String, note: String? = nil, edit: Bool = false,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel(text: title)
                if let note { Text(note).font(.geist(11)).foregroundStyle(Theme.muted) }
                Spacer()
                if edit {
                    Button("Edit") { board.laneSheet = LaneSheet(purpose: .edit(lane.id)) }
                        .buttonStyle(.plain)
                        .font(.mono(10))
                        .foregroundStyle(Theme.textSoft)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge))
                }
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
    }
}

/// A step of the plan: its number, its title (which opens its card), and
/// where its card is.
private struct PlanStepRow: View {
    @EnvironmentObject var board: Board
    let index: Int
    let step: Steward.Step

    var body: some View {
        let card = step.cardId.flatMap(board.card)
        let merged = card?.pullRequest?.state == .merged
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(index + 1)")
                .font(.mono(10))
                .foregroundStyle(Theme.muted)
                .frame(width: 14, alignment: .leading)
            if let card {
                Button { board.select(card.id) } label: {
                    Text(step.title)
                        .strikethrough(merged)
                        .foregroundStyle(merged ? Theme.muted : Theme.text)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .help("Open “\(step.title)”")
            } else {
                Text(step.title).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 6)
            status(card)
        }
        .font(.geist(12))
    }

    @ViewBuilder
    private func status(_ card: Card?) -> some View {
        if let card {
            if let pr = card.pullRequest, pr.state == .merged {
                Chip(text: "#\(pr.number) merged", color: pr.state.color, fill: pr.state.color.opacity(0.18))
            } else if card.proposed == true {
                Chip(text: board.blocker(of: card.id) == nil ? "to approve" : "to approve · waits",
                     color: GlowTone.input.mark, fill: GlowTone.input.glow.opacity(0.12))
            } else {
                Chip(text: card.stage.label)
            }
        } else if step.cardId != nil {
            Chip(text: "closed")
        } else {
            Text("not filed").font(.mono(10)).foregroundStyle(Theme.muted)
        }
    }
}
