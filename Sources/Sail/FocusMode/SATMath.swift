import Foundation

/// SplitMix64: a tiny deterministic generator, so a seed replays exactly the same challenge
/// (the self-test relies on it). Not for anything security-related.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// An exact fraction, always stored reduced with a positive denominator. Math answers are kept
/// exact so "2/3", ".6666" and ".6667" can all be judged the way the SAT judges them.
struct Rational: Hashable, Comparable, CustomStringConvertible, ExpressibleByIntegerLiteral {
    let numerator: Int
    let denominator: Int

    init(_ numerator: Int, _ denominator: Int = 1) {
        precondition(denominator != 0, "Rational with a zero denominator")
        let g = Rational.gcd(numerator, denominator)
        let sign = denominator < 0 ? -1 : 1
        self.numerator = sign * numerator / g
        self.denominator = sign * denominator / g
    }

    init(integerLiteral value: Int) { self.init(value) }

    static func gcd(_ a: Int, _ b: Int) -> Int {
        var (a, b) = (abs(a), abs(b))
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }

    var value: Double { Double(numerator) / Double(denominator) }
    var isInteger: Bool { denominator == 1 }
    var isNegative: Bool { numerator < 0 }

    /// What a student would type: "3/4", "-3/4", "5" (ASCII minus, so it round-trips through `accepts`).
    var description: String { isInteger ? "\(numerator)" : "\(numerator)/\(denominator)" }

    /// For prompts and explanations: a real minus sign ("−3/4").
    var text: String { description.replacingOccurrences(of: "-", with: "−") }

    /// The exact decimal ("0.75", "-2.5", "12"), or nil when it never terminates (1/3).
    var exactDecimal: String? {
        var d = denominator
        while d % 2 == 0 { d /= 2 }
        while d % 5 == 0 { d /= 5 }
        guard d == 1 else { return nil }
        let whole = abs(numerator) / denominator
        var remainder = abs(numerator) % denominator
        var digits = ""
        while remainder != 0 {
            remainder *= 10
            digits.append(String(remainder / denominator))
            remainder %= denominator
        }
        return (isNegative ? "-" : "") + "\(whole)" + (digits.isEmpty ? "" : "." + digits)
    }

    /// The SAT answer sheet holds 5 characters (6 with a minus sign).
    var gridWidth: Int { isNegative ? 6 : 5 }

    /// Whether a student could enter this exactly: as a fraction, or as a terminating decimal
    /// (a leading "0" may be dropped). Generators only keep answers that pass this.
    var fitsGrid: Bool {
        if description.count <= gridWidth { return true }
        guard let decimal = exactDecimal else { return false }
        return Rational.droppingLeadingZero(decimal).count <= gridWidth
    }

    /// A decimal entry the SAT accepts: the exact decimal when it fits, otherwise the value rounded
    /// to fill the whole grid (2/3 → ".6667").
    var decimalEntry: String {
        if let decimal = exactDecimal {
            if decimal.count <= gridWidth { return decimal }
            let short = Rational.droppingLeadingZero(decimal)
            if short.count <= gridWidth { return short }
        }
        let whole = abs(numerator) / denominator
        let sign = isNegative ? 1 : 0
        let wholeDigits = whole == 0 ? 0 : String(whole).count
        let places = max(gridWidth - sign - wholeDigits - 1, 0)
        let rounded = String(format: "%.\(places)f", value)
        return Rational.droppingLeadingZero(rounded)
    }

    private static func droppingLeadingZero(_ s: String) -> String {
        if s.hasPrefix("0.") { return String(s.dropFirst()) }
        if s.hasPrefix("-0.") { return "-" + s.dropFirst(2) }
        return s
    }

    static func < (a: Rational, b: Rational) -> Bool { a.numerator * b.denominator < b.numerator * a.denominator }
    static func + (a: Rational, b: Rational) -> Rational {
        Rational(a.numerator * b.denominator + b.numerator * a.denominator, a.denominator * b.denominator)
    }
    static func - (a: Rational, b: Rational) -> Rational { a + (-b) }
    static func * (a: Rational, b: Rational) -> Rational {
        Rational(a.numerator * b.numerator, a.denominator * b.denominator)
    }
    static func / (a: Rational, b: Rational) -> Rational {
        Rational(a.numerator * b.denominator, a.denominator * b.numerator)
    }
    static prefix func - (a: Rational) -> Rational { Rational(-a.numerator, a.denominator) }
}

/// One SAT "student-produced response" question: the student types a number, no choices.
struct MathProblem: Hashable {
    let topic: String
    let prompt: String
    let answer: Rational
    let explanation: String

    /// SAT grid rules: an integer, a decimal (".75" or "0.75") or a fraction ("3/4", "-3/4", unreduced
    /// is fine); spaces are ignored. A decimal that fills the whole grid may be the answer truncated
    /// or rounded (2/3 → ".666", ".6667", "0.667"); a shorter one must be within 0.0001.
    func accepts(_ input: String) -> Bool {
        guard let entry = SATMath.Entry(input) else { return false }
        let target = answer.value
        if abs(entry.value - target) <= 1e-4 { return true }
        guard entry.isDecimal, entry.length >= answer.gridWidth else { return false }
        let scale = pow(10, Double(entry.places))
        let truncated = (target * scale).rounded(.towardZero) / scale
        let rounded = (target * scale).rounded() / scale
        return abs(entry.value - truncated) < 1e-9 || abs(entry.value - rounded) < 1e-9
    }
}

/// Fresh SAT-style math, generated from templates so the same question never has to repeat.
/// Every template builds its numbers backwards from a clean answer, and throws away any draw whose
/// answer wouldn't fit the SAT answer grid.
enum SATMath {
    enum Topic: String, CaseIterable {
        case linearEquations = "Linear equations"
        case systems = "Systems of equations"
        case linearFunctions = "Linear functions"
        case quadratics = "Quadratics"
        case exponents = "Exponents and radicals"
        case percents = "Percentages"
        case rates = "Ratios, rates, and units"
        case composition = "Function composition"
        case statistics = "Mean and median"
        case rightTriangles = "Right triangles"
        case circles = "Circles"
        case similarTriangles = "Similar triangles"
        case probability = "Probability"
    }

    static func problem(using rng: inout some RandomNumberGenerator) -> MathProblem {
        problem(topic: Topic.allCases.randomElement(using: &rng)!, using: &rng)
    }

    static func problem(topic: Topic, using rng: inout some RandomNumberGenerator) -> MathProblem {
        // A template returns nil when a draw gives an ugly answer; redraw until one is clean.
        for _ in 0..<500 {
            if let problem = attempt(topic, &rng), problem.answer.fitsGrid { return problem }
        }
        return MathProblem(topic: topic.rawValue, prompt: "If 3x + 5 = 26, what is the value of x?",
                           answer: 7, explanation: "Subtract 5 from both sides to get 3x = 21, so x = 7.")
    }

