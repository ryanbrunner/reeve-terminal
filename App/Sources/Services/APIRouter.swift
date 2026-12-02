import AppKit
import ReeveKit

/// `reeve`'s way in: `/api` requests, answered from the board. Cards are
/// named by their full id here; `reeve` works out which one a person meant.
@MainActor
enum APIRouter {
    private struct Failure: Error {
        let status: Int
        let error: APIError
    }

    static func handle(_ request: HTTPRequest, board: Board) async -> HTTPResponse {
        do {
            return try await route(request, board: board)
        } catch let failure as Failure {
            return .error(failure.status, failure.error)
        } catch let error as APIError {
            return .error(409, error)
        } catch {
            return .error(500, APIError("failed", detail: error.localizedDescription))
        }
    }

    private static func route(_ request: HTTPRequest, board: Board) async throws -> HTTPResponse {
        // /api/<resource>[/<id>[/<action>]]
        let parts = Array(request.path.split(separator: "/").map(String.init).dropFirst())
        guard parts.count <= 3 else {
            throw Failure(status: 404, error: APIError("not found", detail: "\(request.method) \(request.path)"))
        }
        func part(_ i: Int) -> String? { parts.indices.contains(i) ? parts[i] : nil }
        // A steward asking is held to its lane's rules; anyone else is the person.
        let steward = request.headers[API.callerHeader.lowercased()].flatMap(UUID.init(uuidString:)).flatMap(board.stewardLane)
        switch (request.method, part(0), part(1), part(2)) {
        case ("GET", "board"?, nil, nil):
            return .json(BoardResponse(cards: board.ordered.map(board.apiCard), lanes: board.lanes, selectedId: board.selectedId, vibes: board.vibes))

        case ("GET", "vibes"?, nil, nil):
            return .json(vibesState(board))

        case ("POST", "vibes"?, nil, nil):
            if try decode(VibesBody.self, request).on != (board.vibes != nil) { board.toggleVibes() }
            return .json(vibesState(board))

        case ("POST", "open"?, nil, nil):
            activate()
            return HTTPResponse(status: 204)

        case ("POST", "cards"?, nil, nil):
            let body = try decode(CreateCardBody.self, request)
            var isFolder: ObjCBool = false
            guard body.cwd.hasPrefix("/"), FileManager.default.fileExists(atPath: body.cwd, isDirectory: &isFolder), isFolder.boolValue else {
                throw Failure(status: 400, error: APIError("no such folder", detail: body.cwd))
            }
            if let effort = body.effort, !Launch.efforts.contains(effort) {
                throw Failure(status: 400, error: APIError("unknown effort \(effort)", detail: "one of " + Launch.efforts.joined(separator: ", ")))
            }
            var lane = try body.lane.map { try findLane($0, board) }
            var backlog = body.backlog
            if let steward, let managed = steward.managed {
                // Its own lane, always; and in a lane that proposes, Backlog,
                // where the card waits for the person.
                if let lane, lane.id != steward.id {
                    throw Failure(status: 403, error: APIError("a steward files cards in its own lane", detail: steward.name))
                }
                if managed.paused { throw Failure(status: 403, error: APIError("\(steward.name) is paused", detail: "the person paused its steward")) }
                lane = steward
                if managed.autonomy == .propose { backlog = true }
                if !backlog {
                    let working = Steward.working(board.cards(inLane: steward.id)).count
                    if working >= managed.limit {
                        throw Failure(status: 403, error: APIError("\(steward.name) already has \(working) cards working, its limit",
                                                                   detail: "file it with --mode backlog and start it once one moves on"))
                    }
                }
            }
            if body.open { activate() }
            let card: Card
            do {
                card = try await board.createCard(cwd: body.cwd, title: body.title, prompt: body.prompt, mode: backlog ? nil : body.mode,
                                                  model: body.model?.nilIfEmpty, effort: body.effort?.nilIfEmpty,
                                                  vibes: body.vibes, lane: lane?.id, open: body.open, inFolder: body.inFolder,
                                                  madeBy: steward?.managed?.stewardId, proposed: steward?.managed?.autonomy == .propose)
            } catch {
                throw Failure(status: 409, error: APIError("couldn't make a worktree for the card",
                                                           detail: error.localizedDescription + " (pass --in-folder to work in the folder itself)"))
            }
            if let steward {
                board.noteLane(steward.id, "Added “\(board.displayTitle(card))” to \(card.stage.label)" + (card.proposed == true ? ", for you to approve" : ""))
            }
            return .json(board.apiCard(board.card(card.id) ?? card), status: 201)

        case let ("GET", "cards"?, id?, nil):
            return .json(board.apiCard(try card(id, board)))

        case let ("PATCH", "cards"?, id?, nil):
            let card = try card(id, board)
            try hold(steward, to: .edit, card, board)
            let body = try decode(EditCardBody.self, request)
            if let ref = body.dependsOnId {
                guard ref.isEmpty || UUID(uuidString: ref) != nil else {
                    throw Failure(status: 400, error: APIError("dependsOnId takes a card's full id", detail: ref))
                }
                do {
                    try board.waitOn(card.id, UUID(uuidString: ref))
                } catch let refusal as APIError {
                    throw Failure(status: 400, error: refusal)
                }
            }
            if let title = body.title { board.rename(card.id, to: title) }
            if let vibes = body.vibes { board.setVibes(card.id, vibes) }
            return .json(board.apiCard(board.card(card.id) ?? card))

        case let ("DELETE", "cards"?, id?, nil):
            let card = try card(id, board)
            try hold(steward, to: .close, card, board)
            if card.isSteward {
                throw Failure(status: 409, error: APIError("that's a lane's steward", detail: "`reeve lane unmanage` ends it"))
            }
            let force = ["1", "true", "yes"].contains(request.query["force"] ?? "")
            if !force, let losing = await board.closeWouldLose(card.id) {
                throw Failure(status: 409, error: APIError("not closed: \(losing.summary)",
                                                           detail: "closing deletes the worktree and its branch; pass --force to close it anyway"))
            }
            let closing = board.apiCard(board.card(card.id) ?? card)
            board.close(card.id)
            return .json(closing)

        case let ("GET", "cards"?, id?, "plan"?):
            let card = try card(id, board)
            let text = await board.loadPlan(card.id)
            return .json(PlanResponse(text: text, path: board.card(card.id)?.planPath))

        case let ("GET", "cards"?, id?, "diff"?):
            let card = try card(id, board)
            let found: Worktrees.Changes?
            do {
                found = try await Worktrees.changes(in: card.worktreePath ?? card.cwd, base: card.baseCommit, env: board.environment)
            } catch {
                throw Failure(status: 500, error: APIError("couldn't read the changes", detail: error.localizedDescription))
            }
            guard let changes = found else {
                throw Failure(status: 409, error: APIError("not a git repository", detail: card.cwd))
            }
            return .json(ChangesResponse(files: changes.files, base: changes.base,
                                         untrackedLeftOut: changes.untrackedLeftOut, truncated: changes.truncated))

        case let ("POST", "cards"?, id?, "move"?):
            let card = try card(id, board)
            let body = try decode(MoveBody.self, request)
            guard body.stage != nil || body.lane != nil else {
                throw Failure(status: 400, error: APIError("nowhere to move it", detail: "give a stage, a lane or both"))
            }
            let lane = try body.lane.map { try findLane($0, board) }
            // A card that would start here can't while what it waits on hasn't
            // merged. Asked again first, since its pull request may have merged
            // since the board last looked.
            let starts = card.queued == true && body.stage.flatMap(Card.launch(movingTo:)) != nil
            try hold(steward, to: .move(lane: lane?.id), card, board)
            if starts { try hold(steward, to: .start, card, board) }
            if body.stage != nil, !starts, body.stage != card.stage { try hold(steward, to: .restage, card, board) }
            if starts, let blocker = board.blocker(of: card.id) {
                await board.findPullRequest(blocker.id)
                if let refusal = board.startRefusal(card.id) { throw Failure(status: 409, error: refusal) }
            }
            board.move(card.id, to: body.stage, lane: lane?.id, launching: false, byPerson: steward == nil)
            // Leaving the backlog starts it, here rather than in the app, so
            // a worktree git won't make is this request's error.
            if card.queued == true, let stage = body.stage, let mode = Card.launch(movingTo: stage) {
                do {
                    try await board.launch(card.id, mode: mode, inFolder: body.inFolder)
                } catch let refusal as APIError {
                    throw Failure(status: 409, error: refusal)
                } catch {
                    throw Failure(status: 409, error: APIError("couldn't make a worktree for the card",
                                                               detail: error.localizedDescription + " (pass --in-folder to work in the folder itself)"))
                }
            }
            if let steward, let moved = board.card(card.id), moved.stage != card.stage {
                board.noteLane(steward.id, (starts ? "Started “\(board.displayTitle(moved))” in " : "Moved “\(board.displayTitle(moved))” to ") + moved.stage.label)
            }
            return .json(board.apiCard(board.card(card.id) ?? card))

        case let ("POST", "cards"?, id?, "run"?):
            let card = try card(id, board)
            try hold(steward, to: .edit, card, board)
            if card.queued == true { throw Board.queuedError }
            if try decode(RunBody.self, request).restart {
                board.restart(card.id)
            } else {
                board.startIfNeeded(card.id)
            }
            return .json(board.apiCard(board.card(card.id) ?? card))

        case let ("POST", "cards"?, id?, "reply"?):
            let card = try card(id, board)
            try hold(steward, to: .reply, card, board)
            let body = try decode(ReplyBody.self, request)
            guard !body.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure(status: 400, error: APIError("nothing to send"))
            }
            // The person may have something half-typed there.
            if steward != nil, board.selectedId == card.id {
                board.holdForPerson(card.id)
                throw Failure(status: 409, error: APIError("the person has “\(board.displayTitle(card))” open",
                                                           detail: "they're at its terminal; Reeve tells you when they leave it"))
            }
            let delivered = try board.reply(card.id, text: body.text, force: body.force)
            return .json(ReplyResponse(delivered: delivered, card: board.apiCard(board.card(card.id) ?? card)))

        case let ("POST", "cards"?, id?, "accept-plan"?):
            let card = try card(id, board)
            try hold(steward, to: .acceptPlan, card, board)
            guard board.planDialogs.contains(card.id) else {
                throw Failure(status: 409, error: APIError("Claude Code isn't asking about a plan",
                                                           detail: "`reeve card plan` shows the plan; it can be approved once Claude puts it up"))
            }
            board.acceptPlan(card.id)
            return .json(board.apiCard(board.card(card.id) ?? card))

        case let ("POST", "cards"?, id?, "open"?):
            let card = try card(id, board)
            activate()
            board.select(card.id)
            return .json(board.apiCard(board.card(card.id) ?? card))

        case let ("POST", "cards"?, id?, "pull-request"?):
            let card = try card(id, board)
            await board.findPullRequest(card.id)
            return .json(board.apiCard(board.card(card.id) ?? card))

        case let ("POST", "cards"?, id?, "merge"?):
            let card = try card(id, board)
            if steward != nil {
                throw Failure(status: 403, error: APIError("merging is the person's call", detail: "say it's ready with `reeve lane note`"))
            }
            // Looked up first: the board may not have seen this card's pull
            // request since Claude opened it.
            await board.findPullRequest(card.id)
            let state = try await board.mergePullRequest(card.id)
            return .json(MergeResponse(state: state, card: board.apiCard(board.card(card.id) ?? card)))

        case let ("POST", "cards"?, id?, action?) where action == "approve" || action == "dismiss":
            let card = try card(id, board)
            if steward != nil { throw Failure(status: 403, error: APIError("only the person approves or dismisses a proposal")) }
            guard card.proposed == true else { throw Failure(status: 409, error: APIError("that card isn't waiting for approval")) }
            if action == "approve" {
                board.approve(card.id)
                return .json(board.apiCard(board.card(card.id) ?? card))
            }
            let dismissed = board.apiCard(card)
            board.dismiss(card.id)
            return .json(dismissed)

        // MARK: Lanes

        case ("GET", "lanes"?, nil, nil):
            return .json(board.lanes.map(board.apiLane))

        case let ("GET", "lanes"?, id?, nil):
            return .json(board.apiLane(try findLane(id, board)))

        case ("POST", "lanes"?, nil, nil):
            try notSteward(steward)
            let body = try decode(CreateLaneBody.self, request)
            let name = body.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw Failure(status: 400, error: APIError("a lane needs a name")) }
            if board.lane(named: name) != nil { throw Failure(status: 409, error: APIError("there's already a lane called \(name)")) }
            if let managed = body.managed {
                try validate(managed)
                return .json(board.apiLane(board.addManagedLane(named: name, managed)), status: 201)
            }
            return .json(board.apiLane(board.addLane(named: name)), status: 201)

