import Foundation
import AppKit
import Observation

/// One run through the focus challenge (the "gauntlet"), stage by stage: the rules live here, the
/// look in FocusChallenge.swift. Every action checks it belongs to the stage on screen, so nothing
/// can be skipped by clicking around; only `finish()` at the end of the cooldown unlocks anything.
/// A new run (and all its progress) starts each time the challenge opens.
@MainActor @Observable
final class FocusGauntlet {
    enum Stage: Int, CaseIterable {
        case intention, math, reading, writing, chores, cooldown

        var title: String {
            switch self {
            case .intention: "Intention"
            case .math: "Math"
            case .reading: "Reading"
            case .writing: "Writing"
            case .chores: "Chores"
            case .cooldown: "Breathe"
            }
        }
    }

    let kind: FocusChallengeKind
    /// What has to be typed first, word for word.
    let sentence: String
    @ObservationIgnored weak var browser: Browser?
    /// Injectable for tests and renders (lockouts, the hold and the cooldown run on it). Only
    /// differences matter, so it's a steady clock (CLOCK_MONOTONIC keeps counting through sleep
    /// and ignores changes to the Mac's time): setting the clock ahead skips no wait.
    @ObservationIgnored var clock: () -> Date = {
        Date(timeIntervalSince1970: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000)
    }
    /// Whether the mouse button is down right now: the hold chore checks the real button, so
    /// letting go outside the window (where SwiftUI never hears about it) still counts.
    @ObservationIgnored var mouseIsDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// Where `ClaudeCLI.locate` looks (tests point SAIL_CLAUDE_PATH at a stub here, never process-wide).
    @ObservationIgnored var claudeEnvironment = ProcessInfo.processInfo.environment
    @ObservationIgnored private var rng: SeededGenerator
    @ObservationIgnored private var work: [Task<Void, Never>] = []
    @ObservationIgnored private var started = false

    private(set) var stage: Stage = .intention
    /// Goes up with every wrong answer; the card shakes when it changes.
    private(set) var mistakes = 0

    // MARK: Intention

    var intentionText = ""
    /// Shown after Return with a sentence that doesn't match yet.
    private(set) var intentionNudge = false

    // MARK: Math

    static let mathCap = 8
    static let lockout: TimeInterval = 20
    private(set) var mathRequired: Int
    private(set) var mathCorrect = 0
    private(set) var mathProblem: MathProblem
    /// The problem just answered wrong: its explanation stays up until "Next problem".
    private(set) var mathMissed: MathProblem?
    private(set) var mathLockedUntil: Date?
    /// "Nice. One more." after a right answer, until the next one is typed.
    private(set) var mathCheer: String?
    var mathInput = ""
    @ObservationIgnored private var mathWrongStreak = 0
    @ObservationIgnored private var topics: [SATMath.Topic] = []

    // MARK: Reading & Writing (multiple choice)

    static let readingCap = 4
    private(set) var readingRequired = 2
    /// The last miss added a question (not once there are `readingCap`).
    private(set) var readingAdded = false
    private(set) var readingCorrect = 0
    private(set) var reading: ReadingQuestion
    /// The choice picked for this question (it stays up, with the explanation, until "Next").
    private(set) var readingPick: Int?
    @ObservationIgnored private var readingSeen: Set<String> = []

    // MARK: Written answer

    /// Nil while Claude is still writing one (up to 30 s from the start).
    private(set) var writingPrompt: WritingPrompt?
    private(set) var writingFromClaude = false
    var writingText = ""
    private(set) var grading = false
    private(set) var grade: WritingGrade?
    private(set) var gradedByClaude = false
    /// Claude was asked but couldn't grade (unreachable, unreadable reply): the offline grade
    /// stood, and the note says so.
    private(set) var claudeSkipped = false
    /// Claude wasn't there (missing, too slow): use the offline grader for the rest of this run
    /// rather than make every try wait out a timeout.
    @ObservationIgnored private(set) var claudeDown = false
    @ObservationIgnored private let bankPrompt: WritingPrompt

