import ReeveKit
import SwiftUI

/// What the managed lane sheet is for.
struct LaneSheet: Identifiable, Equatable {
    enum Purpose: Equatable {
        /// A new lane that Reeve runs.
        case new
        /// Handing a lane a person has been running to Reeve.
        case manage(UUID)
        /// Changing a managed lane's brief.
        case edit(UUID)
    }

    let id = UUID()
    let purpose: Purpose

    var laneId: UUID? {
        switch purpose {
        case .new: nil
        case .manage(let id), .edit(let id): id
        }
    }
}

/// Give Reeve a goal and it fills the lane: the lane's name, its goal and
/// when it's done (or that it never is), who starts the cards, how many may
/// work at once, what wakes the steward, and where and how the steward runs.
struct ManagedLaneSheet: View {
    @EnvironmentObject var board: Board
    @Environment(\.dismiss) private var dismiss
    let sheet: LaneSheet

    @State private var name = ""
    @State private var goal = ""
    @State private var doneWhen = ""
    @State private var ongoing = false
    @State private var autonomy = Steward.Autonomy.propose
    @State private var drives = false
    @State private var limit = Steward.defaultLimit
    @State private var wakeOn = Set(Steward.defaultWakeOn)
    @State private var repoId: UUID?
    @AppStorage("stewardModel", store: Preferences.store) private var model = ""
    @AppStorage("stewardEffort", store: Preferences.store) private var effort = ""
    @State private var showingOptions = false
    @FocusState private var focus: Field?

    private enum Field { case name, goal }

    private var editing: Bool {
        if case .edit = sheet.purpose { return true }
        return false
    }

    private var repo: Repo? {
        board.availableRepos.first { $0.id == repoId } ?? board.pickedRepo
    }

    private var ready: Bool {
        !name.trimmed.isEmpty && !goal.trimmed.isEmpty && (ongoing || !doneWhen.trimmed.isEmpty) && (editing || repo != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("◆").font(.system(size: 10)).foregroundStyle(Theme.sky500)
                    SectionLabel(text: editing ? "Managed swimlane" : "New managed swimlane")
                }
                Text(editing ? "Change what Reeve works toward" : "Give Reeve a goal and it fills the lane")
                    .font(.geist(17, .medium))
                    .foregroundStyle(Theme.text)
                Text("Reeve starts a steward that adds, orders and checks on cards in this lane with reeve. It never edits code itself; its cards do.")
                    .font(.geist(12))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider().overlay(Theme.edge)

            VStack(alignment: .leading, spacing: 16) {
                field("Lane name") {
                    TextField("", text: $name, prompt: Text("Phone alerts").foregroundStyle(Theme.muted.opacity(0.5)))
                        .focused($focus, equals: .name)
                        .modifier(SheetInput())
                }
                field("Goal", hint: "The first thing the steward is told. Write it as you'd tell a teammate.") {
                    TextField("", text: $goal, prompt: Text("What should be true when Reeve is done?").foregroundStyle(Theme.muted.opacity(0.5)), axis: .vertical)
                        .lineLimit(2...4)
                        .focused($focus, equals: .goal)
                        .modifier(SheetInput())
                }
                VStack(alignment: .leading, spacing: 6) {
                    field("Done when") {
                        TextField("", text: $doneWhen, prompt: Text(ongoing ? "Never: the goal is ongoing" : "How you'll know it's done").foregroundStyle(Theme.muted.opacity(0.5)), axis: .vertical)
                            .lineLimit(1...3)
                            .disabled(ongoing)
                            .opacity(ongoing ? 0.5 : 1)
                            .modifier(SheetInput())
                    }
                    Toggle("Ongoing: no finish line, keep the goal true", isOn: $ongoing)
                        .toggleStyle(.checkbox)
                        .font(.geist(13))
                        .foregroundStyle(Theme.textSoft)
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "New cards")
                    autonomyChoice(.propose, "Reeve proposes, you approve",
                                   "Its cards wait in Backlog with Approve and Dismiss. Nothing starts until you say so.")
                    autonomyChoice(.start, "Reeve starts its own cards",
                                   "It moves them to Design, Planning or In Progress itself, within the limit below.")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Reeve drives its cards", isOn: $drives)
                        .toggleStyle(.checkbox)
                        .font(.geist(13))
                        .foregroundStyle(Theme.text)
                    Text("VIBES MODE for this lane, with the steward at the wheel: their questions and plans go to it, and it pushes each card on, resumes it and asks for its pull request. Permission prompts and merges stay yours.")
                        .font(.geist(11))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel(text: "At most working at once")
                        Stepper(value: $limit, in: 1...8) {
                            Text("\(limit)").font(.mono(13)).foregroundStyle(Theme.text).frame(minWidth: 16)
                        }
                        Text("cards in Design, Planning or In Progress")
                            .font(.geist(11))
                            .foregroundStyle(Theme.muted)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Reeve wakes when")
                        wakeToggle(.turnEnded, "A card in the lane ends a turn")
                            .disabled(drives)
                            .help(drives ? "A steward that drives its cards always hears when one ends a turn" : "")
                        wakeToggle(.merged, "A card in the lane merges")
                        wakeToggle(.mainMerged, "Anything merges to main")
                    }
                }

