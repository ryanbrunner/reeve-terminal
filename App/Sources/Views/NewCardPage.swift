import AppKit
import ReeveKit
import SwiftUI

/// A card being written on the new card page: everything but the repo,
/// model and effort, which are the last card's (as in the field) until
/// changed.
struct NewCardDraft: Equatable {
    var name = ""
    var brief = ""
    /// Files Claude is pointed at, as full paths.
    var files: [String] = []
    var lane: UUID
    var stage: Stage
    /// The card it waits on, which keeps it in Backlog until that one merges.
    var waitOn: UUID?

    /// Nothing written that would be missed.
    var isBlank: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty
    }
}

/// The new card page, in place of the board: a name, a brief to go with it,
/// and where and how the card starts. What Create will do is said along the
/// bottom, in the board's words. Esc puts it away; ⌘↩ makes the card.
struct NewCardPage: View {
    @EnvironmentObject var board: Board
    @Binding var draft: NewCardDraft
    @AppStorage("newCardModel", store: Preferences.store) private var model = ""
    @AppStorage("newCardEffort", store: Preferences.store) private var effort = ""
    @State private var previewing = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        nameField
                        briefSection
                        referencesSection
                        firstPromptSection
                    }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 32)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Rectangle().fill(Theme.edge).frame(width: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        stageSection
                        modelSection
                        whereSection
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)
                }
                .frame(width: 340)
            }
            footer
        }
        .background(Theme.ink)
        .onAppear {
            nameFocused = true
            if board.availableRepos.isEmpty { addRepo() }
        }
        .onExitCommand(perform: close)
        .background {
            Button("", action: close).keyboardShortcut(.cancelAction).hidden()
        }
    }

    // MARK: The brief

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Name")
            TextField("", text: $draft.name, prompt: Text("Name it").foregroundStyle(Theme.muted.opacity(0.6)), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.geist(18, .medium))
                .tracking(-0.18)
                .foregroundStyle(Theme.text)
                .lineLimit(1...3)
                .focused($nameFocused)
                .padding(.vertical, 6)
                .overlay(alignment: .bottom) { Rectangle().fill(nameFocused ? Theme.sky600 : Theme.edge).frame(height: 1) }
            Text("The card's title on the board, and the first line Claude reads")
                .font(.geist(12))
                .foregroundStyle(Theme.muted)
        }
    }

    private var briefSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(text: "Brief")
                Spacer(minLength: 12)
                ForEach(Brief.sections, id: \.self) { section in
                    Button("+ \(section)") {
                        draft.brief = Brief.adding(section, to: draft.brief)
                        previewing = false
                    }
                    .buttonStyle(.plain)
                    .font(.mono(10))
                    .foregroundStyle(Theme.textSoft)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge))
                    .help("Add a \(section) section to the brief")
                }
                Segmented(options: ["Write", "Preview"], selection: Binding(get: { previewing ? 1 : 0 }, set: { previewing = $0 == 1 }))
                    .padding(.leading, 6)
            }
            Group {
                if previewing {
                    BriefPreview(text: draft.brief)
                } else {
                    TextEditor(text: $draft.brief)
                        .font(.mono(13))
                        .foregroundStyle(Theme.text)
                        .scrollContentBackground(.hidden)
                        .lineSpacing(4)
                        .padding(12)
                        .overlay(alignment: .topLeading) {
                            if draft.brief.isEmpty {
                                Text("What Claude should do, why, and how you'll know it's done. Markdown")
                                    .font(.mono(13))
                                    .foregroundStyle(Theme.muted.opacity(0.7))
                                    .padding(.horizontal, 17)
                                    .padding(.vertical, 12)
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
            .frame(minHeight: 320)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
            HStack {
                Text("Markdown").font(.mono(10)).foregroundStyle(Theme.muted)
                Spacer()
                Text("\(draft.brief.count) characters").font(.mono(10)).foregroundStyle(Theme.muted)
            }
        }
    }

    private var referencesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "References")
            FlowLayout(spacing: 8) {
                ForEach(draft.files, id: \.self) { path in
                    HStack(spacing: 8) {
                        Text(mention(path))
                            .font(.mono(12))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            draft.files.removeAll { $0 == path }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.muted)
                        .accessibilityLabel("Remove \(mention(path))")
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
                    .help(path)
                }
                Button("Add files…", action: addFiles)
                    .buttonStyle(.plain)
                    .font(.geist(12))
                    .foregroundStyle(Theme.textSoft)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edgeStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            }
            Text("Mentioned with @ under the brief, so Claude reads them first")
                .font(.geist(12))
                .foregroundStyle(Theme.muted)
        }
    }

    private var firstPromptSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SectionLabel(text: "What Claude is told first")
                Text(modeNote).font(.geist(12)).foregroundStyle(Theme.muted)
            }
            Text(firstPrompt)
                .font(.mono(12))
                .foregroundStyle(startMode == nil ? Theme.muted : Theme.textSoft)
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.cardCore))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
        }
    }

    // MARK: Settings

    private var stageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Starting stage")
            VStack(spacing: 4) {
                ForEach(NewCardSpot.stages, id: \.self) { stage in
                    StageOption(stage: stage, selected: stage == landing, disabled: draft.waitOn != nil && stage != .backlog) {
                        draft.stage = stage
                    }
                }
            }
            if draft.waitOn != nil {
                Text("A card that waits on another starts in Backlog")
                    .font(.geist(12))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel(text: "Model")
            StopSlider(title: "Model", stops: [""] + Launch.models.reversed(), selection: $model, label: NewCardField.name, tint: { _ in Theme.sky400 })
            StopSlider(title: "Effort", stops: [""] + Launch.efforts, selection: $effort, label: NewCardField.name, tint: NewCardField.effortTint)
        }
    }

    private var whereSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Where")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    FieldName("Lane")
                    Menu {
                        ForEach(board.lanes) { lane in
                            Button(lane.managed == nil ? lane.name : "◆ \(lane.name)") { draft.lane = lane.id }
                        }
                    } label: {
                        Text(laneName).lineLimit(1)
                    }
                    .modifier(FieldMenu())
                }
                GridRow {
                    FieldName("Repo")
                    Menu {
                        ForEach(board.availableRepos) { repo in
                            Button { board.pickedRepoId = repo.id } label: {
                                Text(repo.name)
                                Text(repo.path)
                            }
                        }
                        if !board.availableRepos.isEmpty { Divider() }
                        Button("Add Repo…", action: addRepo)
                    } label: {
                        Text(board.pickedRepo?.name ?? "Add a repo…").lineLimit(1).truncationMode(.middle)
                    }
                    .modifier(FieldMenu(mono: true))
                    .help(board.pickedRepo?.path ?? "The repo the card works in")
                }
                GridRow {
                    FieldName("Wait on")
                    Menu {
                        Button("Nothing") { draft.waitOn = nil }
                        if !waitable.isEmpty { Divider() }
                        ForEach(waitable) { card in
                            Button("\(board.displayTitle(card)) · \(card.stage.label)") {
                                draft.waitOn = card.id
                                draft.stage = .backlog
                            }
                        }
                    } label: {
                        Text(draft.waitOn.flatMap(board.card).map(board.displayTitle) ?? "Nothing").lineLimit(1).truncationMode(.tail)
                    }
                    .modifier(FieldMenu())
                    .help("Keeps the card in Backlog until that card merges")
                }
            }
        }
    }

    // MARK: The footer

    private var footer: some View {
        HStack(spacing: 14) {
            Text("→").font(.mono(12)).foregroundStyle(Theme.muted)
            (Text("\(laneName) · \(landing.label)").font(.geist(14, .medium)).foregroundStyle(Theme.text)
                + Text(" · " + summary).font(.geist(14)).foregroundStyle(Theme.muted))
                .lineLimit(2)
            Spacer(minLength: 12)
            Button("Cancel", action: close)
                .buttonStyle(SecondaryButtonStyle())
            Button("Create and Add Another") { create(another: true) }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(!canCreate)
            Button(startMode == nil ? "Add to Backlog" : "Create and Start") { create(another: false) }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canCreate)
                .help("⌘↩")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.edge).frame(height: 1) }
    }

    // MARK: What it adds up to

    /// The column it goes in: Backlog while it waits on a card.
    private var landing: Stage {
        draft.waitOn == nil ? draft.stage : .backlog
    }

    private var startMode: StartMode? { Card.launch(movingTo: landing) }

    private var laneName: String {
        board.lanes.first { $0.id == draft.lane }?.name ?? board.lanes[0].name
    }

    private var prompt: String {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Brief.prompt(title: name.isEmpty ? "(its name)" : name, brief: draft.brief, files: draft.files.map(mention))
    }

    private var firstPrompt: String {
        guard let startMode else { return "Nothing yet. When you move it on, Claude is told:\n\n" + prompt }
        return startMode.firstPrompt(prompt)
    }

    private var modeNote: String {
        switch startMode {
        case .plan: "Plan mode"
        case .design, .build: "Auto mode"
        case nil: "Held until the card starts"
        }
    }

    private var summary: String {
        if let id = draft.waitOn, let waited = board.card(id) {
            return "Waits until “\(board.displayTitle(waited))” merges, then you move it on"
        }
        let with = (model.isEmpty ? "your default model" : NewCardField.name(model))
            + (effort.isEmpty ? "" : ", \(NewCardField.name(effort).lowercased()) effort")
        switch startMode {
        case .design: return "Claude starts on /design now with \(with)"
        case .plan: return "Claude starts planning now with \(with)"
        case .build: return "Claude starts building now with \(with)"
        case nil: return "Nothing starts. No worktree until you move it"
        }
    }

    /// Cards it can wait on: those on the board that haven't merged, in the
    /// lanes' order and newest first, leaving out stewards.
    private var waitable: [Card] {
        board.cards
            .filter { $0.stewardOf == nil && Dependency.stillBlocking($0) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var canCreate: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func mention(_ path: String) -> String {
        board.pickedRepo.map { Brief.mention(path, in: $0.path) } ?? path
    }

    // MARK: Doing it

    private func create(another: Bool) {
        guard canCreate else { return }
        guard let repo = board.pickedRepo else { return addRepo() }
        board.create(name: draft.name, brief: draft.brief, files: draft.files.map(mention), in: NewCardSpot(lane: draft.lane, stage: landing),
                     cwd: repo.path, model: model.isEmpty ? nil : model, effort: effort.isEmpty ? nil : effort, waitingOn: draft.waitOn)
        if another {
            draft.name = ""
            draft.brief = ""
            draft.files = []
            draft.waitOn = nil
            previewing = false
            nameFocused = true
        } else {
            board.madeNewCard()
        }
    }

    private func close() {
        board.newCard = nil
    }

    private func addRepo() {
        if let path = RepoPicker.choose(from: board.pickedRepo?.path) {
            board.pickedRepoId = board.addRepo(path: path).id
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Files or folders for Claude to read first"
        if let repo = board.pickedRepo { panel.directoryURL = URL(fileURLWithPath: repo.path) }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !draft.files.contains(url.path) {
            draft.files.append(url.path)
        }
    }
}

private struct FieldName: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.geist(12)).foregroundStyle(Theme.muted).frame(width: 56, alignment: .leading)
    }
}

