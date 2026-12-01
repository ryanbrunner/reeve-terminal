import Foundation

/// A managed lane's brief, and its steward's bookkeeping.
///
/// The steward is a card of its own (`Card.stewardOf`): a long-lived `claude`
/// in the lane's repo, whose only tool is `reeve`. It never writes code. It
/// works toward the goal by filing cards in its lane, ordering them with
/// `--wait-on` and starting them within `limit`, and Reeve wakes it with a
/// message when a card in the lane ends a turn or merges.
public struct Steward: Codable, Equatable, Hashable, Sendable {
    /// Who starts the cards the steward files.
    public enum Autonomy: String, Codable, CaseIterable, Sendable {
        /// They wait in Backlog for a person to approve or dismiss; the steward
        /// starts approved ones.
        case propose
        /// The steward starts them itself.
        case start
    }

    /// What wakes the steward.
    public enum Wake: String, Codable, CaseIterable, Sendable {
        /// A card in the lane ends a turn.
        case turnEnded = "turn_ended"
        /// A card in the lane's pull request merges.
        case merged
        /// Anything lands on the repo's main branch.
        case mainMerged = "main_merged"
    }

    /// A step of the steward's plan: a card's title, or work not filed yet.
    public struct Step: Codable, Equatable, Hashable, Sendable {
        public var title: String
        /// The card that does it, once there is one.
        public var cardId: UUID?

        public init(title: String, cardId: UUID? = nil) {
            self.title = title
            self.cardId = cardId
        }
    }

    /// One thing the steward did, and why.
    public struct Entry: Codable, Equatable, Hashable, Sendable {
        public var at: Date
        public var text: String

        public init(at: Date = Date(), text: String) {
            self.at = at
            self.text = text
        }
    }

    public var goal: String
    /// What has to hold for the goal to be met. Nil for an ongoing goal,
    /// which has no finish line.
    public var doneWhen: String?
    public var autonomy: Autonomy
    /// How many of the lane's cards may be in Design, Planning or In Progress at once.
    public var limit: Int
    public var wakeOn: [Wake]
    /// The steward's card.
    public var stewardId: UUID
    /// The repo the steward reads and files cards in.
    public var repoPath: String
    /// A person paused it: its cards keep running, but it files and starts
    /// nothing, and what would wake it waits in `inbox`.
    public var paused: Bool
    /// The steward said "done when" holds.
    public var goalMet: Bool
    public var plan: [Step]
    /// Newest first, at most `logLimit`.
    public var log: [Entry]
    /// What happened in the lane since the steward last heard, waiting for
    /// it to be free to hear it.
    public var inbox: [String]
    /// The repo's main branch as last seen, so a merge to it can wake the steward.
    public var mainHead: String?

    public static let defaultLimit = 2
    public static let defaultWakeOn: [Wake] = [.turnEnded, .merged]
    public static let logLimit = 50
    /// The columns a card is working in, which `limit` counts.
    public static let workingStages: Set<Stage> = [.design, .planning, .inProgress]

    public init(goal: String, doneWhen: String? = nil, autonomy: Autonomy = .propose, limit: Int = defaultLimit,
                wakeOn: [Wake] = defaultWakeOn, stewardId: UUID = UUID(), repoPath: String) {
        self.goal = goal
        self.doneWhen = doneWhen
        self.autonomy = autonomy
        self.limit = limit
        self.wakeOn = wakeOn
        self.stewardId = stewardId
        self.repoPath = repoPath
        paused = false
        goalMet = false
        plan = []
        log = []
        inbox = []
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goal = try c.decode(String.self, forKey: .goal)
        doneWhen = try c.decodeIfPresent(String.self, forKey: .doneWhen)
        autonomy = try c.decodeIfPresent(Autonomy.self, forKey: .autonomy) ?? .propose
        limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? Self.defaultLimit
        wakeOn = try c.decodeIfPresent([Wake].self, forKey: .wakeOn) ?? Self.defaultWakeOn
        stewardId = try c.decode(UUID.self, forKey: .stewardId)
        repoPath = try c.decode(String.self, forKey: .repoPath)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        goalMet = try c.decodeIfPresent(Bool.self, forKey: .goalMet) ?? false
        plan = try c.decodeIfPresent([Step].self, forKey: .plan) ?? []
        log = try c.decodeIfPresent([Entry].self, forKey: .log) ?? []
        inbox = try c.decodeIfPresent([String].self, forKey: .inbox) ?? []
        mainHead = try c.decodeIfPresent(String.self, forKey: .mainHead)
    }

    public var ongoing: Bool { doneWhen == nil }

    public func wakes(on event: Wake) -> Bool { wakeOn.contains(event) }

