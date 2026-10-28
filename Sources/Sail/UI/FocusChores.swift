import SwiftUI

// The challenge's chores (stage 5): each a small, deliberately tedious task with its own little UI.
// The rules and checks are in FocusGauntlet; content from Chores.swift.

struct ChoresStage: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                ChallengeTitle(title: gauntlet.chore?.title ?? "Chores", detail: gauntlet.chore?.instructions ?? "")
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Text("Chore \(min(gauntlet.choreIndex + 1, gauntlet.chores.count)) of \(gauntlet.chores.count)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    ChallengePips(done: gauntlet.choreIndex + (gauntlet.choreDone ? 1 : 0), total: gauntlet.chores.count, hue: hue)
                        .frame(width: 90)
                }
                .fixedSize()
            }
            Group {
                switch gauntlet.chore {
                case .dots(let points): DotsChore(gauntlet: gauntlet, points: points, hue: hue)
                case .switches(_, let target): SwitchesChore(gauntlet: gauntlet, target: target, hue: hue)
                case .countLetter(let paragraph, let letter, _): CountChore(gauntlet: gauntlet, paragraph: paragraph, letter: letter, hue: hue)
                case .sortNumbers(let numbers): SortChore(gauntlet: gauntlet, numbers: numbers, hue: hue)
                case .hold(let seconds): HoldChore(gauntlet: gauntlet, seconds: seconds, hue: hue)
                case .typeCode(let code): CodeChore(gauntlet: gauntlet, code: code, hue: hue)
                case .maze(let maze): MazeChore(gauntlet: gauntlet, maze: maze, hue: hue)
                case .stroop: StroopChore(gauntlet: gauntlet, hue: hue)
                case nil: EmptyView()
                }
            }
            .id(gauntlet.choreIndex)
            .transition(.opacity)
            if gauntlet.choreDone {
                HStack {
                    Label("Done", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(FocusStyle.mint.accent(scheme))
                    Spacer()
                    ChallengeButton(title: gauntlet.choreIndex + 1 < gauntlet.chores.count ? "Next chore" : "Continue",
                                    symbol: "arrow.right", hue: hue, returnKey: true) { gauntlet.nextChore() }
                }
                .transition(.opacity)
            }
        }
        .animation(FocusStyle.spring, value: gauntlet.choreDone)
        .animation(FocusStyle.spring, value: gauntlet.choreIndex)
    }
}

/// The area most chores draw in: a soft well the width of the card.
private struct ChoreArea<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: Connect the dots