/// A menu that reads as a field in the page's settings.
private struct FieldMenu: ViewModifier {
    var mono = false

    func body(content: Content) -> some View {
        content
            .font(mono ? .mono(12) : .geist(13))
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
    }
}

/// One of the columns a card can start in, with what it does there. ◆ marks
/// the ones where Claude starts.
private struct StageOption: View {
    let stage: Stage
    let selected: Bool
    let disabled: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 12) {
                Circle().fill(stage.tint).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stage.label).font(.geist(14, .medium)).foregroundStyle(Theme.text)
                    Text(NewCardSpot.hint(stage)).font(.geist(12)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                if Card.launch(movingTo: stage) != nil {
                    Text("◆").font(.geist(12)).foregroundStyle(Theme.sky500).help("Claude runs here")
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected || hovering ? Theme.text.opacity(0.04) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Theme.sky600 : Theme.edge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Two or three options side by side, one pressed.
private struct Segmented: View {
    let options: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                Button(options[i]) { selection = i }
                    .buttonStyle(.plain)
                    .font(.geist(12))
                    .foregroundStyle(i == selection ? Theme.text : Theme.muted)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(i == selection ? Theme.text.opacity(0.08) : .clear)
                    .accessibilityAddTraits(i == selection ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
    }
}

/// The brief as Claude's Markdown will read, in the plan's type.
private struct BriefPreview: View {
    let text: String

    var body: some View {
        let blocks = MarkdownBlock.locate(text).map(StyledBlock.init)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if blocks.isEmpty {
                    Text("Nothing written yet").font(.geist(13)).foregroundStyle(Theme.muted)
                }
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    BlockView(block: block)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Rows of chips, wrapping when the next one doesn't fit.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1].indices.append(index)
                rows[rows.count - 1].width += spacing + size.width
                rows[rows.count - 1].height = max(last.height, size.height)
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}
