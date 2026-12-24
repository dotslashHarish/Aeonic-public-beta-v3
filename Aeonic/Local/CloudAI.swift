import Foundation

// Ask Aeonic with an online AI, if you choose one: Claude, ChatGPT or Gemini, with your own key. Aeonic talks to the
// company directly; there's no server in between. What's sent is your question and the summary from askSummary().

/// Who answers in Ask Aeonic.
enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case apple, claude, chatgpt, gemini
    var id: String { rawValue }
    var name: String { switch self { case .apple: "Apple, on this iPhone"; case .claude: "Claude"; case .chatgpt: "ChatGPT"; case .gemini: "Gemini" } }
    var company: String { switch self { case .apple: "Apple"; case .claude: "Anthropic"; case .chatgpt: "OpenAI"; case .gemini: "Google" } }
    var isOnline: Bool { self != .apple }
    /// Where you make a key.
    var keyPage: URL? {
        switch self {
        case .apple: nil
        case .claude: URL(string: "https://platform.claude.com/keys/api-keys")
        case .chatgpt: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        }
    }
    var defaultModel: String {
        switch self { case .apple: ""; case .claude: "claude-opus-5-5"; case .chatgpt: "gpt-6.2-sol"; case .gemini: "gemini-3.8-flash" }
    }

    // Your key stays in this iPhone's Keychain: it's never in a backup and only ever sent to the company it's from.
    var key: String? { isOnline ? Keychain.get("ai.key." + rawValue) : nil }
    func setKey(_ k: String?) { Keychain.set(k, for: "ai.key." + rawValue) }
    var model: String {
        get { UserDefaults.standard.string(forKey: "ai.model." + rawValue) ?? defaultModel }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "ai.model." + rawValue) }
    }

    static let choiceKey = "ai.provider"
    /// The one you picked, or Apple's while the one you picked has no key.
    static var current: AIProvider {
        let p = UserDefaults.standard.string(forKey: choiceKey).flatMap(AIProvider.init) ?? .apple
        return p.isOnline && p.key == nil ? .apple : p
    }
    static func forgetAll() {
        for p in allCases where p.isOnline { p.setKey(nil) }
        UserDefaults.standard.removeObject(forKey: choiceKey)
    }
}

struct CloudTurn: Sendable { let mine: Bool; let text: String }