        case let ("PATCH", "lanes"?, id?, nil):
            try notSteward(steward)
            let lane = try findLane(id, board)
            let body = try decode(EditLaneBody.self, request)
            if lane.managed == nil, body.changesBrief || body.paused != nil {
                throw Failure(status: 409, error: APIError("\(lane.name) isn't managed", detail: "`reeve lane manage` hands it to a steward"))
            }
            board.editLane(lane.id, body)
            return .json(board.apiLane(board.lane(lane.id) ?? lane))

        case let ("POST", "lanes"?, id?, "manage"?):
            try notSteward(steward)
            let lane = try findLane(id, board)
            guard lane.managed == nil else { throw Failure(status: 409, error: APIError("\(lane.name) is managed already")) }
            let body = try decode(ManageBody.self, request)
            try validate(body)
            board.manage(lane.id, body)
            return .json(board.apiLane(board.lane(lane.id) ?? lane))

        case let ("POST", "lanes"?, id?, "unmanage"?):
            try notSteward(steward)
            let lane = try findLane(id, board)
            board.unmanage(lane.id)
            return .json(board.apiLane(board.lane(lane.id) ?? lane))

        case let ("POST", "lanes"?, id?, action?) where ["plan", "note", "done"].contains(action):
            let lane = try findLane(id, board)
            guard lane.managed != nil else { throw Failure(status: 409, error: APIError("\(lane.name) isn't managed")) }
            if let steward, steward.id != lane.id {
                throw Failure(status: 403, error: APIError("a steward only keeps its own lane", detail: steward.name))
            }
            switch action {
            case "plan": board.setPlan(lane.id, try decode(LanePlanBody.self, request).steps)
            case "note": board.noteLane(lane.id, try decode(LaneNoteBody.self, request).text)
            default: board.markGoalMet(lane.id)
            }
            return .json(board.apiLane(board.lane(lane.id) ?? lane))

