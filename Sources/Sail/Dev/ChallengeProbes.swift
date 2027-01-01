import SwiftUI
import AppKit

// The focus challenge's design-review poses (SAIL_RENDER_FOCUS) and self-test checks (run from
// `runFocusSelfTest`). Claude here is always a stub script, never the real CLI.

extension Browser {
    /// Every challenge stage in a moment worth looking at, for the renders. Needs a running focus.
    func challengePreviews(now: Date) -> [(name: String, gauntlet: FocusGauntlet)] {
        func make(_ kind: FocusChallengeKind = .unplannedBreak, seed: UInt64 = 7) -> FocusGauntlet {
            let gauntlet = FocusGauntlet(kind: kind, browser: self, seed: seed)
            gauntlet.clock = { now }
            return gauntlet
        }
        var result: [(String, FocusGauntlet)] = []

        let intention = make()
        intention.intentionText = String(intention.sentence.prefix(31)) + "w"
        result.append(("intention", intention))

        let math = make()
        math.devJump(to: .math)
        math.mathInput = math.mathProblem.answer.description
        math.submitMath()  // the field empties for the next problem, as in the app
        result.append(("math", math))

        let missed = make(.endEarly, seed: 11)
        missed.devJump(to: .math)
        for _ in 0..<2 {
            missed.mathInput = "\(Int(missed.mathProblem.answer.value.rounded()) + 1000)"
            missed.submitMath()
            missed.nextMath()
        }
        result.append(("math-missed", missed))

        let reading = make()
        reading.devJump(to: .reading)
        result.append(("reading", reading))
        let readingMissed = make(seed: 12)
        readingMissed.devJump(to: .reading)
        readingMissed.pickReading((readingMissed.reading.correctIndex + 1) % 4)
        result.append(("reading-missed", readingMissed))

        let claudePrompt = WritingPrompt(prompt: "Your essay is due Friday. Is it better to write a rough draft early or to plan everything first? Use a specific example.",
                                         keywords: ["draft", "plan", "outline", "revise", "essay"])
        let loading = make()
        loading.devJump(to: .writing)
        loading.devSet(writingPrompt: nil)
        result.append(("writing-loading", loading))
        let writing = make()
        writing.devJump(to: .writing)
        writing.devSet(writingPrompt: claudePrompt, fromClaude: true)
        writing.writingText = "I think writing a rough draft early works better for me. Last month I had a history essay and I started writing the night I got it."
        writing.submitWriting()
        result.append(("writing-retry", writing))
        let grading = make()
        grading.devJump(to: .writing)
        grading.devSet(writingPrompt: claudePrompt, fromClaude: true, grading: true)
        grading.writingText = Self.sampleEssay
        result.append(("writing-grading", grading))
        let passed = make()
        passed.devJump(to: .writing)
        passed.devSet(writingPrompt: claudePrompt, fromClaude: true,
                      grade: WritingGrade(pass: true, score: 8, feedback: "Clear position with a concrete example from your own week."))
        passed.writingText = Self.sampleEssay
        result.append(("writing-passed", passed))
        // Drawn as with Claude on and found ("Claude grades it."); nothing here ever runs it.
        for pose in [loading, writing, grading, passed] { pose.claudeEnvironment["SAIL_CLAUDE_PATH"] = "/usr/bin/false" }

        var rng = SeededGenerator(seed: 3)
        for chore in Chore.all(using: &rng) {
            let gauntlet = make()
            gauntlet.devJump(to: .chores, chores: [chore, Chore.make(.hold, using: &rng)])
            switch chore {
            case .dots: (0..<9).forEach { gauntlet.tapDot($0) }
            case .switches(let start, let target):
                for index in start.indices where start[index] != target[index] {
                    gauntlet.flipSwitch(index)
                    if gauntlet.switches.enumerated().filter({ $0.element != target[$0.offset] }).count <= 3 { break }
                }
            case .countLetter: gauntlet.countInput = "1"
            case .sortNumbers(let numbers): numbers.sorted().prefix(4).forEach { gauntlet.place($0) }
            case .hold: gauntlet.devSet(holdStart: now.addingTimeInterval(-12))
            case .typeCode(let code): gauntlet.setCode(String(code.prefix(9)) + "Q")
            case .maze(let maze):
                let path = maze.solution() ?? []
                let steps = zip(path, path.dropFirst()).prefix(14).compactMap { a, b in
                    Maze.Direction.allCases.first { maze.move(from: a, $0) == b }
                }
                gauntlet.devSet(maze: steps)
            case .stroop(let rounds):
                for round in rounds.prefix(3) { gauntlet.pickInk(round.ink) }
                gauntlet.pickInk(rounds[3].word)
            }
            result.append(("chore-\(chore.kind.rawValue)", gauntlet))
        }
        let done = make()
        done.devJump(to: .chores, chores: [.hold(seconds: 30), .hold(seconds: 30)])
        done.mouseIsDown = { true }
        done.holdBegan()
        done.clock = { now.addingTimeInterval(31) }
        done.holdTick()
        done.stop()
        result.append(("chore-done", done))

        let breathing = make()
        breathing.devJump(to: .cooldown)
        breathing.devSet(cooldownStart: now.addingTimeInterval(-21))
        result.append(("cooldown", breathing))
        let decide = make()
        decide.devJump(to: .cooldown)
        decide.devSet(cooldownStart: now.addingTimeInterval(-61))
        result.append(("cooldown-done", decide))
        let ending = make(.endEarly)
        ending.devJump(to: .cooldown)
        ending.devSet(cooldownStart: now.addingTimeInterval(-61))
        result.append(("cooldown-end", ending))
        return result
    }