    var wordCount: Int { WritingPrompts.tokens(writingText).count }

    // MARK: Chores

    private(set) var chores: [Chore]
    private(set) var choreIndex = 0
    private(set) var choreDone = false
    private(set) var dotsNext = 0
    private(set) var switches: [Bool] = []
    var countInput = ""
    /// The last count was wrong, so this is a new paragraph.
    private(set) var countMissed = false
    private(set) var placed: [Int] = []
    private(set) var holdStart: Date?
    private(set) var codeInput = ""
    private(set) var mazePosition = Maze.Cell(x: 0, y: 0)
    private(set) var mazeTrail: [Maze.Cell] = []
    private(set) var stroopRounds: [StroopRound] = []
    private(set) var stroopIndex = 0
    /// The last pick was the word, not the ink.
    private(set) var stroopMissed = false
    /// …and that miss added a round (not once there are `stroopCap`).
    private(set) var stroopAdded = false
    static let stroopCap = 20

    var chore: Chore? { stage == .chores && chores.indices.contains(choreIndex) ? chores[choreIndex] : nil }

    // MARK: Cooldown

    static let cooldownLength: TimeInterval = 60
    private(set) var cooldownStart: Date?

    var cooldownLeft: TimeInterval {
        guard let cooldownStart else { return Self.cooldownLength }
        return max(0, Self.cooldownLength - clock().timeIntervalSince(cooldownStart))
    }

    // MARK: Starting

    /// A fresh run for `kind`. Ending early asks for more: 5 math answers instead of 3, 3 chores
    /// instead of 2.
    init(kind: FocusChallengeKind, browser: Browser?, seed: UInt64 = .random(in: 0...UInt64.max)) {
        self.kind = kind
        self.browser = browser
        var rng = SeededGenerator(seed: seed)
        let now = browser?.focusClock() ?? .now
        let focus = browser?.focus
        let task = focus?.task.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let left = focus.map { TimeInterval($0.focusMinutes * 60) - $0.focusDone(at: now) } ?? 0
        let minutes = max(1, Int((left / 60).rounded(.up)))
        sentence = "I am choosing to stop focusing on \(task.isEmpty ? "my task" : task) with \(minutes) \(minutes == 1 ? "minute" : "minutes") left."
        mathRequired = kind == .endEarly ? 5 : 3
        mathProblem = SATMath.problem(using: &rng)
        reading = ReadingBank.question(using: &rng)
        bankPrompt = WritingPrompts.prompt(using: &rng)
        chores = Chore.distinct(kind == .endEarly ? 3 : 2, using: &rng)
        self.rng = rng
        readingSeen = [reading.passage]
        topics = SATMath.Topic.allCases.filter { $0.rawValue != mathProblem.topic }.shuffled(using: &self.rng)
    }

    /// The challenge is on screen: when Claude is on, start it writing the question now, so it's
    /// usually ready by the time the written answer comes up.
    func start() {
        guard !started else { return }
        started = true
        guard useClaude else {
            writingPrompt = bankPrompt
            return
        }
        let hint = browser?.focus?.task
        let env = claudeEnvironment
        work.append(Task { [weak self] in
            let reply = await Self.askClaude(WritingPrompts.claudeQuestionPrompt(topicHint: hint), timeout: 30, env: env)
            guard let self, !Task.isCancelled else { return }
            switch reply {
            case .success(let text):
                if let prompt = WritingPrompts.parseClaudeQuestion(text) {
                    writingPrompt = prompt
                    writingFromClaude = true
                    return
                }
                print("[focus] claude-err question: unreadable reply")
            case .failure(let error):
                print("[focus] claude-err question: \(error.localizedDescription)")
                if error == .notFound || error == .timedOut { claudeDown = true }
            }
            writingPrompt = bankPrompt
        })
    }

