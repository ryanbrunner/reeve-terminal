import ReeveKit
import SwiftUI

/// The window: the header, and under it the board or the open card. Opening
/// a card goes to its page; Back goes to the board and leaves the session
/// running.
struct ContentView: View {
    @EnvironmentObject var board: Board
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// In VIBES MODE the lights go behind and in front of the stage, which
    /// jolts and shakes. The open card is a sibling of all of it, above the
    /// lights and outside every transform: anything that moved the terminal
    /// would resize its PTY. It starts under the header, which stays usable.
    var body: some View {
        let vibes = board.vibes != nil
        ZStack {
            if vibes { VibesLightsBehind() }
            VStack(spacing: 0) {
                Header()
                CommandBarAnswerView()
                if vibes { VibesTicker(options: board.vibesOptions) }
                ZStack {
                    BoardView()
                    if board.cards.isEmpty, board.composing == nil, board.newCard == nil, board.vibes == nil {
                        EmptyState()
                    }
                }
                .overlay(alignment: .bottom) {
                    if let ledger = board.vibes { VibesHud(ledger: ledger, beat: board.shipBeat) }
                }
                // Still there under the open card, so going back finds it
                // scrolled where it was, but out of reach until then.
                .accessibilityHidden(board.selected != nil || board.newCard != nil)
            }
            .modifier(VibesStage(on: vibes, beat: board.shipBeat))
            if vibes { VibesLightsOver(beat: board.shipBeat) }
            if board.vibesArming { VibesArming(options: board.vibesOptions) }
            ZStack {
                if let card = board.selected {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: Header.height).allowsHitTesting(false)
                        CardPage(card: card)
                    }
                    .transition(.opacity)
                }
                if board.newCard != nil {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: Header.height).allowsHitTesting(false)
                        NewCardPage(draft: Binding(get: { board.newCard ?? NewCardDraft(lane: board.lanes[0].id, stage: .backlog) },
                                                   // Not brought back by a late write as it fades out.
                                                   set: { if board.newCard != nil { board.newCard = $0 } }))
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: board.newCard == nil)
            // Opacity only: the terminal's frame never animates, since every
            // size change resizes the PTY and makes `claude` redraw.
            .animation(.easeOut(duration: 0.15), value: board.selectedId)
        }
        .animation(.easeOut(duration: 0.2), value: board.vibesArming)
        .animation(.easeOut(duration: 0.15), value: board.commandBar.state)
        .environmentObject(board.commandBar)
        .background(vibes ? Vibe.ground : Theme.ink)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.vibesStill, reduceMotion || board.selectedId != nil)
        .sheet(isPresented: $board.showingArchive) {
            ArchiveView().environmentObject(board)
        }
        .sheet(item: $board.laneSheet) { sheet in
            ManagedLaneSheet(sheet: sheet).environmentObject(board)
        }
        .sheet(isPresented: $board.showingSchedules) {
            SchedulesView().environmentObject(board)
        }
        .preferredColorScheme(.dark)
    }
}

private struct Header: View {
    @EnvironmentObject var board: Board

    /// Its height, which the open card starts under.
    static let height: CGFloat = 48