    /// Records what the steward did, newest first.
    public mutating func note(_ text: String, at date: Date = Date()) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        log.insert(Entry(at: date, text: text), at: 0)
        if log.count > Self.logLimit { log.removeLast(log.count - Self.logLimit) }
    }

    /// The plan from step titles, each linked to the lane card of that title
    /// when there is one.
    public static func plan(_ titles: [String], cards: [Card]) -> [Step] {
        titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map { title in
            let match = cards.first { $0.title.caseInsensitiveCompare(title) == .orderedSame }
            return Step(title: title, cardId: match?.id)
        }
    }

    /// The lane's cards working right now, which `limit` counts: started, and
    /// in Design, Planning or In Progress.
    public static func working(_ cards: [Card]) -> [Card] {
        cards.filter { $0.queued != true && !$0.isSteward && workingStages.contains($0.stage) }
    }
}

// MARK: The lane header

/// What a managed lane's header says about its steward. First match wins, in
/// the order of the cases.
public enum StewardState: String, Codable, Sendable {
    /// A person paused it.
    case paused
    /// Its session exited with an error.
    case stopped
    /// Cards wait for approval, or the steward is asking something.
    case needsYou = "needs_you"
    /// "Done when" holds.
    case goalMet = "goal_met"
    /// Woken, and deciding what next.
    case working
    /// Its cards are working; nothing to decide until one ends a turn or merges.
    case waiting
    /// Nothing is happening in the lane.
    case idle
}

public struct StewardReading: Codable, Equatable, Sendable {
    public var state: StewardState
    /// The header's words: "2 cards to approve", "Waiting on 1 card".
    public var line: String
    /// Cards waiting for a person to approve them.
    public var proposals: Int
    /// Cards in Design, Planning or In Progress.
    public var working: Int

    public init(state: StewardState, line: String, proposals: Int, working: Int) {
        self.state = state
        self.line = line
        self.proposals = proposals
        self.working = working
    }

    /// How the steward stands. `session` is the steward's card; `cards` the lane's.
    public static func of(_ steward: Steward, session: Card?, cards: [Card]) -> StewardReading {
        let cards = cards.filter { !$0.isSteward }
        let proposals = cards.filter { $0.proposed == true }.count
        let working = Steward.working(cards).count
        let busy = cards.filter { $0.activity == .running || $0.activity == .waiting }.count
        func reading(_ state: StewardState, _ line: String) -> StewardReading {
            StewardReading(state: state, line: line, proposals: proposals, working: working)
        }
        if steward.paused { return reading(.paused, "Paused") }
        guard let session, session.activity != .error else { return reading(.stopped, "Steward stopped") }
        if session.activity == .needsInput {
            return reading(.needsYou, session.waitingOn.map { "Asks: \($0)" } ?? "Needs your answer")
        }
        if proposals > 0 { return reading(.needsYou, "\(plural(proposals, "card")) to approve") }
        if steward.goalMet { return reading(.goalMet, "Goal met: review and close the lane") }
        if session.activity == .running { return reading(.working, "Working out the next cards…") }
        if busy > 0 { return reading(.waiting, "Waiting on \(plural(busy, "card"))") }
        return reading(.idle, cards.isEmpty ? "No cards yet" : "Nothing running")
    }
}

func plural(_ n: Int, _ noun: String) -> String {
    "\(n) \(noun)\(n == 1 ? "" : "s")"
}

// MARK: What the steward may do

extension Steward {
    /// What a steward asks the board to do to a card.
    public enum Action: Equatable, Sendable {
        /// Start a backlog card, by moving it to `stage` or running it.
        case start
        /// Move a card to `lane`, or within its own when nil.
        case move(lane: UUID?)
        /// Put a started card in another column: never a steward's to do,
        /// since a card's column follows its session, and a person's drag.
        case restage
        case reply
        case edit
        case close
    }

    /// Why the steward of `laneId` may not do `action` to `card`, or nil when
    /// it may. `cards` are the lane's. A person's own requests never come here.
    public static func refusal(_ action: Action, card: Card, cardLane: UUID, steward: Steward, laneId: UUID,
                               laneName: String, cards: [Card]) -> APIError? {
        if card.isSteward { return APIError("that's a steward, not a card") }
        guard cardLane == laneId else {
            return APIError("that card isn't in \(laneName)", detail: "a steward only works with the cards in its own lane")
        }
        if steward.paused {
            return APIError("\(laneName) is paused", detail: "the person paused its steward; nothing more until they resume it")
        }
        switch action {
        case .close:
            return APIError("a steward can't close cards", detail: "say why it should go with `reeve lane note`, and the person can close it")
        case .move(let lane?) where lane != laneId:
            return APIError("a steward keeps its cards in its own lane", detail: laneName)
        case .restage:
            return APIError("a steward only starts cards; their columns follow their sessions",
                            detail: "to move one on, ask it with `reeve card reply` (to open a pull request, say); Release comes with a pull request")
        case .start:
            if card.proposed == true {
                return APIError("it's waiting for the person to approve it", detail: "start it once they have; Reeve tells you when they do")
            }
            let others = working(cards).filter { $0.id != card.id }
            if others.count >= steward.limit {
                return APIError("\(laneName) already has \(plural(others.count, "card")) working, its limit",
                                detail: "start it once one moves on to Testing or Release; Reeve tells you when one does")
            }
            return nil
        default:
            return nil
        }
    }
}