enum CloudAI {
    nonisolated(unsafe) static var session: URLSession = {      // nothing is cached or kept, no cookies
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private static func request(_ p: AIProvider, _ path: String, key: String, body: J? = nil) throws -> URLRequest {
        let base = switch p {
        case .claude: "https://api.anthropic.com/v1/"
        case .chatgpt: "https://api.openai.com/v1/"
        default: "https://generativelanguage.googleapis.com/v1beta/"
        }
        guard let url = URL(string: base + path) else { throw APIError(message: "That model name doesn't work. Choose another in Ask Aeonic's settings.") }
        var r = URLRequest(url: url)
        switch p {
        case .claude: r.setValue(key, forHTTPHeaderField: "x-api-key"); r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .chatgpt: r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        default: r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    private static func send(_ p: AIProvider, _ r: URLRequest) async throws -> J {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: r) }
        catch let e as URLError {
            if e.code == .notConnectedToInternet || e.code == .dataNotAllowed { throw APIError(message: "No internet connection. \(p.name) needs one; Apple's model works without.") }
            if e.code == .timedOut { throw APIError(message: "\(p.name) took too long to answer. Try again.") }
            throw APIError(message: "Couldn't reach \(p.name). Check your connection and try again.")
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let any = try? JSONSerialization.jsonObject(with: data)
        let j = any as? J ?? (any as? [J])?.first ?? [:]
        guard (200..<300).contains(code) else { throw APIError(message: problem(p, code, j["error"] as? J ?? [:])) }
        return j
    }

    /// The company's error in words you can act on.
    static func problem(_ p: AIProvider, _ code: Int, _ e: J) -> String {
        let said = e["message"] as? String ?? "", all = (said + " \(e["code"] ?? "") \(e["type"] ?? "") \(e["details"] ?? "")").lowercased()
        if code == 401 || all.contains("api_key_invalid") { return "\(p.company) didn't accept your key. Check it with the gear in Ask Aeonic." }
        if code == 402 || all.contains("insufficient_quota") || all.contains("credit balance") || all.contains("billing") {
            return "Your \(p.company) API account has no credit left. Add some on their website, or switch to Apple's model."
        }
        if code == 429 { return "\(p.company)'s limit for your key is reached for now. Wait a little and try again." }
        if code == 404 { return "\(p.company) doesn't offer that model for your key. Choose another with the gear in Ask Aeonic." }
        if code >= 500 { return "\(p.name) is busy or down right now. Try again in a moment." }
        return "\(p.name) couldn't answer" + (said.isEmpty ? " (error \(code))." : ": \(said.prefix(160))")
    }

    /// The models your key can use. Also how a new key is checked: it costs nothing and sends none of your data.
    static func models(_ p: AIProvider, key: String) async throws -> [String] {
        switch p {
        case .apple: return []
        case .claude:
            let j = try await send(p, request(p, "models?limit=1000", key: key))
            return (j["data"] as? [J] ?? []).compactMap { $0["id"] as? String }
        case .chatgpt:
            let j = try await send(p, request(p, "models", key: key))
            let skip = ["audio", "image", "realtime", "transcribe", "tts", "search", "instruct", "codex", "embedding"]
            return (j["data"] as? [J] ?? []).sorted { ($0["created"] as? Double ?? 0) > ($1["created"] as? Double ?? 0) }
                .compactMap { $0["id"] as? String }.filter { id in id.hasPrefix("gpt-") && !skip.contains { id.contains($0) } }
        case .gemini:
            let j = try await send(p, request(p, "models?pageSize=1000", key: key))
            let skip = ["image", "tts", "live", "audio", "embedding", "robotics", "computer"]
            return (j["models"] as? [J] ?? []).filter { ($0["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") }
                .compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
                .filter { id in id.hasPrefix("gemini") && !skip.contains { id.contains($0) } }
        }
    }

    /// Claude models that can hand a wrongly declined question to another Claude model by themselves.
    private static func canFallBack(_ m: String) -> Bool {
        ["claude-opus-5", "claude-sonnet-5-5", "claude-fable-5"].contains { m.hasPrefix($0) }
    }

    static func reply(_ p: AIProvider, key: String, model: String, system: String, turns: [CloudTurn]) async throws -> String {
        var text = "", cut = false
        switch p {
        case .apple: return ""
        case .claude:
            var body: J = ["model": model, "max_tokens": 16000, "system": system,
                           "messages": turns.map { ["role": $0.mine ? "user" : "assistant", "content": $0.text] }]
            if canFallBack(model) || model.hasPrefix("claude-haiku-5-5") { body["output_config"] = ["effort": "low"] }      // short answers don't need long thinking
            if canFallBack(model) { body["fallbacks"] = "default" }
            var r = try request(p, "messages", key: key, body: body)
            if canFallBack(model) { r.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
            let j = try await send(p, r)
            if j["stop_reason"] as? String == "refusal" { throw APIError(message: "Claude didn't want to answer that one. Try asking it another way.") }
            text = (j["content"] as? [J] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            cut = j["stop_reason"] as? String == "max_tokens"
        case .chatgpt:
            let j = try await send(p, request(p, "responses", key: key, body: [
                "model": model, "instructions": system, "store": false, "max_output_tokens": 8000,
                "input": turns.map { ["role": $0.mine ? "user" : "assistant", "content": $0.text] }]))
            let parts = (j["output"] as? [J] ?? []).filter { $0["type"] as? String == "message" }.flatMap { $0["content"] as? [J] ?? [] }
            if let no = parts.first(where: { $0["type"] as? String == "refusal" })?["refusal"] as? String { throw APIError(message: no) }
            text = parts.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
            cut = j["status"] as? String == "incomplete"
        case .gemini:
            let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            let j = try await send(p, request(p, "models/\(name):generateContent", key: key, body: [
                "system_instruction": ["parts": [["text": system]]],
                "contents": turns.map { ["role": $0.mine ? "user" : "model", "parts": [["text": $0.text]]] }]))
            let first = (j["candidates"] as? [J])?.first
            text = ((first?["content"] as? J)?["parts"] as? [J] ?? []).filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
            cut = first?["finishReason"] as? String == "MAX_TOKENS"
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw APIError(message: "\(p.name) sent back an empty answer. Try asking it another way.") }
        return cut ? text + " …" : text
    }

    static func instructions(_ summary: String) -> String {
        """
        You are the assistant inside Aeonic, a personal budgeting app for a student in Germany. Answer the user's question about their own money from the figures below.
        Use only these figures. If they don't contain the answer, say what's missing instead of guessing. When you add or subtract figures, be exact. Amounts are in euros.
        Whether something is affordable depends first on the real money: balance, bills still due, the savings goal and the days until the next pay. Budgets are only a plan; mention them second.
        For savings goals, give concrete monthly limits per category based on what the user really spends, and say plainly if the goal can't be reached by cutting back alone.
        Keep it short and practical: usually two to five sentences, or a short list if that's clearer. Plain words, no headings, no tables. Don't recommend specific investments.
        Answer in the language of the question.

        \(summary)
        """
    }
}

extension LocalEngine {
    /// Everything an online AI gets about you besides the question: totals, budgets and well-known stores. No single
    /// payments, account numbers or people: a place Aeonic doesn't recognise is left out by name, since it could be a person.
    func askSummary(today: String = Day.today) -> String {
        let cur = String(today.prefix(7)), b = budgets()
        func known(_ m: String) -> Bool { Categorize.catOfKnown[m] != nil }
        func label(_ c: String) -> String { Categorize.label[c] ?? c }
        func spending(_ c: String) -> Bool { ["needs", "wants"].contains(Categorize.group[c] ?? "") }
        var out = ["Today: \(today)."]
        let cash = r2(walletBalance()), bal = data.ebAccounts.compactMap(\.balance)
        out.append((bal.isEmpty ? "" : "Bank balance: \(eur(r2(bal.reduce(0, +)))). ") + "Cash: \(eur(cash)).")

        let o = outlook(today)
        out.append("Next regular pay: " + (o.payday.map { "around \($0)" } ?? "none seen") + ". Days until then: \(o.days).")
        if !o.bills.isEmpty { out.append("Bills still due before then: " + o.bills.map { "\(known($0.name) ? $0.name : label($0.category)) \(eur($0.amount)) around \($0.date)" }.joined(separator: ", ") + ".") }
        out.append("Savings goal: \(eur(o.goal)) a month, \(eur(o.toSave)) still to put aside this month.")
        if o.bank != nil { out.append("Really free to spend until then (balance and cash minus those bills and savings): \(eur(o.free)). Usual everyday spending: \(eur(o.usualDay)) a day.") }
        let t = typicalMonth(today)
        if !t.isEmpty {
            let spentT = r2(t.filter { $0.key != "income" }.values.reduce(0, +)), inc = t["income"] ?? 0
            out.append("Typical month: income \(eur(inc)), spending \(eur(spentT)), left over \(eur(r2(inc - spentT))).")
        }

        let m = Day.monthBounds(cur), now = summarize(m.0, m.1), limit = spendBudgetTotal(b)
        out.append("\nThis month so far (\(cur), \(Day.day(m.1) - Day.day(today) + 1) days left including today): spent \(eur(now.spent)) of a \(eur(limit)) budget, \(eur(r2(limit - now.spent))) left. Income \(eur(now.income)).")
        out.append("Category: spent / monthly budget")
        for c in Categorize.categories where spending(c.id) && ((now.byCat[c.id] ?? 0) != 0 || (b[c.id] ?? 0) > 0) {
            out.append("- \(c.label): \(eur(r2(now.byCat[c.id] ?? 0))) / \(eur(b[c.id] ?? 0))")
        }

        out.append("\nEarlier months:")
        let first = allTx().last?.month ?? cur
        for i in 1...6 {
            let mon = AskPeriod.shift(cur, -i); guard mon >= first else { break }
            let (s, e) = Day.monthBounds(mon), x = summarize(s, e)
            let by = x.byCat.filter { spending($0.key) && $0.value > 0 }.sorted { $0.value > $1.value }.map { "\(label($0.key)) \(eur(r2($0.value)))" }
            out.append("- \(mon)\(mon == first ? " (records start during this month)" : ""): spent \(eur(x.spent)), income \(eur(x.income)). \(by.joined(separator: ", ")).")
        }

        for (name, mon) in [("this month", cur), ("last month", AskPeriod.shift(cur, -1))] {
            let (s, e) = Day.monthBounds(mon)
            let top = summarize(s, e).stores.filter { known($0["merchant"] as? String ?? "") && ($0["total"] as? Double ?? 0) > 0 }.prefix(10)
            if !top.isEmpty { out.append("\nTop known stores \(name): " + top.map { "\($0["merchant"] as? String ?? "") \(eur($0["total"] as? Double ?? 0)) in \($0["count"] as? Int ?? 0) purchases" }.joined(separator: ", ") + ".") }
        }
        let reg = recurring(today).map { r -> String in
            let n = r["merchant"] as? String ?? "", c = r["category"] as? String ?? "other"
            return "\(known(n) ? n : label(c)) \(eur(r["amount"] as? Double ?? 0)) every \((r["every"] as? String ?? "month").replacingOccurrences(of: "_", with: " ")), next on \(r["next"] as? String ?? "")"
        }
        if !reg.isEmpty { out.append("\nRegular payments: " + reg.joined(separator: ", ") + ".") }
        return out.joined(separator: "\n")
    }
}