    var body: some View {
        let vibes = board.vibes != nil
        GeometryReader { geo in
            let tier = HeaderTier(width: geo.size.width)
            HStack(spacing: 10) {
                Glyph(height: 18, vibes: vibes)
                Wordmark(vibes: vibes)
                Tallies(mostUrgentOnly: tier == .minimum)
                    .padding(.leading, 8)
                    .fixedSize()
                // The search takes what the rest leaves.
                CommandBarField(short: tier != .full)
                    .padding(.leading, 8)
                    .padding(.trailing, 6)
                // What happened while you were not being asked. Said once, on the
                // way out, and then gone.
                if let toast = board.vibesToast, tier == .full {
                    Text(toast)
                        .font(.mono(11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transition(.opacity)
                }
                UsageMeter(usage: board.usage, size: tier.usageSize)
                    .fixedSize()
                if tier.overflows {
                    HeaderOverflow(vibes: vibes)
                    Button { board.writeNewCard() } label: {
                        Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(PrimaryButtonStyle(height: 28, square: true))
                    .help("New Card")
                    .accessibilityLabel("New Card")
                } else {
                    // Quiet until it is hovered: the one control here that changes
                    // what Reeve is rather than what it shows.
                    VibesSwitch(on: vibes) { toggleVibes() }
                        .fixedSize()
                    let scheduled = board.schedules.filter(\.enabled).count
                    if tier == .full {
                        Button(scheduled == 0 ? "Schedules" : "Schedules \(scheduled)") { board.showingSchedules = true }
                            .buttonStyle(SecondaryButtonStyle())
                            .help("Work that starts itself on a schedule")
                            .fixedSize()
                        Button(board.archive.isEmpty ? "Archive" : "Archive \(board.archive.count)") { board.showingArchive = true }
                            .buttonStyle(SecondaryButtonStyle())
                            .fixedSize()
                    } else {
                        IconCountButton(symbol: "clock", count: scheduled, label: "Schedules") { board.showingSchedules = true }
                            .help("Work that starts itself on a schedule")
                        IconCountButton(symbol: "archivebox", count: board.archive.count, label: "Archive") { board.showingArchive = true }
                    }
                    Button("New Card") { board.writeNewCard() }
                        .buttonStyle(PrimaryButtonStyle())
                        .fixedSize()
                }
            }
            // Clear of the traffic lights, which sit over the header.
            .padding(.leading, 84)
            .padding(.trailing, 14)
            .frame(width: geo.size.width, height: Self.height)
        }
        .frame(height: Self.height)
        .background(vibes ? Vibe.ground.opacity(0.85) : .clear)
        .overlay(alignment: .bottom) {
            if vibes {
                FlowingRainbow(period: 1.4).frame(height: 2).shadow(color: Vibe.r1, radius: 7).offset(y: 1)
            } else {
                Rectangle().fill(Theme.edge).frame(height: 1)
            }
        }
        .zIndex(1)
        .animation(.easeOut(duration: 0.35), value: board.vibesToast)
    }

    /// VIBES MODE plays out on the board, so it goes there to watch.
    private func toggleVibes() {
        if board.selected != nil { board.dismissOpenCard() }
        board.toggleVibes()
    }
}

/// How much of the header fits, by the window's width. Narrower, the usage
/// meter shows one window, Schedules and Archive become icons, then they and
/// VIBES MODE go into ⋯ and New Card becomes +. The wordmark, the search,
/// the usage number and New Card are always there.
enum HeaderTier: Equatable {
    case full, medium, compact, minimum

    init(width: CGFloat) {
        switch width {
        case 1200...: self = .full
        case 880..<1200: self = .medium
        case 720..<880: self = .compact
        default: self = .minimum
        }
    }

    var overflows: Bool { self == .compact || self == .minimum }

    var usageSize: UsageMeter.Size {
        switch self {
        case .full: .full
        case .medium, .compact: .single
        case .minimum: .number
        }
    }
}

/// A secondary button squeezed to an icon and its count.
private struct IconCountButton: View {
    let symbol: String
    let count: Int
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                if count > 0 { Text("\(count)").font(.mono(11)) }
            }
        }
        .buttonStyle(SecondaryButtonStyle(horizontalPadding: 8))
        .accessibilityLabel(count > 0 ? "\(label), \(count)" : label)
        .fixedSize()
    }
}

/// ⋯: VIBES MODE, Schedules and Archive, when the header has no room for them.
private struct HeaderOverflow: View {
    @EnvironmentObject var board: Board
    let vibes: Bool

    var body: some View {
        Menu {
            Button(vibes ? "Turn Off Vibes Mode" : "Vibes Mode") {
                if board.selected != nil { board.dismissOpenCard() }
                board.toggleVibes()
            }
            let scheduled = board.schedules.filter(\.enabled).count
            Button(scheduled == 0 ? "Schedules" : "Schedules (\(scheduled))") { board.showingSchedules = true }
            Button(board.archive.isEmpty ? "Archive" : "Archive (\(board.archive.count))") { board.showingArchive = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(width: 28, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge))
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More: Vibes mode, Schedules, Archive")
    }
}

/// "Reeve", which in VIBES MODE splits into its colours now and then.
private struct Wordmark: View {
    let vibes: Bool
    @Environment(\.vibesStill) private var still

    var body: some View {
        TimelineView(.animation(paused: !vibes || still)) { context in
            let (pink, cyan) = vibes && !still ? split(Vibe.phase(context.date, 1.3)) : (.zero, .zero)
            ZStack {
                if pink != .zero {
                    text.foregroundStyle(Vibe.r1).offset(pink)
                    text.foregroundStyle(Vibe.r5).offset(cyan)
                }
                text.foregroundStyle(Theme.text)
            }
        }
    }

    private var text: some View {
        Text("Reeve").font(.geist(16, .semibold)).tracking(-0.32)
    }

    /// `sk-rgbsplit`: still most of the time, with two short faults.
    private func split(_ p: Double) -> (CGSize, CGSize) {
        switch p {
        case 0.08..<0.14: (CGSize(width: -2, height: 0), CGSize(width: 2, height: 0))
        case 0.46..<0.52: (CGSize(width: 3, height: 0), CGSize(width: -3, height: 1))
        case 0.52..<0.60: (CGSize(width: -1, height: 0), CGSize(width: 1, height: 0))
        default: (.zero, .zero)
        }
    }
}

/// The stage's two motions: a glitch on its own clock, and a jump each time
/// something ships. Only in VIBES MODE, where the board is a different tree
/// anyway: a repeating animator costs a frame every frame, even at nothing.
private struct VibesStage: ViewModifier {
    let on: Bool
    let beat: Int