    /// The challenge closed (passed, Esc, or a planned break arrived): drop whatever's in flight.
    func stop() {
        work.forEach { $0.cancel() }
        work.removeAll()
        holdStart = nil
    }

    /// Claude is on in Settings. Never the real CLI from a self-test or a render: there it takes a
    /// stub (SAIL_CLAUDE_PATH in `claudeEnvironment`).
    /// Whether the next answer goes to Claude (for the stage's "Claude grades it").
    var claudeWillGrade: Bool { useClaude && !claudeDown }

    private var useClaude: Bool {
        guard browser?.settings.focusUseClaude == true else { return false }
        if Edition.isFriends, ClaudeCLI.locate(env: claudeEnvironment) == nil { return false }  // PLAN.md §67
        let env = ProcessInfo.processInfo.environment
        let dev = env["SAIL_SELFTEST"] != nil || env["SAIL_FOCUS_TEST"] != nil || env["SAIL_RENDER_FOCUS"] != nil
        return !dev || claudeEnvironment["SAIL_CLAUDE_PATH"] != nil
    }

    /// Finding and running the CLI both stay off the main thread.
    nonisolated static func askClaude(_ prompt: String, timeout: TimeInterval, env: [String: String]) async -> Result<String, ClaudeError> {
        let url = await Task.detached { ClaudeCLI.locate(env: env) }.value
        guard let url else { return .failure(.notFound) }
        return await ClaudeCLI.run(prompt: prompt, timeout: timeout, executable: url)
    }

    private func advance() {
        guard let next = Stage(rawValue: stage.rawValue + 1) else { return }
        stage = next
        switch next {
        case .chores:
            choreIndex = 0
            resetChore()
        case .cooldown:
            cooldownStart = clock()
        default:
            break
        }
    }

    private func missed() { mistakes += 1 }

    // MARK: Intention

