import Foundation
import ReeveKit

/// `reeve lane <name>`: the swimlanes, and the managed ones' goals and stewards.
let laneVerbs: [Verb] = [
    laneListVerb, laneShowVerb, laneAddVerb, laneEditVerb, laneManageVerb, laneUnmanageVerb,
    lanePlanVerb, laneNoteVerb, laneDoneVerb, lanePauseVerb, laneResumeVerb,
]

private func lanePath(_ lane: APILane) -> String {
    "/api/lanes/\(lane.lane.id.uuidString)"
}

/// The `ManageBody` the managing options describe, or nil when there are none.
private func manageBody(_ args: Arguments, required: Bool) throws -> ManageBody? {
    guard let goal = args.value("goal") else {
        if required { throw UsageError("--goal is needed to manage a lane") }
        for option in ["done-when", "autonomy", "limit", "wake", "repo", "model", "effort"] where args.value(option) != nil {
            throw UsageError("--\(option) needs --goal")
        }
        if args.has("drive") { throw UsageError("--drive needs --goal") }
        return nil
    }
    let doneWhen = try doneWhen(args)
    if doneWhen == nil, !args.has("ongoing") {
        throw UsageError("--done-when TEXT, or --ongoing for a goal with no finish line")
    }
    let here = FileManager.default.currentDirectoryPath
    let repo = URL(fileURLWithPath: (args.value("repo").map { ($0 as NSString).expandingTildeInPath }) ?? here,
                   relativeTo: URL(fileURLWithPath: here, isDirectory: true)).standardizedFileURL.path
    if let effort = args.value("effort"), !Launch.efforts.contains(effort) {
        throw UsageError("unknown effort “\(effort)”: \(Launch.efforts.joined(separator: ", "))")
    }
    return ManageBody(goal: goal, doneWhen: doneWhen ?? nil, autonomy: try autonomy(args) ?? .propose,
                      drives: try drives(args) ?? false, limit: try limit(args) ?? Steward.defaultLimit, wakeOn: try wakes(args) ?? Steward.defaultWakeOn,
                      repo: repo, model: args.value("model"), effort: args.value("effort"))
}

/// `--done-when TEXT` or `--ongoing`: some(text), some(nil) for ongoing, nil for neither.
private func doneWhen(_ args: Arguments) throws -> String?? {
    switch (args.value("done-when"), args.has("ongoing")) {
    case (_?, true): throw UsageError("--done-when or --ongoing, not both")
    case let (text?, false): return .some(text)
    case (nil, true): return .some(nil)
    case (nil, false): return nil
    }
}

private func autonomy(_ args: Arguments) throws -> Steward.Autonomy? {
    guard let given = args.value("autonomy") else { return nil }
    guard let autonomy = Steward.Autonomy(rawValue: given) else { throw UsageError("unknown autonomy “\(given)”: propose or start") }
    return autonomy
}

/// `--drive` or `--no-drive`: whether the steward drives its cards, or nil for neither.
private func drives(_ args: Arguments) throws -> Bool? {
    switch (args.has("drive"), args.has("no-drive")) {
    case (true, true): throw UsageError("--drive or --no-drive, not both")
    case (true, false): return true
    case (false, true): return false
    case (false, false): return nil
    }
}

private func limit(_ args: Arguments) throws -> Int? {
    guard let given = args.value("limit") else { return nil }
    guard let n = Int(given), n >= 1 else { throw UsageError("--limit takes a number from 1") }
    return n
}

private func wakes(_ args: Arguments) throws -> [Steward.Wake]? {
    guard let given = args.value("wake") else { return nil }
    let names = ["turn": Steward.Wake.turnEnded, "merge": .merged, "main": .mainMerged]
    return try given.split(separator: ",").map { word in
        let key = word.trimmingCharacters(in: .whitespaces)
        guard let wake = names[key] ?? Steward.Wake(rawValue: key) else { throw UsageError("unknown --wake “\(key)”: turn, merge, main") }
        return wake
    }
}

private let managingOptions = """
      --goal TEXT                what the steward works toward
      --done-when TEXT           when the goal is met …
      --ongoing                  … or no finish line: keep the goal true
      --repo DIR                 the repo the steward files cards in (default: here)
      --autonomy propose|start   propose: its cards wait for your approval (default);
                                 start: it starts them itself
      --drive                    it drives its cards as VIBES MODE would: their questions
                                 and plans go to it, and it pushes them on and resumes them
      --limit N                  cards in design, planning or in-progress at once (default 2)
      --wake turn,merge,main     what wakes it: a lane card's turn ending, one merging,
                                 anything merging to main (default turn,merge)
      --model MODEL, --effort EFFORT   the steward's, see `reeve models`
"""

private let managingValued: Set<String> = ["goal", "done-when", "repo", "autonomy", "limit", "wake", "model", "effort"]