    func body(content: Content) -> some View {
        if on {
            content.modifier(VibesMotion(beat: beat))
        } else {
            content
        }
    }
}

private struct VibesMotion: ViewModifier {
    let beat: Int
    @Environment(\.vibesStill) private var still

    func body(content: Content) -> some View {
        // `sk-jolt`: mostly still, with two hard glitches per 3.4 seconds.
        // The stillness is what makes them read as faults. Paused, not just
        // zeroed, behind an open card and under Reduce Motion.
        TimelineView(.animation(paused: still)) { context in
            let j = still ? Jolt() : Jolt(Vibe.phase(context.date, 3.4))
            content
                .modifier(Skew(degrees: j.skew))
                .offset(x: j.x, y: j.y)
                .scaleEffect(x: 1, y: j.stretch)
                .hueRotation(.degrees(j.hue))
        }
        // `sk-shake`: the board jumps when something ships.
        .keyframeAnimator(initialValue: CGSize.zero, trigger: beat) { view, shake in
            view.offset(still ? .zero : shake)
        } keyframes: { _ in
            let s = beat % 2 == 0 ? 1.0 : -1.0
            KeyframeTrack {
                LinearKeyframe(CGSize(width: -7 * s, height: 3 * s), duration: 0.042)
                LinearKeyframe(CGSize(width: 6 * s, height: -4 * s), duration: 0.042)
                LinearKeyframe(CGSize(width: -5 * s, height: -2 * s), duration: 0.042)
                LinearKeyframe(CGSize(width: 4 * s, height: 4 * s), duration: 0.042)
                LinearKeyframe(CGSize(width: -2 * s, height: 1 * s), duration: 0.063)
                LinearKeyframe(CGSize(width: 2 * s, height: -1 * s), duration: 0.063)
                LinearKeyframe(.zero, duration: 0.126)
            }
        }
    }
}

/// Where `sk-jolt` has the stage at `p` through its loop: still, but for the
/// two faults, run through between their keyframes.
private struct Jolt {
    var x = 0.0, y = 0.0, skew = 0.0, hue = 0.0, stretch = 1.0

    init() {}

    init(_ p: Double) {
        func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        switch p {
        case 0.31..<0.316:
            let t = (p - 0.31) / 0.006
            (x, skew, hue) = (mix(0, -9, t), mix(0, 7, t), mix(0, 90, t))
        case 0.316..<0.326:
            let t = (p - 0.316) / 0.01
            (x, skew, hue) = (mix(-9, 6, t), mix(7, -4, t), mix(90, -40, t))
        case 0.326..<0.335:
            let t = (p - 0.326) / 0.009
            (x, skew, hue) = (mix(6, 0, t), mix(-4, 0, t), mix(-40, 0, t))
        case 0.72..<0.725:
            let t = (p - 0.72) / 0.005
            (y, stretch, hue) = (mix(0, 3, t), mix(1, 1.015, t), mix(0, -70, t))
        case 0.725..<0.735:
            let t = (p - 0.725) / 0.01
            (y, stretch, hue) = (mix(3, 0, t), mix(1.015, 1, t), mix(-70, 0, t))
        default:
            break
        }
    }
}

/// A skew along x about the view's middle, as CSS `skewX`.
private struct Skew: GeometryEffect {
    var degrees: Double

    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let t = tan(degrees * .pi / 180)
        return ProjectionTransform(CGAffineTransform(a: 1, b: 0, c: CGFloat(t), d: 1, tx: -CGFloat(t) * size.height / 2, ty: 0))
    }
}

/// A dot and a count for each card waiting on someone or working, most
/// urgent first — what a hidden board would otherwise hide.
private struct Tallies: View {
    @EnvironmentObject var board: Board
    /// At the narrowest, only the most urgent dot, and how many more there are.
    var mostUrgentOnly = false

    private static let order: [(Activity, String)] = [(.needsInput, "Needs your answer"), (.needsReview, "Ready for review"), (.error, "Error"), (.running, "Claude running"), (.waiting, "Waiting on shells")]

    var body: some View {
        let counts = Self.order.map { activity, label in (activity, label, board.cards.filter { $0.activity == activity }.count) }.filter { $0.2 > 0 }
        let shown = mostUrgentOnly ? Array(counts.prefix(1)) : counts
        let rest = counts.dropFirst(shown.count).reduce(0) { $0 + $1.2 }
        HStack(spacing: 12) {
            ForEach(shown, id: \.0) { activity, label, count in
                if let tone = GlowTone(activity) {
                    HStack(spacing: 6) {
                        Circle().fill(tone.mark).frame(width: 6, height: 6)
                        Text("\(count)").font(.mono(11, .medium)).foregroundStyle(Theme.muted)
                    }
                    .help(label)
                }
            }
            if rest > 0 {
                Text("+\(rest)").font(.mono(11, .medium)).foregroundStyle(Theme.muted)
                    .help("\(rest) more cards working or waiting")
            }
        }
    }
}