private struct DotsChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let points: [ChorePoint]
    let hue: FocusStyle.Hue
    private let size: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChoreArea(height: 330) {
                GeometryReader { geometry in
                    let inset: CGFloat = 4
                    let w = geometry.size.width - inset * 2, h = geometry.size.height - inset * 2
                    let at = { (p: ChorePoint) in CGPoint(x: inset + p.x * w, y: inset + p.y * h) }
                    ZStack {
                        Path { path in
                            for index in 0..<min(gauntlet.dotsNext, points.count) {
                                if index == 0 { path.move(to: at(points[0])) } else { path.addLine(to: at(points[index])) }
                            }
                        }
                        .stroke(hue.accent(scheme).opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        ForEach(points.indices, id: \.self) { index in
                            let done = index < gauntlet.dotsNext
                            Button { gauntlet.tapDot(index) } label: {
                                Text("\(index + 1)")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(done ? hue.onAccent(scheme) : Color.primary.opacity(0.8))
                                    .frame(width: size, height: size)
                                    .background(done ? hue.accent(scheme) : FocusStyle.surface(scheme), in: Circle())
                                    .overlay(Circle().stroke(done ? .clear : Color.primary.opacity(0.14), lineWidth: 1))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(FocusPressStyle())
                            .position(at(points[index]))
                        }
                    }
                }
                .padding(12)
            }
            Text(gauntlet.dotsNext < points.count ? "Next: \(gauntlet.dotsNext + 1)" : "All \(points.count) connected")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Match the switches

private struct SwitchesChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let target: [Bool]
    let hue: FocusStyle.Hue

    var body: some View {
        let differences = zip(gauntlet.switches, target).filter { $0 != $1 }.count
        ChoreArea(height: 260) {
            HStack(spacing: 34) {
                VStack(spacing: 10) {
                    grid(target, cell: 26, interactive: false)
                    Text("Pattern")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "arrow.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.tertiary)
                VStack(spacing: 10) {
                    grid(gauntlet.switches, cell: 44, interactive: true)
                    Text(differences == 0 ? "Matched" : "Yours · \(differences) to go")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func grid(_ states: [Bool], cell: CGFloat, interactive: Bool) -> some View {
        Grid(horizontalSpacing: cell * 0.18, verticalSpacing: cell * 0.18) {
            ForEach(0..<4, id: \.self) { row in
                GridRow {
                    ForEach(0..<4, id: \.self) { column in
                        let index = row * 4 + column
                        let on = states.indices.contains(index) && states[index]
                        let tile = RoundedRectangle(cornerRadius: cell * 0.28, style: .continuous)
                            .fill(on ? hue.accent(scheme) : FocusStyle.surface(scheme))
                            .overlay(tileEdge(on: on, cell: cell))
                            .frame(width: cell, height: cell)
                        if interactive {
                            Button { gauntlet.flipSwitch(index) } label: { tile }
                                .buttonStyle(FocusPressStyle())
                        } else {
                            tile
                        }
                    }
                }
            }
        }
    }

    private func tileEdge(on: Bool, cell: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cell * 0.28, style: .continuous)
            .stroke(on ? Color.clear : Color.primary.opacity(0.14), lineWidth: 1)
            .overlay {
                if cell > 30 {
                    Circle()
                        .fill(on ? hue.onAccent(scheme).opacity(0.9) : Color.primary.opacity(0.12))
                        .frame(width: 8, height: 8)
                }
            }
    }
}

// MARK: Count the letters

private struct CountChore: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var gauntlet: FocusGauntlet
    let paragraph: String
    let letter: Character
    let hue: FocusStyle.Hue

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if gauntlet.countMissed {
                ChallengeNote(tone: .miss, symbol: "arrow.uturn.left.circle.fill", text: "Not quite. Here's a new one to count.")
            }
            HStack(alignment: .top, spacing: 14) {
                Text(letter.uppercased())
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(hue.accent(scheme))
                    .frame(width: 58, height: 58)
                    .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(paragraph)
                    .font(.system(size: 15, weight: .regular, design: .serif))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack(spacing: 10) {
                Text("How many “\(letter.uppercased())”s?")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer()
                ChallengeWell(height: 44, outline: gauntlet.choreDone ? FocusStyle.mint.accent(scheme) : nil) {
                    ChallengeInput(text: $gauntlet.countInput, placeholder: "0", monospaced: true, fontSize: 17,
                                   editable: !gauntlet.choreDone, caret: hue.accent(scheme)) { gauntlet.submitCount() }
                }
                .frame(width: 90)
                ChallengeButton(title: "Check", hue: hue, enabled: !gauntlet.choreDone && gauntlet.countInput.contains(where: \.isNumber),
                                height: 44) { gauntlet.submitCount() }
            }
        }
        .id(paragraph + String(letter))
    }
}

// MARK: Sort the numbers

private struct SortChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let numbers: [Int]
    let hue: FocusStyle.Hue

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Slots, smallest first. Tap a placed number to take it back.
            HStack(spacing: 5) {
                ForEach(0..<numbers.count, id: \.self) { index in
                    if index < gauntlet.placed.count {
                        let number = gauntlet.placed[index]
                        Button { gauntlet.unplace(number) } label: {
                            chip(number, width: 40, filled: true, wrong: gauntlet.sortWrong)
                        }
                        .buttonStyle(FocusPressStyle())
                        .disabled(gauntlet.choreDone)
                    } else {
                        slot(width: 40)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if gauntlet.sortWrong {
                ChallengeNote(tone: .miss, symbol: "arrow.up.arrow.down.circle.fill", text: "Not in order yet.",
                              detail: "Tap a number above to take it back, then place it again.")
            }
            // The numbers to place, in rows of five; a placed one leaves its outline behind.
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(0..<(numbers.count + 4) / 5, id: \.self) { row in
                    GridRow {
                        ForEach(row * 5..<min(row * 5 + 5, numbers.count), id: \.self) { index in
                            let number = numbers[index]
                            if gauntlet.placed.contains(number) {
                                slot(width: 56)
                            } else {
                                Button { gauntlet.place(number) } label: { chip(number, width: 56, filled: false, wrong: false) }
                                    .buttonStyle(FocusPressStyle())
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .animation(FocusStyle.spring, value: gauntlet.placed)
    }

    private func slot(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            .frame(width: width, height: 40)
    }

    private func chip(_ number: Int, width: CGFloat, filled: Bool, wrong: Bool) -> some View {
        let tone = wrong ? FocusStyle.rose : hue
        return Text("\(number)")
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(filled ? tone.onAccent(scheme) : Color.primary.opacity(0.85))
            .frame(width: width, height: 40)
            .background(filled ? tone.accent(scheme) : hue.fill(scheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// MARK: Hold the button

private struct HoldChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let seconds: Int
    let hue: FocusStyle.Hue

    var body: some View {
        ChoreArea(height: 250) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: gauntlet.holdStart == nil)) { _ in
                let held = gauntlet.holdStart.map { gauntlet.clock().timeIntervalSince($0) } ?? 0
                let progress = gauntlet.choreDone ? 1 : min(1, held / TimeInterval(seconds))
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .stroke(hue.track(scheme), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(hue.accent(scheme), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Circle()
                            .fill(gauntlet.holdStart != nil || gauntlet.choreDone ? hue.accent(scheme) : hue.fill(scheme))
                            .padding(16)
                            .scaleEffect(gauntlet.holdStart != nil ? 0.94 : 1)
                        VStack(spacing: 2) {
                            Image(systemName: gauntlet.choreDone ? "checkmark" : "hand.point.up.left.fill")
                                .font(.system(size: 22, weight: .semibold))
                            Text(gauntlet.choreDone ? "Done" : gauntlet.holdStart == nil ? "Hold" : FocusStyle.countdown(TimeInterval(seconds) - held))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                        }
                        .foregroundStyle(gauntlet.holdStart != nil || gauntlet.choreDone ? hue.onAccent(scheme) : hue.accent(scheme))
                    }
                    .frame(width: 150, height: 150)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in gauntlet.holdBegan() }
                            .onEnded { _ in gauntlet.holdEnded() }
                    )
                    .animation(.spring(response: 0.25, dampingFraction: 0.7), value: gauntlet.holdStart != nil)
                    Text(gauntlet.choreDone ? "All \(seconds) seconds." : gauntlet.holdStart == nil ? "Press and keep holding" : "Keep holding…")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: Retype the code

private struct CodeChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let code: String
    let hue: FocusStyle.Hue

    var body: some View {
        let typed = gauntlet.codeInput
        let correct = zip(typed, code).prefix { $0 == $1 }.count
        VStack(alignment: .leading, spacing: 12) {
            Text(typedProgress(code, correct: correct, typed: typed.count, hue: hue, scheme: scheme))
                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                .kerning(1.5)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            ChallengeWell(height: 48, outline: gauntlet.choreDone ? FocusStyle.mint.accent(scheme) : nil) {
                ChallengeInput(text: Binding(get: { gauntlet.codeInput }, set: { gauntlet.setCode($0) }),
                               placeholder: "Type the code", monospaced: true, fontSize: 18,
                               editable: !gauntlet.choreDone, caret: hue.accent(scheme))
            }
            Group {
                if typed.count > correct {
                    Label(correct == code.count ? "Remove the extra characters at the end" : "Check the highlighted character (capitals count)",
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(FocusStyle.rose.accent(scheme))
                } else {
                    Text("\(correct) of \(code.count) characters").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
        }
    }
}

// MARK: Walk the maze

private struct MazeChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let maze: Maze
    let hue: FocusStyle.Hue
    private let cell: CGFloat = 32

    var body: some View {
        VStack(spacing: 10) {
            ChoreArea(height: cell * CGFloat(maze.height) + 36) {
                Canvas { context, _ in
                    let wall = Color.primary.opacity(scheme == .dark ? 0.6 : 0.55)
                    func center(_ c: Maze.Cell) -> CGPoint { CGPoint(x: (CGFloat(c.x) + 0.5) * cell, y: (CGFloat(c.y) + 0.5) * cell) }
                    // The goal, then the trail walked so far, then the walls on top.
                    let goal = CGRect(x: CGFloat(maze.goal.x) * cell + 5, y: CGFloat(maze.goal.y) * cell + 5, width: cell - 10, height: cell - 10)
                    context.fill(Path(roundedRect: goal, cornerRadius: 7), with: .color(FocusStyle.mint.accent(scheme).opacity(0.85)))
                    var trail = Path()
                    for (index, c) in gauntlet.mazeTrail.enumerated() {
                        if index == 0 { trail.move(to: center(c)) } else { trail.addLine(to: center(c)) }
                    }
                    context.stroke(trail, with: .color(hue.accent(scheme).opacity(0.35)),
                                   style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                    var walls = Path()
                    for y in 0..<maze.height {
                        for x in 0..<maze.width {
                            let c = Maze.Cell(x: x, y: y)
                            let left = CGFloat(x) * cell, top = CGFloat(y) * cell
                            if !maze.isOpen(c, .up) { walls.move(to: CGPoint(x: left, y: top)); walls.addLine(to: CGPoint(x: left + cell, y: top)) }
                            if !maze.isOpen(c, .left) { walls.move(to: CGPoint(x: left, y: top)); walls.addLine(to: CGPoint(x: left, y: top + cell)) }
                            if x == maze.width - 1, !maze.isOpen(c, .right) {
                                walls.move(to: CGPoint(x: left + cell, y: top)); walls.addLine(to: CGPoint(x: left + cell, y: top + cell))
                            }
                            if y == maze.height - 1, !maze.isOpen(c, .down) {
                                walls.move(to: CGPoint(x: left, y: top + cell)); walls.addLine(to: CGPoint(x: left + cell, y: top + cell))
                            }
                        }
                    }
                    context.stroke(walls, with: .color(wall), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    let me = center(gauntlet.mazePosition)
                    context.fill(Path(ellipseIn: CGRect(x: me.x - 9, y: me.y - 9, width: 18, height: 18)), with: .color(hue.accent(scheme)))
                }
                .frame(width: cell * CGFloat(maze.width), height: cell * CGFloat(maze.height))
                .animation(.spring(response: 0.2, dampingFraction: 0.8), value: gauntlet.mazePosition)
            }
            HStack(spacing: 6) {
                ForEach(["arrow.left", "arrow.up", "arrow.down", "arrow.right"], id: \.self) { symbol in
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 20)
                        .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Text("Arrow keys to move · get to the green square")
                    .padding(.leading, 4)
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: Name the ink

extension StroopColor {
    /// Ink strong enough to read on the card, distinct from each other in both modes.
    func ink(_ scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch self {
        case .red: return Color(hex: dark ? "#FF6B6B" : "#D93A3A")
        case .blue: return Color(hex: dark ? "#5EA2FF" : "#2563D9")
        case .green: return Color(hex: dark ? "#4CD58A" : "#1E9A50")
        case .yellow: return Color(hex: dark ? "#F7D348" : "#D6A800")
        case .purple: return Color(hex: dark ? "#B88CFF" : "#8540D6")
        case .orange: return Color(hex: dark ? "#FF9D4D" : "#EB7414")
        }
    }
}

private struct StroopChore: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        let rounds = gauntlet.stroopRounds
        let index = min(gauntlet.stroopIndex, max(rounds.count - 1, 0))
        VStack(spacing: 12) {
            if let round = rounds.indices.contains(index) ? rounds[index] : nil {
                VStack(spacing: 8) {
                    Text(gauntlet.choreDone ? "Done" : round.word.name.uppercased())
                        .font(.system(size: 46, weight: .heavy, design: .rounded))
                        .kerning(1)
                        .foregroundStyle(gauntlet.choreDone ? FocusStyle.mint.accent(scheme) : round.ink.ink(scheme))
                        .id(gauntlet.stroopIndex)
                        .transition(.asymmetric(insertion: .scale(scale: 0.8).combined(with: .opacity), removal: .opacity))
                    Text(gauntlet.stroopMissed ? "That was the word. Pick the ink." + (gauntlet.stroopAdded ? " One round added." : "")
                                               : "Round \(min(gauntlet.stroopIndex + 1, rounds.count)) of \(rounds.count)")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(gauntlet.stroopMissed ? FocusStyle.rose.accent(scheme) : .secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 130)
                .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: gauntlet.stroopIndex)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(round.options, id: \.self) { option in
                        Button { gauntlet.pickInk(option) } label: {
                            Text(option.name)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.primary.opacity(0.85))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(FocusPressStyle())
                        .disabled(gauntlet.choreDone)
                    }
                }
                ChallengePips(done: gauntlet.stroopIndex, total: rounds.count, hue: hue)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}
