import Foundation

/// A point in the unit square (0…1 on both axes), for laying out the dots chore.
struct ChorePoint: Hashable {
    var x: Double
    var y: Double

    func distance(to other: ChorePoint) -> Double { hypot(x - other.x, y - other.y) }
}

/// A perfect maze (exactly one path between any two cells), walked from the top-left cell to the
/// bottom-right one. Each cell is one byte of open sides, so the whole maze is `width × height` bytes.
struct Maze: Hashable {
    struct Cell: Hashable {
        var x: Int
        var y: Int
    }

    enum Direction: CaseIterable {
        case up, right, down, left

        var bit: UInt8 {
            switch self {
            case .up: 1
            case .right: 2
            case .down: 4
            case .left: 8
            }
        }

        var opposite: Direction {
            switch self {
            case .up: .down
            case .right: .left
            case .down: .up
            case .left: .right
            }
        }

        var offset: (dx: Int, dy: Int) {
            switch self {
            case .up: (0, -1)
            case .right: (1, 0)
            case .down: (0, 1)
            case .left: (-1, 0)
            }
        }
    }

    let width: Int
    let height: Int
    /// Row-major; each byte has a `Direction.bit` set for every side without a wall.
    let openings: [UInt8]

    var start: Cell { Cell(x: 0, y: 0) }
    var goal: Cell { Cell(x: width - 1, y: height - 1) }

    func isOpen(_ cell: Cell, _ direction: Direction) -> Bool {
        contains(cell) && openings[cell.y * width + cell.x] & direction.bit != 0
    }

    /// Where an arrow key leads, or nil when a wall is in the way.
    func move(from cell: Cell, _ direction: Direction) -> Cell? {
        guard isOpen(cell, direction) else { return nil }
        return Cell(x: cell.x + direction.offset.dx, y: cell.y + direction.offset.dy)
    }

    func isSolved(at cell: Cell) -> Bool { cell == goal }

    func contains(_ cell: Cell) -> Bool { (0..<width).contains(cell.x) && (0..<height).contains(cell.y) }

    /// The path from start to goal (breadth-first), or nil if there is none.
    func solution() -> [Cell]? {
        var previous: [Cell: Cell] = [start: start]
        var queue = [start], head = 0
        while head < queue.count {
            let cell = queue[head]
            head += 1
            if cell == goal {
                var path = [goal]
                while path.last != start { path.append(previous[path.last!]!) }
                return path.reversed()
            }
            for direction in Direction.allCases {
                if let next = move(from: cell, direction), previous[next] == nil {
                    previous[next] = cell
                    queue.append(next)
                }
            }
        }
        return nil
    }

    /// Recursive backtracker (done with an explicit stack): long winding corridors, no loops.
    static func generate(width: Int, height: Int, using rng: inout some RandomNumberGenerator) -> Maze {
        var openings = [UInt8](repeating: 0, count: width * height)
        var visited = [Bool](repeating: false, count: width * height)
        var stack = [Cell(x: 0, y: 0)]
        visited[0] = true
        while let cell = stack.last {
            let choices = Direction.allCases.filter { direction in
                let next = Cell(x: cell.x + direction.offset.dx, y: cell.y + direction.offset.dy)
                return (0..<width).contains(next.x) && (0..<height).contains(next.y) && !visited[next.y * width + next.x]
            }
            guard let direction = choices.randomElement(using: &rng) else {
                stack.removeLast()
                continue
            }
            let next = Cell(x: cell.x + direction.offset.dx, y: cell.y + direction.offset.dy)
            openings[cell.y * width + cell.x] |= direction.bit
            openings[next.y * width + next.x] |= direction.opposite.bit
            visited[next.y * width + next.x] = true
            stack.append(next)
        }
        return Maze(width: width, height: height, openings: openings)
    }
}

enum StroopColor: String, CaseIterable, Hashable {
    case red, blue, green, yellow, purple, orange

    var name: String { rawValue.capitalized }
}

/// The word names one colour and is printed in another; the right pick is the ink.
struct StroopRound: Hashable {
    let word: StroopColor
    let ink: StroopColor
    /// Four buttons, always including both the ink and the (tempting) word.
    let options: [StroopColor]

    func isCorrect(_ pick: StroopColor) -> Bool { pick == ink }
}

/// Deliberately tedious little tasks that stand between a student and an unplanned break. The model
/// and checkers live here; the UI draws them.
enum Chore: Hashable {
    /// Click 24 numbered dots in order, 1 to 24.
    case dots([ChorePoint])
    /// A 4×4 grid (row-major); flip switches until `start` matches `target`.
    case switches(start: [Bool], target: [Bool])
    /// Count one letter (either case) in a paragraph.
    case countLetter(paragraph: String, letter: Character, answer: Int)
    /// Ten distinct three-digit numbers to place smallest to largest.
    case sortNumbers([Int])
    /// Hold a button down; letting go starts over.
    case hold(seconds: Int)
    /// Retype a code like "k7Qm-2xRt-9pLw-4nHz-8bVs" exactly (24 characters, no pasting).
    case typeCode(String)
    /// Walk from the top-left to the bottom-right with the arrow keys.
    case maze(Maze)
    /// Pick the ink colour, not the word, for each round.
    case stroop([StroopRound])