private func describe(_ api: APILane) -> String {
    let lane = api.lane
    guard let managed = lane.managed else { return "\(lane.name) (not managed)" }
    var facts: [[String]] = [
        ["Id", lane.id.uuidString.lowercased()],
        ["Goal", managed.goal],
        ["Done when", managed.doneWhen ?? "ongoing"],
        ["Steward", api.steward.map { "\($0.state.rawValue) · \($0.line)" } ?? "?"],
        ["Rules", "\(managed.autonomy == .propose ? "you approve its cards" : "starts its own cards"), "
            + (managed.drives ? "drives them, " : "")
            + "at most \(managed.limit) working"],
        ["Repo", managed.repoPath],
    ]
    if let session = api.session { facts.append(["Session", session.short]) }
    var text = lane.name + "\n" + Table.format(facts, indent: "  ")
    if !managed.plan.isEmpty {
        text += "\n\nPlan\n" + managed.plan.enumerated().map { i, step in
            "  \(i + 1). \(step.title)" + (step.cardId.map { " (\(CardRef.short($0)))" } ?? "")
        }.joined(separator: "\n")
    }
    if !managed.log.isEmpty {
        text += "\n\nWhat Reeve did\n" + Table.format(managed.log.prefix(10).map { [when($0.at), $0.text] }, indent: "  ")
    }
    return text
}

let laneListVerb = Verb(
    name: "list",
    usage: """
    reeve lane list [--json]

    The swimlanes, top to bottom, and how each managed one's steward stands.
    """,
    flags: ["json"]
) { args in
    let lanes = try await Client.connect().lanes()
    if args.has("json") {
        try printJSON(lanes)
        return .ok
    }
    out(Table.format(lanes.map { api in
        [api.lane.managed == nil ? " " : "◆", api.lane.name, api.steward.map { "\($0.state.rawValue): \($0.line)" } ?? ""]
    }))
    return .ok
}

let laneShowVerb = Verb(
    name: "show",
    usage: """
    reeve lane show [<lane>] [--json]

    A lane: its goal, its steward, the plan, and what the steward did. With no
    lane, the one this steward runs.
    """,
    flags: ["json"]
) { args in
    guard args.positionals.count <= 1 else { throw UsageError("one lane at a time") }
    let lane = try await Client.connect().lane(args.positionals.first)
    if args.has("json") {
        try printJSON(lane)
    } else {
        out(describe(lane))
    }
    return .ok
}

let laneAddVerb = Verb(
    name: "add",
    usage: """
    reeve lane add <name…> [--goal TEXT (--done-when TEXT | --ongoing)] [options] [--json]

    A new swimlane. With --goal it is managed: Reeve starts a steward that
    files and starts cards in it toward the goal.
    \(managingOptions)
    """,
    valued: managingValued, flags: ["ongoing", "drive", "json"]
) { args in
    let name = args.positionals.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { throw UsageError("what is it called?") }
    let body = CreateLaneBody(name: name, managed: try manageBody(args, required: false))
    let lane: APILane = try await Client.connect().call("POST", "/api/lanes", body: body)
    if args.has("json") {
        try printJSON(lane)
    } else {
        out("Added \(lane.lane.name)" + (lane.lane.managed == nil ? "" : ", and started its steward"))
    }
    return .ok
}

let laneEditVerb = Verb(
    name: "edit",
    usage: """
    reeve lane edit [<lane>] [--name NAME] [--goal TEXT] [--done-when TEXT | --ongoing]
                    [--autonomy propose|start] [--drive | --no-drive] [--limit N] [--wake …] [--json]

    Renames a lane, or changes a managed one's brief. Its steward is told.
    """,
    valued: ["name", "goal", "done-when", "autonomy", "limit", "wake"], flags: ["ongoing", "drive", "no-drive", "json"]
) { args in
    guard args.positionals.count <= 1 else { throw UsageError("one lane at a time") }
    var body = EditLaneBody(name: args.value("name"), goal: args.value("goal"), autonomy: try autonomy(args),
                            drives: try drives(args), limit: try limit(args), wakeOn: try wakes(args))
    if let done = try doneWhen(args) { body.doneWhen = done ?? "" }
    guard body.name != nil || body.changesBrief else { throw UsageError("nothing to change") }
    let client = try Client.connect()
    let lane = try await client.lane(args.positionals.first)
    let edited: APILane = try await client.call("PATCH", lanePath(lane), body: body)
    if args.has("json") { try printJSON(edited) } else { out("Changed \(edited.lane.name)") }
    return .ok
}

let laneManageVerb = Verb(
    name: "manage",
    usage: """
    reeve lane manage <lane> --goal TEXT (--done-when TEXT | --ongoing) [options] [--json]

    Lets Reeve run a lane: starts a steward that reads the cards already in it
    and works toward the goal.
    \(managingOptions)
    """,
    valued: managingValued, flags: ["ongoing", "drive", "json"]
) { args in
    guard args.positionals.count == 1 else { throw UsageError("which lane?") }
    let client = try Client.connect()
    let lane = try await client.lane(args.positionals[0])
    let managed: APILane = try await client.call("POST", lanePath(lane) + "/manage", body: try manageBody(args, required: true))
    if args.has("json") { try printJSON(managed) } else { out("Reeve runs \(managed.lane.name) now") }
    return .ok
}