    /// Curly quotes count as straight ones (the task may have been typed with smart quotes).
    /// Smart punctuation folded away: the task name may have picked up curly quotes, a dash made
    /// from "--" or "…" from "...", which the no-paste field (substitutions off) can't type.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "--", with: "-").replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "...", with: "…")
    }

    var intentionMatches: Bool { Self.plain(intentionText) == Self.plain(sentence) }

    /// How many characters of the sentence are typed correctly so far.
    var intentionCorrectPrefix: Int {
        zip(Self.plain(intentionText), Self.plain(sentence)).prefix { $0 == $1 }.count
    }

    func submitIntention() {
        guard stage == .intention else { return }
        if intentionMatches {
            intentionNudge = false
            advance()
        } else {
            intentionNudge = true
            missed()
        }
    }

    // MARK: Math

    var mathLocked: Bool { mathLockedUntil.map { clock() < $0 } ?? false }

    func submitMath() {
        guard stage == .math, mathMissed == nil, !mathLocked else { return }
        let input = mathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        // Not an answer yet (empty, or no digits at all): nothing to judge.
        guard input.contains(where: \.isNumber) else { return }
        if mathProblem.accepts(input) {
            mathCorrect += 1
            mathWrongStreak = 0
            mathInput = ""
            if mathCorrect >= mathRequired {
                mathCheer = nil
                advance()
            } else {
                mathCheer = mathRequired - mathCorrect == 1 ? "Nice. One more." : "Nice. \(mathRequired - mathCorrect) to go."
                nextProblem()
            }
        } else {
            missed()
            mathCheer = nil
            mathMissed = mathProblem
            mathRequired = min(Self.mathCap, mathRequired + 1)
            mathWrongStreak += 1
            if mathWrongStreak >= 2 {
                mathWrongStreak = 0
                mathLockedUntil = clock().addingTimeInterval(Self.lockout)
            }
        }
    }

    /// After reading the explanation of a miss (and any lockout): a new problem.
    func nextMath() {
        guard stage == .math, mathMissed != nil, !mathLocked else { return }
        mathMissed = nil
        mathLockedUntil = nil
        mathInput = ""
        nextProblem()
    }

    /// A different topic each time, until they've all come up.
    private func nextProblem() {
        if topics.isEmpty { topics = SATMath.Topic.allCases.filter { $0.rawValue != mathProblem.topic }.shuffled(using: &rng) }
        mathProblem = SATMath.problem(topic: topics.removeFirst(), using: &rng)
    }

    // MARK: Reading

    func pickReading(_ index: Int) {
        guard stage == .reading, readingPick == nil, reading.choices.indices.contains(index) else { return }
        readingPick = index
        if index == reading.correctIndex {
            readingCorrect += 1
            readingAdded = false
        } else {
            missed()
            readingAdded = readingRequired < Self.readingCap
            readingRequired = min(Self.readingCap, readingRequired + 1)
        }
    }

    func nextReading() {
        guard stage == .reading, readingPick != nil else { return }
        readingPick = nil
        if readingCorrect >= readingRequired {
            advance()
            return
        }
        // A question not seen in this run (the bank has plenty).
        var next = ReadingBank.question(using: &rng)
        for _ in 0..<20 where readingSeen.contains(next.passage) { next = ReadingBank.question(using: &rng) }
        readingSeen.insert(next.passage)
        reading = next
    }

    // MARK: Written answer

    /// The offline grader always goes first (it's instant, and a lazy answer never reaches Claude).
    /// An answer it passes then goes to Claude when that's on; if Claude can't be reached (not
    /// installed, too slow, failed to run) the offline grade stands. A reply Claude gave but Sail
    /// can't read (which the answer itself could ask for) is asked again once, more strictly, and
    /// then doesn't pass: it's only a "submit again", not a miss.
    func submitWriting() {
        guard stage == .writing, let prompt = writingPrompt, !grading, grade?.pass != true else { return }
        let answer = writingText
        let offline = WritingPrompts.gradeOffline(answer, for: prompt)
        gradedByClaude = false
        claudeSkipped = false
        guard offline.pass else {
            grade = offline
            missed()
            return
        }
        guard useClaude, !claudeDown else {
            grade = offline
            return
        }
        grading = true
        grade = nil
        let env = claudeEnvironment
        work.append(Task { [weak self] in
            for strict in [false, true] {
                let reply = await Self.askClaude(WritingPrompts.claudeGradingPrompt(prompt: prompt.prompt, answer: answer, strict: strict),
                                                 timeout: 45, env: env)
                guard let self, !Task.isCancelled else { return }
                switch reply {
                case .success(let text):
                    if let verdict = WritingPrompts.parseClaudeGrade(text) {
                        grading = false
                        grade = verdict
                        gradedByClaude = true
                        if !verdict.pass { missed() }
                        return
                    }
                    print("[focus] claude-err grade: unreadable reply")
                case .failure(.empty):
                    print("[focus] claude-err grade: empty reply")
                case .failure(let error):
                    print("[focus] claude-err grade: \(error.localizedDescription)")
                    if error == .notFound || error == .timedOut { claudeDown = true }
                    grading = false
                    claudeSkipped = true
                    grade = offline
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            grading = false
            grade = WritingGrade(pass: false, score: 0, feedback: "Claude's reply couldn't be read. Submit your answer again.")
        })
    }

    func continueFromWriting() {
        guard stage == .writing, !grading, grade?.pass == true else { return }
        advance()
    }

    // MARK: Chores

    private func resetChore() {
        choreDone = false
        dotsNext = 0
        countInput = ""
        countMissed = false
        placed = []
        holdStart = nil
        codeInput = ""
        stroopIndex = 0
        stroopMissed = false
        stroopAdded = false
        switch chore {
        case .switches(let start, _): switches = start
        case .maze(let maze):
            mazePosition = maze.start
            mazeTrail = [maze.start]
        case .stroop(let rounds): stroopRounds = rounds
        default: break
        }
    }

    func nextChore() {
        guard stage == .chores, choreDone else { return }
        choreIndex += 1
        if choreIndex >= chores.count {
            advance()
        } else {
            resetChore()
        }
    }

    func tapDot(_ index: Int) {
        guard case .dots(let points) = chore, !choreDone, points.indices.contains(index), index >= dotsNext else { return }
        guard index == dotsNext else { return missed() }
        dotsNext += 1
        if dotsNext == points.count { choreDone = true }
    }

    func flipSwitch(_ index: Int) {
        guard case .switches(_, let target) = chore, !choreDone, switches.indices.contains(index) else { return }
        switches[index].toggle()
        if Chore.switchesSolved(switches, target: target) { choreDone = true }
    }

    /// A wrong count gets a new paragraph (or letter), so guessing numbers gets nowhere.
    func submitCount() {
        guard case .countLetter(let paragraph, let letter, let answer) = chore, !choreDone,
              countInput.contains(where: \.isNumber) else { return }
        if Chore.countSolved(countInput, answer: answer) {
            choreDone = true
            countMissed = false
            return
        }
        missed()
        var fresh = Chore.make(.countLetter, using: &rng)
        for _ in 0..<10 {
            if case .countLetter(let p, let l, _) = fresh, p != paragraph || l != letter { break }
            fresh = Chore.make(.countLetter, using: &rng)
        }
        chores[choreIndex] = fresh
        countInput = ""
        countMissed = true
    }

    func place(_ number: Int) {
        guard case .sortNumbers(let numbers) = chore, !choreDone, numbers.contains(number), !placed.contains(number) else { return }
        placed.append(number)
        guard placed.count == numbers.count else { return }
        if Chore.sortSolved(placed, numbers: numbers) { choreDone = true } else { missed() }
    }

    func unplace(_ number: Int) {
        guard case .sortNumbers = chore, !choreDone else { return }
        placed.removeAll { $0 == number }
    }

    /// All placed, but not in order.
    var sortWrong: Bool {
        guard case .sortNumbers(let numbers) = chore else { return false }
        return placed.count == numbers.count && !choreDone
    }

    func holdBegan() {
        guard case .hold = chore, !choreDone, holdStart == nil else { return }
        let start = clock()
        holdStart = start
        work.append(Task { [weak self] in
            while let self, self.holdStart == start, !self.choreDone, !Task.isCancelled {
                self.holdTick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        })
    }

    func holdEnded() {
        guard !choreDone else { return }
        holdStart = nil
    }

    /// Done after the whole time with the button down; let go (anywhere) and it starts over.
    func holdTick() {
        guard case .hold(let seconds) = chore, let start = holdStart, !choreDone else { return }
        guard mouseIsDown() else {
            holdStart = nil
            return
        }
        if clock().timeIntervalSince(start) >= TimeInterval(seconds) {
            holdStart = nil
            choreDone = true
        }
    }

    func setCode(_ text: String) {
        guard case .typeCode(let code) = chore, !choreDone else { return }
        codeInput = text
        if Chore.codeSolved(text, code: code) { choreDone = true }
    }

    /// One step through the maze; false (and a shake) at a wall.
    @discardableResult
    func moveMaze(_ direction: Maze.Direction) -> Bool {
        guard case .maze(let maze) = chore, !choreDone else { return false }
        guard let next = maze.move(from: mazePosition, direction) else {
            missed()
            return false
        }
        mazePosition = next
        // Walking back over the trail rolls it up, so it always shows the way from the start.
        if let index = mazeTrail.firstIndex(of: next) {
            mazeTrail.removeSubrange((index + 1)...)
        } else {
            mazeTrail.append(next)
        }
        if maze.isSolved(at: next) { choreDone = true }
        return true
    }

    /// Only a right pick moves on, so every round has to be read. A wrong one swaps in a fresh round
    /// (no trying each button in turn) and adds a round at the end, up to `stroopCap`.
    func pickInk(_ color: StroopColor) {
        guard case .stroop = chore, !choreDone, stroopRounds.indices.contains(stroopIndex) else { return }
        if stroopRounds[stroopIndex].isCorrect(color) {
            stroopMissed = false
            stroopAdded = false
            stroopIndex += 1
            if stroopIndex >= stroopRounds.count { choreDone = true }
            return
        }
        missed()
        stroopMissed = true
        if case .stroop(let fresh) = Chore.make(.stroop, using: &rng), let round = fresh.first {
            stroopRounds[stroopIndex] = round
        }
        stroopAdded = stroopRounds.count < Self.stroopCap
        if stroopAdded, case .stroop(let extra) = Chore.make(.stroop, using: &rng), let round = extra.first {
            stroopRounds.append(round)
        }
    }

    /// Arrow keys (key codes 123–126) walk the maze while it's on screen. True when used.
    func handleKey(_ keyCode: UInt16) -> Bool {
        guard case .maze = chore else { return false }
        let direction: Maze.Direction
        switch keyCode {
        case 123: direction = .left
        case 124: direction = .right
        case 125: direction = .down
        case 126: direction = .up
        default: return false
        }
        moveMaze(direction)
        return true
    }

    // MARK: Cooldown

    /// "Take my 5 minutes" / "End my focus": only after the full minute. The one place that unlocks.
    func finish() {
        guard stage == .cooldown, cooldownLeft <= 0, let browser else { return }
        stop()
        switch kind {
        case .unplannedBreak: browser.takeUnplannedBreak()
        case .endEarly: browser.endFocusEarly()
        case .appAppeal(let app, let name): browser.appGate.grantAppeal(app: app, name: name)
        }
    }

    // MARK: Development

    /// Renders and tests only: jump straight to a stage, or use given chores. Nothing in the UI calls these.
    func devJump(to stage: Stage, chores: [Chore]? = nil) {
        if let chores { self.chores = chores }
        self.stage = stage
        if stage == .chores {
            choreIndex = 0
            resetChore()
        }
        if stage == .cooldown { cooldownStart = clock() }
        if stage == .writing, writingPrompt == nil { writingPrompt = bankPrompt }
    }

    func devSet(writingPrompt: WritingPrompt?, fromClaude: Bool = false, grade: WritingGrade? = nil, grading: Bool = false) {
        self.writingPrompt = writingPrompt
        writingFromClaude = fromClaude
        self.grade = grade
        gradedByClaude = fromClaude && grade != nil
        self.grading = grading
    }

    func devSet(dotsNext: Int? = nil, switches: [Bool]? = nil, placed: [Int]? = nil, holdStart: Date? = nil,
                code: String? = nil, maze: [Maze.Direction]? = nil, stroopIndex: Int? = nil, cooldownStart: Date? = nil,
                mathLockedUntil: Date? = nil, mathMissed: Bool = false, readingPick: Int? = nil, countMissed: Bool = false) {
        if let dotsNext { self.dotsNext = dotsNext }
        if let switches { self.switches = switches }
        if let placed { self.placed = placed }
        if let holdStart { self.holdStart = holdStart }
        if let code { codeInput = code }
        if let maze { maze.forEach { moveMaze($0) } }
        if let stroopIndex { self.stroopIndex = stroopIndex }
        if let cooldownStart { self.cooldownStart = cooldownStart }
        if mathMissed { self.mathMissed = mathProblem; mathRequired += 1 }
        if let mathLockedUntil { self.mathLockedUntil = mathLockedUntil }
        if let readingPick { self.readingPick = readingPick; if readingPick != reading.correctIndex { readingRequired += 1 } }
        if countMissed { self.countMissed = true }
    }
}