// MARK: What the steward is told

extension Steward {
    /// The message that wakes the steward: what happened in its lane since it
    /// last heard, oldest first.
    public static func wakeMessage(_ events: [String]) -> String {
        guard events.count > 1 else { return "[Reeve] " + (events.first ?? "Check on the lane.") }
        return "[Reeve] Since your last turn:\n" + events.map { "- \($0)" }.joined(separator: "\n")
    }

    /// A steward's first prompt.
    public static func openingPrompt(laneName: String, hasCards: Bool) -> String {
        hasCards
            ? "[Reeve] You now run \(laneName). Read the board and the cards already in the lane, then plan the rest of the way to the goal."
            : "[Reeve] You now run \(laneName). Read the board, then plan the first cards toward the goal."
    }

    /// The steward's `claude` arguments, after the ones every card gets:
    /// Bash is its only tool and `reeve` the only command it may run, as for
    /// the command bar, with the lane's brief added to its system prompt. On
    /// every start, so a resumed steward still has them and a changed brief
    /// takes. None of the person's settings, so their permission rules can't
    /// let anything else through; Reeve's hooks come in with `--settings`,
    /// which still loads.
    public static func arguments(laneName: String, steward: Steward) -> [String] {
        ["--tools", "Bash",
         "--allowedTools"] + CommandBar.allowed + ["--disallowedTools"] + CommandBar.denied + [
         "--permission-mode", "dontAsk",
         "--setting-sources", "",
         "--strict-mcp-config",
         "--append-system-prompt", systemPrompt(laneName: laneName, steward: steward)]
    }

    public static func systemPrompt(laneName: String, steward: Steward) -> String {
        let lane = Launch.shellQuote(laneName)
        let done = steward.doneWhen.map { "Done when: \($0)" }
            ?? "This goal is ongoing: there is no finish line. Keep it true, and file cards whenever it slips."
        let starting = steward.autonomy == .propose
            ? "New cards wait in Backlog for the person to approve; never try to start one they haven't. Once one is approved, start it with `reeve card move <card> planning` (or `design`, or `in-progress` for small, clear work) when the lane has room."
            : "Start cards yourself with `reeve card move <card> planning` (or `design`, or `in-progress` for small, clear work) when the lane has room."
        let finish = steward.ongoing
            ? "- The goal never finishes. When nothing needs doing, end your turn and wait."
            : "- When \"done when\" holds, run `reeve lane done`, say so, and stop filing cards."
        return """
        You are the steward of \(laneName), a managed swimlane on Reeve, a macOS kanban board of Claude Code sessions. Each card is a Claude Code session working in its own worktree of a repo; its column follows the session: backlog, design, planning, in_progress, testing, release.

        The goal: \(steward.goal)
        \(done)
        The repo: \(steward.repoPath)

        You don't write code or read files yourself; the cards do the work. You run the lane with the `reeve` command line, through the Bash tool. It is the only command you can run: one `reeve` command per call, with no pipes, `&&` or other programs. --force is refused.

        \(CLIUsage.text)

        How to run the lane:
        - Start every turn by reading where things stand: `reeve lane show --json` and `reeve board --lane \(lane) --json`. Never guess.
        - Break the goal into cards a session can finish in one sitting. File each with `reeve card add "<2 to 6 word title>" --prompt "<what to do, and how to know it's done>" --mode backlog`. They land in this lane, in the repo.
        - \(starting)
        - At most \(steward.limit) of the lane's cards may be in design, planning or in progress at once; Reeve refuses more.
        - When a card needs another to land first, say so: `reeve card edit <card> --wait-on <other>`.
        - Once started, a card's column follows its session: you can't move it. When one is in Testing and its work does what its prompt asked, ask it to open a pull request with `reeve card reply <card> "<what to do>"`; it goes to Release with the pull request. Merging is the person's call.
        - Keep the plan current with `reeve lane plan "<step>" "<step>" …`, in order, each step a card's title or work not filed yet. Whenever you add, start or reorder cards, say what you did and why in one line with `reeve lane note "<what, and why>"`.
        - A card that asks something in text: answer with `reeve card reply <card> "<answer>"` only when the goal or the person has already settled it; otherwise leave it for the person. Never answer a dialog.
        - You can't close cards, or touch cards outside this lane.
        \(finish)
        - Then end your turn. Reeve wakes you with a message starting "[Reeve]" when a card in the lane ends a turn or merges, or the person approves, moves or closes one.

        Keep replies short: what you did, and what you're waiting on.
        """
    }
}