    private static func attempt<R: RandomNumberGenerator>(_ topic: Topic, _ g: inout R) -> MathProblem? {
        switch topic {
        case .linearEquations: linearEquation(&g)
        case .systems: system(&g)
        case .linearFunctions: linearFunction(&g)
        case .quadratics: quadratic(&g)
        case .exponents: exponent(&g)
        case .percents: percent(&g)
        case .rates: rate(&g)
        case .composition: composition(&g)
        case .statistics: statistics(&g)
        case .rightTriangles: rightTriangle(&g)
        case .circles: circle(&g)
        case .similarTriangles: similarTriangle(&g)
        case .probability: probability(&g)
        }
    }

    // MARK: Parsing what the student typed

    struct Entry {
        let value: Double
        let isDecimal: Bool
        /// Characters used on the grid (sign and point included).
        let length: Int
        /// Digits after the decimal point.
        let places: Int

        init?(_ raw: String) {
            var s = raw
            for dash in ["−", "–", "—", "﹣", "－"] { s = s.replacingOccurrences(of: dash, with: "-") }
            s = s.filter { !$0.isWhitespace }
            func digits(_ part: Substring) -> Bool { !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } }
            // "$300" and "4,104" (prompts write numbers that way): the dollar sign and thousands
            // commas go; a comma anywhere else ("4,10") still makes it not a number.
            if s.hasPrefix("$") { s.removeFirst() } else if s.hasPrefix("-$") { s.remove(at: s.index(after: s.startIndex)) }
            if s.contains(",") {
                let unsigned = s.hasPrefix("-") ? s.dropFirst() : Substring(s)
                let whole = unsigned.prefix { $0 != "." }
                let groups = whole.split(separator: ",", omittingEmptySubsequences: false)
                guard !unsigned[whole.endIndex...].contains(","), groups.count > 1, (1...3).contains(groups[0].count),
                      groups.allSatisfy(digits), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
                s.removeAll { $0 == "," }
            }
            guard !s.isEmpty, s.count <= 16 else { return nil }