        default:
            throw Failure(status: 404, error: APIError("not found", detail: "\(request.method) \(request.path)"))
        }
    }

    /// Refuses what a steward may not do to `card` (see `Steward.refusal`).
    /// Nothing for the person.
    private static func hold(_ steward: Lane?, to action: Steward.Action, _ card: Card, _ board: Board) throws {
        guard let steward, let managed = steward.managed else { return }
        if let refusal = Steward.refusal(action, card: card, cardLane: board.lane(of: card).id, steward: managed, laneId: steward.id,
                                         laneName: steward.name, cards: board.cards(inLane: steward.id)) {
            throw Failure(status: 403, error: refusal)
        }
    }

    private static func notSteward(_ steward: Lane?) throws {
        if steward != nil {
            throw Failure(status: 403, error: APIError("a steward can't change lanes", detail: "only the person adds, edits, manages or pauses them"))
        }
    }

    private static func validate(_ body: ManageBody) throws {
        guard !body.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(status: 400, error: APIError("a managed lane needs a goal"))
        }
        var isFolder: ObjCBool = false
        guard body.repo.hasPrefix("/"), FileManager.default.fileExists(atPath: body.repo, isDirectory: &isFolder), isFolder.boolValue else {
            throw Failure(status: 400, error: APIError("no such folder", detail: body.repo))
        }
        if let effort = body.effort?.nilIfEmpty, !Launch.efforts.contains(effort) {
            throw Failure(status: 400, error: APIError("unknown effort \(effort)", detail: "one of " + Launch.efforts.joined(separator: ", ")))
        }
    }

    private static func vibesState(_ board: Board) -> VibesResponse {
        VibesResponse(on: board.vibes != nil, arming: board.vibesArming, ledger: board.vibes, options: board.vibesOptions)
    }

    private static func card(_ id: String, _ board: Board) throws -> Card {
        guard let uuid = UUID(uuidString: id), let card = board.card(uuid) else {
            throw Failure(status: 404, error: APIError("no such card", detail: id))
        }
        return card
    }

    private static func findLane(_ ref: String, _ board: Board) throws -> Lane {
        guard let lane = board.lane(named: ref) else {
            throw Failure(status: 404, error: APIError("no such lane", detail: "\(ref); the lanes are " + board.lanes.map(\.name).joined(separator: ", ")))
        }
        return lane
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ request: HTTPRequest) throws -> T {
        do {
            return try API.decoder().decode(type, from: request.body.isEmpty ? Data("{}".utf8) : request.body)
        } catch {
            throw Failure(status: 400, error: APIError("bad request body", detail: String(describing: error)))
        }
    }

    private static func activate() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