    enum Kind: String, CaseIterable {
        case dots, switches, countLetter, sortNumbers, hold, typeCode, maze, stroop
    }

    var kind: Kind {
        switch self {
        case .dots: .dots
        case .switches: .switches
        case .countLetter: .countLetter
        case .sortNumbers: .sortNumbers
        case .hold: .hold
        case .typeCode: .typeCode
        case .maze: .maze
        case .stroop: .stroop
        }
    }

    var title: String {
        switch self {
        case .dots: "Connect the Dots"
        case .switches: "Match the Switches"
        case .countLetter: "Count the Letters"
        case .sortNumbers: "Sort the Numbers"
        case .hold: "Hold the Button"
        case .typeCode: "Retype the Code"
        case .maze: "Walk the Maze"
        case .stroop: "Name the Ink"
        }
    }

    var instructions: String {
        switch self {
        case .dots(let points): "Click the dots in order, from 1 to \(points.count)."
        case .switches: "Flip the switches until your grid matches the pattern."
        case .countLetter(_, let letter, _): "Count every “\(letter.uppercased())” in the paragraph, capital or lowercase."
        case .sortNumbers(let numbers): "Place the \(numbers.count) numbers in order, from smallest to largest."
        case .hold(let seconds): "Press and hold the button for \(seconds) seconds. Letting go starts it over."
        case .typeCode: "Type the code exactly as shown, dashes and capitals included."
        case .maze: "Use the arrow keys to walk from the top-left corner to the bottom-right."
        case .stroop(let rounds): "For each of the \(rounds.count) words, pick the colour of the ink, not the colour the word names."
        }
    }

    static func random(using rng: inout some RandomNumberGenerator) -> Chore {
        make(Kind.allCases.randomElement(using: &rng)!, using: &rng)
    }

    /// `count` chores of different kinds, in random order.
    static func distinct(_ count: Int, using rng: inout some RandomNumberGenerator) -> [Chore] {
        Kind.allCases.shuffled(using: &rng).prefix(count).map { make($0, using: &rng) }
    }

    /// One of every kind, in `Kind` order (for previews and tests).
    static func all(using rng: inout some RandomNumberGenerator) -> [Chore] {
        Kind.allCases.map { make($0, using: &rng) }
    }

    static func make(_ kind: Kind, using rng: inout some RandomNumberGenerator) -> Chore {
        switch kind {
        case .dots: .dots(dotPositions(count: 24, using: &rng))
        case .switches: switchPattern(using: &rng)
        case .countLetter: letterCount(using: &rng)
        case .sortNumbers: .sortNumbers(threeDigitNumbers(using: &rng))
        case .hold: .hold(seconds: 30)
        case .typeCode: .typeCode(code(using: &rng))
        case .maze: .maze(Maze.generate(width: 9, height: 9, using: &rng))
        case .stroop: .stroop(stroopRounds(12, using: &rng))
        }
    }

    // MARK: Checkers

    static func switchesSolved(_ current: [Bool], target: [Bool]) -> Bool { current == target }

    static func sortSolved(_ placed: [Int], numbers: [Int]) -> Bool { placed == numbers.sorted() }

    /// Accepts the count typed with surrounding spaces; anything else is wrong.
    static func countSolved(_ input: String, answer: Int) -> Bool {
        Int(input.trimmingCharacters(in: .whitespacesAndNewlines)) == answer
    }

    static func codeSolved(_ typed: String, code: String) -> Bool { typed == code }

    /// Case-insensitive count of a letter.
    static func count(_ letter: Character, in text: String) -> Int {
        let target = letter.lowercased()
        return text.filter { $0.lowercased() == target }.count
    }

    // MARK: Generators

    /// Dots spread out so none overlap (at least 0.13 apart, 0.05 from the edges).
    static let minDotSpacing = 0.13

    private static func dotPositions(count: Int, using rng: inout some RandomNumberGenerator) -> [ChorePoint] {
        for _ in 0..<50 {
            var points: [ChorePoint] = []
            var tries = 0
            while points.count < count, tries < 4000 {
                tries += 1
                let p = ChorePoint(x: Double.random(in: 0.05...0.95, using: &rng), y: Double.random(in: 0.05...0.95, using: &rng))
                if points.allSatisfy({ $0.distance(to: p) >= minDotSpacing }) { points.append(p) }
            }
            if points.count == count { return points }
        }
        // Practically unreachable; a shuffled grid always fits (5 × 5 cells are 0.18 apart).
        let side = Int(Double(count).squareRoot().rounded(.up))
        let cell = 0.9 / Double(side)
        return (0..<(side * side)).shuffled(using: &rng).prefix(count).map { i in
            ChorePoint(x: 0.05 + cell * (Double(i % side) + 0.5), y: 0.05 + cell * (Double(i / side) + 0.5))
        }
    }