let laneUnmanageVerb = Verb(
    name: "unmanage",
    usage: """
    reeve lane unmanage <lane> [--json]

    Ends a lane's steward. Its cards stay where they are, and the lane is yours again.
    """,
    flags: ["json"]
) { args in
    guard args.positionals.count == 1 else { throw UsageError("which lane?") }
    let client = try Client.connect()
    let lane = try await client.lane(args.positionals[0])
    let after: APILane = try await client.call("POST", lanePath(lane) + "/unmanage", body: [String: String]())
    if args.has("json") { try printJSON(after) } else { out("\(after.lane.name) is yours again") }
    return .ok
}

let lanePlanVerb = Verb(
    name: "plan",
    usage: """
    reeve lane plan <step…> [--file PATH|-] [--lane LANE] [--json]

    Sets the steward's plan, in order: each step a card's title, or work not
    filed yet. With --file, one step per line.
    """,
    valued: ["file", "lane"], flags: ["json"]
) { args in
    var steps = args.positionals
    if let file = args.value("file") {
        guard steps.isEmpty else { throw UsageError("the steps or --file, not both") }
        steps = try readText(file).split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^(\d+[.)]|[-*])\s*"#, with: "", options: .regularExpression)
        }
    }
    steps = steps.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    guard !steps.isEmpty else { throw UsageError("no steps") }
    let client = try Client.connect()
    let lane = try await client.lane(args.value("lane"))
    let after: APILane = try await client.call("POST", lanePath(lane) + "/plan", body: LanePlanBody(steps: steps))
    if args.has("json") { try printJSON(after) } else { out("\(after.lane.name)'s plan has \(steps.count) step\(steps.count == 1 ? "" : "s")") }
    return .ok
}

let laneNoteVerb = Verb(
    name: "note",
    usage: """
    reeve lane note <text…> [--lane LANE] [--json]

    Adds a line to the lane's log: what the steward did, and why.
    """,
    valued: ["lane"], flags: ["json"]
) { args in
    let text = args.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw UsageError("nothing to note") }
    let client = try Client.connect()
    let lane = try await client.lane(args.value("lane"))
    let after: APILane = try await client.call("POST", lanePath(lane) + "/note", body: LaneNoteBody(text: text))
    if args.has("json") { try printJSON(after) } else { out("Noted in \(after.lane.name)") }
    return .ok
}

let laneDoneVerb = Verb(
    name: "done",
    usage: """
    reeve lane done [--lane LANE] [--json]

    Says the lane's goal is met: "done when" holds. The person reviews it and
    closes the lane.
    """,
    valued: ["lane"], flags: ["json"]
) { args in
    let client = try Client.connect()
    let lane = try await client.lane(args.value("lane"))
    let after: APILane = try await client.call("POST", lanePath(lane) + "/done", body: [String: String]())
    if args.has("json") { try printJSON(after) } else { out("\(after.lane.name)'s goal is met") }
    return .ok
}

private func pausing(_ paused: Bool) -> (Arguments) async throws -> ExitCode {
    { args in
        guard args.positionals.count <= 1 else { throw UsageError("one lane at a time") }
        let client = try Client.connect()
        let lane = try await client.lane(args.positionals.first)
        let after: APILane = try await client.call("PATCH", lanePath(lane), body: EditLaneBody(paused: paused))
        if args.has("json") { try printJSON(after) } else { out("\(after.lane.name)'s steward is \(paused ? "paused" : "back")") }
        return .ok
    }
}

let lanePauseVerb = Verb(
    name: "pause",
    usage: """
    reeve lane pause [<lane>] [--json]

    Pauses a lane's steward: its cards keep going, but it files and starts
    nothing, and hears what happened when it's resumed.
    """,
    flags: ["json"],
    run: pausing(true)
)

let laneResumeVerb = Verb(
    name: "resume",
    usage: """
    reeve lane resume [<lane>] [--json]

    Resumes a paused steward, and tells it what happened while it was paused.
    """,
    flags: ["json"],
    run: pausing(false)
)

// MARK: Proposals

private func deciding(_ action: String, _ done: String) -> (Arguments) async throws -> ExitCode {
    { args in
        guard args.positionals.count == 1 else { throw UsageError("which card?") }
        let client = try Client.connect()
        let api = try await client.card(args.positionals[0])
        let after: APICard = try await client.call("POST", "/api/cards/\(api.card.id.uuidString)/\(action)", body: [String: String]())
        if args.has("json") { try printJSON(after) } else { out("\(done) \(after.short) \(after.displayTitle)") }
        return .ok
    }
}

let approveVerb = Verb(
    name: "approve",
    usage: """
    reeve card approve <card> [--json]

    Approves a card a steward proposed. The steward starts it when its lane has room.
    """,
    flags: ["json"],
    run: deciding("approve", "Approved")
)

let dismissVerb = Verb(
    name: "dismiss",
    usage: """
    reeve card dismiss <card> [--json]

    Turns down a card a steward proposed, and closes it. The steward is told.
    """,
    flags: ["json"],
    run: deciding("dismiss", "Dismissed")
)
