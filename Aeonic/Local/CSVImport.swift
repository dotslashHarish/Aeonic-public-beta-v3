import Foundation

/// CSV import for German bank exports (Sparkasse, Volksbank, DKB, ING, comdirect, N26...) and Wise's
/// transaction history. Port of csv_import.py.
enum CSVImport {
    struct Row { var date: String; var amount: Double; var raw: String; var payee: String?; var id: String? = nil; var fallback: String? = nil
        /// How earlier versions wrote the same payment, so importing a file again doesn't add it twice.
        var before: String? = nil }

    static let dateCols = [#"^buchungstag$"#, #"^buchung$"#, #"^buchungsdatum$"#, #"^datum$"#, #"^date$"#, #"booking date"#, #"^wertstellung"#, #"^valuta"#, #"date"#]
    static let payeeCols = [#"zahlungsempf(ä|a|ae)nger|zahlungsbeteiligte"#,
                            #"beg(ü|u|ue)nstigter|zahlungspflichtiger|auftraggeber|empf(ä|a|ae)nger|^payee|^partner name$|^name$|counterparty|merchant"#]
    static let payerCols = [#"^zahlungspflichtige"#]
    static let textCols = [#"verwendungszweck"#, #"payment reference"#, #"^beschreibung$|^description$"#, #"details|memo"#, #"^buchungstext$"#, #"^vorgang|^umsatzart"#]
    // The plain column first: "Umsatzart" and "Umsatztyp" say what kind of payment it was, not how much.
    static let amountCols = [#"^(betrag|amount|umsatz)$"#, #"^(betrag|amount|umsatz)( in)? ?\(?(eur|€)\)?$"#, #"^betrag|^amount"#, #"^umsatz (in|\()"#]
    static let debitCols = [#"^soll$|^debit|^ausgang|^lastschrift|^money out|^paid out"#]
    static let creditCols = [#"^haben$|^credit|^eingang|^gutschrift|^money in|^paid in"#]
    static let signCols = [#"^soll/haben|^s/h$"#]
    static let stateCols = [#"^status$|^state$"#]
    /// Not booked, or never went through.
    static let unbooked: Set<String> = ["vorgemerkt", "pending", "reverted", "declined", "failed", "cancelled", "canceled"]
    static let wiseCat = ["groceries": "groceries", "shopping": "shopping", "personal care": "drugstore", "eating out": "dining",
                          "transport": "transport", "bills": "other", "cash": "cashout", "money added": "income", "general": "other", "expenses": "other"]

    static func decode(_ d: Data) -> String {
        let utf16 = d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF])
        var s = (utf16 ? String(data: d, encoding: .utf16) : nil) ?? String(data: d, encoding: .utf8)
            ?? String(data: d, encoding: .windowsCP1252) ?? String(decoding: d, as: UTF8.self)
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        return s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").precomposedStringWithCanonicalMapping
    }

    /// RFC 4180 CSV: quoted fields, doubled quotes, newlines inside quotes.
    static func parse(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var it = Array(text).makeIterator()
        var pending: Character? = nil
        while let c = pending ?? it.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let n = it.next() { if n == "\"" { field.append("\"") } else { quoted = false; pending = n } } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == delimiter { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" { row.append(field); rows.append(row); row = []; field = "" }
            else if c == "\r" { continue }
            else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { $0.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    static func find(_ header: [String], _ patterns: [String], skip: Set<Int> = []) -> Int {
        for p in patterns {
            let re = try! NSRegularExpression(pattern: p)
            for (i, h) in header.enumerated() where !skip.contains(i) && Categorize.matches(re, h) { return i }
        }
        return -1
    }

    private static let yearFirst = try! NSRegularExpression(pattern: #"^(\d{4})[-./]?(\d{2})[-./]?(\d{2})(?!\d)"#)
    private static let yearLast = try! NSRegularExpression(pattern: #"^(\d{1,2})[-./](\d{1,2})[-./](\d{4}|\d{2})(?!\d)"#)

    private static func numbers(_ re: NSRegularExpression, _ s: String) -> [Int]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1...3).compactMap { Range(m.range(at: $0), in: s).flatMap { Int(s[$0]) } }
    }

    /// "16.12.2026", "16.12.26", "2026-12-16 10:22", "16 Dec 2026"; "12/16/2026" when the file puts the month first.
    static func parseDate(_ s: String, monthFirst: Bool = false) -> String? {
        let s = s.trimmingCharacters(in: .whitespaces)
        var y = 0, m = 0, d = 0
        if let n = numbers(yearFirst, s) { (y, m, d) = (n[0], n[1], n[2]) }
        else if let n = numbers(yearLast, s) {
            (d, m, y) = monthFirst ? (n[1], n[0], n[2]) : (n[0], n[1], n[2])
            if y < 100 { y += 2000 }
        } else {
            let f = DateFormatter(); f.timeZone = .current; f.isLenient = false
            for lang in ["en_US_POSIX", "de_DE"] {
                f.locale = Locale(identifier: lang)
                for fmt in ["d MMM yyyy", "d. MMM yyyy", "d. MMMM yyyy", "MMM d, yyyy"] {
                    f.dateFormat = fmt
                    if let x = f.date(from: s) { return Day.string(x) }
                }
            }
            return nil
        }
        let c = DateComponents(calendar: Calendar(identifier: .gregorian), year: y, month: m, day: d)
        return c.isValidDate ? String(format: "%04d-%02d-%02d", y, m, d) : nil
    }

    /// American files write 12/16/2026: true when a date in the file only makes sense that way round.
    static func monthComesFirst(_ dates: [String]) -> Bool {
        let all = dates.compactMap { numbers(yearLast, $0.trimmingCharacters(in: .whitespaces)) }
        return all.contains { $0[1] > 12 } && !all.contains { $0[0] > 12 }
    }

    /// "-1.234,56" → -1234.56 ; "1,234.56" → 1234.56 ; "12,50 €" → 12.5 ; "1.234" → 1234, unless points are always decimals
    static func parseAmount(_ s: String, pointIsDecimal: Bool = false) -> Double? {
        guard s.filter(\.isLetter).count <= 3 else { return nil }          // a currency at most, not a word
        var s = String(s.map { "−–".contains($0) ? "-" : $0 }.filter { ("0"..."9").contains($0) || ",.-+()".contains($0) })
        let neg = s.hasPrefix("-") || s.hasSuffix("-") || (s.hasPrefix("(") && s.hasSuffix(")"))
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "-+()"))
        if s.contains(","), s.contains(".") {
            let lc = s.lastIndex(of: ",")!, ld = s.lastIndex(of: ".")!
            s = lc > ld ? s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") : s.replacingOccurrences(of: ",", with: "")
        } else if !(pointIsDecimal && s.contains(".")), let sep = s.first(where: { $0 == "," || $0 == "." }) {
            let parts = s.split(separator: sep, omittingEmptySubsequences: false)
            let thousands = parts.count > 2 || (parts[1].count == 3 && parts[0] != "0" && !parts[0].isEmpty)
            s = parts.joined(separator: thousands ? "" : ".")
        }
        guard let v = Double(s) else { return nil }
        return neg ? -v : v
    }

    static func readWise(_ rows: [[String]]) throws -> [Row] {
        let h = rows[0].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func col(_ n: String) -> Int { h.firstIndex(of: n) ?? -1 }
        let need = ["status", "created on", "target name", "category", "source currency", "target currency",
                    "source amount (after fees)", "target amount (after fees)", "source fee amount", "id", "reference", "direction"]
        guard need.allSatisfy({ col($0) >= 0 }) else { throw APIError(message: "This Wise export is missing some columns.") }
        var out: [Row] = []
        for r in rows.dropFirst() {
            guard r.count >= h.count, r[col("status")].trimmingCharacters(in: .whitespaces).uppercased() == "COMPLETED" else { continue }
            let d = String(r[col("created on")].prefix(10))
            let name = r[col("target name")].trimmingCharacters(in: .whitespaces)
            let cat = wiseCat[r[col("category")].trimmingCharacters(in: .whitespaces).lowercased()] ?? "other"
            let srcCur = r[col("source currency")], tgtCur = r[col("target currency")]
            let srcAmt = parseAmount(r[col("source amount (after fees)")], pointIsDecimal: true) ?? 0
            let tgtAmt = parseAmount(r[col("target amount (after fees)")], pointIsDecimal: true) ?? 0
            let fee = parseAmount(r[col("source fee amount")], pointIsDecimal: true) ?? 0
            let tid = "wise:" + r[col("id")].trimmingCharacters(in: .whitespaces)
            let ref = r[col("reference")].trimmingCharacters(in: .whitespaces)
            if r[col("direction")].trimmingCharacters(in: .whitespaces).uppercased() == "IN" {
                let amt = tgtCur == "EUR" ? tgtAmt : 0
                if amt != 0 { out.append(Row(date: d, amount: r2(amt), raw: "Money added to Wise", payee: nil, id: tid, fallback: "income")) }
                continue
            }
            let amt = srcCur == "EUR" ? srcAmt : (tgtCur == "EUR" ? tgtAmt : 0)
            if amt == 0 { continue }
            if cat == "cashout" {
                out.append(Row(date: d, amount: -r2(amt), raw: "Cash withdrawal \(name)", payee: nil, id: tid, fallback: "cashout"))
            } else {
                out.append(Row(date: d, amount: -r2(amt), raw: [name, ref].filter { !$0.isEmpty }.joined(separator: " "), payee: name, id: tid, fallback: cat))
            }
            if fee != 0 && srcCur == "EUR" {
                out.append(Row(date: d, amount: -r2(fee), raw: "Wise fee", payee: nil, id: tid + ":fee", fallback: "other"))
            }
        }
        if out.isEmpty { throw APIError(message: "No completed transactions in this Wise export.") }
        return out
    }

    static func read(_ data: Data) throws -> [Row] {
        let text = decode(data)
        let first = parse(String(text.prefix(4000)), delimiter: ",").first ?? []
        if Set(["direction", "target name", "status"]).isSubset(of: Set(first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })) {
            return try readWise(parse(text, delimiter: ","))
        }
        guard let (delim, hi, c) = layout(text) else {
            let dated = [";", "\t", ","].contains { d in parse(String(text.prefix(20_000)), delimiter: d).prefix(40).contains { $0.count >= 3 && find($0.map(clean), dateCols) >= 0 } }
            throw APIError(message: dated ? "Found a header row but couldn't match the date, payee and amount columns."
                                          : "Couldn't find a header row with a date column. Is this a transactions export?")
        }
        let body = parse(text, delimiter: delim).dropFirst(hi + 1)
        let monthFirst = monthComesFirst(body.compactMap { c.date < $0.count ? $0[c.date] : nil })
        var out: [Row] = []
        for r in body {
            func cell(_ i: Int) -> String { i >= 0 && i < r.count ? r[i].trimmingCharacters(in: .whitespacesAndNewlines) : "" }
            guard let d = parseDate(cell(c.date), monthFirst: monthFirst), !unbooked.contains(cell(c.state).lowercased()) else { continue }
            var amt: Double
            if let a = parseAmount(cell(c.amount)) {
                amt = ["s", "soll"].contains(cell(c.sign).lowercased()) ? -abs(a) : a
                amt -= abs(parseAmount(cell(c.fee)) ?? 0)
            } else { amt = abs(parseAmount(cell(c.credit)) ?? 0) - abs(parseAmount(cell(c.debit)) ?? 0) }
            amt = r2(amt)
            if amt == 0 { continue }
            let payee = amt > 0 && !cell(c.payer).isEmpty ? cell(c.payer) : cell(c.payee)      // DKB names both sides: take the other one
            let purpose = cell(c.text)
            func tidy(_ s: String) -> String { Categorize.sub(#"\s+"#, s.trimmingCharacters(in: .whitespaces), " ") }
            var raw = tidy("\(payee) \(purpose)")
            if raw.isEmpty { raw = c.texts.map { tidy(cell($0)) }.first { !$0.isEmpty } ?? "Transaction" }
            out.append(Row(date: d, amount: amt, raw: raw, payee: payee.isEmpty ? nil : payee, before: payee.isEmpty || purpose.isEmpty ? nil : tidy(purpose)))
        }
        if out.isEmpty { throw APIError(message: "No transactions found below the header row.") }
        return out
    }

    struct Columns { var date, payee, payer, text, amount, debit, credit, sign, state, fee: Int; var texts: [Int] }

    private static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    static func columns(_ row: [String]) -> Columns? {
        let h = row.map(clean)
        let di = find(h, dateCols), pi = find(h, payeeCols, skip: [di]), ti = find(h, textCols, skip: [di, pi])
        let c = Columns(date: di, payee: pi, payer: find(h, payerCols, skip: [di, pi]), text: ti, amount: find(h, amountCols, skip: [di]),
                        debit: find(h, debitCols, skip: [di]), credit: find(h, creditCols, skip: [di]), sign: find(h, signCols), state: find(h, stateCols),
                        fee: h.contains("started date") ? h.firstIndex(of: "fee") ?? -1 : -1,             // Revolut keeps its fee apart
                        texts: textCols.map { find(h, [$0], skip: [di, pi]) }.filter { $0 >= 0 })
        return di >= 0 && (pi >= 0 || ti >= 0) && (c.amount >= 0 || c.debit >= 0 || c.credit >= 0) ? c : nil
    }

    /// Which character separates the columns, and the header row: banks put a few lines about the account above it.
    static func layout(_ text: String) -> (Character, Int, Columns)? {
        let top = String(text.prefix(20_000))
        for d: Character in [";", "\t", ",", "|"] {
            for (i, r) in parse(top, delimiter: d).prefix(40).enumerated() where r.count >= 3 {
                if let c = columns(r) { return (d, i, c) }
            }
        }
        return nil
    }
}

extension LocalEngine {
    /// Rows your bank connection already brought in: the same amount within 3 days, and the same store or a word in common.
    /// The file words a payment differently than the connection does, so the text alone can't tell. Each payment counts once.
    private func alreadySynced(_ rows: [CSVImport.Row]) -> Set<Int> {
        var bank: [Int: [StoredTx]] = [:]
        for t in data.transactions where t.source == "enablebanking" { bank[Int((t.amount * 100).rounded()), default: []].append(t) }
        guard !bank.isEmpty else { return [] }
        let filler: Set<String> = ["sepa", "karte", "kartenzahlung", "abrechnung", "lastschrift", "lastschrifteinzug", "gutschrift", "ueberweisung", "überweisung", "visa", "debit", "mastercard", "gmbh", "folgenr", "verfalld", "germany", "deutschland"]
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 3 }).subtracting(filler)
        }
        var out = Set<Int>()
        for near in [0, 3] {        // the same day first, so two payments of the same amount find the right one
            for (i, r) in rows.enumerated() where r.id == nil && !out.contains(i) {
                let cents = Int((r.amount * 100).rounded()), day = Day.purchase(r.raw, booked: r.date)
                guard let list = bank[cents] else { continue }
                let name = Categorize.identify(r.raw, r.amount, hint: Categorize.looksLikeStore(r.payee) ? r.payee : nil).0, mine = words(r.raw)
                if let k = list.firstIndex(where: { abs(Day.between($0.date, day)) <= near && ($0.merchant == name || !words($0.rawName).isDisjoint(with: mine)) }) {
                    bank[cents]!.remove(at: k); out.insert(i)
                }
            }
        }
        return out
    }

    /// Import a CSV file. Past ATM withdrawals don't change the cash you counted.
    func importCSV(_ file: Data) throws -> J {
        let rows = try CSVImport.read(file)
        // Earlier versions read 16.12.26 as the year 26: put those payments in the right year.
        for i in data.transactions.indices where data.transactions[i].source == "csv" && data.transactions[i].date.hasPrefix("00") {
            let t = data.transactions[i], day = "20" + t.date.dropFirst(2)
            data.transactions[i].date = day
            data.transactions[i].dedupeKey = dedupeKey(day, t.amount, t.rawName)
            effective = nil
        }
        let known = Set(data.transactions.filter { $0.source == "csv" }.map(\.dedupeKey))
        var seen: [String: Int] = [:]
        let wallet = data.settings.cashBaseline != nil ? walletBalance() : nil
        var added = 0, skipped = 0
        let synced = alreadySynced(rows)
        for (i, r) in rows.enumerated() {
            if synced.contains(i) { skipped += 1; continue }
            let day = Day.purchase(r.raw, booked: r.date), key = dedupeKey(day, r.amount, r.raw)
            if let old = r.before, !known.contains(key), known.contains(dedupeKey(Day.purchase(old, booked: r.date), r.amount, old)) { skipped += 1; continue }
            seen[key, default: 0] += 1         // two coffees at the same price on one day are two payments
            if add(r.date, r.amount, r.raw, "csv", hint: Categorize.looksLikeStore(r.payee) ? r.payee : nil, txId: r.id, fallback: r.fallback, copy: seen[key]!) {
                added += 1
            } else { skipped += 1 }
        }
        if added > 0, let wallet { setCashOnHand(wallet) }
        try commit()
        return ["added": added, "skipped": skipped, "last_date": rows.map(\.date).max() ?? ""]
    }
}
