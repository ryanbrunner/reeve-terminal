import AppKit
import Combine
import ReeveKit
import SwiftUI

/// The board: every card, which one is open, and what keeps them up to date.
///
/// Cards learn what their session is doing from Claude Code's hooks, the
/// moment it happens. Their column follows from the same hooks — plan mode,
/// working, a turn that ended with changed code — and from whether the
/// branch has a pull request. A title and summary come from asking Claude
/// once each turn ends.
@MainActor
final class Board: ObservableObject {
    @Published private(set) var cards: [Card] = []
    /// Cards cleaned up once their pull requests merged, newest first. They
    /// have no session or worktree any more; this is only a record.
    @Published private(set) var archive: [Card] = []
    @Published var showingArchive = false
    /// The managed lane sheet, while it is up: a new lane, handing one to
    /// Reeve, or changing one's brief.
    @Published var laneSheet: LaneSheet?
    /// Work that starts itself on a cron schedule, each with its runs.
    @Published private(set) var schedules: [Schedule] = []
    @Published var showingSchedules = false
    /// The usage meter's detail, open under the header.
    @Published var showingUsage = false
    /// The swimlanes, top to bottom. Never empty.
    @Published private(set) var lanes: [Lane] = [Lane.starter()]
    /// The folders a new card can start in.
    @Published private(set) var repos: [Repo] = []
    /// The repo picked for the last new card, so a run of cards starts in
    /// the same one.
    @Published var pickedRepoId: UUID? {
        didSet { Preferences.store.set(pickedRepoId?.uuidString, forKey: "newCardRepo") }
    }
    /// The open card, in place of the board, if any. Opening one puts the
    /// new card page away.
    @Published var selectedId: UUID? {
        didSet {
            if selectedId != nil {
                newCard = nil
                composing = nil
            }
        }
    }
    /// The card just gone back from, ringed on the board for a moment so
    /// going back lands where you left.
    @Published private(set) var cameBackFrom: UUID?
    /// Cards whose terminal has a live `claude` in it.
    @Published private(set) var live: Set<UUID> = []
    /// Cards Claude is working out the column of right now.
    @Published private(set) var classifying: Set<UUID> = []
    /// Why the last classification of a card failed, until the next one works.
    @Published private(set) var classifyErrors: [UUID: String] = [:]
    /// What `claude` last set as each terminal's title. Published by hand,
    /// only when more than its spinner changes: that turns many times a
    /// second while Claude works, and would redraw everything watching the board.
    private(set) var terminalTitles: [UUID: String] = [:]
    /// Which tab each open card shows. Every card starts on its terminal.
    @Published private(set) var tabs: [UUID: CardTab] = [:]
    /// Cards with a plan nobody has looked at in the Plan tab yet.
    @Published private(set) var unseenPlans: Set<UUID> = []
    /// Cards with a design nobody has looked at in the Design tab yet.
    @Published private(set) var unseenDesigns: Set<UUID> = []
    /// Cards whose terminal has the plan dialog open: Claude asked for its
    /// plan to be approved, and nothing has happened since.
    @Published private(set) var planDialogs: Set<UUID> = []
    /// Cards whose plan a person approved from the Plan tab, while Reeve picks
    /// the option in the dialog and until Claude Code says it took.
    @Published private(set) var acceptingPlans: Set<UUID> = []
    /// Cards whose plan dialog VIBES MODE has pressed Enter on and not yet
    /// seen go: a key sent before the dialog drew is sent again.
    @Published private(set) var approvingPlans: Set<UUID> = []
    /// Cards whose plan dialog is being answered with the person's comments
    /// on the plan, while Reeve picks the option that takes them.
    @Published private(set) var answeringPlans: Set<UUID> = []
    /// Raised when a card showing its changes may have new ones, so the tab
    /// reads them again. Only for that card, so others' tool calls cost nothing.
    @Published private(set) var changeTicks: [UUID: Int] = [:]
    /// Where a new card is being named, inline on the board. Nil when none is.
    @Published var composing: NewCardSpot?
    /// The new card page, in place of the board, while a card is written
    /// there. Nil when it is put away.
    /// A card written there and put away unmade is kept, and the next ⌘N
    /// brings it back.
    @Published var newCard: NewCardDraft? {
        didSet { if newCard == nil, let oldValue, !oldValue.isBlank { unsentCard = oldValue } }
    }
    private var unsentCard: NewCardDraft?
    @Published private(set) var environment: ShellEnvironment?
    /// The person's Claude usage, from the cards' status lines: what the
    /// header's meter shows.
    @Published private(set) var usage: UsageLedger

    /// The board-wide VIBES MODE switch, and its tally since it was flipped.
    /// Nil is off.
    @Published private(set) var vibes: VibesLedger?
    /// What VIBES MODE skips and whether it merges.
    @Published var vibesOptions = VibesOptions() {
        didSet { save() }
    }
    /// The two seconds after the switch goes on, spent saying what came off.
    @Published private(set) var vibesArming = false
    /// What happened while you were out, said once when the switch goes off.
    @Published private(set) var vibesToast: String?
    /// Cards that shipped a moment ago: they get the stamp.
    @Published private(set) var justShipped: Set<UUID> = []
    /// Raised on every ship, so the board can shake, flash and pop each time.
    @Published private(set) var shipBeat = 0
    /// Columns something landed in a moment ago.
    @Published private(set) var hotStages: Set<Stage> = []

    let terminals = Terminals()
    let previews = Previews()
    /// Each card's Design tab: the design on show, in a Gloss session of its own.
    let designViews = Previews(sessionName: Gloss.designSession)
    /// The field above the board that runs a request through `reeve`.
    let commandBar = CommandBarRunner()
    /// Claude Code is showing a dialog on these cards — a permission prompt,
    /// a question, a plan to approve — so typing into them would answer it.
    private(set) var dialogOpen: Set<UUID> = []
    /// Cards sent a prompt that hasn't reached Claude yet. Their title can't
    /// say the turn was interrupted, because it hasn't started.
    private var awaitingPrompt: Set<UUID> = []
    /// Raised with each prompt sent, so only the latest one's timer acts.
    private var promptsSent: [UUID: Int] = [:]
    private var server: LocalServer?
    private var hookPort: UInt16?
    /// Raised by every prompt, so a classification that a newer turn has
    /// overtaken leaves the card's activity alone.
    private var turns: [UUID: Int] = [:]
    private var pendingClassify: [UUID: Task<Void, Never>] = [:]
    /// Cards whose pull requests are being looked up right now.
    @Published private(set) var findingPullRequests: Set<UUID> = []
    /// Cards whose pull request gh is merging right now.
    @Published private(set) var merging: Set<UUID> = []
    /// Why the last Merge didn't land, by card, in gh's words. Cleared by the next try.
    @Published private(set) var mergeErrors: [UUID: String] = [:]
    /// How many times in a row GitHub has answered `unknown` about a Release
    /// card's pull request since something other than a recheck looked.
    private var mergeableRechecks: [UUID: Int] = [:]
    private var restarting: Set<UUID> = []
    /// Backlog cards whose worktree is being made on the way to their first start.
    @Published private(set) var launching: Set<UUID> = []
    /// Cards waiting on a person because of a notification (a permission
    /// prompt, often a subagent's) rather than a question Claude asked.
    private var notifiedInput: Set<UUID> = []
    private var pendingRemovals: [WorktreeRemoval] = []
    /// Starts waiting on the shell environment or the hook port.
    private var waitingToStart: [(Card, String?)] = []
    /// Cards whose turn ended with a Stop, and nothing since. Not a card
    /// whose title says it stopped: that is also what a dialog looks like, and
    /// keys typed into one pick options.
    private var stopped: Set<UUID> = []
    /// Stopped cards that have been sorted since: the only ones VIBES MODE may
    /// type into, and it knows which column they are in.
    private var settled: Set<UUID> = []
    /// The question a stopped card's last message left, as the classifier
    /// read it. Not the card's: only a dialog makes a card wait on a person.
    /// VIBES MODE answers it, as it would have been answered in the terminal.
    private var leftQuestions: [UUID: String] = [:]
    /// Stopped cards read as done: by the classifier, or by Claude replying
    /// "Nothing left to do." as VIBES MODE asks. VIBES MODE closes them, if
    /// nothing in them changed, rather than push them on.
    private var leftDone: Set<UUID> = []
    /// What VIBES MODE last typed into each card, so its prompt is told apart
    /// from a person's when the hook reports it.
    private var vibesPrompts: [UUID: String] = [:]
    /// Repos VIBES MODE is asking what to build next, by path.
    private var thinking: Set<String> = []
    /// Backlog cards VIBES MODE couldn't start, left for a person rather than
    /// tried again on every sweep.
    private var vibesStartFailed: Set<UUID> = []
    /// Cards VIBES MODE has left alone because what they wait on hasn't
    /// merged, so the ledger says so once rather than at every sweep.
    private var vibesHeld: Set<UUID> = []
    /// The turn each lane card last told its steward about, so a turn sorted
    /// twice is heard once.
    private var toldTurns: [UUID: Int] = [:]
    /// What each card said at the end of its last turn, since launch: what a
    /// steward that drives it reads.
    private var lastMessages: [UUID: String] = [:]
    /// The question a card in a driven lane asked, sent to its steward
    /// instead, until its turn ends and the steward hears it.
    private var askedSteward: [UUID: String] = [:]
    /// Cards a steward was refused a reply to while the person had them open.
    private var heldForPerson: Set<UUID> = []
    /// Looks for schedules that have come due, from once the shell
    /// environment is in.
    private var scheduleTimer: Timer?
    private let dataDir: URL
    /// Where the board lives, which the command bar's `reeve` is pointed at.
    var dataDirectory: URL { dataDir }
    private let storeURL: URL
    /// Where each card's review goes to Claude and its replies come back.
    private let reviewsDir: URL