            let halves = s.split(separator: "/", omittingEmptySubsequences: false)
            if halves.count == 2 {
                var top = halves[0]
                let negative = top.first == "-"
                if negative { top = top.dropFirst() }
                guard digits(top), digits(halves[1]), let n = Double(top), let d = Double(halves[1]), d != 0 else { return nil }
                value = (negative ? -n : n) / d
                isDecimal = false
                length = s.count
                places = 0
                return
            }
            guard halves.count == 1 else { return nil }
            var body = Substring(s)
            let negative = body.first == "-"
            if negative { body = body.dropFirst() }
            let pieces = body.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else { return nil }
            let whole = pieces[0], fraction = pieces.count == 2 ? pieces[1] : ""
            guard whole.isEmpty || digits(whole), fraction.isEmpty || digits(fraction),
                  !(whole.isEmpty && fraction.isEmpty),
                  let magnitude = Double((whole.isEmpty ? "0" : String(whole)) + "." + (fraction.isEmpty ? "0" : String(fraction)))
            else { return nil }
            value = negative ? -magnitude : magnitude
            isDecimal = pieces.count == 2
            length = s.count
            places = fraction.count
        }
    }

    // MARK: Formatting helpers (prompts use a real minus sign)

    /// "−5", "12"
    private static func n(_ v: Int) -> String { v < 0 ? "−\(-v)" : "\(v)" }
    /// A number being subtracted or multiplied: "(−5)", "12".
    private static func paren(_ v: Int) -> String { v < 0 ? "(\(n(v)))" : n(v) }
    /// "3x", "(5/2)x"
    private static func times(_ r: Rational, _ v: String = "x") -> String { r.isInteger ? lead(r.numerator, v) : "(\(r.text))\(v)" }
    /// "34/106 = 17/53", or just "9/19" when it's already reduced.
    private static func ratio(_ top: Int, _ bottom: Int) -> String {
        let r = Rational(top, bottom)
        return r.numerator == top && r.denominator == bottom ? r.text : "\(n(top))/\(bottom) = \(r.text)"
    }
    /// A leading term: "3x", "−x", "x²"; a constant when `v` is empty.
    private static func lead(_ a: Int, _ v: String = "x") -> String {
        if v.isEmpty || abs(a) != 1 { return n(a) + v }
        return (a < 0 ? "−" : "") + v
    }
    /// A following term: " + 3x", " − y", " − 5"; nothing for 0.
    private static func then(_ a: Int, _ v: String = "") -> String {
        guard a != 0 else { return "" }
        let size = abs(a) == 1 && !v.isEmpty ? v : "\(abs(a))\(v)"
        return (a < 0 ? " − " : " + ") + size
    }
    /// "2,400"
    private static func grouped(_ v: Int) -> String {
        let digits = String(abs(v))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return (v < 0 ? "−" : "") + out
    }
    /// A Rational as a decimal for explanations ("1.2"), falling back to the fraction.
    private static func dec(_ r: Rational) -> String {
        (r.exactDecimal ?? r.description).replacingOccurrences(of: "-", with: "−")
    }
    private static func nonzero<R: RandomNumberGenerator>(_ range: ClosedRange<Int>, _ g: inout R) -> Int {
        while true { let v = Int.random(in: range, using: &g); if v != 0 { return v } }
    }
    private static func pick<T, R: RandomNumberGenerator>(_ items: [T], _ g: inout R) -> T {
        items.randomElement(using: &g)!
    }

    private static func make(_ topic: Topic, _ prompt: String, _ answer: Rational, _ explanation: String) -> MathProblem {
        MathProblem(topic: topic.rawValue, prompt: prompt, answer: answer, explanation: explanation)
    }

    // MARK: Templates

    private static func linearEquation<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        switch Int.random(in: 0...2, using: &g) {
        case 0:
            // a(x + b) + c = dx + e, solution chosen first (possibly a fraction).
            let diff = pick([2, 3, 4, 5, 6, -2, -3, -4], &g)
            let d = nonzero(-5...6, &g)
            let a = d + diff
            guard abs(a) >= 2 else { return nil }
            let b = nonzero(-7...7, &g), c = Int.random(in: -9...9, using: &g)
            let k = pick((1...abs(diff)).filter { abs(diff) % $0 == 0 }, &g)
            let top = nonzero(-12...12, &g)
            guard Rational.gcd(top, k) == 1 else { return nil }
            let x = Rational(top, k)
            let e = diff * top / k + a * b + c
            let left = "\(n(a))(x\(then(b)))\(then(c))"
            let right = "\(lead(d))\(then(e))"
            return make(.linearEquations, "\(left) = \(right)\nWhat is the solution to the given equation?", x,
                        "Distributing gives \(lead(a))\(then(a * b + c)) = \(right), so \(lead(diff)) = \(n(e - a * b - c)) and x = \(x.text).")
        case 1:
            // (x + p)/q = (x − r)/s
            let q = Int.random(in: 2...7, using: &g), s = Int.random(in: 2...7, using: &g)
            guard q != s else { return nil }
            let p = Int.random(in: 1...9, using: &g), r = Int.random(in: 1...9, using: &g)
            let x = Rational(-q * r - s * p, s - q)
            return make(.linearEquations, "(x + \(p))/\(q) = (x − \(r))/\(s)\nWhat value of x satisfies the equation above?", x,
                        "Cross-multiplying gives \(s)(x + \(p)) = \(q)(x − \(r)), so \(s)x + \(s * p) = \(q)x − \(q * r). Then \(lead(s - q)) = \(n(-q * r - s * p)), so x = \(x.text).")
        default:
            // Spot the multiple: solving for x first is the slow way.
            let a = Int.random(in: 2...9, using: &g), b = nonzero(-12...12, &g)
            let c = Int.random(in: -20...30, using: &g), k = Int.random(in: 2...5, using: &g)
            guard Rational(c - b, a).isInteger == false else { return nil }
            let answer = Rational(k * c)
            return make(.linearEquations, "If \(a)x\(then(b)) = \(n(c)), what is the value of \(k * a)x\(then(k * b))?", answer,
                        "\(k * a)x\(then(k * b)) = \(k)(\(a)x\(then(b))) = \(k) × \(paren(c)) = \(answer.text). There's no need to find x.")
        }
    }

    private static func system<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        let a1 = nonzero(-7...7, &g), b1 = nonzero(-7...7, &g), a2 = nonzero(-7...7, &g), b2 = nonzero(-7...7, &g)
        switch Int.random(in: 0...2, using: &g) {
        case 0:
            guard a1 * b2 - a2 * b1 != 0, [a1, b1, a2, b2].filter({ abs($0) == 1 }).count <= 1 else { return nil }
            let x = Int.random(in: -8...9, using: &g), y = Int.random(in: -8...9, using: &g)
            let c1 = a1 * x + b1 * y, c2 = a2 * x + b2 * y
            let (label, value): (String, Int) = pick([("x + y", x + y), ("x − y", x - y), ("xy", x * y), ("y − x", y - x)], &g)
            let lines = "\(lead(a1))\(then(b1, "y")) = \(n(c1))\n\(lead(a2))\(then(b2, "y")) = \(n(c2))"
            return make(.systems, "\(lines)\nThe solution to the system of equations above is (x, y). What is the value of \(label)?",
                        Rational(value), "Solving by elimination gives x = \(n(x)) and y = \(n(y)), so \(label) = \(n(value)).")
        case 1:
            // Adding (or subtracting) the equations gives the asked expression directly.
            guard a1 * b2 - a2 * b1 != 0 else { return nil }
            let c1 = Int.random(in: -20...30, using: &g), c2 = Int.random(in: -20...30, using: &g)
            let add = Bool.random(using: &g)
            let (ca, cb, cc) = add ? (a1 + a2, b1 + b2, c1 + c2) : (a1 - a2, b1 - b2, c1 - c2)
            guard ca != 0, cb != 0, (ca, cb) != (a1, b1), (ca, cb) != (a2, b2) else { return nil }
            let lines = "\(lead(a1))\(then(b1, "y")) = \(n(c1))\n\(lead(a2))\(then(b2, "y")) = \(n(c2))"
            return make(.systems, "\(lines)\nIf (x, y) satisfies the system of equations above, what is the value of \(lead(ca))\(then(cb, "y"))?",
                        Rational(cc), "\(add ? "Adding" : "Subtracting the second equation from the first") gives \(lead(ca))\(then(cb, "y")) = \(n(cc)) directly.")
        default:
            // No solution (parallel lines) or infinitely many (the same line).
            let a = nonzero(-6...6, &g), b = nonzero(-6...6, &g), c = nonzero(-12...12, &g)
            let m = Int.random(in: 2...5, using: &g)
            if Bool.random(using: &g) {
                var c1 = Int.random(in: -30...30, using: &g)
                if c1 == m * c { c1 += 1 }
                return make(.systems, "kx\(then(m * b, "y")) = \(n(c1))\n\(lead(a))\(then(b, "y")) = \(n(c))\nIn the system of equations above, k is a constant. If the system has no solution, what is the value of k?",
                            Rational(m * a), "No solution means the lines are parallel: the x- and y-coefficients must be in the same ratio (\(n(m * b)) = \(m) × \(paren(b))) while the constants are not. So k = \(m) × \(paren(a)) = \(n(m * a)).")
            }
            return make(.systems, "\(lead(m * a))\(then(m * b, "y")) = k\n\(lead(a))\(then(b, "y")) = \(n(c))\nIn the system of equations above, k is a constant. If the system has infinitely many solutions, what is the value of k?",
                        Rational(m * c), "Infinitely many solutions means the first equation is \(m) times the second, so k = \(m) × \(paren(c)) = \(n(m * c)).")
        }
    }

    private static func linearFunction<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        let q = pick([1, 1, 2, 3, 4], &g), p = nonzero(-6...6, &g)
        guard Rational.gcd(p, q) == 1 else { return nil }
        let m = Rational(p, q), b = Int.random(in: -10...10, using: &g)
        let x1 = q * Int.random(in: -4...4, using: &g), x2 = x1 + q * Int.random(in: 1...4, using: &g)
        let y1 = (m * Rational(x1)).numerator + b, y2 = (m * Rational(x2)).numerator + b
        guard x1 != 0, x2 != 0 else { return nil }
        let slope = "The slope is (\(n(y2)) − \(paren(y1)))/(\(n(x2)) − \(paren(x1))) = \(m.text)"
        let points = "A line in the xy-plane passes through the points (\(n(x1)), \(n(y1))) and (\(n(x2)), \(n(y2)))."
        switch Int.random(in: 0...3, using: &g) {
        case 0:
            return make(.linearFunctions, "\(points) What is the slope of the line?", m, "\(slope).")
        case 1:
            return make(.linearFunctions, "\(points) What is the y-coordinate of the line's y-intercept?", Rational(b),
                        "\(slope). Then b = \(n(y1)) − (\(m.text))(\(n(x1))) = \(n(b)).")
        case 2:
            guard b != 0, y1 != 0, y2 != 0 else { return nil }
            let root = Rational(-b) / m
            return make(.linearFunctions, "\(points) What is the x-coordinate of the line's x-intercept?", root,
                        "\(slope), and the y-intercept is \(n(b)). Setting \(times(m))\(then(b)) = 0 gives x = \(root.text).")
        default:
            let x3 = Int.random(in: -10...12, using: &g)
            guard x3 != x1, x3 != x2 else { return nil }
            let value = m * Rational(x3) + Rational(b)
            return make(.linearFunctions, "For the linear function f, f(\(n(x1))) = \(n(y1)) and f(\(n(x2))) = \(n(y2)). What is the value of f(\(n(x3)))?", value,
                        "\(slope), and f(0) = \(n(b)), so f(x) = \(times(m))\(then(b)) and f(\(n(x3))) = \(value.text).")
        }
    }

    private static func quadratic<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        switch Int.random(in: 0...5, using: &g) {
        case 0...3:
            // (ux − r)(vx − s) = 0, roots r/u and s/v.
            let u = pick([1, 1, 2, 3], &g), v = pick([1, 2, 3], &g)
            let r = nonzero(-9...9, &g), s = nonzero(-9...9, &g)
            // Primitive factors multiply to a primitive polynomial, so the equation needs no reducing.
            guard Rational.gcd(u, r) == 1, Rational.gcd(v, s) == 1 else { return nil }
            let root1 = Rational(r, u), root2 = Rational(s, v)
            guard root1 != root2 else { return nil }
            let (A, B, C) = (u * v, -(u * s + v * r), r * s)
            guard B != 0 else { return nil }
            let equation = "\(lead(A, "x²"))\(then(B, "x"))\(then(C)) = 0"
            let factored = "(\(lead(u))\(then(-r)))(\(lead(v))\(then(-s))) = 0"
            let sum = Rational(-B, A), product = Rational(C, A)
            switch Int.random(in: 0...3, using: &g) {
            case 0:
                return make(.quadratics, "What is the sum of the solutions to \(equation)?", sum,
                            "For ax² + bx + c = 0 the solutions add up to −b/a = \(sum.text). (It factors as \(factored).)")
            case 1:
                return make(.quadratics, "What is the product of the solutions to \(equation)?", product,
                            "For ax² + bx + c = 0 the solutions multiply to c/a = \(product.text). (It factors as \(factored).)")
            case 2:
                let gap = root1 > root2 ? root1 - root2 : root2 - root1
                return make(.quadratics, "What is the positive difference between the two solutions to \(equation)?", gap,
                            "It factors as \(factored), so the solutions are \(root1.text) and \(root2.text), which differ by \(gap.text).")
            default:
                let squares = sum * sum - Rational(2) * product
                return make(.quadratics, "The equation \(equation) has solutions a and b. What is the value of a² + b²?", squares,
                            "a + b = \(sum.text) and ab = \(product.text), so a² + b² = (a + b)² − 2ab = \(squares.text).")
            }
        case 4:
            let a = pick([1, 2, 3, -1, -2], &g), h = nonzero(-6...6, &g), k = Int.random(in: -15...15, using: &g)
            let function = "\(lead(a, "x²"))\(then(-2 * a * h, "x"))\(then(a * h * h + k))"
            let word = a > 0 ? "minimum" : "maximum"
            if Bool.random(using: &g) {
                return make(.quadratics, "What is the \(word) value of the function f(x) = \(function)?", Rational(k),
                            "The vertex is at x = −b/(2a) = \(n(h)), and f(\(n(h))) = \(n(k)). Since a is \(a > 0 ? "positive" : "negative"), that is the \(word).")
            }
            return make(.quadratics, "The graph of y = \(function) in the xy-plane has its vertex at (h, k). What is the value of h + k?", Rational(h + k),
                        "The vertex is at x = −b/(2a) = \(n(h)), and y there is \(n(k)), so h + k = \(n(h + k)).")
        default:
            let m = Int.random(in: 1...4, using: &g), c = Int.random(in: 1...9, using: &g)
            guard m != c else { return nil }
            let k = 2 * m * c
            return make(.quadratics, "In the equation \(lead(m * m, "x²")) − kx + \(c * c) = 0, k is a positive constant. If the equation has exactly one real solution, what is the value of k?",
                        Rational(k), "Exactly one solution means the discriminant is zero: k² − 4(\(m * m))(\(c * c)) = 0, so k² = \(k * k) and k = \(k).")
        }
    }

    private static func exponent<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        switch Int.random(in: 0...3, using: &g) {
        case 0:
            // (g^m)^(x + q) = (g^n)^(x + s)
            let (base, top) = pick([(2, 5), (3, 4), (5, 3)], &g)
            let m = Int.random(in: 1...top, using: &g), p = Int.random(in: 1...top, using: &g)
            guard m != p else { return nil }
            let q = nonzero(-6...6, &g), s = nonzero(-6...6, &g)
            let x = Rational(p * s - m * q, m - p)
            guard x.isInteger, x.numerator != 0 else { return nil }
            func power(_ e: Int) -> Int { Int(pow(Double(base), Double(e))) }
            func scaled(_ k: Int, _ c: Int) -> String { k == 1 ? "x\(then(c))" : "\(k)(x\(then(c)))" }
            return make(.exponents, "If \(power(m))^(x\(then(q))) = \(power(p))^(x\(then(s))), what is the value of x?", x,
                        "Write both sides as powers of \(base): \(base)^(\(scaled(m, q))) = \(base)^(\(scaled(p, s))). So \(scaled(m, q)) = \(scaled(p, s)), which gives x = \(x.text).")
        case 1:
            let k = pick([2, 3, 5, 6, 7], &g), a = Int.random(in: 2...7, using: &g), b = Int.random(in: 2...7, using: &g)
            guard a != b else { return nil }
            let minus = Bool.random(using: &g)
            let c = minus ? a - b : a + b
            return make(.exponents, "If √\(a * a * k) \(minus ? "−" : "+") √\(b * b * k) = c√\(k), where c is a constant, what is the value of c?", Rational(c),
                        "√\(a * a * k) = \(a)√\(k) and √\(b * b * k) = \(b)√\(k), so c = \(a) \(minus ? "−" : "+") \(b) = \(n(c)).")
        case 2:
            // Rational exponents of perfect powers: base = root^q, base^(p/q) = root^p.
            let table: [(base: Int, p: Int, q: Int, root: Int)] = [
                (8, 2, 3, 2), (27, 2, 3, 3), (16, 3, 4, 2), (32, 3, 5, 2), (25, 3, 2, 5), (9, 3, 2, 3),
                (64, 5, 6, 2), (81, 3, 4, 3), (4, 5, 2, 2), (125, 2, 3, 5), (36, 3, 2, 6), (16, 5, 4, 2),
            ]
            let first = pick(table, &g), second = pick(table, &g)
            guard first.base != second.base else { return nil }
            func value(_ t: (base: Int, p: Int, q: Int, root: Int)) -> Int { Int(pow(Double(t.root), Double(t.p))) }
            func step(_ t: (base: Int, p: Int, q: Int, root: Int)) -> String {
                "\(t.base)^(1/\(t.q)) = \(t.root), so \(t.base)^(\(t.p)/\(t.q)) = \(t.root)^\(t.p) = \(value(t))"
            }
            let divide = Bool.random(using: &g)
            let answer = divide ? Rational(value(first), value(second)) : Rational(value(first) * value(second))
            return make(.exponents, "What is the value of \(first.base)^(\(first.p)/\(first.q)) \(divide ? "÷" : "×") \(second.base)^(\(second.p)/\(second.q))?", answer,
                        "\(step(first)); \(step(second)). The result is \(answer.text).")
        default:
            let base = pick([2, 3, 5], &g), v = Int.random(in: 3...12, using: &g)
            guard v != base, v != base * base else { return nil }
            let opening = "If \(base)^a = \(v), what is the value of"
            switch Int.random(in: 0...3, using: &g) {
            case 0:
                let t = Int.random(in: 1...3, using: &g), factor = Int(pow(Double(base), Double(t)))
                return make(.exponents, "\(opening) \(base)^(a + \(t))?", Rational(v * factor),
                            "\(base)^(a + \(t)) = \(base)^a × \(t == 1 ? "\(base)" : "\(base)^\(t)") = \(v) × \(factor) = \(v * factor).")
            case 1:
                return make(.exponents, "\(opening) \(base * base)^a?", Rational(v * v),
                            "\(base * base)^a = (\(base)²)^a = (\(base)^a)² = \(v)² = \(v * v).")
            case 2:
                return make(.exponents, "\(opening) \(base)^(2a + 1)?", Rational(v * v * base),
                            "\(base)^(2a + 1) = (\(base)^a)² × \(base) = \(v * v) × \(base) = \(v * v * base).")
            default:
                let answer = Rational(v, base)
                return make(.exponents, "\(opening) \(base)^(a − 1)?", answer,
                            "\(base)^(a − 1) = \(base)^a ÷ \(base) = \(ratio(v, base)).")
            }
        }
    }

    private static func percent<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        let up = 5 * Int.random(in: 1...12, using: &g), down = 5 * Int.random(in: 1...10, using: &g)
        let rise = Rational(100 + up, 100), fall = Rational(100 - down, 100)
        let chain = rise * fall * Rational(100)
        switch Int.random(in: 0...3, using: &g) {
        case 0:
            let item = pick(["jacket", "concert ticket", "used car", "laptop", "pair of headphones"], &g)
            return make(.percents, "The price of a \(item) was increased by \(up)%. Later, the new price was decreased by \(down)%. The final price is p% of the original price. What is the value of p?", chain,
                        "Multiply the changes: \(dec(rise)) × \(dec(fall)) = \(dec(rise * fall)), so the final price is \(chain.text)% of the original.")
        case 1:
            let (a, b, c) = pick([("a", "b", "c"), ("p", "q", "r"), ("x", "y", "z")], &g)
            return make(.percents, "The positive number \(a) is \(up)% greater than \(b), and \(b) is \(down)% less than \(c). If \(a) is k% of \(c), what is the value of k?", chain,
                        "\(a) = \(dec(rise))\(b) and \(b) = \(dec(fall))\(c), so \(a) = \(dec(rise)) × \(dec(fall))\(c) = \(dec(rise * fall))\(c). That is \(chain.text)% of \(c).")
        case 2:
            let off = pick([10, 15, 20, 25, 30, 35, 40], &g), original = 20 * Int.random(in: 2...20, using: &g)
            guard original * (100 - off) % 100 == 0 else { return nil }
            let sale = original * (100 - off) / 100
            let item = pick(["bicycle", "tent", "keyboard", "pair of boots", "desk lamp"], &g)
            return make(.percents, "After a \(off)% discount, a \(item) sells for $\(grouped(sale)). What was the price of the \(item), in dollars, before the discount?", Rational(original),
                        "The sale price is \(100 - off)% of the original: \(dec(Rational(100 - off, 100)))p = \(sale), so p = \(sale) ÷ \(dec(Rational(100 - off, 100))) = \(original).")
        default:
            // A multiple of 100 times a whole percent, so the first year's total is a whole number too.
            let start = 100 * Int.random(in: 10...90, using: &g)
            let end = Rational(start) * rise * fall
            guard end.isInteger else { return nil }
            return make(.percents, "A town's population was \(grouped(start)) at the start of a two-year period. During the first year it increased by \(up)%, and during the second year it decreased by \(down)%. What was the population at the end of the two years?", end,
                        "\(grouped(start)) × \(dec(rise)) = \(grouped((Rational(start) * rise).numerator)), and then × \(dec(fall)) = \(grouped(end.numerator)).")
        }
    }

    private static func rate<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        switch Int.random(in: 0...4, using: &g) {
        case 0:
            let perMinute = pick([4, 5, 6, 8, 10, 12, 15, 20, 24, 25, 30], &g), hours = Rational(Int.random(in: 2...12, using: &g), 2)
            let gallons = (Rational(60 * perMinute) * hours).numerator
            return make(.rates, "A pump moves water into a tank at a constant rate of \(perMinute) gallons per minute. At this rate, how many hours will it take the pump to move \(grouped(gallons)) gallons?", hours,
                        "In one hour the pump moves \(perMinute) × 60 = \(grouped(60 * perMinute)) gallons, so it takes \(grouped(gallons)) ÷ \(grouped(60 * perMinute)) = \(dec(hours)) hours.")
        case 1:
            if Bool.random(using: &g) {
                let kmh = 18 * Int.random(in: 1...8, using: &g)
                return make(.rates, "A train travels at a constant speed of \(kmh) kilometers per hour. What is the train's speed in meters per second? (1 kilometer = 1,000 meters)", Rational(kmh * 5, 18),
                            "\(kmh) km/h = \(grouped(kmh * 1000)) meters per 3,600 seconds = \(kmh * 5 / 18) meters per second.")
            }
            let ms = Int.random(in: 4...40, using: &g), answer = Rational(ms * 18, 5)
            return make(.rates, "A drone flies at a constant speed of \(ms) meters per second. What is its speed in kilometers per hour? (1 kilometer = 1,000 meters)", answer,
                        "In an hour it flies \(ms) × 3,600 = \(grouped(ms * 3600)) meters, which is \(dec(answer)) kilometers.")
        case 2:
            let a = Int.random(in: 2...9, using: &g), b = Int.random(in: 2...9, using: &g)
            guard a != b, Rational.gcd(a, b) == 1 else { return nil }
            let t = Int.random(in: 2...9, using: &g)
            if Bool.random(using: &g) {
                return make(.rates, "A punch recipe uses juice and sparkling water in a ratio of \(a) to \(b) by volume. How many cups of juice are in \(t * (a + b)) cups of the punch?", Rational(a * t),
                            "Each batch of \(a + b) cups has \(a) cups of juice; \(t * (a + b)) cups is \(t) batches, so \(a) × \(t) = \(a * t) cups.")
            }
            let (small, big) = (min(a, b), max(a, b))
            return make(.rates, "A bag contains only red and blue marbles in a ratio of \(small) to \(big). There are \((big - small) * t) more blue marbles than red marbles. How many marbles are in the bag?", Rational((a + b) * t),
                        "The difference is \(big - small) parts, so one part is \((big - small) * t) ÷ \(big - small) = \(t). The bag holds \(a + b) parts, or \((a + b) * t) marbles.")
        case 3:
            let yards = Rational(Int.random(in: 3...20, using: &g), 2), piece = pick([3, 4, 6, 9, 12, 18], &g)
            let pieces = Rational(36) * yards / Rational(piece)
            guard pieces.isInteger else { return nil }
            return make(.rates, "A ribbon is \(dec(yards)) yards long. How many pieces, each \(piece) inches long, can be cut from the ribbon? (1 yard = 3 feet and 1 foot = 12 inches)", pieces,
                        "\(dec(yards)) yards = \(dec(yards * Rational(36))) inches, and \(dec(yards * Rational(36))) ÷ \(piece) = \(pieces.text).")
        default:
            let a = Int.random(in: 2...12, using: &g), b = Int.random(in: 3...20, using: &g)
            guard a < b else { return nil }
            let (one, two) = pick([("Ana", "Ben"), ("Priya", "Marcus"), ("Lena", "Omar"), ("Jae", "Sofia")], &g)
            let together = Rational(a * b, a + b)
            return make(.rates, "Working alone, \(one) can paint a fence in \(a) hours, and \(two) can paint the same fence in \(b) hours. Working together at these rates, how many hours will it take them to paint the fence?", together,
                        "Together they paint 1/\(a) + 1/\(b) = \(Rational(a + b, a * b).text) of the fence per hour, so the job takes \(together.text) hours.")
        }
    }

    private static func composition<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        let a = pick([-4, -3, -2, 2, 3, 4, 5], &g), b = nonzero(-9...9, &g)
        let f = "f(x) = \(lead(a))\(then(b))"
        switch Int.random(in: 0...2, using: &g) {
        case 0:
            let c = pick([1, 2, 3, -1], &g), d = nonzero(-9...9, &g), t = nonzero(-4...4, &g)
            let gText = "g(x) = \(lead(c, "x²"))\(then(d))"
            if Bool.random(using: &g) {
                let inner = c * t * t + d, value = a * inner + b
                return make(.composition, "The functions f and g are defined by \(f) and \(gText). What is the value of f(g(\(n(t))))?", Rational(value),
                            "g(\(n(t))) = \(n(inner)), so f(g(\(n(t)))) = f(\(n(inner))) = \(n(value)).")
            }
            let inner = a * t + b, value = c * inner * inner + d
            return make(.composition, "The functions f and g are defined by \(f) and \(gText). What is the value of g(f(\(n(t))))?", Rational(value),
                        "f(\(n(t))) = \(n(inner)), so g(f(\(n(t)))) = g(\(n(inner))) = \(n(value)).")
        case 1:
            let k = Rational(nonzero(-9...9, &g), pick([1, 2, 3, 4], &g)), e = nonzero(-6...6, &g), t = nonzero(-5...5, &g)
            let total = Rational(a) * (k * Rational(t) + Rational(e)) + Rational(b)
            guard total.isInteger else { return nil }
            let v = total.numerator
            return make(.composition, "The functions f and g are defined by \(f) and g(x) = kx\(then(e)), where k is a constant. If f(g(\(n(t)))) = \(n(v)), what is the value of k?", k,
                        "g(\(n(t))) = \(lead(t, "k"))\(then(e)), so f(g(\(n(t)))) = \(n(a))(\(lead(t, "k"))\(then(e)))\(then(b)) = \(lead(a * t, "k"))\(then(a * e + b)). Setting that equal to \(n(v)) gives k = \(k.text).")
        default:
            let t = nonzero(-6...6, &g), inner = a * t + b, value = a * inner + b
            return make(.composition, "The function f is defined by \(f). What is the value of f(f(\(n(t))))?", Rational(value),
                        "f(\(n(t))) = \(n(inner)), and f(\(n(inner))) = \(n(value)).")
        }
    }

    private static func statistics<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        func list(_ values: [String]) -> String { values.dropLast().joined(separator: ", ") + ", and " + values.last! }
        switch Int.random(in: 0...3, using: &g) {
        case 0:
            let count = Int.random(in: 5...8, using: &g), mean = Int.random(in: 15...35, using: &g)
            let known = (1..<count).map { _ in Int.random(in: 8...45, using: &g) }
            let x = count * mean - known.reduce(0, +)
            guard (1...99).contains(x) else { return nil }
            var shown = known.map(String.init)
            shown.insert("x", at: Int.random(in: 0...shown.count, using: &g))
            return make(.statistics, "The mean of the \(count) numbers \(list(shown)) is \(mean). What is the value of x?", Rational(x),
                        "The numbers add up to \(count) × \(mean) = \(count * mean). The known ones add up to \(known.reduce(0, +)), so x = \(x).")
        case 1:
            let count = Int.random(in: 4...12, using: &g), before = Int.random(in: 60...88, using: &g)
            let after = before + nonzero(-4...4, &g), score = (count + 1) * after - count * before
            guard (0...100).contains(score) else { return nil }
            return make(.statistics, "The mean score of \(count) students on a quiz was \(before) points. After one more student took the quiz, the mean score of all \(count + 1) students was \(after) points. What was the last student's score, in points?", Rational(score),
                        "The total went from \(count) × \(before) = \(count * before) to \(count + 1) × \(after) = \((count + 1) * after), so the new score is \(score).")
        case 2:
            let count = Int.random(in: 6...12, using: &g), before = Int.random(in: 15...40, using: &g)
            let after = before + nonzero(-4...4, &g), removed = count * before - (count - 1) * after
            guard (1...99).contains(removed) else { return nil }
            return make(.statistics, "The mean of a list of \(count) numbers is \(before). When one number is removed from the list, the mean of the remaining \(count - 1) numbers is \(after). What number was removed?", Rational(removed),
                        "The total drops from \(count) × \(before) = \(count * before) to \(count - 1) × \(after) = \((count - 1) * after), so the removed number is \(removed).")
        default:
            // Six values; x sits strictly between the 2nd and 4th of the others, so the median
            // (x + third)/2 pins x down uniquely.
            var others = Set<Int>()
            while others.count < 5 { others.insert(Int.random(in: 5...60, using: &g)) }
            let sorted = others.sorted()
            guard sorted[3] - sorted[1] >= 3 else { return nil }
            let x = Int.random(in: (sorted[1] + 1)...(sorted[3] - 1), using: &g)
            guard x != sorted[2] else { return nil }
            let median = Rational(sorted[2] + x, 2)
            var shown = Array(others).shuffled(using: &g).map(String.init)
            shown.insert("x", at: Int.random(in: 0...shown.count, using: &g))
            return make(.statistics, "A data set consists of the 6 values \(list(shown)). The median of the data set is \(dec(median)). What is the value of x?", Rational(x),
                        "In order, the other values are \(sorted.map(String.init).joined(separator: ", ")). The median of six values is the mean of the 3rd and 4th; here those are \(sorted[2]) and x, so (\(sorted[2]) + x)/2 = \(dec(median)) and x = \(x).")
        }
    }

    private static func rightTriangle<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        let triples = [(3, 4, 5), (5, 12, 13), (8, 15, 17), (7, 24, 25), (20, 21, 29), (9, 40, 41)]
        var (a, b, c) = pick(triples, &g)
        if Bool.random(using: &g) { swap(&a, &b) }
        let k = Int.random(in: 1...4, using: &g)
        switch Int.random(in: 0...4, using: &g) {
        case 0:
            // sin A = a/c, cos A = b/c, tan A = a/b (a opposite A); and sin B = cos A, cos B = sin A.
            let ratios = [("sin A", Rational(a, c)), ("cos A", Rational(b, c)), ("tan A", Rational(a, b)),
                          ("sin B", Rational(b, c)), ("cos B", Rational(a, c))]
            let given = Int.random(in: 0...2, using: &g)
            let asked = Int.random(in: 0...4, using: &g)
            guard asked != given else { return nil }
            return make(.rightTriangles, "In right triangle ABC, angle C is a right angle and \(ratios[given].0) = \(ratios[given].1.text). What is the value of \(ratios[asked].0)?", ratios[asked].1,
                        "Use sides \(a) (opposite A), \(b) (opposite B) and hypotenuse \(c), since \(a)² + \(b)² = \(c)². Then \(ratios[asked].0) = \(ratios[asked].1.text).")
        case 1:
            return make(.rightTriangles, "In right triangle PQR, angle R is a right angle, PQ = \(k * c), and cos P = \(Rational(b, c).text). What is the length of QR?", Rational(k * a),
                        "cos P = PR/PQ, so PR = \(k * c) × \(b)/\(c) = \(k * b). Then QR = √(\(k * c)² − \(k * b)²) = \(k * a).")
        case 2:
            return make(.rightTriangles, "A rectangle has a diagonal of length \(k * c) and one side of length \(k * a). What is the area of the rectangle?", Rational(k * k * a * b),
                        "The other side is √(\(k * c)² − \(k * a)²) = \(k * b), so the area is \(k * a) × \(k * b) = \(k * k * a * b).")
        case 3:
            return make(.rightTriangles, "An isosceles triangle has two sides of length \(k * c) and a base of length \(2 * k * a). What is the area of the triangle?", Rational(k * k * a * b),
                        "The height splits the base in half: √(\(k * c)² − \(k * a)²) = \(k * b). The area is ½ × \(2 * k * a) × \(k * b) = \(k * k * a * b).")
        default:
            // A ladder sliding down a wall: two legs with the same hypotenuse.
            let families: [(Int, [(Int, Int)])] = [
                (25, [(7, 24), (15, 20)]), (50, [(14, 48), (30, 40)]), (65, [(16, 63), (25, 60), (33, 56), (39, 52)]),
                (85, [(13, 84), (36, 77), (40, 75), (51, 68)]),
            ]
            let (length, legs) = pick(families, &g)
            let first = Int.random(in: 0..<legs.count - 1, using: &g)
            let second = Int.random(in: (first + 1)..<legs.count, using: &g)
            let (out1, up1) = legs[first], (out2, up2) = legs[second]
            return make(.rightTriangles, "A \(length)-foot ladder leans against a vertical wall with its base \(out1) feet from the wall. The top of the ladder then slides \(up1 - up2) feet down the wall. How many feet farther from the wall is the base of the ladder now?", Rational(out2 - out1),
                        "At first the top is √(\(length)² − \(out1)²) = \(up1) feet up. After sliding it is \(up2) feet up, so the base is √(\(length)² − \(up2)²) = \(out2) feet out, \(out2 - out1) feet farther.")
        }
    }

    private static func circle<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        switch Int.random(in: 0...4, using: &g) {
        case 0:
            let r = Rational(Int.random(in: 3...30, using: &g), 2)
            return make(.circles, "A circle has a circumference of \(dec(r * Rational(2)))π centimeters. The area of the circle is kπ square centimeters. What is the value of k?", r * r,
                        "2πr = \(dec(r * Rational(2)))π, so r = \(dec(r)) and the area is πr² = \(dec(r * r))π.")
        case 1:
            let r = Int.random(in: 2...15, using: &g)
            return make(.circles, "A circle has an area of \(r * r)π square inches. The circumference of the circle is kπ inches. What is the value of k?", Rational(2 * r),
                        "πr² = \(r * r)π, so r = \(r) and the circumference is 2πr = \(2 * r)π.")
        case 2:
            let h = nonzero(-7...7, &g), j = nonzero(-7...7, &g), r = Int.random(in: 2...10, using: &g)
            let k = r * r - h * h - j * j
            guard k != 0 else { return nil }
            let equation = "x² + y²\(then(-2 * h, "x"))\(then(-2 * j, "y")) = "
            let completed = "(x\(then(-h)))² + (y\(then(-j)))² = k + \(h * h + j * j)"
            if Bool.random(using: &g) {
                return make(.circles, "In the xy-plane, the graph of \(equation)k is a circle with radius \(r). What is the value of k?", Rational(k),
                            "Completing the square: \(completed). The right side is r² = \(r * r), so k = \(n(k)).")
            }
            return make(.circles, "In the xy-plane, the graph of \(equation)\(n(k)) is a circle. What is the radius of the circle?", Rational(r),
                        "Completing the square: (x\(then(-h)))² + (y\(then(-j)))² = \(n(k)) + \(h * h + j * j) = \(r * r), so the radius is \(r).")
        case 3:
            let angle = pick([20, 30, 36, 40, 45, 60, 72, 80, 90, 120, 135, 144, 150, 160, 240, 270, 300], &g)
            let r = Int.random(in: 2...18, using: &g), arc = Rational(r * angle, 180)
            return make(.circles, "In a circle with radius \(r), a central angle measures \(angle)°. The length of the arc intercepted by the angle is kπ. What is the value of k?", arc,
                        "The arc is \(angle)/360 of the circumference 2π(\(r)) = \(2 * r)π, so k = \(2 * r) × \(angle)/360 = \(arc.text).")
        default:
            let angle = pick([20, 30, 40, 45, 60, 72, 80, 90, 120, 135, 150, 240, 270], &g)
            let r = Int.random(in: 2...12, using: &g), area = Rational(r * r * angle, 360)
            return make(.circles, "A sector of a circle with radius \(r) has a central angle of \(angle)°. The area of the sector is kπ. What is the value of k?", area,
                        "The sector is \(angle)/360 of the circle's area \(r * r)π, so k = \(r * r) × \(angle)/360 = \(area.text).")
        }
    }

    private static func similarTriangle<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        switch Int.random(in: 0...3, using: &g) {
        case 0:
            let p = Int.random(in: 1...5, using: &g), q = Int.random(in: 1...5, using: &g)
            guard p != q, Rational.gcd(p, q) == 1 else { return nil }
            let u = Int.random(in: 2...6, using: &g), w = Int.random(in: 2...9, using: &g)
            guard u != w else { return nil }
            let ab = q * u, de = p * u, bc = q * w, ef = Rational(p * w)
            return make(.similarTriangles, "Triangle ABC is similar to triangle DEF, where A, B, and C correspond to D, E, and F, respectively. If AB = \(ab), BC = \(bc), and DE = \(de), what is the length of EF?", ef,
                        "Corresponding sides are proportional: EF/BC = DE/AB = \(de)/\(ab), so EF = \(bc) × \(de)/\(ab) = \(ef.text).")
        case 1:
            let ad = Int.random(in: 2...9, using: &g), db = Int.random(in: 2...12, using: &g), de = Int.random(in: 3...15, using: &g)
            let bc = Rational(de * (ad + db), ad)
            guard bc.denominator <= 4 else { return nil }
            return make(.similarTriangles, "In triangle ABC, point D lies on side AB and point E lies on side AC so that DE is parallel to BC. If AD = \(ad), DB = \(db), and DE = \(de), what is the length of BC?", bc,
                        "Triangle ADE is similar to triangle ABC, so BC/DE = AB/AD = \(ad + db)/\(ad). BC = \(de) × \(ad + db)/\(ad) = \(bc.text).")
        case 2:
            let p = Int.random(in: 2...5, using: &g), q = Int.random(in: 3...7, using: &g)
            guard p < q, Rational.gcd(p, q) == 1 else { return nil }
            let scale = Int.random(in: 2...6, using: &g), t = Int.random(in: 1...4, using: &g)
            let smallArea = p * p * t, bigArea = q * q * t
            return make(.similarTriangles, "Two similar triangles have perimeters of \(p * scale) and \(q * scale). The area of the smaller triangle is \(smallArea) square units. What is the area of the larger triangle, in square units?", Rational(bigArea),
                        "The scale factor is \(q * scale)/\(p * scale) = \(Rational(q, p).text), and areas scale by its square, \(Rational(q * q, p * p).text). So the area is \(smallArea) × \(Rational(q * q, p * p).text) = \(bigArea).")
        default:
            let height = pick([5, 6], &g), shadow = Int.random(in: 2...9, using: &g), tree = Int.random(in: 10...40, using: &g)
            let answer = Rational(height * tree, shadow)
            // Trees get whole- or half-foot heights.
            guard shadow != height, answer.denominator <= 2 else { return nil }
            return make(.similarTriangles, "At the same time of day, a \(height)-foot-tall person casts a shadow \(shadow) feet long, and a nearby tree casts a shadow \(tree) feet long. How tall, in feet, is the tree?", answer,
                        "The sun makes similar triangles, so height/shadow is the same: \(height)/\(shadow) = h/\(tree), and h = \(answer.text).")
        }
    }

    private struct Survey {
        let intro: String            // "%d" is the total
        let rows: [String]           // table labels
        let columns: [String]
        let rowIs: [String]          // "is in grade 9"
        let rowAre: [String]         // "are in grade 9"
        let rowGroup: [String]       // "the grade 9 students"
        let columnDoes: [String]     // "takes the bus"
        let columnGroup: [String]    // "the students who take the bus"
        let noun: String
        let plural: String
    }

    private static let surveys = [
        Survey(intro: "A survey asked %d students how they usually get to school. The results are shown below.",
               rows: ["Grade 9", "Grade 10"], columns: ["walk", "bus", "car"],
               rowIs: ["is in grade 9", "is in grade 10"], rowAre: ["are in grade 9", "are in grade 10"], rowGroup: ["the grade 9 students", "the grade 10 students"],
               columnDoes: ["walks", "takes the bus", "rides in a car"],
               columnGroup: ["the students who walk", "the students who take the bus", "the students who ride in a car"],
               noun: "student", plural: "students"),
        Survey(intro: "A museum asked %d visitors which of three exhibits they liked best. The results are shown below.",
               rows: ["Adults", "Children"], columns: ["Dinosaurs", "Space", "Oceans"],
               rowIs: ["is an adult", "is a child"], rowAre: ["are adults", "are children"], rowGroup: ["the adults", "the children"],
               columnDoes: ["chose Dinosaurs", "chose Space", "chose Oceans"],
               columnGroup: ["the visitors who chose Dinosaurs", "the visitors who chose Space", "the visitors who chose Oceans"],
               noun: "visitor", plural: "visitors"),
        Survey(intro: "A biology class planted %d seeds, some coated with a fertilizer and some uncoated, and recorded whether each seed sprouted. The results are shown below.",
               rows: ["Coated", "Uncoated"], columns: ["sprouted", "did not sprout"],
               rowIs: ["was coated", "was uncoated"], rowAre: ["were coated", "were uncoated"], rowGroup: ["the coated seeds", "the uncoated seeds"],
               columnDoes: ["sprouted", "did not sprout"],
               columnGroup: ["the seeds that sprouted", "the seeds that did not sprout"],
               noun: "seed", plural: "seeds"),
    ]

    private static func probability<R: RandomNumberGenerator>(_ g: inout R) -> MathProblem? {
        let survey = pick(surveys, &g)
        let counts = survey.rows.map { _ in survey.columns.map { _ in Int.random(in: 6...45, using: &g) } }
        let rowTotals = counts.map { $0.reduce(0, +) }
        let columnTotals = survey.columns.indices.map { c in counts.map { $0[c] }.reduce(0, +) }
        let total = rowTotals.reduce(0, +)
        let table = survey.rows.indices.map { r in
            survey.rows[r] + " — " + survey.columns.indices.map { "\(survey.columns[$0]): \(counts[r][$0])" }.joined(separator: ", ")
        }.joined(separator: "\n")
        let r = Int.random(in: 0..<survey.rows.count, using: &g), c = Int.random(in: 0..<survey.columns.count, using: &g)
        let head = survey.intro.replacingOccurrences(of: "%d", with: String(total)) + "\n" + table + "\n"
        let answer: Rational, question: String, why: String
        switch Int.random(in: 0...3, using: &g) {
        case 0:
            answer = Rational(counts[r][c], columnTotals[c])
            question = "If one of \(survey.columnGroup[c]) is selected at random, what is the probability that the \(survey.noun) \(survey.rowIs[r])?"
            why = "There are \(columnTotals[c]) in that group and \(counts[r][c]) of them \(survey.rowAre[r]), so the probability is \(ratio(counts[r][c], columnTotals[c]))."
        case 1:
            answer = Rational(counts[r][c], rowTotals[r])
            question = "If one of \(survey.rowGroup[r]) is selected at random, what is the probability that the \(survey.noun) \(survey.columnDoes[c])?"
            why = "There are \(rowTotals[r]) in that group and \(counts[r][c]) of them match, so the probability is \(ratio(counts[r][c], rowTotals[r]))."
        case 2:
            answer = Rational(counts[r][c], total)
            question = "If one of the \(total) \(survey.plural) is selected at random, what is the probability that the \(survey.noun) \(survey.rowIs[r]) and \(survey.columnDoes[c])?"
            why = "\(counts[r][c]) of the \(total) \(survey.plural) fit both conditions, so the probability is \(ratio(counts[r][c], total))."
        default:
            let either = rowTotals[r] + columnTotals[c] - counts[r][c]
            answer = Rational(either, total)
            question = "If one of the \(total) \(survey.plural) is selected at random, what is the probability that the \(survey.noun) \(survey.rowIs[r]) or \(survey.columnDoes[c])?"
            why = "\(rowTotals[r]) + \(columnTotals[c]) − \(counts[r][c]) (counted twice) = \(either) fit at least one condition, so the probability is \(ratio(either, total))."
        }
        guard answer.denominator > 1 else { return nil }
        return make(.probability, head + question, answer, why)
    }
}