    static let sampleEssay = """
        Writing a rough draft early usually works better than planning everything first. Last month I had a history \
        essay about the printing press, and I wrote a messy draft the first night instead of building a perfect outline. \
        The draft showed me which arguments were weak, so I spent the rest of the week revising the parts that mattered. \
        A friend who planned for days ran out of time and rushed her writing. A plan still helps, but a draft gives you \
        something real to fix.
        """

    // MARK: Self-test

    /// The challenge, run the way the UI runs it: every stage gated, misses add work, the written
    /// answer graded by a stub Claude (or offline), and only the end of the cooldown unlocks.
    func runChallengeSelfTest(_ check: (Bool, String) -> Void) async {
        let savedUseClaude = settings.focusUseClaude
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail-claude-stub-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A stand-in for the CLI: logs each prompt, answers a question request with a fixed question,
        // and a grading request with whatever grade.txt says (exit status from exit.txt).
        let stub = folder.appendingPathComponent("claude")
        let log = folder.appendingPathComponent("calls.log")
        let gradeFile = folder.appendingPathComponent("grade.txt")
        let exitFile = folder.appendingPathComponent("exit.txt")
        let script = """
            #!/bin/sh
            input=$(cat)
            dir="\(folder.path)"
            printf '%s\\n---\\n' "$input" >> "$dir/calls.log"
            case "$input" in
              *"STUDENT ANSWER"*) cat "$dir/grade.txt" ;;
              *) echo 'Sure!'; echo '{"prompt": "Is it better to write a rough draft early or to plan an essay first? Use a specific example.", "keywords": ["draft", "plan", "outline", "revise", "essay"]}' ;;
            esac
            exit $(cat "$dir/exit.txt")
            """
        try? script.write(to: stub, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        func setGrade(_ line: String, exit status: Int = 0) {
            try? line.write(to: gradeFile, atomically: true, encoding: .utf8)
            try? "\(status)".write(to: exitFile, atomically: true, encoding: .utf8)
        }
        func gradingCalls() -> Int {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").components(separatedBy: "STUDENT ANSWER").count - 1
        }
        setGrade(#"{"score": 9, "pass": true, "feedback": "Specific and on topic."}"#)
        var env = ProcessInfo.processInfo.environment
        env["SAIL_CLAUDE_PATH"] = stub.path
        ClaudeCLI.resetCache()

        var draft = defaultFocusDraft(task: "Gauntlet test", minutes: 60)
        draft.breakEvery = 0
        draft.blocklist = []
        startFocus(draft)
        let realNow = focusClock
        var shift: TimeInterval = 0
        func gauntlet(_ kind: FocusChallengeKind, seed: UInt64) -> FocusGauntlet {
            let g = FocusGauntlet(kind: kind, browser: self, seed: seed)
            g.claudeEnvironment = env
            g.clock = { realNow().addingTimeInterval(shift) }
            return g
        }

        // Opening the challenge starts a fresh run; switching to "end early" starts another.
        requestFocusBreak()
        let first = focusGauntlet
        check(first?.kind == .unplannedBreak && first?.stage == .intention && focusChallengeKeys != nil,
              "opening the challenge starts a run at the first stage, with its keys")
        requestEndFocus()
        check(focusGauntlet !== first && focusGauntlet?.kind == .endEarly, "switching to End Focus starts over")
        cancelFocusChallenge()
        check(focusGauntlet == nil && focusChallengeKeys == nil, "Never mind drops the run and its keys")
        check(FocusChallengeKeys.action(keyCode: 53, modifiers: [], gauntlet: nil) == .cancel
              && FocusChallengeKeys.action(keyCode: 53, modifiers: .command, gauntlet: nil) == .pass
              && FocusChallengeKeys.action(keyCode: 0, modifiers: [], gauntlet: nil) == .pass,
              "Esc means Never mind; other keys pass through")

        // A whole unplanned-break run, with Claude on (the stub).
        settings.focusUseClaude = true
        requestFocusBreak()
        let g = gauntlet(.unplannedBreak, seed: 99)
        g.start()
        for _ in 0..<100 where g.writingPrompt == nil { try? await Task.sleep(for: .milliseconds(100)) }
        check(g.writingFromClaude && g.writingPrompt?.keywords.contains("draft") == true,
              "Claude (a stub via SAIL_CLAUDE_PATH) writes the question (got \(g.writingPrompt?.prompt ?? "none"))")

        // Nothing later can be done first.
        g.submitMath()
        g.pickReading(0)
        g.submitWriting()
        g.tapDot(0)
        g.finish()
        check(g.stage == .intention && g.mathCorrect == 0 && g.readingPick == nil && g.grade == nil,
              "no stage can be done before its turn")
        g.intentionText = "I am choosing to stop"
        g.submitIntention()
        check(g.stage == .intention && g.mistakes == 1, "a half-typed intention doesn't count")
        check(g.sentence.contains("Gauntlet test") && g.sentence.hasSuffix("minutes left."), "the intention names the task and the time left (\(g.sentence))")
        check(FocusGauntlet.plain("Ch 3 — notes…") == FocusGauntlet.plain("Ch 3 -- notes...")
              && FocusGauntlet.plain("a – b") == FocusGauntlet.plain("a - b"),
              "smart dashes and ellipses in the task name can be typed plainly")
        g.intentionText = g.sentence.replacingOccurrences(of: "'", with: "’")
        g.submitIntention()
        check(g.stage == .math && g.mathRequired == 3, "typing the sentence exactly moves on to 3 math problems")

        // Math: two misses in a row add two problems and a 20 s lockout.
        func wrong(_ p: MathProblem) -> String { "\(Int(p.answer.value.rounded()) + 1000)" }
        g.mathInput = "abc"
        g.submitMath()
        check(g.mathMissed == nil && g.mistakes == 1, "an answer with no number in it isn't judged")
        g.mathInput = wrong(g.mathProblem)
        g.submitMath()
        check(g.mathMissed != nil && g.mathRequired == 4 && !g.mathLocked, "a wrong answer shows the explanation and adds one")
        g.mathInput = g.mathMissed!.answer.description
        g.submitMath()
        check(g.mathCorrect == 0, "the missed problem can't be answered again")
        g.nextMath()
        g.mathInput = wrong(g.mathProblem)
        g.submitMath()
        g.nextMath()
        check(g.mathLocked && g.mathRequired == 5 && g.mathMissed != nil, "two misses in a row: locked for 20 s")
        shift += 21
        g.nextMath()
        check(!g.mathLocked && g.mathMissed == nil, "…then the next problem")
        var topics: Set<String> = []
        for _ in 0..<5 where g.stage == .math {
            topics.insert(g.mathProblem.topic)
            g.mathInput = " \(g.mathProblem.answer.description) "
            g.submitMath()
        }
        check(g.stage == .reading && g.mathCorrect == 5 && topics.count == 5, "five right answers (different topics) finish math")

        // Reading: a miss adds a question.
        g.pickReading((g.reading.correctIndex + 1) % 4)
        g.pickReading(g.reading.correctIndex)
        check(g.readingRequired == 3 && g.readingCorrect == 0, "a wrong choice adds a question; a second pick is ignored")
        var passages: Set<String> = [g.reading.passage]
        g.nextReading()
        for _ in 0..<3 where g.stage == .reading {
            passages.insert(g.reading.passage)
            g.pickReading(g.reading.correctIndex)
            g.nextReading()
        }
        check(g.stage == .writing && passages.count == 4, "three right answers finish reading, no question twice")

        // Writing, graded offline first, then by Claude.
        g.writingText = "Drafts are good. I like to plan my essay."
        g.submitWriting()
        check(g.grade?.pass == false && gradingCalls() == 0, "a lazy answer fails offline and never reaches Claude")
        setGrade(#"{"score": 4, "pass": false, "feedback": "Needs a real example."}"#)
        g.writingText = Self.sampleEssay
        g.submitWriting()
        check(g.grading, "a real answer goes to Claude (Grading…)")
        for _ in 0..<100 where g.grading { try? await Task.sleep(for: .milliseconds(100)) }
        check(g.grade?.pass == false && g.gradedByClaude && gradingCalls() == 1 && g.stage == .writing,
              "Claude's fail stands, even when the offline grader would pass it")
        g.continueFromWriting()
        check(g.stage == .writing, "a failed answer can't continue")
        setGrade("I'd give it a {\"score\": 9, \"pass\": true, \"feedback\": \"Specific.\"}")
        g.submitWriting()
        for _ in 0..<100 where g.grading { try? await Task.sleep(for: .milliseconds(100)) }
        check(g.grade?.pass == true && g.gradedByClaude, "Claude's pass lets you continue")
        g.continueFromWriting()
        check(g.stage == .chores && g.chores.count == 2 && Set(g.chores.map(\.kind)).count == 2, "then 2 different chores")

        // Chores: every kind, solved the way the UI does it.
        var rng = SeededGenerator(seed: 5)
        g.devJump(to: .chores, chores: Chore.all(using: &rng))
        g.mouseIsDown = { true }
        var solved: [String] = []
        var heldBack = true
        for _ in 0..<8 {
            guard let chore = g.chore else { break }
            let index = g.choreIndex
            g.nextChore()
            heldBack = heldBack && g.choreIndex == index
            solve(chore, g, check: check, shift: { shift += $0 })
            if g.choreDone { solved.append(chore.kind.rawValue) }
            g.nextChore()
        }
        check(solved.count == 8 && heldBack && g.stage == .cooldown,
              "all 8 chores can be solved, and none skipped (got \(solved))")

        // Cooldown: a full minute, then the break.
        g.finish()
        check(focusPhase?.isFocus == true && focusChallenge == .unplannedBreak, "no break before the minute is up")
        shift += 61
        g.finish()
        check(focusPhase?.isBreak == true && focusChallenge == nil && focusGauntlet == nil,
              "after the minute, “Take my 5 minutes” starts the break")
        endBreakEarly()

        // Claude failing: the offline grade decides (never a free pass), and Claude isn't waited on again.
        setGrade("not json", exit: 3)
        let h = gauntlet(.unplannedBreak, seed: 5)
        h.devJump(to: .writing)
        h.devSet(writingPrompt: WritingPrompt(prompt: "Draft first, or plan first? Use an example.", keywords: ["draft", "plan", "essay"]))
        h.writingText = Self.sampleEssay
        let before = gradingCalls()
        h.submitWriting()
        for _ in 0..<100 where h.grading { try? await Task.sleep(for: .milliseconds(100)) }
        let offline = WritingPrompts.gradeOffline(Self.sampleEssay, for: h.writingPrompt!)
        check(gradingCalls() == before + 1 && h.grade == offline && !h.gradedByClaude,
              "when Claude fails, the offline grader decides")
        // Claude answered, but not in JSON (the answer can ask for that): asked once more, then no pass.
        setGrade("OK")
        let r = gauntlet(.unplannedBreak, seed: 7)
        r.devJump(to: .writing)
        r.devSet(writingPrompt: WritingPrompt(prompt: "Draft first, or plan first? Use an example.", keywords: ["draft", "plan", "essay"]))
        r.writingText = Self.sampleEssay
        let beforeUnreadable = gradingCalls()
        let mistakesBefore = r.mistakes
        r.submitWriting()
        for _ in 0..<100 where r.grading { try? await Task.sleep(for: .milliseconds(100)) }
        check(gradingCalls() == beforeUnreadable + 2 && r.grade?.pass == false && !r.claudeSkipped && r.mistakes == mistakesBefore,
              "an unreadable reply from Claude is asked again, then doesn't pass (no free offline pass, no miss)")
        setGrade("Sure, it passes!")
        let i = gauntlet(.unplannedBreak, seed: 6)
        i.devJump(to: .writing)
        i.writingText = "Plans are fine. Drafts are fine too. Essays need both."
        i.submitWriting()
        check(i.grade?.pass == false && !i.grading, "an answer the offline grader fails never reaches Claude")
        var missing = env
        missing["SAIL_CLAUDE_PATH"] = folder.appendingPathComponent("nope").path
        let j = gauntlet(.unplannedBreak, seed: 8)
        j.claudeEnvironment = missing
        j.start()
        for _ in 0..<50 where j.writingPrompt == nil { try? await Task.sleep(for: .milliseconds(100)) }
        check(j.writingPrompt != nil && !j.writingFromClaude && (j.claudeDown || Edition.isFriends), "no Claude: a question from the bank")

        // Claude off in Settings: the stub is never asked.
        settings.focusUseClaude = false
        let calls = (try? String(contentsOf: log, encoding: .utf8))?.count ?? 0
        let k = gauntlet(.endEarly, seed: 9)
        k.start()
        k.devJump(to: .writing)
        k.writingText = Self.sampleEssay
        k.submitWriting()
        try? await Task.sleep(for: .milliseconds(300))
        check(k.writingPrompt != nil && !k.writingFromClaude && k.grade != nil && !k.grading
              && ((try? String(contentsOf: log, encoding: .utf8))?.count ?? 0) == calls,
              "with Claude off, question and grade are offline (got \(k.grade?.feedback ?? "no grade"))")
        check(k.mathRequired == 5 && k.chores.count == 3, "ending early asks for 5 math answers and 3 chores")

        // Ending early, all the way through.
        requestEndFocus()
        k.devJump(to: .cooldown)
        shift += 61
        k.finish()
        check(focus == nil && focusSummary?.endedEarly == true && focusChallenge == nil, "passing the end-early challenge ends the focus")
        dismissFocusSummary()

        // No pasting into the answer boxes.
        do {
            let view = NoPasteTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            view.configureForTyping()
            view.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            view.insertText("hello world", replacementRange: NSRange(location: NSNotFound, length: 0))
            view.paste(nil)
            view.pasteAsPlainText(nil)
            check(view.string == "a" && view.acceptableDragTypes.isEmpty
                  && view.validRequestor(forSendType: nil, returnType: .string) == nil
                  && !view.shouldChangeText(in: NSRange(location: 1, length: 0), replacementString: "pasted text")
                  && view.shouldChangeText(in: NSRange(location: 0, length: 1), replacementString: "")
                  && !view.isAutomaticQuoteSubstitutionEnabled,
                  "answer boxes take typing, not pastes, drops, services or big inserts (got “\(view.string)”)")
            // An input method composes and commits a whole word at once (Pinyin: zhongwen → 中文).
            let none = NSRange(location: NSNotFound, length: 0)
            let ime = NoPasteTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            ime.configureForTyping()
            ime.setMarkedText("z", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
            ime.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: none)
            ime.setMarkedText("zhong wen", selectedRange: NSRange(location: 9, length: 0), replacementRange: none)
            let composed = ime.hasMarkedText() && ime.string == "zhong wen"
            ime.insertText("中文作业", replacementRange: none)
            ime.insertText("课本练习", replacementRange: none)
            check(composed && !ime.hasMarkedText() && ime.string == "中文作业",
                  "answer boxes take an input method's composed word, still not a big insert (got “\(ime.string)”)")
            // A Text Replacement offered as an input method's candidate: far longer than what was typed.
            let phrase = "I am choosing to stop focusing on my homework with "
            let swap = NoPasteTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            swap.configureForTyping()
            swap.setMarkedText("q", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
            swap.setMarkedText("qq", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            swap.setMarkedText(phrase, selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
            let keptMarked = swap.hasMarkedText() && swap.string == "qq"
            swap.insertText(phrase, replacementRange: none)
            let date = NoPasteTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
            date.configureForTyping()
            date.setMarkedText("きょう", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
            date.setMarkedText("2026年10月28日", selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
            date.insertText("2026年10月28日", replacementRange: none)
            check(keptMarked && !swap.hasMarkedText() && swap.string == "qq" && date.string == "2026年10月28日",
                  "an input method can't commit a phrase much longer than what was typed (got “\(swap.string)”, “\(date.string)”)")
        }

        settings.focusUseClaude = savedUseClaude
        ClaudeCLI.resetCache()
    }

    /// Solves one chore through the gauntlet's own actions, trying a wrong move first where there is one.
    private func solve(_ chore: Chore, _ g: FocusGauntlet, check: (Bool, String) -> Void, shift: (TimeInterval) -> Void) {
        switch chore {
        case .dots(let points):
            g.tapDot(1)
            check(g.dotsNext == 0 && !g.choreDone, "dots: clicking out of order does nothing")
            points.indices.forEach { g.tapDot($0) }
        case .switches(let start, let target):
            for index in start.indices where start[index] != target[index] { g.flipSwitch(index) }
        case .countLetter(_, _, let answer):
            g.countInput = "\(answer + 1)"
            g.submitCount()
            check(!g.choreDone && g.countMissed, "count: a wrong count brings a new paragraph")
            if case .countLetter(_, _, let fresh) = g.chore {
                g.countInput = " \(fresh) "
                g.submitCount()
            }
        case .sortNumbers(let numbers):
            numbers.sorted().reversed().forEach { g.place($0) }
            check(!g.choreDone && g.sortWrong, "sort: the wrong order isn't accepted")
            numbers.forEach { g.unplace($0) }
            numbers.sorted().forEach { g.place($0) }
        case .hold(let seconds):
            var down = true
            g.mouseIsDown = { down }
            g.holdBegan()
            shift(TimeInterval(seconds) / 2)
            down = false
            g.holdTick()
            check(g.holdStart == nil && !g.choreDone, "hold: letting go starts it over")
            down = true
            g.holdBegan()
            shift(TimeInterval(seconds) - 1)
            g.holdTick()
            check(!g.choreDone, "hold: not done before the full time")
            shift(1.5)
            g.holdTick()
        case .typeCode(let code):
            g.setCode(code.lowercased())
            check(!g.choreDone || code == code.lowercased(), "code: capitals count")
            g.setCode(code)
        case .maze(let maze):
            check(!g.moveMaze(.up), "maze: there's a wall above the start")
            let path = maze.solution() ?? []
            var keys = 0
            for (a, b) in zip(path, path.dropFirst()) {
                guard let direction = Maze.Direction.allCases.first(where: { maze.move(from: a, $0) == b }) else { break }
                let code: UInt16 = switch direction { case .left: 123; case .right: 124; case .down: 125; case .up: 126 }
                if FocusChallengeKeys.action(keyCode: code, modifiers: [], gauntlet: g) == .handled { keys += 1 }
            }
            check(g.choreDone && keys == path.count - 1, "maze: the arrow keys walk it to the end (\(keys) steps)")
        case .stroop(let rounds):
            g.pickInk(rounds[0].word)
            check(g.stroopRounds.count == rounds.count + 1 && g.stroopIndex == 0 && g.stroopAdded,
                  "stroop: picking the word adds a round and doesn't move on")
            for _ in 0..<40 {
                let round = g.stroopRounds[g.stroopIndex]
                if let wrong = round.options.first(where: { !round.isCorrect($0) }) { g.pickInk(wrong) }
            }
            check(!g.choreDone && g.stroopIndex == 0 && g.stroopRounds.count == FocusGauntlet.stroopCap && !g.stroopAdded,
                  "stroop: wrong picks never finish it, and stop adding rounds at \(FocusGauntlet.stroopCap)")
            while g.chore != nil, !g.choreDone, g.stroopRounds.indices.contains(g.stroopIndex) {
                g.pickInk(g.stroopRounds[g.stroopIndex].ink)
            }
        }
    }
}
