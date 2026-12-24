import Foundation

/// Turns what you say into an amount: "twelve fifty", "12 euros 50", "zwölf Euro fünfzig" and "fifty cents".
enum Spoken {
    /// The amount as the money fields write it ("12", "12.50"), or nil when there's no amount in it.
    /// `steps` is what dictation had written before, while you were still speaking. It writes both "twelve fifty" and
    /// "twelve hundred fifty" as 1250; only on the way there (12, 1250 or 12, 1200, 1250) can you tell which it was.
    static func amount(_ said: String, steps: [String] = []) -> String? {
        guard var v = value(said), v >= 0 else { return nil }
        if v >= 100, v < 10_000, v == v.rounded(), v.truncatingRemainder(dividingBy: 100) != 0, !said.contains(where: { ".,:".contains($0) }) {
            let earlier = steps.compactMap(value), euros = (v / 100).rounded(.down)
            if earlier.contains(euros), !earlier.contains(where: { $0 >= 100 && $0.truncatingRemainder(dividingBy: 100) == 0 }) { v /= 100 }
        }
        guard v < 100_000 else { return nil }
        let cents = Int((v * 100).rounded())
        return cents % 100 == 0 ? String(cents / 100) : String(format: "%d.%02d", cents / 100, cents % 100)
    }

    private enum Part: Equatable { case number(Double), euro, cent, point }

    static func value(_ said: String) -> Double? {
        let parts = parts(said)
        // "twelve point five": what follows the point is read digit by digit.
        if let p = parts.firstIndex(of: .point) {
            let whole = parts[..<p].compactMap(number).last ?? 0
            let digits = parts[(p + 1)...].prefix { number($0) != nil }.compactMap(number).map { String(Int($0)) }.joined().prefix(2)
            return digits.isEmpty ? (parts[..<p].contains { number($0) != nil } ? whole : nil) : Double("\(Int(whole)).\(digits)")
        }
        // "fifty cents", "three euros and fifty cents"
        if let c = parts.firstIndex(of: .cent), c > 0, let cents = number(parts[c - 1]) {
            return (parts[..<(c - 1)].compactMap(number).last ?? 0) + cents / 100
        }
        let numbers = parts.compactMap(number)
        guard let first = numbers.first else { return nil }
        // "twelve fifty", "12 euros 50"
        if numbers.count > 1, first == first.rounded(), numbers[1] == numbers[1].rounded(), numbers[1] < 100 {
            let euroBetween = parts.firstIndex(of: .euro).map { $0 > 0 && $0 < parts.count - 1 && number(parts[$0 - 1]) != nil } ?? false
            if numbers[1] >= 10 || euroBetween { return first + numbers[1] / 100 }
        }
        return first
    }

    private static func number(_ p: Part) -> Double? { if case .number(let v) = p { return v }; return nil }

    private static func parts(_ said: String) -> [Part] {
        let text = said.lowercased().replacingOccurrences(of: "€", with: " euro ").replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "$", with: "")
        var out: [Part] = [], open = false        // open: the last number was said in words and may go on
        for raw in text.split(whereSeparator: \.isWhitespace) {
            var w = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'“”"))
            if raw.first == ".", w.first?.isNumber == true { w = "0." + w }        // "fifty cents" arrives as ".50"
            if w.isEmpty || w == "and" || w == "und" || w == "a" { continue }
            if ["euro", "euros", "eur"].contains(w) { out.append(.euro); open = false; continue }
            if ["cent", "cents"].contains(w) { out.append(.cent); open = false; continue }
            if ["point", "comma", "komma", "punkt"].contains(w) { out.append(.point); open = false; continue }
            if w.first!.isNumber {
                if let v = written(w) { out.append(.number(v)); open = false }
                continue
            }
            let last = out.last.flatMap(number)
            if w == "hundred" || w == "thousand" {
                guard let last else { out.append(.number(w == "hundred" ? 100 : 1000)); open = true; continue }
                let low = last.truncatingRemainder(dividingBy: 1000)
                out[out.count - 1] = .number(w == "thousand" ? last * 1000 : last - low + max(low, 1) * 100)
                open = true; continue
            }
            guard let n = english[w] ?? german(w) else { open = false; continue }
            if open, let last, goesOn(Int(last), n) { out[out.count - 1] = .number(last + Double(n)) } else { out.append(.number(Double(n))) }
            open = true
        }
        return out
    }

    /// "twenty" + "five" is one number, "twelve" + "fifty" is two.
    private static func goesOn(_ last: Int, _ next: Int) -> Bool {
        if last >= 1000 && last % 1000 == 0 { return next < 1000 }
        if last >= 100 && last % 100 == 0 { return next < 100 }
        return last % 100 >= 20 && last % 10 == 0 && (1...9).contains(next)
    }

    /// "12.50", "12,50", "1.250,50" and "12:50", as dictation sometimes hears a time.
    private static func written(_ w: String) -> Double? {
        var s = w.replacingOccurrences(of: ":", with: ".")
        guard s.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }) else { return nil }
        if let mark = s.lastIndex(where: { $0 == "." || $0 == "," }) {
            let after = s[s.index(after: mark)...], before = s[..<mark].filter(\.isNumber)
            s = after.count == 3 ? before + after : before + "." + after
        }
        return Double(s)
    }

    private static let english: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    private static let ones: [String: Int] = [
        "null": 0, "ein": 1, "eins": 1, "eine": 1, "einen": 1, "zwei": 2, "zwo": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8,
        "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12, "dreizehn": 13, "vierzehn": 14, "fünfzehn": 15, "sechzehn": 16, "siebzehn": 17, "achtzehn": 18,
        "neunzehn": 19, "zwanzig": 20, "dreißig": 30, "dreissig": 30, "vierzig": 40, "fünfzig": 50, "sechzig": 60, "siebzig": 70, "achtzig": 80, "neunzig": 90]

    /// German writes a number as one word: "zweihundertfünfundzwanzig".
    private static func german(_ w: String) -> Int? {
        if let n = ones[w] { return n }
        for (word, size) in [("tausend", 1000), ("hundert", 100)] {
            guard let r = w.range(of: word) else { continue }
            let before = String(w[..<r.lowerBound])
            var after = String(w[r.upperBound...])
            if after.hasPrefix("und") { after.removeFirst(3) }
            guard let a = before.isEmpty ? 1 : german(before), let b = after.isEmpty ? 0 : german(after) else { return nil }
            return a * size + b
        }
        if let r = w.range(of: "und"), let a = ones[String(w[..<r.lowerBound])], let b = ones[String(w[r.upperBound...])], a < 10, b >= 20 { return a + b }
        return nil
    }

    /// Words put after what's in the field already. Dictation ends a phrase with a full stop, which a name or a note doesn't need.
    static func joined(_ before: String, _ said: String) -> String {
        var s = said.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("."), !s.hasSuffix("..") { s.removeLast() }
        let b = before.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? s : s.isEmpty ? before : b + " " + s
    }
}