    init() {
        dataDir = DataDirectory.url()
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        storeURL = dataDir.appendingPathComponent("board.json")
        reviewsDir = dataDir.appendingPathComponent("reviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: reviewsDir, withIntermediateDirectories: true)
        usage = UsageLedger.load(dataDir: dataDir)
        pickedRepoId = Preferences.store.string(forKey: "newCardRepo").flatMap(UUID.init)
        load()

        terminals.onStateChange = { [weak self] id, running, exitCode in
            self?.processChanged(id, running: running, exitCode: exitCode)
        }
        terminals.onTitle = { [weak self] id, title in
            self?.titleChanged(id, title)
        }

        do {
            let server = try LocalServer(reviewsDir: reviewsDir.path)
            server.onReady = { [weak self, weak server] port in
                guard let self, let server else { return }
                self.hookPort = port
                // How `reeve` finds this app.
                do {
                    try ServerInfo(port: port, pid: ProcessInfo.processInfo.processIdentifier, token: server.token).write(dataDir: self.dataDir)
                } catch {
                    NSLog("Reeve: couldn't write server.json: \(error)")
                }
                self.drainStarts()
            }
            server.onEvent = { [weak self] id, body, reply in self?.receive(id, body, reply: reply) }
            server.onStatusLine = { [weak self] id, body in self?.receiveStatusLine(id, body) }
            server.vibesCards.set(Set(cards.filter(inVibes).map(\.id)))
            server.stewardCards.set(Set(cards.filter(drivenBySteward).map(\.id)))
            server.onGloss = { [weak self] id, body, respond in
                guard let self else { return respond("Reeve is closing") }
                self.hostGloss(id, body, respond: respond)
            }
            server.onRequest = { [weak self] request in
                guard let self else { return .error(503, APIError("shutting down")) }
                return await APIRouter.handle(request, board: self)
            }
            server.start()
            self.server = server
        } catch {
            NSLog("Reeve: local server failed to start: \(error)")
        }

        Task {
            let env = await ShellEnvironment.load()
            self.environment = env
            self.drainStarts()
            for card in self.cards { self.refreshPullRequest(card.id) }
            // A steward that drives its cards hears which ones slept through
            // the relaunch, to resume them; and what stewards were told
            // before a quit, they hear now.
            for lane in self.lanes where lane.managed != nil {
                self.tellAsleep(lane.id)
                self.deliverInbox(lane.id)
            }
            self.watchStewards()
            self.startSchedules()
        }
    }

    // MARK: Reading the board

    // A managed lane's steward is a card, so it gets a session, hooks and a
    // terminal like any other, but it is never in a column: these leave it out.

    func cards(in stage: Stage) -> [Card] {
        cards.filter { $0.stage == stage && !$0.isSteward }
    }

    func cards(in stage: Stage, lane: UUID) -> [Card] {
        cards.filter { $0.stage == stage && !$0.isSteward && self.lane(of: $0).id == lane }
    }

    func cards(inLane lane: UUID) -> [Card] {
        cards.filter { !$0.isSteward && self.lane(of: $0).id == lane }
    }

    /// The board in reading order: lane by lane, and in each, column by
    /// column, top to bottom.
    var ordered: [Card] {
        lanes.flatMap { lane in Stage.allCases.flatMap { cards(in: $0, lane: lane.id) } }
    }

    /// The card's swimlane: its own, else the first.
    func lane(of card: Card) -> Lane {
        card.lane(in: lanes) ?? lanes[0]
    }

    var selected: Card? {
        selectedId.flatMap { id in cards.first { $0.id == id } }
    }

    func card(_ id: UUID) -> Card? {
        cards.first { $0.id == id }
    }

    /// A card's name for the board: its title, else what its terminal says, else its folder.
    func displayTitle(_ card: Card) -> String {
        if !card.title.isEmpty { return card.title }
        if let title = terminalTitles[card.id].map(cleanTerminalTitle), !title.isEmpty, title.lowercased() != "claude code" {
            return title
        }
        return "New session"
    }

    /// Claude Code prefixes its title with a spinner glyph.
    private func cleanTerminalTitle(_ title: String) -> String {
        String(title.drop { !$0.isLetter && !$0.isNumber }).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Changing the board

    /// Makes a card named on the board, where it was named: in Backlog it
    /// waits, in Planning it plans and in In Progress it builds, with its
    /// name as its first prompt. The board stays in front. When git can't
    /// make a worktree, asks whether to work in the folder instead.
    ///
    /// From the new card page it has a brief and files too, which follow the
    /// name in its first prompt. One that waits on another card goes in
    /// Backlog, whatever column was picked, since it can't start yet.
    func create(name: String, brief: String = "", files: [String] = [], in spot: NewCardSpot, cwd: String,
                model: String? = nil, effort: String? = nil, waitingOn: UUID? = nil) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let waitingOn = waitingOn.flatMap { card($0)?.id }
        let mode = waitingOn == nil ? Card.launch(movingTo: spot.stage) : nil
        let prompt = Brief.prompt(title: name, brief: brief, files: files)
        Task {
            await withWorktreeFallback { inFolder in
                _ = try await self.createCard(cwd: cwd, title: name, prompt: prompt, mode: mode, model: model, effort: effort,
                                              lane: spot.lane, open: false, inFolder: inFolder, waitingOn: waitingOn)
            }
        }
    }

    /// Runs `make`, and when git couldn't make the card a worktree, asks
    /// whether to work in the folder itself and runs it again if so.
    private func withWorktreeFallback(_ make: (_ inFolder: Bool) async throws -> Void) async {
        do {
            try await make(false)
        } catch let refusal as APIError {
            refuse(refusal)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't make a worktree for this card"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Work in the Folder")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try? await make(true)
        }
    }

    /// Opens the new card page, starting where `spot` says and on `name`. In
    /// VIBES MODE, whose board is its own, the field opens instead.
    /// With nothing said, it is the page as it was left: open, or the card
    /// put away unmade.
    func writeNewCard(in stage: Stage = .backlog, lane: UUID? = nil, name: String = "") {
        if vibes != nil { return compose(in: stage, lane: lane) }
        if selectedId != nil { dismissOpenCard() }
        composing = nil
        let asIs = lane == nil && name.isEmpty
        if asIs, newCard != nil { return }
        if asIs, let unsent = unsentCard, lanes.contains(where: { $0.id == unsent.lane }) {
            newCard = unsent
        } else {
            let lane = lanes.contains { $0.id == lane } ? lane! : lanes[0].id
            newCard = NewCardDraft(name: name, lane: lane, stage: stage)
        }
        unsentCard = nil
    }

    /// The card on the page was made: nothing to keep.
    func madeNewCard() {
        newCard = nil
        unsentCard = nil
    }

    /// Opens the new card field in `spot`, over whatever the board shows.
    func compose(in stage: Stage = .backlog, lane: UUID? = nil) {
        // The page is in front; the field would only be typed into unseen.
        guard newCard == nil else { return }
        if selectedId != nil { dismissOpenCard() }
        composing = NewCardSpot(lane: lane ?? lanes[0].id, stage: stage)
    }

    /// The repos a new card can start in: those whose folder is still there.
    /// Settings shows the rest.
    var availableRepos: [Repo] {
        repos.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The repo a new card starts in: the one picked last while it is still
    /// available, else the first.
    var pickedRepo: Repo? {
        let available = availableRepos
        return available.first { $0.id == pickedRepoId } ?? available.first
    }

    /// The repo for `path`, added to the list if it isn't on it yet.
    @discardableResult
    func addRepo(path: String) -> Repo {
        let repo = Repo(path: path)
        if let existing = repos.first(where: { $0.path == repo.path }) { return existing }
        repos.append(repo)
        save()
        return repo
    }

    /// Takes a repo off the list. Its cards keep working where they are.
    func removeRepo(_ id: UUID) {
        repos.removeAll { $0.id == id }
        save()
    }

    /// A card in a git repo gets its own worktree, on a branch from the
    /// folder's HEAD; anywhere else it works in the folder itself. It starts
    /// in the column its mode begins in. When git can't make the worktree,
    /// the card works in the folder if `inFolder`, else this throws.
    ///
    /// With no mode it goes in Backlog and nothing happens: no worktree and
    /// no session until it is moved on (see `launch`). The worktree waits
    /// too, so it starts from HEAD as it is then.
    ///
    /// `madeBy` is the steward that filed it, which `proposed` has wait for a
    /// person's approval. A card a person adds to a managed lane is news to
    /// its steward.
    @discardableResult
    func createCard(cwd: String, title: String, prompt: String?, mode: StartMode?, model: String?, effort: String?,
                    vibes: Bool = false, lane: UUID? = nil, open: Bool, inFolder: Bool, scheduleId: UUID? = nil,
                    madeBy: UUID? = nil, proposed: Bool = false, waitingOn: UUID? = nil) async throws -> Card {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var card = Card(title: title, cwd: cwd, stage: .backlog)
        card.vibes = vibes ? true : nil
        card.scheduleId = scheduleId
        card.laneId = lanes.contains { $0.id == lane } ? lane : nil
        card.model = model
        card.effort = effort
        card.madeBy = madeBy
        card.proposed = proposed && mode == nil ? true : nil
        // Waiting from the start, so nothing starts it in between.
        card.dependsOnId = waitingOn.flatMap { self.card($0)?.id }
        guard let mode else {
            card.queued = true
            let prompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            card.brief = prompt.isEmpty || prompt == title ? nil : prompt
            cards.append(card)
            if open { selectedId = card.id }
            save()
            landedInLane(card)
            startBacklog()
            return card
        }
        let start = startingMode(mode, vibes: vibes)
        card.stage = start.stage
        // On the board straight away, making its worktree, and started once
        // git is done. A card git can't make one for goes again.
        card.queued = true
        launching.insert(card.id)
        defer { launching.remove(card.id) }
        cards.append(card)
        if open { selectedId = card.id }
        save()
        do {
            try await makeWorktreeAndBegin(card.id, start: start, inFolder: inFolder) { _ in prompt }
        } catch {
            cards.removeAll { $0.id == card.id }
            if selectedId == card.id { selectedId = nil }
            save()
            throw error
        }
        landedInLane(card)
        return self.card(card.id) ?? card
    }

    /// VIBES MODE flies over Planning unless its options say otherwise. A
    /// card started in Design was asked for a design, and gets one.
    private func startingMode(_ mode: StartMode, vibes: Bool) -> StartMode {
        mode == .plan && (vibes || self.vibes != nil) && vibesOptions.skipPlanning ? .build : mode
    }

    /// The card's worktree, or nil for a folder outside git, or when git
    /// can't make one and the card may work in the folder.
    private func makeWorktree(for id: UUID, in folder: String, inFolder: Bool) async throws -> Worktrees.Made? {
        do {
            return try await Worktrees.make(for: id, in: folder, env: environment)
        } catch {
            guard inFolder else { throw error }
            return nil
        }
    }

    /// A new session's first start, on `prompt` if there is one.
    private func begin(_ id: UUID, prompt: String?) {
        guard let card = card(id) else { return }
        let prompted = prompt.map { !$0.isEmpty } ?? false
        // Working from the moment it's asked, so a `reeve card wait` straight
        // after doesn't find it idle before Claude has read the prompt.
        if prompted {
            update(id) { $0.activity = .running }
            expectPrompt(id)
        }
        start(self.card(id) ?? card, prompt: prompt)
    }

    /// Starts a backlog card: its worktree from HEAD as it is now, then its
    /// session in `mode`, on its brief, else its name. A card moved to its
    /// column stays there; one started where it is goes to the mode's column.
    func launch(_ id: UUID, mode: StartMode, inFolder: Bool) async throws {
        guard let card = card(id), card.queued == true, !launching.contains(id) else { return }
        if let refusal = startRefusal(id) { throw refusal }
        launching.insert(id)
        defer { launching.remove(id) }
        try await makeWorktreeAndBegin(id, start: startingMode(mode, vibes: card.vibes == true), inFolder: inFolder) { card in
            card.brief ?? (card.title.isEmpty ? nil : card.title)
        }
    }

    /// Makes a queued card its worktree from HEAD as it is now, then takes it
    /// off the queue and starts its session in `start`, on what `prompt` says
    /// for it. The caller marks it `launching` while this runs.
    private func makeWorktreeAndBegin(_ id: UUID, start: StartMode, inFolder: Bool, prompt: (Card) -> String?) async throws {
        guard let card = card(id) else { return }
        let made = try await makeWorktree(for: id, in: card.cwd, inFolder: inFolder)
        // Closed while git was busy: the worktree has nobody to go to.
        guard let card = self.card(id), card.queued == true else {
            if let made { removeWorktree(WorktreeRemoval(path: made.path, repo: made.repo, branch: made.branch)) }
            return
        }
        update(id) { card in
            if let made {
                card.cwd = made.cwd
                card.repoPath = made.repo
                card.worktreePath = made.path
                card.branch = made.branch
                card.baseCommit = made.base
            }
            card.queued = nil
            // Started by a person, it is approved.
            card.proposed = nil
            card.startMode = start
            if card.stage == .backlog { card.stage = start.stage }
        }
        let told = prompt(card)
        update(id) { $0.brief = nil }
        begin(id, prompt: told)
    }

    /// `launch`, from the board, asking about the folder if git says no.
    func startQueued(_ id: UUID, mode: StartMode) {
        if let refusal = startRefusal(id) { return refuseStart(id, refusal) }
        Task {
            await withWorktreeFallback { inFolder in try await self.launch(id, mode: mode, inFolder: inFolder) }
        }
    }

    func select(_ id: UUID) {
        let leaving = selectedId
        selectedId = id
        // A steward left for one of its cards hears what it missed.
        if let leaving, leaving != id, let lane = stewardLane(leaving) { deliverInbox(lane.id) }
        if let leaving, leaving != id { personLeft(leaving) }
        cameBackFrom = nil
        refreshPullRequest(id)
        // What it waits on may have merged since the board last asked.
        if let blocker = blocker(of: id) { refreshPullRequest(blocker.id) }
        // Whatever Claude is asking is in the terminal.
        if card(id)?.activity == .needsInput { tabs[id] = .terminal }
        if let card = card(id), !live.contains(id) {
            start(card)
        }
        // The card left behind is nobody's to type into any more.
        vibesSweep()
    }

    /// Back to the board. The card's session keeps running.
    func dismissOpenCard() {
        let leaving = selectedId
        if let id = selectedId {
            cameBackFrom = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                if self?.cameBackFrom == id { self?.cameBackFrom = nil }
            }
        }
        selectedId = nil
        save()
        if let leaving, let lane = stewardLane(leaving) { deliverInbox(lane.id) }
        if let leaving { personLeft(leaving) }
        // Nobody is typing into it any more, so VIBES MODE can.
        vibesSweep()
    }

    func selectOffset(_ offset: Int) {
        let order = ordered
        guard !order.isEmpty else { return }
        let at = order.firstIndex { $0.id == selectedId } ?? (offset > 0 ? -1 : 0)
        select(order[(at + offset + order.count) % order.count].id)
    }

    func selectIndex(_ index: Int) {
        let order = ordered
        if order.indices.contains(index) { select(order[index].id) }
    }

    func tab(_ id: UUID) -> CardTab {
        tabs[id] ?? .terminal
    }

    func show(_ tab: CardTab, for id: UUID) {
        tabs[id] = tab
        if tab == .plan { unseenPlans.remove(id) }
        if tab == .design { unseenDesigns.remove(id) }
        // Checks and reviews move on their own, so the tab is never stale.
        if tab == .prs { refreshPullRequest(id) }
    }

    /// The text of the card's plan: its file, which may have been edited since
    /// Claude asked for approval, else what the approval carried. A card that
    /// missed the hook finds its plan in the transcript.
    /// A card's status line: the subscription's limits, or what it has spent.
    private func receiveStatusLine(_ id: UUID, _ body: Data) {
        guard let payload = try? StatusLinePayload.decode(body) else { return }
        var ledger = usage
        ledger.record(payload, cardId: id)
        guard ledger != usage else { return }
        usage = ledger
        ledger.save(dataDir: dataDir)
    }

    func loadPlan(_ id: UUID) async -> String? {
        guard var card = card(id) else { return nil }
        if card.plan == nil, card.planPath == nil, let transcript = card.transcriptPath {
            let found = await Task.detached { PlanSighting.latest(inTranscriptAt: transcript) }.value
            if let found {
                update(id) { card in
                    card.plan = found.text
                    card.planPath = found.path
                }
                card = self.card(id) ?? card
            }
        }
        if let path = card.planPath {
            let text = await Task.detached { try? String(contentsOfFile: path, encoding: .utf8) }.value
            if let text, !text.isEmpty { return text }
        }
        return card.plan
    }

    /// Fills in the card's designs from its transcript, for a card that
    /// missed the hooks or was made before Reeve kept them.
    func backfillDesigns(_ id: UUID) async {
        guard let card = card(id), card.designs == nil, let transcript = card.transcriptPath else { return }
        let links = await Task.detached { DesignSighting.all(inTranscriptAt: transcript) }.value
        guard !links.isEmpty else { return }
        // Oldest first in the transcript; the newest goes to the top.
        let now = Date()
        let found = links.enumerated().map { DesignArtifact(url: $1, at: now.addingTimeInterval(Double($0 - links.count))) }
        update(id) { card in card.designs = DesignSighting.merged(found, over: card.designs) }
    }

    /// The card's `GLOSS_HOST`, once the hook server is up.
    func glossHost(for id: UUID) -> String? {
        hookPort.map { Gloss.hostURL(port: $0, cardId: id) }
    }

    /// Shows `url` in the card's Preview tab, under review in Gloss.
    func openPreview(_ id: UUID, url: URL) {
        guard let card = card(id), let env = environment else { return }
        let preview = previews.preview(for: id)
        if preview.isRunning { preview.navigate(url) } else { preview.open(url, cwd: card.cwd, env: env) }
    }

    /// Shows `url`, one of the card's designs, in its Design tab, in the
    /// tab's Gloss session if one is up.
    func showDesign(_ id: UUID, url: URL) {
        designViews.preview(for: id).navigate(url)
    }

    /// Starts a Gloss session on the design the card's Design tab shows, for
    /// Claude's `gloss wait --name design`.
    func reviewDesign(_ id: UUID, url: URL) {
        guard let card = card(id), let env = environment else { return }
        designViews.preview(for: id).open(url, cwd: card.cwd, env: env)
    }

    /// Claude published a design: a new one goes on show in the Design tab,
    /// and one published over is shown afresh. In a Gloss session,
    /// `gloss open` and `gloss ready` move and reload the page instead.
    private func designsShared(_ id: UUID) {
        // The one just shared is the newest.
        guard let view = designViews.existing(id), view.session != .live, view.session != .starting,
              let newest = card(id)?.designs?.first, let url = URL(string: newest.url) else { return }
        if view.requested == url { view.reload() } else { view.navigate(url) }
    }

    /// A `gloss open` in the card, asking to show its page here rather than in
    /// a window of Gloss's own: the Preview tab's session, or with `--name
    /// design` the Design tab's. Gloss opens its window instead if this says no.
    private func hostGloss(_ id: UUID, _ body: Data, respond: @escaping (String?) -> Void) {
        guard card(id) != nil else { return respond("no such card") }
        guard let request = try? JSONDecoder().decode(Gloss.OpenRequest.self, from: body),
              let url = URL(string: request.url) else { return respond("Reeve could not read the request") }
        let (views, tab): (Previews, CardTab)
        switch request.name {
        case "": (views, tab) = (previews, .preview)
        case Gloss.designSession: (views, tab) = (designViews, .design)
        default: return respond("a card holds two sessions: its Preview tab's, without --name, and its Design tab's, --name \(Gloss.designSession)")
        }
        guard let env = environment else { return respond("Reeve is still starting") }
        views.preview(for: id).open(url, cwd: request.cwd, live: request.live, env: env) { [weak self] error in
            if error == nil { self?.show(tab, for: id) }
            respond(error)
        }
    }

    /// A person put the card here. It stays until they next speak to Claude.
    /// A backlog card moved to Design, Planning or In Progress starts, unless
    /// `launching` is off, for a caller that starts it itself. One waiting on
    /// a card that hasn't merged can't start, so it stays where it is.
    ///
    /// A managed lane's steward hears of the move, unless `byPerson` is off:
    /// the steward moved it itself.
    func move(_ id: UUID, to stage: Stage? = nil, lane: UUID? = nil, launching: Bool = true, byPerson: Bool = true) {
        if let stage, card(id)?.queued == true, Card.launch(movingTo: stage) != nil, let refusal = startRefusal(id) {
            // A caller that starts it itself says why in its own words.
            if launching { refuseStart(id, refusal) }
            return
        }
        let before = card(id)
        update(id) { card in
            if let lane, lanes.contains(where: { $0.id == lane }) { card.laneId = lane }
            guard let stage, card.stage != stage else { return }
            card.stage = stage
            card.stagePinned = true
        }
        if byPerson, let before, let after = card(id) { personMoved(before, after) }
        if launching, let stage, card(id)?.queued == true, let mode = Card.launch(movingTo: stage) {
            startQueued(id, mode: mode)
        }
    }

    // MARK: Waiting on another card

    /// The card `id` waits on, while it hasn't merged.
    func blocker(of id: UUID) -> Card? {
        card(id).flatMap { Dependency.blocker(of: $0, in: cards) }
    }

    /// Why the backlog card `id` can't start yet, else nil.
    func startRefusal(_ id: UUID) -> APIError? {
        card(id).flatMap { Dependency.refusal($0, in: cards, name: { self.displayTitle($0) }) }
    }

    /// The card `id` waits on `target`, or on nothing. Refused for itself, a
    /// card that isn't on the board, or a loop.
    func waitOn(_ id: UUID, _ target: UUID?) throws {
        guard let card = card(id) else { throw APIError("no such card") }
        if let target {
            guard let waited = self.card(target) else { throw APIError("no such card on the board", detail: target.uuidString) }
            if let refusal = Dependency.linkRefusal(card, waitingOn: waited, in: cards + archive, name: { self.displayTitle($0) }) { throw refusal }
        }
        update(id) { $0.dependsOnId = target }
        // Let go, it may be VIBES MODE's to push on.
        if target == nil { vibesSweep() }
    }

    /// The card `card` waits on, as `reeve` sees it.
    func dependencyLink(_ card: Card) -> DependencyLink? {
        guard let id = card.dependsOnId else { return nil }
        guard let waited = self.card(id) ?? archive.first(where: { $0.id == id }) else {
            return DependencyLink(id: id, title: "", done: true, status: "closed")
        }
        return DependencyLink(id: id, title: displayTitle(waited), done: !Dependency.stillBlocking(waited), status: Dependency.status(of: waited))
    }

    /// Says why `id` can't start. Merged is only what its badge last said, so
    /// the card it waits on is asked again, and a try once it has merged goes
    /// through.
    private func refuseStart(_ id: UUID, _ refusal: APIError) {
        if let blocker = blocker(of: id) { refreshPullRequest(blocker.id) }
        refuse(refusal)
    }

    /// Says why the board didn't do what was asked. After the gesture that
    /// asked, since a drop calls in from inside an animation.
    func refuse(_ refusal: APIError) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = refusal.error.prefix(1).uppercased() + refusal.error.dropFirst()
            alert.informativeText = refusal.detail ?? ""
            alert.runModal()
        }
    }

    // MARK: Swimlanes

    @discardableResult
    func addLane(named name: String) -> Lane {
        let lane = Lane(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        lanes.append(lane)
        save()
        return lane
    }

    func renameLane(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = lanes.firstIndex(where: { $0.id == id }), lanes[i].name != name else { return }
        lanes[i].name = name
        save()
        if let steward = lanes[i].managed?.stewardId {
            update(steward) { $0.title = "\(name) steward" }
            tellSteward(id, "The person renamed the lane \(name).")
        }
    }

    /// Takes a lane off the board. Its cards go to the lane above it, or the
    /// one below for the top lane. The last lane stays.
    func deleteLane(_ id: UUID) {
        guard lanes.count > 1, lanes.contains(where: { $0.id == id }) else { return }
        unmanage(id)
        guard let i = lanes.firstIndex(where: { $0.id == id }) else { return }
        let heir = lanes[i == 0 ? 1 : i - 1].id
        for card in cards where lane(of: card).id == id {
            update(card.id) { $0.laneId = heir }
        }
        lanes.remove(at: i)
        if composing?.lane == id { composing = nil }
        save()
    }

    /// Moves a lane up (negative) or down the board.
    func moveLane(_ id: UUID, by offset: Int) {
        guard let i = lanes.firstIndex(where: { $0.id == id }), lanes.indices.contains(i + offset) else { return }
        lanes.swapAt(i, i + offset)
        save()
    }

    /// The lane `ref` names, by id or name.
    func lane(named ref: String) -> Lane? {
        Lane.find(ref, in: lanes)
    }

    // MARK: Managed lanes

    func lane(_ id: UUID) -> Lane? {
        lanes.first { $0.id == id }
    }

    /// The managed lane whose steward is the card `id`.
    func stewardLane(_ id: UUID) -> Lane? {
        lanes.first { $0.managed?.stewardId == id }
    }

    /// How the lane's steward stands, for its header. Nil for a lane a person runs.
    func stewardReading(_ lane: Lane) -> StewardReading? {
        lane.managed.map { StewardReading.of($0, session: card($0.stewardId), cards: cards(inLane: lane.id)) }
    }

    /// The lane as `reeve` sees it.
    func apiLane(_ lane: Lane) -> APILane {
        APILane(lane: lane, steward: stewardReading(lane), session: lane.managed.flatMap { card($0.stewardId) }.map(apiCard))
    }

    /// A new lane that Reeve runs toward `brief`'s goal.
    @discardableResult
    func addManagedLane(named name: String, _ brief: ManageBody) -> Lane {
        let lane = addLane(named: name)
        manage(lane.id, brief)
        return self.lane(lane.id) ?? lane
    }

    /// Hands the lane to a steward: a session of its own in the brief's repo,
    /// with no worktree, told the goal and started at once. It reads whatever
    /// cards are already in the lane.
    func manage(_ laneId: UUID, _ brief: ManageBody) {
        guard let i = lanes.firstIndex(where: { $0.id == laneId }), lanes[i].managed == nil else { return }
        let name = lanes[i].name
        var session = Card(title: "\(name) steward", cwd: brief.repo, stage: .backlog)
        session.stewardOf = laneId
        session.laneId = laneId
        session.model = brief.model?.isEmpty == false ? brief.model : nil
        session.effort = brief.effort?.isEmpty == false ? brief.effort : nil
        cards.append(session)
        let done = brief.doneWhen?.trimmingCharacters(in: .whitespacesAndNewlines)
        lanes[i].managed = Steward(goal: brief.goal.trimmingCharacters(in: .whitespacesAndNewlines),
                                   doneWhen: done?.isEmpty == false ? done : nil, autonomy: brief.autonomy, drives: brief.drives,
                                   limit: max(1, brief.limit), wakeOn: brief.wakeOn, stewardId: session.id, repoPath: brief.repo)
        save()
        begin(session.id, prompt: Steward.openingPrompt(laneName: name, hasCards: !cards(inLane: laneId).isEmpty))
        // Where main is now, so the next merge to it is news.
        if brief.wakeOn.contains(.mainMerged) { Task { await checkMain(laneId) } }
    }

    /// Ends the lane's steward and hands the lane back to the person. Its
    /// cards stay where they are; proposals become plain backlog cards.
    func unmanage(_ laneId: UUID) {
        guard let i = lanes.firstIndex(where: { $0.id == laneId }), let managed = lanes[i].managed else { return }
        lanes[i].managed = nil
        for card in cards where card.laneId == laneId && card.proposed == true {
            update(card.id) { $0.proposed = nil }
        }
        close(managed.stewardId, tell: false)
        save()
    }

    private func updateSteward(_ laneId: UUID, _ change: (inout Steward) -> Void) {
        guard let i = lanes.firstIndex(where: { $0.id == laneId }), var managed = lanes[i].managed else { return }
        let before = managed
        change(&managed)
        guard managed != before else { return }
        lanes[i].managed = managed
        save()
    }

    /// Renames the lane, changes its brief, or pauses or resumes its steward.
    /// The steward hears of a new brief; its next start takes it as well.
    func editLane(_ laneId: UUID, _ body: EditLaneBody) {
        if let name = body.name { renameLane(laneId, to: name) }
        var told: [String] = []
        updateSteward(laneId) { steward in
            if let goal = body.goal?.trimmingCharacters(in: .whitespacesAndNewlines), !goal.isEmpty, goal != steward.goal {
                steward.goal = goal
                steward.goalMet = false
                told.append("The goal is now: \(goal)")
            }
            if let given = body.doneWhen?.trimmingCharacters(in: .whitespacesAndNewlines) {
                let done = given.isEmpty ? nil : given
                if done != steward.doneWhen {
                    steward.doneWhen = done
                    steward.goalMet = false
                    told.append(done.map { "Done when: \($0)" } ?? "The goal is ongoing now, with no finish line")
                }
            }
            if let autonomy = body.autonomy, autonomy != steward.autonomy {
                steward.autonomy = autonomy
                told.append(autonomy == .propose ? "New cards wait for the person to approve them from now on" : "You may start cards yourself from now on")
            }
            if let drives = body.drives, drives != steward.drives {
                steward.drives = drives
                told.append(drives
                    ? "You drive the lane's cards from now on: their questions and plans come to you, and you push them on"
                    : "You no longer drive the lane's cards: their questions and plans go to the person")
            }
            if let limit = body.limit.map({ max(1, $0) }), limit != steward.limit {
                steward.limit = limit
                told.append("At most \(limit) cards may work at once now")
            }
            if let wakeOn = body.wakeOn { steward.wakeOn = wakeOn }
        }
        if !told.isEmpty { tellSteward(laneId, "The person changed the brief. " + told.joined(separator: ". ") + ".") }
        if let paused = body.paused { setPaused(laneId, paused) }
        if body.wakeOn?.contains(.mainMerged) == true { Task { await checkMain(laneId) } }
    }

    /// A paused steward files and starts nothing; what happens meanwhile
    /// waits for it, and it hears all of it when resumed.
    func setPaused(_ laneId: UUID, _ paused: Bool) {
        updateSteward(laneId) { $0.paused = paused }
        if !paused { deliverInbox(laneId) }
    }

    /// The steward's plan, each step linked to the lane's card of that title.
    func setPlan(_ laneId: UUID, _ steps: [String]) {
        let plan = Steward.plan(steps, cards: cards(inLane: laneId))
        updateSteward(laneId) { $0.plan = plan }
    }

    func noteLane(_ laneId: UUID, _ text: String) {
        updateSteward(laneId) { $0.note(text) }
    }

    /// The steward says "done when" holds. The header says so, for the person to review.
    func markGoalMet(_ laneId: UUID) {
        updateSteward(laneId) { steward in
            steward.goalMet = true
            steward.note("Said the goal is met")
        }
    }

    /// A person approved a card the steward proposed: the steward may start it now.
    func approve(_ id: UUID) {
        guard let card = card(id), card.proposed == true else { return }
        update(id) { $0.proposed = nil }
        tellSteward(about: card, "The person approved “\(displayTitle(card))”. Start it when the lane has room.")
    }

    /// A person turned a proposal down: it closes, and the steward hears not to file it again.
    func dismiss(_ id: UUID) {
        guard let card = card(id), card.proposed == true else { return }
        tellSteward(about: card, "The person dismissed “\(displayTitle(card))”, so it's closed. Don't file it again unless they ask.")
        close(id, tell: false)
    }

    /// A card just made in a lane: a step of the steward's plan by its title
    /// links to it, and a person's card is news to the steward.
    private func landedInLane(_ card: Card) {
        let laneId = lane(of: card).id
        guard lane(laneId)?.managed != nil else { return }
        updateSteward(laneId) { steward in
            for i in steward.plan.indices where steward.plan[i].cardId == nil
                && steward.plan[i].title.caseInsensitiveCompare(card.title) == .orderedSame {
                steward.plan[i].cardId = card.id
            }
        }
        if card.madeBy == nil {
            tellSteward(laneId, "The person added “\(displayTitle(card))” to the lane, in \(card.stage.label).")
        }
    }

    private func personMoved(_ before: Card, _ after: Card) {
        let from = lane(of: before).id
        let to = lane(of: after).id
        let title = displayTitle(after)
        if from != to {
            tellSteward(from, "The person moved “\(title)” out of the lane.")
            tellSteward(to, "The person moved “\(title)” into the lane, in \(after.stage.label).")
        } else if before.stage != after.stage {
            tellSteward(to, "The person moved “\(title)” to \(after.stage.label).")
        }
    }

    /// Tells the steward of `card`'s lane what happened to it, when the lane
    /// is managed and its steward wakes for that.
    private func tellSteward(about card: Card, _ event: String, wake: Steward.Wake? = nil) {
        guard !card.isSteward else { return }
        tellSteward(lane(of: card).id, event, wake: wake)
    }

    private func tellSteward(_ laneId: UUID, _ event: String, wake: Steward.Wake? = nil) {
        guard let managed = lane(laneId)?.managed else { return }
        if let wake, !managed.wakes(on: wake) { return }
        updateSteward(laneId) { steward in
            steward.inbox.append(event)
            if steward.inbox.count > 20 { steward.inbox.removeFirst(steward.inbox.count - 20) }
        }
        deliverInbox(laneId)
    }

    /// Wakes the lane's steward with everything it hasn't heard, in one
    /// message, once it is free to hear it: not paused, not mid-turn and not
    /// showing a dialog. Otherwise it waits, for the steward's next Stop or
    /// its resume. A steward that isn't running is started with it.
    func deliverInbox(_ laneId: UUID) {
        guard let managed = lane(laneId)?.managed, !managed.paused, !managed.inbox.isEmpty,
              let session = card(managed.stewardId), !starting.contains(session.id), !dialogOpen.contains(session.id),
              session.activity != .running, session.activity != .waiting,
              // Open, it may be mid-sentence with a person; it hears once they leave.
              selectedId != session.id else { return }
        guard (try? reply(session.id, text: Steward.wakeMessage(managed.inbox), force: false)) != nil else { return }
        updateSteward(laneId) { $0.inbox = [] }
    }

    /// After a relaunch every card sleeps until someone opens it. A steward
    /// that drives its lane's cards is the someone: it hears which started
    /// ones are asleep, and resumes those with work left.
    private func tellAsleep(_ laneId: UUID) {
        let asleep = cards(inLane: laneId).filter {
            drivenBySteward($0) && $0.queued != true && $0.hasConversation && $0.shippedAt == nil && !live.contains($0.id)
        }
        guard !asleep.isEmpty else { return }
        let names = asleep.map { "“\(displayTitle($0))” (\(CardRef.short($0.id)), \($0.stage.label))" }.joined(separator: ", ")
        tellSteward(laneId, "Reeve restarted, and these cards are asleep: \(names). Resume the ones with work left with `reeve card run <card>`, or reply to them.")
    }

    /// A steward's reply was refused because the person had the card open:
    /// once they leave it, the steward hears it is free again.
    func holdForPerson(_ id: UUID) {
        heldForPerson.insert(id)
    }

    private func personLeft(_ id: UUID) {
        guard heldForPerson.remove(id) != nil, let card = card(id) else { return }
        tellSteward(about: card, "The person left “\(displayTitle(card))” (\(CardRef.short(id))); you can reply to it now.")
    }

    /// A lane card's turn ended and was sorted: its steward hears where it
    /// got to, once a turn.
    private func heardTurnEnd(_ id: UUID) {
        guard stopped.contains(id), let card = card(id), !card.isSteward, lane(of: card).managed != nil else { return }
        let turn = turns[id, default: 0]
        guard toldTurns[id] != turn else { return }
        toldTurns[id] = turn
        var line = "“\(displayTitle(card))” (\(CardRef.short(id))) ended a turn, in \(card.stage.label)"
        line += card.summary.map { ": \($0)" } ?? "."
        guard drivenBySteward(card) else {
            if let question = leftQuestions[id] { line += " It asks: \(question)" }
            tellSteward(about: card, line, wake: .turnEnded)
            return
        }
        // Nobody else is pushing it on: its steward always hears, with what it said.
        // It may have made the call itself after all; what it said settles that.
        if let asked = askedSteward.removeValue(forKey: id) { line += " It tried to ask: \(asked)" }
        if let said = lastMessages[id], !said.isEmpty { line += " It said: \(Steward.excerpt(said))" }
        tellSteward(about: card, line)
    }

    /// Every two minutes, while any lane is managed: its Release cards'
    /// pull requests are looked up again, since a merge on GitHub fires no
    /// hook, and main is looked at for stewards that wake on it.
    private func watchStewards() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard let self else { return }
                await self.lookInOnStewards()
            }
        }
    }

    private func lookInOnStewards() async {
        for lane in lanes {
            guard let managed = lane.managed, !managed.paused else { continue }
            for card in cards(in: .release, lane: lane.id) where card.pullRequest.map({ $0.state == .open || $0.state == .draft }) == true {
                await findPullRequest(card.id)
            }
            if managed.wakes(on: .mainMerged) { await checkMain(lane.id) }
        }
    }

    private func checkMain(_ laneId: UUID) async {
        guard let managed = lane(laneId)?.managed,
              let head = await Worktrees.remoteHead(repo: managed.repoPath, env: environment) else { return }
        let before = lane(laneId)?.managed?.mainHead
        guard head != before else { return }
        updateSteward(laneId) { $0.mainHead = head }
        if before != nil { tellSteward(laneId, "Something merged to main (now \(head.prefix(8))).", wake: .mainMerged) }
    }

    func rename(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        update(id) { card in
            card.title = title
            card.titledByPerson = !title.isEmpty
        }
    }

    /// Ends the card's session and removes its worktree. Every way a card
    /// leaves the board comes through here.
    /// A managed lane's steward hears its card went, unless `tell` is off.
    func close(_ id: UUID, archiving: Bool = false, tell: Bool = true) {
        let closing = card(id)
        // Archived, it merged. Closed before it shipped, its run came to nothing.
        if let closing {
            if archiving {
                settleRun(of: closing, .succeeded, "Merged · archived")
            } else if closing.shippedAt == nil {
                settleRun(of: closing, .failed, "Closed before it shipped")
            }
        }
        if archiving, var kept = closing {
            kept.archivedAt = Date()
            kept.activity = .idle
            kept.waitingOn = nil
            kept.background = nil
            archive.insert(kept, at: 0)
        }
        terminals.close(id)
        previews.close(id)
        designViews.close(id)
        // Only ever a worktree Reeve made: a card without one works in the
        // person's own folder.
        if let closing, let path = closing.worktreePath, let repo = closing.repoPath {
            let removal = WorktreeRemoval(path: path, repo: repo, branch: closing.branch)
            // Saved with the card's going, so a quit or crash before git is
            // done still sees it through at the next launch.
            pendingRemovals.append(removal)
            removeWorktree(removal)
        }
        pendingClassify[id]?.cancel()
        stopped.remove(id)
        settled.remove(id)
        approvingPlans.remove(id)
        planDialogs.remove(id)
        acceptingPlans.remove(id)
        answeringPlans.remove(id)
        vibesPrompts[id] = nil
        leftDone.remove(id)
        vibesStartFailed.remove(id)
        vibesHeld.remove(id)
        launching.remove(id)
        cards.removeAll { $0.id == id }
        // Gone without merging, it has nothing left to wait for. An archived
        // one stays linked, and says it merged.
        if !archiving {
            for card in cards where card.dependsOnId == id { update(card.id) { $0.dependsOnId = nil } }
        }
        live.remove(id)
        dialogOpen.remove(id)
        awaitingPrompt.remove(id)
        classifying.remove(id)
        terminalTitles[id] = nil
        tabs[id] = nil
        unseenPlans.remove(id)
        unseenDesigns.remove(id)
        changeTicks[id] = nil
        try? FileManager.default.removeItem(at: reviewURL(id))
        try? FileManager.default.removeItem(at: reviewURL(id, .plan))
        // Back to the board, rather than opening (and starting) a neighbour.
        if selectedId == id { selectedId = nil }
        toldTurns[id] = nil
        lastMessages[id] = nil
        askedSteward[id] = nil
        heldForPerson.remove(id)
        save()
        if tell, let closing {
            tellSteward(about: closing, archiving ? "“\(displayTitle(closing))” merged and was archived." : "“\(displayTitle(closing))” was closed.")
        }
        // The repo's last open card may just have gone.
        thinkOfIdeas()
    }

    /// The cards on the board whose pull requests have all merged.
    var archivable: [Card] {
        cards.filter(\.isFullyMerged)
    }

    /// Archives every card whose pull requests have merged: ends its session,
    /// deletes its worktree and moves it to the archive. A card whose worktree
    /// has uncommitted changes stays on the board, since deleting the worktree
    /// would lose them. Returns how many were archived and how many were kept.
    @discardableResult
    func archiveMerged() async -> (archived: Int, kept: Int) {
        var archived = 0
        var kept = 0
        for candidate in archivable {
            var changes = 0
            if let path = candidate.worktreePath, FileManager.default.fileExists(atPath: path) {
                changes = await Worktrees.uncommittedChanges(at: path, env: environment)
            }
            // The board moved on while git was answering.
            guard let current = card(candidate.id), current.isFullyMerged else { continue }
            if changes > 0 {
                kept += 1
            } else {
                close(current.id, archiving: true)
                archived += 1
            }
        }
        return (archived, kept)
    }

    /// Forgets an archived card for good.
    func deleteArchived(_ id: UUID) {
        archive.removeAll { $0.id == id }
        save()
    }

    private func removeWorktree(_ removal: WorktreeRemoval) {
        Task { [environment] in
            guard await Worktrees.remove(path: removal.path, branch: removal.branch, repo: removal.repo, env: environment) else { return }
            pendingRemovals.removeAll { $0 == removal }
            save()
        }
    }

    /// Code of the card's that hasn't landed, which closing would throw away
    /// or leave behind.
    struct Unmerged {
        var uncommitted = 0
        var commits = 0
        var openPullRequests: [PullRequest] = []

        var isEmpty: Bool { uncommitted == 0 && commits == 0 && openPullRequests.isEmpty }

        /// In a line: "its worktree has 2 uncommitted changes and PR #42 is still open".
        var summary: String {
            var reasons: [String] = []
            if uncommitted > 0 { reasons.append("its worktree has \(uncommitted) uncommitted change\(uncommitted == 1 ? "" : "s")") }
            if commits > 0 { reasons.append("its branch has \(commits) unmerged commit\(commits == 1 ? "" : "s")") }
            if !openPullRequests.isEmpty {
                let numbers = openPullRequests.map { "#\($0.number)" }.joined(separator: ", ")
                reasons.append("PR\(openPullRequests.count == 1 ? "" : "s") \(numbers) \(openPullRequests.count == 1 ? "is" : "are") still open")
            }
            return reasons.joined(separator: " and ")
        }
    }

    /// What closing the card would lose that a person might want: work in its
    /// worktree not yet committed, commits not yet merged, and pull requests
    /// still open. A live session alone isn't worth asking about. Nil when nothing.
    func closeWouldLose(_ id: UUID) async -> Unmerged? {
        guard let card = card(id) else { return nil }
        var unmerged = Unmerged()
        unmerged.openPullRequests = (card.pullRequests ?? []).filter { $0.state == .open || $0.state == .draft }
        if let path = card.worktreePath, FileManager.default.fileExists(atPath: path) {
            unmerged.uncommitted = await Worktrees.uncommittedChanges(at: path, env: environment)
            if let repo = card.repoPath, card.pullRequest?.state != .merged {
                unmerged.commits = await Worktrees.unmergedCommits(at: path, repo: repo, env: environment)
            }
        }
        return unmerged.isEmpty ? nil : unmerged
    }

    /// Starts the card's session if it isn't running, without opening the card.
    func startIfNeeded(_ id: UUID, prompt: String? = nil) {
        guard let card = card(id), card.queued != true, !live.contains(id), !starting.contains(id) else { return }
        if let prompt, !prompt.isEmpty { sendingPrompt(id) }
        start(self.card(id) ?? card, prompt: prompt)
    }

    /// Cards waiting for the shell environment or the server before they start.
    var starting: Set<UUID> {
        Set(waitingToStart.map(\.0.id))
    }

    /// Sends the card's Claude a message: typed into its terminal when the
    /// session is live, else as the prompt the session starts with. Not while
    /// a dialog is up unless `force`, since the text would answer it.
    func reply(_ id: UUID, text: String, force: Bool) throws -> ReplyResponse.Delivery {
        guard let card = card(id) else { throw APIError("no such card") }
        if card.queued == true { throw Board.queuedError }
        if starting.contains(id) {
            throw APIError("the session is still starting", detail: "try again in a moment")
        }
        guard live.contains(id) else {
            startIfNeeded(id, prompt: text)
            return .started
        }
        if dialogOpen.contains(id), !force {
            let showing = card.waitingOn.map { ": \($0)" } ?? ""
            throw APIError("Claude is showing a dialog\(showing)", detail: "answer it in the app, or pass --force to type into it anyway")
        }
        sendingPrompt(id)
        terminals.send(text, to: id)
        return .typed
    }

    /// What `reeve` hears for a backlog card that hasn't started.
    static let queuedError = APIError("the card is in the backlog and hasn't started",
                                      detail: "move it to design, planning or in-progress to start it")

    /// The card is busy from the moment a prompt goes out, until its hooks say otherwise.
    private func sendingPrompt(_ id: UUID) {
        // Typed into a turn in progress, the message waits in Claude Code's
        // queue, which a long tool call can hold for minutes: not a stall.
        let midTurn = live.contains(id) && card(id)?.activity == .running
        update(id) { card in
            card.activity = .running
            card.waitingOn = nil
        }
        if !midTurn { expectPrompt(id) }
    }

    /// The title check for interrupted turns waits for the prompt to arrive.
    /// A prompt that hasn't arrived in half a minute is held up by something
    /// in the terminal that fires no hook (trusting a new folder, logging in),
    /// so the card says it needs you rather than look busy forever.
    private func expectPrompt(_ id: UUID) {
        awaitingPrompt.insert(id)
        promptsSent[id, default: 0] += 1
        let sent = promptsSent[id]
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.promptsSent[id] == sent, self.awaitingPrompt.remove(id) != nil,
                  self.live.contains(id), self.card(id)?.activity == .running else { return }
            self.dialogOpen.insert(id)
            self.update(id) { card in
                card.activity = .needsInput
                card.waitingOn = "Something in the terminal needs you before Claude gets the message"
            }
            self.updateBadge()
        }
    }

    func restart(_ id: UUID) {
        guard let card = card(id) else { return }
        if live.contains(id) {
            // Started again once the exit comes back through processChanged.
            restarting.insert(id)
            terminals.stop(id)
        } else {
            start(card)
        }
    }

    func classifyNow(_ id: UUID) {
        scheduleClassify(id, lastMessage: nil, delay: 0)
    }

    func shutdown() {
        terminals.stopAll()
        previews.stopAll()
        designViews.stopAll()
        server?.stop()
        ServerInfo.remove(dataDir: dataDir, pid: ProcessInfo.processInfo.processIdentifier)
        save()
    }

    // MARK: Terminals

    private func start(_ card: Card, prompt: String? = nil) {
        // A backlog card has no worktree yet: its `cwd` is the person's own
        // folder. Only `launch` starts it, once it has one.
        guard card.queued != true else { return }
        guard let env = environment, let port = hookPort else {
            waitingToStart.append((card, prompt))
            return
        }
        var card = card
        // A session nobody has prompted has nothing to resume, and Claude Code
        // may already have claimed its id; start it under a new one.
        if !card.hasConversation {
            update(card.id) { $0.sessionId = UUID() }
            card = self.card(card.id) ?? card
        }
        // A steward runs `reeve` and nothing else, with its lane's brief.
        let extra = stewardLane(card.id).flatMap { lane in lane.managed.map { Steward.arguments(laneName: lane.name, steward: $0) } } ?? []
        terminals.start(card, prompt: prompt, env: env, hookPort: port, reviewsDir: reviewsDir.path, extra: extra)
    }

    private func drainStarts() {
        guard environment != nil, hookPort != nil else { return }
        let starts = waitingToStart
        waitingToStart = []
        for (card, prompt) in starts {
            if let current = self.card(card.id) { start(current, prompt: prompt) }
        }
    }

    private func processChanged(_ id: UUID, running: Bool, exitCode: Int32?) {
        if running {
            live.insert(id)
            return
        }
        live.remove(id)
        planDialogs.remove(id)
        acceptingPlans.remove(id)
        answeringPlans.remove(id)
        dialogOpen.remove(id)
        awaitingPrompt.remove(id)
        update(id) { card in
            if card.activity == .running || card.activity == .needsInput || card.activity == .waiting {
                card.activity = (exitCode ?? 0) == 0 ? .idle : .error
            }
            card.background = nil
            if let exitCode, exitCode != 0 { card.waitingOn = nil }
        }
        if restarting.remove(id) != nil, let card = card(id) {
            start(card)
        }
    }

    /// Claude Code spins a glyph at the front of its title while it works and
    /// puts ✳ there when it stops. No hook fires when a person presses Esc
    /// mid-turn, so the title is how a card learns its turn was interrupted.
    /// A card still running after its Stop is running on its subagents, with
    /// ✳ up while they work.
    private func titleChanged(_ id: UUID, _ title: String) {
        if terminalTitles[id].map(cleanTerminalTitle) != cleanTerminalTitle(title) { objectWillChange.send() }
        terminalTitles[id] = title
        guard title.hasPrefix("\u{2733}"), card(id)?.activity == .running, !awaitingPrompt.contains(id), !stopped.contains(id) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.terminalTitles[id]?.hasPrefix("\u{2733}") == true, self.card(id)?.activity == .running,
                  !self.awaitingPrompt.contains(id), !self.stopped.contains(id) else { return }
            self.update(id) { card in
                card.activity = .idle
                card.waitingOn = nil
            }
            self.scheduleClassify(id, lastMessage: nil, delay: 0)
        }
    }

    // MARK: Hooks

    private func receive(_ cardId: UUID, _ body: Data, reply: VibesReply?) {
        guard let event = try? HookEvent.decode(body), let before = card(cardId) else { return }
        var effect = event.effect
        if reply != nil || (inVibes(before) && event.toolName == "ExitPlanMode") {
            // Answered before anyone could have been asked: the question went
            // back to Claude, and the plan dialog is about to be approved.
            // Nothing waits on a person.
            effect = HookEffect(activity: .running, waitingOn: .some(nil))
        }
        if event.hookEventName == "Stop" {
            stopped.insert(cardId)
        } else if effect.activity != nil {
            stopped.remove(cardId)
            settled.remove(cardId)
            leftQuestions[cardId] = nil
            leftDone.remove(cardId)
        }
        if let reply {
            if reply.toSteward {
                askedSteward[cardId] = reply.asked ?? reply.question
            } else {
                noteVibesReply(reply, on: before)
            }
        }
        if event.hookEventName == "Stop" { lastMessages[cardId] = event.lastAssistantMessage }
        let dialogWasOpen = dialogOpen.contains(cardId)
        if Vibes.showsPlanDialog(event) {
            if planDialogs.insert(cardId).inserted, drivenBySteward(before) {
                let ref = CardRef.short(cardId)
                tellSteward(about: before, "“\(displayTitle(before))” (\(ref)) put up a plan for approval. Read it with `reeve card plan \(ref)`, "
                    + "then approve it with `reeve card plan \(ref) --accept`, or leave it for the person and say why.")
            }
        } else if event.closesPlanDialog {
            planDialogs.remove(cardId)
            acceptingPlans.remove(cardId)
        }
        if Vibes.showsPlanDialog(event), inVibes(before) { approvePlan(before) }
        if event.hookEventName == "PostToolUse", event.toolName == "ExitPlanMode" { approvingPlans.remove(cardId) }
        if event.hookEventName == "UserPromptSubmit", inVibes(before) { notePrompt(event.prompt, on: before) }
        if effect.startsConversation {
            turns[cardId, default: 0] += 1
            awaitingPrompt.remove(cardId)
        }
        if effect.activity == .needsInput {
            dialogOpen.insert(cardId)
        } else if effect.activity != nil {
            dialogOpen.remove(cardId)
        }
        let askedByNotification = notifiedInput.contains(cardId)
        if effect.activity != nil {
            if event.hookEventName == "Notification" { notifiedInput.insert(cardId) } else { notifiedInput.remove(cardId) }
        }
        var newDesign = false
        update(cardId) { card in
            // A subagent working again means the prompt that stopped it was answered.
            if effect.bySubagent, let activity = HookEvent.activityAfterSubagentWork(card.activity, askedByNotification: askedByNotification, waitingOnBackground: card.background != nil) {
                card.activity = activity
                card.waitingOn = nil
                notifiedInput.remove(cardId)
            }
            // `/clear` starts a new session in the same terminal; follow it, so
            // a restart resumes the conversation that is actually on screen.
            if let session = UUID(uuidString: event.sessionId), session != card.sessionId {
                card.sessionId = session
            }
            if let path = event.transcriptPath { card.transcriptPath = path }
            if let activity = effect.activity { card.activity = activity }
            if let waiting = effect.waitingOn { card.waitingOn = waiting }
            if let background = effect.background { card.background = background.isEmpty ? nil : background }
            if effect.startsConversation { card.hasConversation = true }
            if effect.unpinsStage { card.stagePinned = false }
            if let mode = event.permissionMode { card.permissionMode = mode }
            if effect.editsFiles { card.lastEditAt = Date() }
            if effect.working { card.stage = card.stage(running: true, hasChanges: false) }
            // Told to build, a design session starts changing the worktree:
            // the design is done with.
            if card.stage == .design, !card.stagePinned, effect.editsFiles, !effect.bySubagent,
               let path = event.toolInput?.filePath, DesignSighting.movesToBuild(path: path, cwd: card.cwd) {
                card.stage = .inProgress
            }
            if let designs = effect.designs {
                let known = Set((card.designs ?? []).map(\.url))
                newDesign = designs.contains { !known.contains($0.url) }
                card.designs = DesignSighting.merged(designs, over: card.designs)
            }
            if let plan = effect.plan {
                let merged = plan.merged(over: PlanSighting(text: card.plan, path: card.planPath))
                card.plan = merged.text
                card.planPath = merged.path
            }
            if event.putsUpNewPlan { card.planApproved = nil }
            if event.approvesPlan { card.planApproved = true }
        }
        let showing = selectedId == cardId ? tab(cardId) : nil
        if effect.plan != nil, showing != .plan { unseenPlans.insert(cardId) }
        if newDesign, showing != .design { unseenDesigns.insert(cardId) }
        if effect.publishesDesign { designsShared(cardId) }
        if showing == .changes, event.hookEventName == "PostToolUse" || event.hookEventName == "Stop" {
            changeTicks[cardId, default: 0] += 1
        }
        for target in [ReviewTarget.changes, .plan] where event.hookEventName == "Stop"
            || (event.hookEventName == "PostToolUse" && event.toolInput?.filePath == reviewURL(cardId, target).path) {
            readReplies(cardId, target)
        }
        if effect.classify {
            // Looks up the pull request too: a turn is where Claude opens one.
            scheduleClassify(cardId, lastMessage: event.lastAssistantMessage, delay: 1.0)
        }
        updateBadge()
        // A permission prompt in a driven card is the person's to answer, but
        // its steward should know the card is stuck. A plan is told above.
        if effect.activity == .needsInput, !dialogWasOpen, event.toolName != "ExitPlanMode", !planDialogs.contains(cardId),
           let card = card(cardId), drivenBySteward(card) {
            tellSteward(about: card, "“\(displayTitle(card))” (\(CardRef.short(cardId))) waits on the person"
                + (card.waitingOn.map { ": \($0)" } ?? ", in its terminal") + ". You can't answer it; it carries on once they do.")
        }
        // A steward that has finished its turn hears what happened meanwhile.
        if event.hookEventName == "Stop", let lane = stewardLane(cardId) { deliverInbox(lane.id) }
    }

    private func scheduleClassify(_ id: UUID, lastMessage: String?, delay: TimeInterval) {
        pendingClassify[id]?.cancel()
        pendingClassify[id] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.settleStage(id)
            guard !Task.isCancelled else { return }
            await self?.classify(id, lastMessage: lastMessage)
            self?.heardTurnEnd(id)
        }
    }

    /// Puts a card whose turn is over in its column: testing if the code has
    /// changed, release once its branch has a pull request.
    private func settleStage(_ id: UUID) async {
        guard let card = card(id) else { return }
        let turn = turns[id, default: 0]
        var changed = card.lastEditAt != nil
        if !changed { changed = await Worktrees.uncommittedChanges(at: card.cwd, env: environment) > 0 }
        if !changed, let base = card.baseCommit {
            changed = await Worktrees.commits(at: card.cwd, since: base, env: environment) > 0
        }
        await findPullRequest(id)
        // A prompt sent since means the session is working again; a session
        // waiting on its agents is still in progress.
        guard turns[id, default: 0] == turn, let activity = self.card(id)?.activity, activity != .running, activity != .waiting else { return }
        update(id) { card in
            card.stage = card.stage(running: false, hasChanges: changed)
        }
    }

    private func classify(_ id: UUID, lastMessage: String?) async {
        guard let card = card(id), let env = environment else { return }
        guard let transcript = card.transcriptPath else {
            classifyErrors[id] = "No transcript yet"
            return
        }
        let turn = turns[id, default: 0]
        classifying.insert(id)
        defer { classifying.remove(id) }
        do {
            let result = try await StageClassifier.classify(card: card, transcriptPath: transcript, lastMessage: lastMessage, env: env)
            classifyErrors[id] = nil
            let current = turns[id, default: 0] == turn
            update(id) { card in
                if !card.titledByPerson, !result.title.isEmpty { card.title = result.title }
                card.summary = result.summary
                // Only while nothing newer has happened: a prompt sent since
                // means the session has moved on from what was read. A
                // question asked in text leaves the card ready for review;
                // only a dialog waits on a person. A card waiting on its
                // agents has no question, whatever Claude said as it
                // launched them.
                if current, card.activity == .needsReview {
                    card.waitingOn = nil
                    leftQuestions[id] = result.waitingOn
                    if result.done || Vibes.saysNothingLeft(lastMessage) { leftDone.insert(id) } else { leftDone.remove(id) }
                }
            }
            updateBadge()
            if current, stopped.contains(id) {
                settled.insert(id)
                vibesFollowUp(id)
            }
        } catch {
            classifyErrors[id] = error.localizedDescription
            NSLog("Reeve: classifying \(id) failed: \(error.localizedDescription)")
        }
    }

    // MARK: VIBES MODE

    /// Whether VIBES MODE drives this card: the board's switch, or its own.
    /// Not once it has shipped; after that there is nothing left for it to do.
    func inVibes(_ card: Card) -> Bool {
        (vibes != nil || card.vibes == true) && card.shippedAt == nil && !card.isSteward
            // Its steward's to drive, or, paused, the person's.
            && lane(of: card).managed?.drives != true
    }

    /// Whether the steward of the card's lane drives it, in VIBES MODE's
    /// place: the lane is managed with Drives Its Cards on, and not paused.
    /// A paused steward hears nothing until it is resumed, so the person
    /// answers meanwhile.
    func drivenBySteward(_ card: Card) -> Bool {
        guard !card.isSteward, let managed = lane(of: card).managed else { return false }
        return managed.drives && !managed.paused
    }

    /// The header's switch. On, the board arms for two seconds and goes;
    /// off, it says what happened while you were out.
    func toggleVibes() {
        if let ledger = vibes {
            vibes = nil
            vibesArming = false
            let toast = "You’re back in the loop · \(count(ledger.moves, "move")) and \(count(ledger.merged, "merge")) while you were out"
            vibesToast = toast
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
                if self?.vibesToast == toast { self?.vibesToast = nil }
            }
        } else {
            vibes = VibesLedger()
            vibesToast = nil
            vibesArming = true
            // The two seconds are the undo: nothing is typed anywhere until
            // they are up, and nothing at all if the switch went off again.
            let since = vibes?.since
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.vibes?.since == since else { return }
                self.vibesArming = false
                self.vibesSweep()
            }
        }
        save()
    }

    /// A card in VIBES MODE on its own, or back out of it.
    func setVibes(_ id: UUID, _ on: Bool) {
        update(id) { card in
            card.vibes = on ? true : nil
            if on {
                card.shippedAt = nil
                card.vibesNudges = nil
            }
        }
        vibesSweep()
    }

    /// Every card whose turn has ended, given its next push. For when a card
    /// becomes VIBES MODE's to drive with nothing else happening to it.
    /// Then Backlog started, and a repo that has run dry asked what is next.
    private func vibesSweep() {
        for id in settled { vibesFollowUp(id) }
        startBacklog()
        thinkOfIdeas()
    }

    /// With the board's switch on, Backlog is where work starts rather than
    /// where it waits: every card in it is started, in the column VIBES MODE
    /// starts in. A worktree git won't make leaves the card for a person, with
    /// no dialog to ask about the folder: there is nobody to answer one. A
    /// card waiting on another that hasn't merged is held, and started by the
    /// sweep once that one merges.
    private func startBacklog() {
        guard vibes != nil, !vibesArming else { return }
        // A managed lane's backlog is its steward's to start, within its limit
        // and once the person approves.
        for card in cards where card.queued == true && !launching.contains(card.id) && !vibesStartFailed.contains(card.id)
            && lane(of: card).managed == nil {
            let id = card.id, name = "“\(displayTitle(card))”"
            if let blocker = blocker(of: id) {
                if vibesHeld.insert(id).inserted { vibes?.note("Holding \(name) · it waits on “\(displayTitle(blocker))”") }
                continue
            }
            vibesHeld.remove(id)
            Task {
                do {
                    // Planning, unless VIBES MODE skips it.
                    try await launch(id, mode: .plan, inFolder: false)
                } catch {
                    vibesStartFailed.insert(id)
                    vibes?.note("Couldn't start \(name) · left for you")
                    NSLog("Reeve: VIBES MODE starting \(id) failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Asks every repo that has run dry what should follow the card it
    /// shipped last. The board's switch only; see `Ideas`.
    private func thinkOfIdeas() {
        guard let since = vibes?.since, !vibesArming else { return }
        let repos = Set((cards + archive).filter { $0.shippedAt.map { $0 > since } ?? false }.map(Ideas.repo(of:)))
        for repo in repos.subtracting(thinking).sorted() {
            if let source = Ideas.source(for: repo, board: cards, archive: archive, since: since) {
                askForIdeas(after: source, in: repo)
            }
        }
    }

    /// One `claude -p` reading the repo and proposing what is next. Marked as
    /// asked as it starts, so a run that fails or thinks of nothing isn't
    /// tried again until something else in the repo ships.
    private func askForIdeas(after source: Card, in repo: String) {
        guard let env = environment else { return }
        thinking.insert(repo)
        markIdeasAsked(source.id)
        // Its own worktree if that is still there, since it holds the work
        // that just finished; the repo's checkout if not, which a card merged
        // and archived no longer has.
        let directory = [source.worktreePath, source.repoPath, source.cwd].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0) } ?? repo
        let history = (cards + archive).filter { Ideas.repo(of: $0) == repo }
        let prompt = Ideas.prompt(repo: repo, directory: directory, source: source, history: history)
        let title = source.title.isEmpty ? "New session" : source.title
        vibes?.note("Asking Claude what to build after “\(title)”")
        save()
        Task {
            defer { thinking.remove(repo) }
            do {
                let ideas = try await IdeaGenerator.think(prompt: prompt, in: directory, env: env)
                landIdeas(ideas, after: source, in: repo)
            } catch {
                vibes?.note("Couldn't think of what to build after “\(title)”")
                NSLog("Reeve: ideas after \(source.id) failed: \(error.localizedDescription)")
            }
        }
    }

    /// Into Backlog, in the lane of the card they were had after, each
    /// starting from the repo's own checkout. Nothing is flagged for VIBES
    /// MODE on its own: these go because the board's switch is on, and if it
    /// has gone off by the time they land they wait for a person like any
    /// other card in Backlog.
    private func landIdeas(_ ideas: [Ideas.Idea], after source: Card, in repo: String) {
        let history = (cards + archive).filter { Ideas.repo(of: $0) == repo }
        let accepted = Ideas.accepted(ideas, existingTitles: history.map(\.title))
        // Read now: a person may have moved it into another lane since.
        let lane = (card(source.id) ?? source).laneId
        let folder = repos.first { $0.path == repo }?.path ?? repo
        var made = 0
        for idea in accepted {
            var card = Card(title: idea.title, cwd: folder, stage: .backlog)
            card.titledByPerson = false
            card.queued = true
            card.brief = idea.brief
            card.laneId = lanes.contains { $0.id == lane } ? lane : nil
            card.ideaFrom = source.id
            cards.append(card)
            made += 1
        }
        if vibes != nil { vibes?.ideas = (vibes?.ideas ?? 0) + made }
        vibes?.note(Ideas.summary(made, after: source.title.isEmpty ? "New session" : source.title))
        save()
        startBacklog()
    }

    private func markIdeasAsked(_ id: UUID) {
        if card(id) != nil {
            update(id) { $0.ideasAsked = true }
        } else if let i = archive.firstIndex(where: { $0.id == id }) {
            archive[i].ideasAsked = true
            save()
        }
    }

    /// What VIBES MODE does with a card whose turn just ended: answer the
    /// question it left, push it to its next column, or call it shipped.
    private func vibesFollowUp(_ id: UUID) {
        guard settled.contains(id), let card = card(id), inVibes(card), live.contains(id) else { return }
        // A person may have something half-typed in the open card; text and an
        // Enter from here would send both.
        guard selectedId != id else { return }
        guard card.activity == .needsReview else { return }
        let name = "“\(displayTitle(card))”"
        // Its work builds on a card that hasn't merged: left settled, so the
        // sweep once that one merges picks it up.
        if let blocker = blocker(of: id) {
            if vibesHeld.insert(id).inserted { vibes?.note("Holding \(name) · it waits on “\(displayTitle(blocker))”") }
            return
        }
        vibesHeld.remove(id)
        settled.remove(id)
        let done = leftDone.remove(id) != nil
        switch Vibes.next(stage: card.stage, waitingOn: leftQuestions.removeValue(forKey: id), done: done, nudges: card.vibesNudges, options: vibesOptions) {
        case .answer:
            type(Vibes.answerYourself, into: id)
            update(id) { $0.vibesNudges = ($0.vibesNudges ?? VibesNudges(stage: $0.stage)).answering(in: $0.stage) }
            vibes?.questionsSelfAnswered += 1
            vibes?.note("Claude answered its own question on \(name)")
        case .nudge(let prompt, let step):
            push(id, prompt, step: step, name: name)
        case .checkShipped:
            Task { await checkShipped(id, name: name) }
        case .finish:
            Task { await finishDone(id, name: name) }
        case .giveUp:
            vibes?.note("Gave up pushing \(name) · left for you")
            settleRun(of: card, .failed, "VIBES MODE gave up · left for you")
        }
        save()
    }

    /// Types the next step in, and remembers it was said.
    private func push(_ id: UUID, _ prompt: String, step: VibesStep.Kind, name: String) {
        type(prompt, into: id)
        update(id) { $0.vibesNudges = ($0.vibesNudges ?? VibesNudges(stage: $0.stage)).adding(from: $0.stage, step: step) }
        vibes?.reviewsSkipped += 1
        vibes?.note(step == .ship
            ? "Shipping \(name) · \(vibesOptions.autoMerge ? "merging it" : "yours to merge")"
            : "Claude approved its own work on \(name) · nobody read it")
        save()
    }

    /// Claude was told to ship; whether it did is git's and GitHub's to say,
    /// not Claude's. Landed, the card is done: merged when its branch is on
    /// main, or with merging left to a person, when its pull request is up.
    /// Not landed, it is told again, until the pushes run out.
    private func checkShipped(_ id: UUID, name: String) async {
        guard let card = card(id) else { return }
        var merged = card.pullRequest?.state == .merged
        if !merged, let branch = card.branch, let repo = card.repoPath {
            merged = await Worktrees.isMerged(branch: branch, repo: repo, env: environment)
        }
        guard let card = self.card(id), inVibes(card) else { return }
        guard merged || (!vibesOptions.autoMerge && card.hasLivePullRequest) else {
            push(id, Vibes.ship(vibesOptions), step: .ship, name: name)
            return
        }
        update(id) { card in
            card.shippedAt = Date()
            card.merged = merged
            card.vibesNudges = nil
        }
        settleRun(of: card, .succeeded, merged ? "Merged → main" : "Pull request open · yours to merge")
        if merged {
            vibes?.merged += 1
            vibes?.note("Claude merged \(name) → main · 0 reviews")
        } else {
            vibes?.note("Pull request open on \(name) · yours to merge")
        }
        justShipped.insert(id)
        shipBeat += 1
        save()
        // Whatever waited on it can go on.
        vibesSweep()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in self?.justShipped.remove(id) }
        // It may have been the repo's last card.
        thinkOfIdeas()
    }

    /// The classifier read the card as done, with nothing that needed a file
    /// changed: it is closed into the Archive, summary and all. Only once git
    /// agrees nothing would be lost, and only while nothing has happened since.
    private func finishDone(_ id: UUID, name: String) async {
        let turn = turns[id, default: 0]
        if let lose = await closeWouldLose(id) {
            vibes?.note("\(name) looks done, but \(lose.summary) · left for you")
            save()
            return
        }
        guard let card = card(id), inVibes(card), card.activity == .needsReview,
              turns[id, default: 0] == turn, selectedId != id else { return }
        vibes?.note("\(name) done · nothing to ship, closed")
        close(id, archiving: true)
    }

    /// The plan dialog, approved unread. Enter takes its first option, a yes,
    /// which is selected when it opens; a moment's wait lets it draw first.
    /// A key that beat the dialog is sent again, twice, and after that the
    /// card says it is waiting rather than claim to be running.
    /// Done even with the card open: a dialog has no half-typed line to spoil.
    private func approvePlan(_ card: Card) {
        let id = card.id
        let view = terminals.view(for: id)
        approvingPlans.insert(id)
        for delay in [0.6, 2.1, 3.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard self?.approvingPlans.contains(id) == true else { return }
                view.send(txt: "\r")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) { [weak self] in
            guard let self, self.approvingPlans.remove(id) != nil else { return }
            self.update(id) { card in
                card.activity = .needsInput
                card.waitingOn = "Approve the plan?"
            }
            self.updateBadge()
        }
        vibes?.reviewsSkipped += 1
        vibes?.note("Claude approved its own plan on “\(displayTitle(card))” · nobody read it")
        save()
    }

    /// A person approves the plan from the Plan tab: Reeve picks the dialog's
    /// auto mode option, as they would in the terminal. The dialog is read off
    /// the screen, so the selection moves from wherever it is, and nothing is
    /// typed until the dialog is seen, nor Enter pressed until its selection
    /// is the approval. Otherwise the button comes back.
    func acceptPlan(_ id: UUID) {
        guard planDialogs.contains(id), live.contains(id), !acceptingPlans.contains(id), !approvingPlans.contains(id) else { return }
        acceptingPlans.insert(id)
        choosePlanApproval(id, tries: 3)
    }

    private func choosePlanApproval(_ id: UUID, tries: Int) {
        guard acceptingPlans.contains(id) else { return }
        guard let dialog = PlanDialog.find(onScreen: terminals.screen(id)) else {
            // Not drawn yet, perhaps.
            if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.choosePlanApproval(id, tries: tries - 1) }
            } else {
                acceptingPlans.remove(id)
            }
            return
        }
        let target = dialog.approval
        let view = terminals.view(for: id)
        // One key a write, so Claude Code reads each arrow as its own.
        let moves = dialog.moves(to: target)
        for (i, key) in moves.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(i)) { [weak self] in
                guard self?.acceptingPlans.contains(id) == true else { return }
                view.send(txt: key)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(moves.count) + 0.3) { [weak self] in
            guard let self, self.acceptingPlans.contains(id) else { return }
            guard PlanDialog.find(onScreen: self.terminals.screen(id))?.selected == target else {
                self.acceptingPlans.remove(id)
                return
            }
            view.send(txt: "\r")
            // A dialog that took the key says so with `ExitPlanMode`'s
            // PostToolUse; one that didn't gets its button back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.acceptingPlans.remove(id) }
        }
    }

    /// Types a line into the card's terminal and submits it, as a person would.
    private func type(_ text: String, into id: UUID) {
        vibesPrompts[id] = text
        terminals.send(text, to: id)
    }

    private func noteVibesReply(_ reply: VibesReply, on card: Card) {
        vibes?.questionsSelfAnswered += 1
        vibes?.note("Claude answered its own question on “\(displayTitle(card))”")
    }

    /// A prompt VIBES MODE didn't type is a person stepping in: the HUD says
    /// so, and the card's pushes start again from nothing.
    private func notePrompt(_ prompt: String?, on card: Card) {
        if let typed = vibesPrompts[card.id], prompt?.trimmingCharacters(in: .whitespacesAndNewlines) == typed {
            vibesPrompts[card.id] = nil
            return
        }
        // The first prompt is the card's brief, not someone stepping in.
        guard card.hasConversation else { return }
        update(card.id) { $0.vibesNudges = nil }
        vibes?.humanApprovals += 1
        vibes?.note("You stepped in on “\(displayTitle(card))”")
    }

    private func markHot(_ stage: Stage) {
        hotStages.insert(stage)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.hotStages.remove(stage) }
    }

    private func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    // MARK: Schedules

    /// Looks for schedules come due now, at the top of every minute after
    /// that, and on waking: a Mac asleep through a run time runs it once it wakes.
    private func startSchedules() {
        guard scheduleTimer == nil else { return }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tickSchedules() }
        }
        tickSchedules()
        armScheduleTimer()
    }

    /// A second into the next minute, so a run due at 9:00 starts at 9:00.
    private func armScheduleTimer() {
        let now = Date()
        let minute = Calendar.current.dateInterval(of: .minute, for: now)?.end ?? now.addingTimeInterval(60)
        let timer = Timer(fire: minute.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.tickSchedules()
                self?.armScheduleTimer()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        scheduleTimer = timer
    }

    /// Runs every schedule that has come due, once however many times it
    /// was missed. One whose last card hasn't shipped is skipped, and says so.
    private func tickSchedules(now: Date = Date()) {
        for schedule in schedules {
            guard let due = schedule.due(now: now) else { continue }
            updateSchedule(schedule.id) { $0.checkedThrough = now }
            // A card gone some way other than `close` can't hold the schedule up.
            if let running = schedule.runInFlight, let cardId = running.cardId, card(cardId) == nil, !archive.contains(where: { $0.id == cardId }) {
                updateSchedule(schedule.id) { $0.settle(cardId: cardId, .failed, detail: "Its card has gone") }
            }
            if let running = schedules.first(where: { $0.id == schedule.id })?.runInFlight {
                let paused = running.cardId.map { !live.contains($0) } ?? false
                updateSchedule(schedule.id) {
                    $0.record(ScheduleRun(scheduledFor: due.scheduledFor, status: .skipped,
                                          detail: paused ? "The last run’s card is paused · open it to carry on" : "The last run is still going",
                                          late: due.late))
                }
                continue
            }
            fire(schedule.id, scheduledFor: due.scheduledFor, late: due.late)
        }
    }

    /// Run now: a card straight away, whatever the last run is doing.
    func runSchedule(_ id: UUID) {
        fire(id, scheduledFor: Date(), late: false, manual: true)
    }

    /// One run: a card in the schedule's repo, on its prompt, straight into
    /// In Progress with VIBES MODE on. Never the dialog that offers to work
    /// in the folder when git won't make a worktree: there is nobody to
    /// answer it, so the run fails instead.
    private func fire(_ id: UUID, scheduledFor: Date, late: Bool, manual: Bool = false) {
        guard let schedule = schedules.first(where: { $0.id == id }) else { return }
        guard FileManager.default.fileExists(atPath: schedule.repoPath) else {
            return updateSchedule(id) {
                $0.record(ScheduleRun(scheduledFor: scheduledFor, status: .failed, detail: "\(schedule.repoPath) isn’t there any more", late: late, manual: manual))
            }
        }
        let name = schedule.name.isEmpty ? "Scheduled" : schedule.name
        let title = "\(name) · \(scheduledFor.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
        Task {
            do {
                let card = try await createCard(cwd: schedule.repoPath, title: title, prompt: schedule.prompt, mode: .build,
                                                model: schedule.model, effort: schedule.effort, vibes: true, lane: schedule.laneId,
                                                open: false, inFolder: false, scheduleId: id)
                updateSchedule(id) { $0.record(ScheduleRun(scheduledFor: scheduledFor, cardId: card.id, status: .running, late: late, manual: manual)) }
            } catch {
                NSLog("Reeve: schedule \(id) couldn't start a card: \(error.localizedDescription)")
                updateSchedule(id) {
                    $0.record(ScheduleRun(scheduledFor: scheduledFor, status: .failed, detail: "Couldn’t start a card: \(error.localizedDescription)", late: late, manual: manual))
                }
            }
        }
    }

    /// How a scheduled card's run came out. Nothing for any other card.
    private func settleRun(of card: Card, _ status: ScheduleRun.Status, _ detail: String) {
        guard let scheduleId = card.scheduleId else { return }
        updateSchedule(scheduleId) { $0.settle(cardId: card.id, status, detail: detail) }
    }

    @discardableResult
    func addSchedule(_ schedule: Schedule) -> Schedule {
        var schedule = schedule
        schedule.checkedThrough = Date()
        schedules.append(schedule)
        save()
        return schedule
    }

    /// Saves a schedule's edits, onto its runs as they are now (see `Schedule.applying`).
    func saveSchedule(_ edited: Schedule) {
        updateSchedule(edited.id) { $0 = $0.applying(edited) }
    }

    /// Its cards stay on the board, as cards of nobody's.
    func deleteSchedule(_ id: UUID) {
        schedules.removeAll { $0.id == id }
        for card in cards where card.scheduleId == id { update(card.id) { $0.scheduleId = nil } }
        save()
    }

    private func updateSchedule(_ id: UUID, _ change: (inout Schedule) -> Void) {
        guard let index = schedules.firstIndex(where: { $0.id == id }) else { return }
        var schedule = schedules[index]
        change(&schedule)
        guard schedule != schedules[index] else { return }
        schedules[index] = schedule
        save()
    }

    // MARK: Review

    /// What a review is of: the card's changes, or its plan.
    enum ReviewTarget {
        case changes, plan
    }

    func reviewURL(_ id: UUID, _ target: ReviewTarget = .changes) -> URL {
        reviewsDir.appendingPathComponent(id.uuidString + (target == .plan ? "-plan" : "") + ".json")
    }

    /// The card's threads on the target.
    private func threads(_ card: Card, _ target: ReviewTarget) -> [ReviewThread]? {
        target == .plan ? card.planReview : card.review
    }

    /// Why a review can't go to the card's session right now, if it can't.
    /// While Claude works it can: Claude Code queues the prompt. A plan's
    /// review can go in plan mode, and answer the plan dialog.
    func reviewBlocker(_ id: UUID, _ target: ReviewTarget = .changes) -> String? {
        guard let card = card(id) else { return nil }
        switch target {
        case .changes:
            if card.activity == .needsInput { return "Claude is waiting on you in the terminal. Answer it first." }
            if card.permissionMode == "plan" { return "Claude is in plan mode, where it can't change code. Leave plan mode in the terminal first." }
        case .plan:
            if acceptingPlans.contains(id) || approvingPlans.contains(id) || answeringPlans.contains(id) { return "The plan dialog is being answered." }
            if card.activity == .needsInput, !planDialogs.contains(id) { return "Claude is waiting on you in the terminal. Answer it first." }
        }
        return nil
    }

    /// A new comment on a line. Sent now, or kept as part of a review.
    func comment(on anchor: ReviewAnchor, _ body: String, in id: UUID, _ target: ReviewTarget = .changes, send: Bool) {
        let thread = ReviewThread(anchor: anchor, messages: [ReviewMessage(author: .person, body: body, pending: true)])
        updateReview(id, target) { $0.append(thread) }
        if send { submitReview(id, target, only: thread.id) }
    }

    /// The person answers a thread. Sent now, or kept as part of a review.
    func reply(to threadId: UUID, _ body: String, in id: UUID, _ target: ReviewTarget = .changes, send: Bool) {
        updateReview(id, target) { threads in
            guard let i = threads.firstIndex(where: { $0.id == threadId }) else { return }
            threads[i].messages.append(ReviewMessage(author: .person, body: body, pending: true))
            threads[i].resolved = false
        }
        if send { submitReview(id, target, only: threadId) }
    }

    /// Drops a thread's unsent drafts, and the thread with them if that was all it had.
    func discardDrafts(_ threadId: UUID, in id: UUID, _ target: ReviewTarget = .changes) {
        updateReview(id, target) { threads in
            guard let i = threads.firstIndex(where: { $0.id == threadId }) else { return }
            threads[i].messages.removeAll { $0.pending }
            if threads[i].messages.isEmpty { threads.remove(at: i) }
        }
    }

    func resolve(_ threadId: UUID, _ resolved: Bool, in id: UUID, _ target: ReviewTarget = .changes) {
        updateReview(id, target) { threads in
            guard let i = threads.firstIndex(where: { $0.id == threadId }) else { return }
            threads[i].resolved = resolved
        }
    }

    /// Sends the card's drafts to Claude (or one thread's): writes every
    /// thread waiting on a reply to the review file and asks the session,
    /// woken if it is asleep, to answer them there. A plan's review, while
    /// the plan dialog is open, goes in as the dialog's feedback.
    func submitReview(_ id: UUID, _ target: ReviewTarget = .changes, only threadId: UUID? = nil) {
        guard reviewBlocker(id, target) == nil else { return }
        // A reply already in the file would go with the rewrite.
        readReplies(id, target)
        updateReview(id, target) { threads in
            for i in threads.indices where threadId == nil || threads[i].id == threadId {
                for m in threads[i].messages.indices { threads[i].messages[m].pending = false }
            }
        }
        guard let card = card(id), let threads = threads(card, target), threads.contains(where: { $0.awaitingReply && !$0.resolved }) else { return }
        let url = reviewURL(id, target)
        let data = target == .plan ? ReviewFile.encode(plan: threads, planPath: card.planPath) : ReviewFile.encode(threads)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("Reeve: writing the review for \(id) failed: \(error.localizedDescription)")
            return
        }
        let prompt = target == .plan ? ReviewFile.prompt(plan: url.path) : ReviewFile.prompt(path: url.path)
        if target == .plan, planDialogs.contains(id), live.contains(id) {
            answeringPlans.insert(id)
            answerPlanDialog(id, with: prompt, tries: 3)
        } else if live.contains(id) {
            terminals.send(prompt, to: id)
        } else {
            start(card, prompt: prompt)
        }
    }

    /// Puts `prompt` to Claude through the plan dialog: its last option, the
    /// one that doesn't approve, as the person would. "Tell Claude what to
    /// change" takes the text in place; an older "No, keep planning" goes
    /// back to the prompt, where the text is typed. As with approving, the
    /// selection is read off the screen before anything is typed, and Enter
    /// is pressed only once it is on that option: Enter anywhere else would
    /// approve the plan.
    private func answerPlanDialog(_ id: UUID, with prompt: String, tries: Int) {
        guard answeringPlans.contains(id) else { return }
        guard let dialog = PlanDialog.find(onScreen: terminals.screen(id)), let target = dialog.feedback else {
            if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.answerPlanDialog(id, with: prompt, tries: tries - 1) }
            } else {
                answeringPlans.remove(id)
            }
            return
        }
        let inPlace = !dialog.options[target].hasPrefix("No")
        let view = terminals.view(for: id)
        let moves = dialog.moves(to: target)
        for (i, key) in moves.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(i)) { [weak self] in
                guard self?.answeringPlans.contains(id) == true else { return }
                view.send(txt: key)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(moves.count) + 0.3) { [weak self] in
            guard let self, self.answeringPlans.contains(id) else { return }
            guard PlanDialog.find(onScreen: self.terminals.screen(id))?.selected == target else {
                self.answeringPlans.remove(id)
                return
            }
            if inPlace {
                // Typed into the option, then submitted from it.
                self.terminals.send(prompt, to: id)
            } else {
                view.send(txt: "\r")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.terminals.send(prompt, to: id) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.answeringPlans.remove(id) }
        }
    }

    /// Takes in whatever Claude has replied in the card's review file.
    private func readReplies(_ id: UUID, _ target: ReviewTarget) {
        guard let card = card(id), threads(card, target)?.contains(where: \.awaitingReply) == true,
              let data = try? Data(contentsOf: reviewURL(id, target)) else { return }
        updateReview(id, target) { $0 = ReviewFile.merge(data, into: $0) }
    }

    private func updateReview(_ id: UUID, _ target: ReviewTarget, _ change: (inout [ReviewThread]) -> Void) {
        update(id) { card in
            var threads = (target == .plan ? card.planReview : card.review) ?? []
            change(&threads)
            if target == .plan {
                card.planReview = threads.isEmpty ? nil : threads
            } else {
                card.review = threads.isEmpty ? nil : threads
            }
        }
    }

    // MARK: Pull requests

    /// Looks up the pull requests from every branch the card's worktree has
    /// been on: the one it is on now, which Claude may have switched to from
    /// the one Reeve made, and the ones it left. A branch gh can't say about
    /// keeps the pull requests it had.
    func refreshPullRequest(_ id: UUID, recheck: Bool = false) {
        Task { await findPullRequest(id, recheck: recheck) }
    }

    /// A pull request found open or merged on the card's branch moves the
    /// card to Release.
    func findPullRequest(_ id: UUID, recheck: Bool = false) async {
        guard let card = card(id), let worktree = card.worktreePath, let env = environment,
              !findingPullRequests.contains(id), FileManager.default.fileExists(atPath: worktree) else { return }
        findingPullRequests.insert(id)
        defer {
            findingPullRequests.remove(id)
            recheckMergeable(id, again: recheck)
        }
        let head = await Worktrees.currentBranch(at: worktree, env: env)
        let owns = Set([head, card.branch].compactMap { $0 })
        let tracked = card.pullRequests ?? []
        // A branch whose pull requests have all merged has nothing left to say.
        let settled = Set(tracked.map(\.branch)).filter { branch in
            !owns.contains(branch) && tracked.allSatisfy { $0.branch != branch || $0.state == .merged }
        }
        var branches: [String] = []
        for branch in [head, card.branch].compactMap({ $0 }) + tracked.map(\.branch)
            + (await Worktrees.reflogBranches(at: worktree, env: env))
        where !branch.isEmpty && !settled.contains(branch) && !branches.contains(branch) {
            branches.append(branch)
        }
        // A few at a time, so the end of a turn isn't waiting on one gh after
        // another, and a launch that refreshes every card doesn't start dozens.
        let answers = await withTaskGroup(of: [PullRequest]?.self) { group in
            var pending = branches[...]
            var answers: [[PullRequest]?] = []
            func next() {
                guard let branch = pending.popFirst() else { return }
                group.addTask { await PullRequests.find(branch: branch, in: worktree, env: env) }
            }
            for _ in 0..<4 { next() }
            for await answer in group {
                answers.append(answer)
                next()
            }
            return answers
        }
        guard answers.contains(where: { $0 != nil }) else { return }
        let wasMerged = self.card(id)?.pullRequest?.state == .merged
        let found = PullRequest.belonging(answers.compactMap { $0 }.flatMap { $0 }, owns: owns, tracked: tracked, since: card.createdAt)
        update(id) { card in
            let all = PullRequest.merge(card.pullRequests ?? [], found)
            card.pullRequests = all.isEmpty ? nil : all
            // Never written to `card.branch`: closing the card deletes that one.
            if let head { card.headBranch = head }
            if card.hasLivePullRequest, !card.stagePinned { card.stage = .release }
        }
        // Merged, whatever waited on it can go on.
        if let card = self.card(id), let pr = card.pullRequest, pr.state == .merged {
            // However it got there: a person may have seen it through.
            settleRun(of: card, .succeeded, "Merged")
            if cards.contains(where: { $0.dependsOnId == id }) { vibesSweep() }
            if !wasMerged { tellSteward(about: card, "“\(displayTitle(card))” merged: PR #\(pr.number).", wake: .merged) }
        }
    }

    /// GitHub works out whether a pull request merges cleanly only once it is
    /// asked, so the first look after a push is usually `unknown`, and nothing
    /// else here looks again until a turn ends. A Release card's is asked a
    /// few more times, so its Merge button turns up without anyone opening it.
    private func recheckMergeable(_ id: UUID, again: Bool) {
        guard let card = card(id), card.stage == .release, let pr = card.pullRequest,
              pr.state == .open, pr.mergeable == .unknown else {
            mergeableRechecks[id] = nil
            return
        }
        let tries = again ? mergeableRechecks[id, default: 0] : 0
        guard tries < 4 else { return }
        mergeableRechecks[id] = tries + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.refreshPullRequest(id, recheck: true) }
    }

    /// Lands a Release card's pull request on GitHub, squashed. Only what the
    /// board offers: the card has to be `canMergePullRequest`, and GitHub is
    /// asked again first, since Claude may have pushed since it last said.
    /// Anything gh refuses (a branch protection rule, a required review, a
    /// token without `workflow`) is thrown in its words and kept on the card.
    /// Returns where the pull request stands after: merged, or still open
    /// when GitHub queued it rather than landing it.
    @discardableResult
    func mergePullRequest(_ id: UUID) async throws -> PullRequest.State {
        guard let card = card(id) else { throw APIError("no such card") }
        guard !merging.contains(id) else { throw APIError("already merging", detail: card.pullRequest?.url) }
        merging.insert(id)
        mergeErrors[id] = nil
        defer { merging.remove(id) }
        return try await merge(card)
    }

    private func merge(_ card: Card) async throws -> PullRequest.State {
        guard card.stage == .release else {
            throw APIError("only a Release card's pull request is merged", detail: "it is in \(card.stage.label)")
        }
        guard let pr = card.pullRequest else {
            throw APIError("nothing to merge", detail: "the card has no pull request" + (card.branch.map { " from \($0)" } ?? ""))
        }
        guard pr.state == .open else {
            throw APIError("#\(pr.number) is \(pr.state.rawValue)", detail: pr.state == .draft ? "mark it ready for review first" : pr.url)
        }
        // The order the work has to land in is kept here too: a card told to
        // wait after it had started could otherwise merge first.
        if let blocker = blocker(of: card.id) {
            throw APIError("waits on “\(displayTitle(blocker))”, which hasn't merged",
                           detail: "\(CardRef.short(blocker.id)) is in \(Dependency.status(of: blocker)); merge it first")
        }
        let directory = [card.repoPath, card.worktreePath, card.cwd].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0) } ?? card.cwd
        let env = environment
        do {
            var now = try await PullRequests.view(url: pr.url, in: directory, env: env)
            // Asking is what sets GitHub working it out; it answers in seconds.
            for _ in 0..<3 where now.state == .open && now.mergeable == .unknown {
                try? await Task.sleep(for: .seconds(2))
                now = try await PullRequests.view(url: pr.url, in: directory, env: env)
            }
            noteMergeable(card.id, number: pr.number, now.state, now.mergeable)
            guard now.state == .open else {
                throw APIError("#\(pr.number) is \(now.state.rawValue)", detail: now.state == .draft ? "mark it ready for review first" : pr.url)
            }
            guard now.mergeable == .mergeable else {
                throw APIError("GitHub doesn't say #\(pr.number) merges cleanly",
                               detail: now.mergeable == .conflicting ? "it conflicts with its base branch" : "it is still working that out; try again in a moment")
            }
            try await PullRequests.merge(url: pr.url, in: directory, env: env)
        } catch {
            // GitHub's answer, kept under the card's button whoever asked;
            // a refusal before asking is only the asker's.
            let failure = switch error {
            case let error as APIError: error
            case let refusal as PullRequests.Refusal: APIError("couldn't merge #\(pr.number)", detail: refusal.message)
            default: APIError("couldn't merge #\(pr.number)", detail: error.localizedDescription)
            }
            mergeErrors[card.id] = failure.detail.map { "\(failure.error): \($0)" } ?? failure.error
            throw failure
        }
        // Asked rather than assumed: a repo with a merge queue takes the
        // pull request and lands it later.
        var after = PullRequest.State.merged
        if let now = try? await PullRequests.view(url: pr.url, in: directory, env: env) {
            noteMergeable(card.id, number: pr.number, now.state, now.mergeable)
            after = now.state
        }
        refreshPullRequest(card.id)
        return after
    }

    private func noteMergeable(_ id: UUID, number: Int, _ state: PullRequest.State, _ mergeable: PullRequest.Mergeable) {
        update(id) { card in
            card.pullRequests = card.pullRequests?.map { pr in
                guard pr.number == number else { return pr }
                var pr = pr
                pr.state = state
                pr.mergeable = mergeable
                return pr
            }
        }
    }

    func clearMergeError(_ id: UUID) {
        mergeErrors[id] = nil
    }

    /// The card as `reeve` sees it.
    func apiCard(_ card: Card) -> APICard {
        APICard(card: card, live: live.contains(card.id), starting: starting.contains(card.id),
                dialogOpen: dialogOpen.contains(card.id), displayTitle: displayTitle(card), dependsOn: dependencyLink(card),
                lastMessage: lastMessages[card.id])
    }

    // MARK: Persistence

    private func update(_ id: UUID, _ change: (inout Card) -> Void) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        var card = cards[index]
        let before = card
        change(&card)
        guard card != before else { return }
        card.updatedAt = Date()
        cards[index] = card
        if card.stage != before.stage, vibes != nil {
            markHot(card.stage)
            // A card that moved itself; a person's move pins it.
            if !card.stagePinned {
                vibes?.moves += 1
                vibes?.note("“\(displayTitle(card))” → \(card.stage.label)")
            }
        }
        save()
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: storeURL),
              let saved = try? decoder.decode(SavedBoard.self, from: data) else {
            repos = seededRepos()
            return
        }
        // Nothing is running after a restart; a card left mid-turn says so.
        cards = saved.cards.map { card in
            var card = card
            if card.activity == .running || card.activity == .waiting { card.activity = .idle }
            card.background = nil
            return card
        }
        // Before anything below saves the board.
        repos = saved.repos ?? seededRepos()
        if let saved = saved.lanes, !saved.isEmpty { lanes = saved }
        // Launch lands on the board; opening a card is what starts its session.
        updateBadge()
        vibes = saved.vibes
        vibesOptions = saved.vibesOptions ?? VibesOptions()
        archive = saved.archive ?? []
        schedules = saved.schedules ?? []
        pendingRemovals = saved.pendingRemovals ?? []
        pendingRemovals.forEach(removeWorktree)
    }

    /// A board saved before there were repos starts with the folders its
    /// cards were made in, and the ones the new card sheet remembered. Not
    /// a scratch folder in /tmp, which is where smoke tests start cards.
    private func seededRepos() -> [Repo] {
        let recent = Preferences.store.stringArray(forKey: "recentFolders") ?? []
        return Repo.seeded(from: recent + cards.compactMap { $0.repoPath ?? ($0.worktreePath == nil ? $0.cwd : nil) })
            .filter { !$0.path.hasPrefix("/tmp/") && !$0.path.hasPrefix("/private/tmp/") && FileManager.default.fileExists(atPath: $0.path) }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(SavedBoard(cards: cards, archive: archive, selectedId: selectedId, pendingRemovals: pendingRemovals, vibes: vibes, vibesOptions: vibesOptions, repos: repos, lanes: lanes, schedules: schedules)) else { return }
        try? data.write(to: storeURL, options: .atomic)
        // Every change comes through here, so the hooks never answer off a stale list.
        server?.vibesCards.set(Set(cards.filter(inVibes).map(\.id)))
        server?.stewardCards.set(Set(cards.filter(drivenBySteward).map(\.id)))
    }

    /// The Dock says how many cards are waiting on you.
    private func updateBadge() {
        let waiting = cards.filter { $0.activity == .needsInput }.count
        NSApp?.dockTile.badgeLabel = waiting > 0 ? String(waiting) : nil
    }

    private struct SavedBoard: Codable {
        var cards: [Card]
        var archive: [Card]?
        var selectedId: UUID?
        /// Worktrees of closed cards that git hasn't finished removing.
        var pendingRemovals: [WorktreeRemoval]?
        var vibes: VibesLedger?
        var vibesOptions: VibesOptions?
        var repos: [Repo]?
        var lanes: [Lane]?
        var schedules: [Schedule]?
    }

    private struct WorktreeRemoval: Codable, Equatable {
        var path: String
        var repo: String
        var branch: String?
    }
}