                if !editing {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel(text: "Steward and its cards")
                        HStack(spacing: 6) {
                            Menu {
                                ForEach(board.availableRepos) { repo in
                                    Button { repoId = repo.id } label: {
                                        Text(repo.name)
                                        Text(repo.path)
                                    }
                                }
                                if !board.availableRepos.isEmpty { Divider() }
                                Button("Add Repo…") {
                                    if let path = RepoPicker.choose(from: repo?.path) { repoId = board.addRepo(path: path).id }
                                }
                            } label: {
                                Text(repo?.name ?? "Add a repo…")
                            }
                            .modifier(SheetChip(muted: repo == nil))
                            .help(repo?.path ?? "The repo the steward files its cards in")
                            Button { showingOptions.toggle() } label: {
                                Text([model, effort].filter { !$0.isEmpty }.map(NewCardField.name).joined(separator: " · ").nonEmpty ?? "Default model")
                            }
                            .buttonStyle(.plain)
                            .modifier(SheetChip(muted: model.isEmpty && effort.isEmpty))
                            .help("The model and effort the steward runs with")
                            .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
                                VStack(alignment: .leading, spacing: 12) {
                                    StopSlider(title: "Model", stops: [""] + Launch.models.reversed(), selection: $model, label: NewCardField.name, tint: { _ in Theme.sky400 })
                                    StopSlider(title: "Effort", stops: [""] + Launch.efforts, selection: $effort, label: NewCardField.name, tint: NewCardField.effortTint)
                                }
                                .padding(12)
                                .frame(width: 240)
                                .background(Theme.ink)
                            }
                        }
                    }
                }
            }
            .padding(20)

            Divider().overlay(Theme.edge)
            HStack(spacing: 8) {
                Text(editing ? "The steward hears what changed." : "You can change all of this later from the lane's ⋯")
                    .font(.geist(11))
                    .foregroundStyle(Theme.muted)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(editing ? "Save" : "Create and start Reeve", action: submit)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.5)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 560)
        .background(Theme.panel)
        .onAppear(perform: fill)
    }

    private func field<Content: View>(_ label: String, hint: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: label)
            content()
            if let hint {
                Text(hint).font(.geist(11)).foregroundStyle(Theme.muted)
            }
        }
    }

    private func autonomyChoice(_ choice: Steward.Autonomy, _ title: String, _ detail: String) -> some View {
        let on = autonomy == choice
        return Button { autonomy = choice } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(on ? Theme.sky400 : Theme.muted)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.geist(13, .medium)).foregroundStyle(Theme.text)
                    Text(detail).font(.geist(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.text.opacity(0.04) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Theme.sky600 : Theme.edge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func wakeToggle(_ wake: Steward.Wake, _ label: String) -> some View {
        Toggle(label, isOn: Binding(
            get: { wakeOn.contains(wake) },
            set: { if $0 { wakeOn.insert(wake) } else { wakeOn.remove(wake) } }
        ))
        .toggleStyle(.checkbox)
        .font(.geist(13))
        .foregroundStyle(Theme.textSoft)
    }

    private func fill() {
        repoId = board.pickedRepo?.id
        if let id = sheet.laneId, let lane = board.lane(id) {
            name = lane.name
            if let managed = lane.managed {
                goal = managed.goal
                doneWhen = managed.doneWhen ?? ""
                ongoing = managed.ongoing
                autonomy = managed.autonomy
                drives = managed.drives
                limit = managed.limit
                wakeOn = Set(managed.wakeOn)
            }
        }
        focus = name.isEmpty ? .name : .goal
    }

    private func submit() {
        guard ready else { return }
        let wakes = Steward.Wake.allCases.filter(wakeOn.contains)
        switch sheet.purpose {
        case .edit(let id):
            board.editLane(id, EditLaneBody(name: name.trimmed, goal: goal.trimmed, doneWhen: ongoing ? "" : doneWhen.trimmed,
                                            autonomy: autonomy, drives: drives, limit: limit, wakeOn: wakes))
        case .manage(let id):
            guard let repo else { return }
            if name.trimmed != board.lane(id)?.name { board.renameLane(id, to: name.trimmed) }
            board.manage(id, brief(repo: repo, wakes: wakes))
        case .new:
            guard let repo else { return }
            board.addManagedLane(named: name.trimmed, brief(repo: repo, wakes: wakes))
        }
        if let repo { board.pickedRepoId = repo.id }
        dismiss()
    }

    private func brief(repo: Repo, wakes: [Steward.Wake]) -> ManageBody {
        ManageBody(goal: goal.trimmed, doneWhen: ongoing ? nil : doneWhen.trimmed, autonomy: autonomy, drives: drives, limit: limit,
                   wakeOn: wakes, repo: repo.path, model: model.nonEmpty, effort: effort.nonEmpty)
    }
}

private struct SheetInput: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.geist(13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.cardCore))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
    }
}

private struct SheetChip: ViewModifier {
    let muted: Bool

    func body(content: Content) -> some View {
        content
            .font(.geist(11))
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(muted ? Theme.muted : Theme.textSoft)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.ink))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge))
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}