    private static func switchPattern(using rng: inout some RandomNumberGenerator) -> Chore {
        let target = (0..<16).map { _ in Bool.random(using: &rng) }
        let flips = Int.random(in: 6...10, using: &rng)
        var start = target
        for i in Array(0..<16).shuffled(using: &rng).prefix(flips) { start[i].toggle() }
        return .switches(start: start, target: target)
    }

    private static func letterCount(using rng: inout some RandomNumberGenerator) -> Chore {
        let paragraph = paragraphs.randomElement(using: &rng)!
        // A letter common enough to be tedious, rare enough to count by hand.
        let letters = "abcdefghiklmnoprstuwy".filter { (6...25).contains(count($0, in: paragraph)) }
        let letter = letters.randomElement(using: &rng) ?? "e"
        return .countLetter(paragraph: paragraph, letter: letter, answer: count(letter, in: paragraph))
    }

    private static func threeDigitNumbers(using rng: inout some RandomNumberGenerator) -> [Int] {
        // Half share a hundreds digit so the order takes a second look.
        let shared = Int.random(in: 1...9, using: &rng) * 100
        var numbers = Set<Int>()
        while numbers.count < 5 { numbers.insert(shared + Int.random(in: 0...99, using: &rng)) }
        while numbers.count < 10 { numbers.insert(Int.random(in: 100...999, using: &rng)) }
        return Array(numbers).shuffled(using: &rng)
    }

    /// No 0/O, 1/l/I: every character is unambiguous to read.
    private static let codeAlphabet = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    private static func code(using rng: inout some RandomNumberGenerator) -> String {
        (0..<5).map { _ in String((0..<4).map { _ in codeAlphabet.randomElement(using: &rng)! }) }.joined(separator: "-")
    }

    private static func stroopRounds(_ count: Int, using rng: inout some RandomNumberGenerator) -> [StroopRound] {
        (0..<count).map { _ in
            let word = StroopColor.allCases.randomElement(using: &rng)!
            let ink = StroopColor.allCases.filter { $0 != word }.randomElement(using: &rng)!
            let others = StroopColor.allCases.filter { $0 != word && $0 != ink }.shuffled(using: &rng).prefix(2)
            return StroopRound(word: word, ink: ink, options: ([word, ink] + others).shuffled(using: &rng))
        }
    }

    /// Original paragraphs of about 60 words.
    static let paragraphs = [
        "On the first warm morning of spring, the old ferry captain opened every window in his tiny house by the river. He swept the porch, fed the three noisy geese that lived beneath it, and carried a chair down to the water. There he sat for hours, watching the ice drift past in slow gray rafts.",
        "Maya had never baked bread before, so she followed the recipe exactly, measuring the flour twice and checking the clock every few minutes. The dough rose far more than she expected, spilling over the edge of the bowl like a slow, pale wave. The loaf came out lopsided and enormous, but her whole family agreed it was delicious.",
        "The museum guard knew every painting in the east wing by heart. He knew which floorboards creaked, which visitors would lean too close, and which child would try to touch the bronze horse by the stairs. After twenty years, he said, the paintings no longer felt like art to him. They felt like old neighbors.",
        "Every autumn, millions of monarch butterflies travel thousands of kilometers to spend the winter in the same mountain forests. No single butterfly makes the whole round trip, yet each new generation somehow finds its way. Scientists believe the insects use the position of the sun, along with an internal clock, to keep themselves pointed in the right direction.",
        "Our neighborhood library is small, but it is never quiet. On Tuesdays a knitting club fills the back room with gossip, on Thursdays a chess group argues over openings, and on Saturday mornings a librarian reads picture books aloud to a crowd of toddlers who almost never sit still. Somehow, everyone still manages to find a good book.",
        "The trail climbed steeply through a forest of twisted pines before opening onto a ridge of bare granite. From the top, we could see three lakes, a fire tower, and a line of storm clouds moving in from the west. We ate our sandwiches quickly, took one photograph, and hurried back down before the first drops of rain.",
        "My grandmother keeps a drawer full of keys that no longer open anything. There is a brass key from her first apartment, a tiny key from a diary she lost decades ago, and a heavy iron key that nobody can explain. She refuses to throw any of them away, because each one, she says, still unlocks a memory.",
        "When the power went out during the storm, the whole street seemed to change. Neighbors who usually hurried past one another stood on their porches with flashlights, trading candles and batteries. Someone set up a grill and cooked everything in a freezer before it could spoil. By midnight, half the block was eating hot dogs together in the dark.",
    ]
}
