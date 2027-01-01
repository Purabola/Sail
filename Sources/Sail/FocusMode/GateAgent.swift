import Foundation
import Security

/// The small agent you justify yourself to when the bank is empty (PLAN.md section 70, step 2).
/// OpenAI's gpt-6-luna through Chat Completions with a strict JSON schema. One request per press
/// of Ask, nothing in the background. Any failure is a no (the gate offers the appeal), never a yes.
struct GateVerdict: Equatable {
    var allow: Bool
    var minutes: Int
    var reason: String
}

enum GateAgentError: LocalizedError, Equatable {
    case noKey
    case timedOut
    case http(Int)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: "No OpenAI key is set."
        case .timedOut: "The agent took too long to answer."
        case .http(401), .http(403): "OpenAI didn't accept the key."
        case .http(429): "OpenAI is rate-limiting or out of credit."
        case .http(let code): "OpenAI answered \(code)."
        case .unreadable: "The agent's answer couldn't be read."
        }
    }
}

/// What the agent is told for one ask.
struct GateAsk: Equatable {
    var app: String
    var group: AppGroup
    var reason: String
    var task: String
    var minutesLeft: Int
    var ceiling: Int
    var earlier: [(reason: String, verdict: String)]

    static func == (a: GateAsk, b: GateAsk) -> Bool {
        a.app == b.app && a.group == b.group && a.reason == b.reason && a.task == b.task
            && a.minutesLeft == b.minutesLeft && a.ceiling == b.ceiling
            && a.earlier.map(\.reason) == b.earlier.map(\.reason) && a.earlier.map(\.verdict) == b.earlier.map(\.verdict)
    }
}

/// Anything that can judge an ask: OpenAI, or a stand-in in the self-test.
protocol GateJudge: Sendable {
    func judge(_ ask: GateAsk) async throws -> GateVerdict
}

struct OpenAIGateJudge: GateJudge {
    static let model = "gpt-6-luna"
    static let endpoint = URL(string: "https://api.openai.com/v1/chat/completions")!
    static let timeout: TimeInterval = 12

    var key: String
    var endpoint: URL = Self.endpoint

    static let instructions = """
    You guard a student's focus session on their Mac. During focus, distracting apps are hidden. \
    Their time bank for distractions is empty, so they must justify opening this app to you. \
    Decide whether to let them in, and for how long.

    Allow only when the reason is specific and either needed for the focus task (for example, a \
    classmate's message with the assignment, a file that only opens in that app) or a real \
    obligation that can't wait until the next break (family, safety, a time-boxed reply someone is \
    waiting on). Deny vague wants ("just checking", "bored", "quick look", "one message"), \
    entertainment, and anything that can wait for the break. Deny a reason that repeats or \
    rephrases an earlier one this session. Be brief, kind and firm; address them as "you".

    Grant the fewest minutes that cover what they described, never more than the ceiling given. \
    When you deny, minutes is 0 and the reason says what would count, or when the next break is.
    """

    static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["verdict", "minutes", "reason"],
        "properties": [
            "verdict": ["type": "string", "enum": ["allow", "deny"]],
            "minutes": ["type": "integer", "minimum": 0, "maximum": AppGate.maxAgentMinutes],
            "reason": ["type": "string", "description": "One or two short sentences to the user."],
        ],
    ]

    static func userMessage(_ ask: GateAsk) -> String {
        var lines = ["Focus task: \(ask.task)"]
        lines.append("Focus time left: \(ask.minutesLeft) min")
        lines.append("App: \(ask.app) (\(ask.group == .hard ? "games/entertainment" : ask.group == .soft ? "messaging" : ask.group.rawValue))")
        lines.append("Ceiling: \(ask.ceiling) min")
        if ask.earlier.isEmpty {
            lines.append("Earlier asks this session: none")
        } else {
            lines.append("Earlier asks this session:")
            for item in ask.earlier { lines.append("- \"\(item.reason)\" → \(item.verdict)") }
        }
        lines.append("Their reason now: \"\(ask.reason)\"")
        return lines.joined(separator: "\n")
    }

    static func body(_ ask: GateAsk) -> [String: Any] {
        [
            "model": model,
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": userMessage(ask)],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "gate_verdict", "strict": true, "schema": schema],
            ],
            "max_completion_tokens": 300,
            "store": false,
        ]
    }

    /// A reply's message content as a verdict, held to the ceiling. Nil when it isn't one.
    static func verdict(from content: String, ceiling: Int) -> GateVerdict? {
        guard let data = content.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let verdict = object["verdict"] as? String, ["allow", "deny"].contains(verdict),
              let minutes = (object["minutes"] as? NSNumber)?.intValue,
              let reason = (object["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        let cap = min(max(ceiling, 1), AppGate.maxAgentMinutes)
        let allow = verdict == "allow" && minutes > 0
        return GateVerdict(allow: allow, minutes: allow ? min(minutes, cap) : 0,
                           reason: reason.isEmpty ? (allow ? "Go ahead." : "Not now.") : String(reason.prefix(300)))
    }

    func judge(_ ask: GateAsk) async throws -> GateVerdict {
        var request = URLRequest(url: endpoint, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.body(ask))
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Self.timeout
        config.timeoutIntervalForResource = Self.timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw GateAgentError.timedOut
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // OpenAI's error text is never kept: a 401's message quotes part of the key.
        guard status == 200 else { throw GateAgentError.http(status) }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let choices = object?["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              let verdict = Self.verdict(from: content, ceiling: ask.ceiling)
        else { throw GateAgentError.unreadable }
        return verdict
    }
}

/// A stand-in judge for the self-test: `allow:<minutes>`, `deny` or `fail`.
struct FakeGateJudge: GateJudge {
    var mode: String
    func judge(_ ask: GateAsk) async throws -> GateVerdict {
        if mode == "fail" { throw GateAgentError.timedOut }
        if mode.hasPrefix("allow"), let minutes = Int(mode.split(separator: ":").last ?? "") {
            return GateVerdict(allow: true, minutes: min(minutes, ask.ceiling), reason: "Fine, briefly.")
        }
        return GateVerdict(allow: false, minutes: 0, reason: "That can wait for your break.")
    }
}

/// The OpenAI key: in the login Keychain, entered by the owner in Settings › Focus. Never logged
/// or written anywhere else. The self-test uses memory and never touches the Keychain.
struct OpenAIKeyStore {
    var load: () -> String?
    var save: (String) -> Bool
    var delete: () -> Void

    static let keychain: OpenAIKeyStore = {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "io.github.purabola.sail.openai",
                                   kSecAttrAccount as String: "api-key"]
        return OpenAIKeyStore(load: {
            var query = base
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
                  let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
            return key
        }, save: { key in
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, let data = key.data(using: .utf8) else { return false }
            SecItemDelete(base as CFDictionary)
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Sail – Focus agent (OpenAI)"
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }, delete: {
            SecItemDelete(base as CFDictionary)
        })
    }()

    static func memory(_ initial: String? = nil) -> OpenAIKeyStore {
        final class Box: @unchecked Sendable { var value: String? }
        let box = Box()
        box.value = initial
        return OpenAIKeyStore(load: { box.value }, save: { box.value = $0; return true }, delete: { box.value = nil })
    }
}
