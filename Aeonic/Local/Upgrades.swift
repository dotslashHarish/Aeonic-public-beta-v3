import Foundation

/// Upgrades for data saved by an earlier version. Nothing personal is built into this app.
extension LocalEngine {
    /// Store names an older version of Aeonic used for two companies at once ("ChatGPT / Claude"): name
    /// each payment again from the bank's text, so a Claude payment says Claude.
    func renameOldStores() {
        let old: Set<String> = ["ChatGPT / Claude"]
        var changed = false
        for i in data.transactions.indices where old.contains(data.transactions[i].merchant) {
            let t = data.transactions[i]
            let (m, cat) = Categorize.identify(t.rawName, t.amount)
            data.transactions[i].merchant = m
            data.transactions[i].autoCategory = cat
            changed = true
        }
        for o in old { if let c = data.merchantRules.removeValue(forKey: o) { data.merchantRules["Claude"] = data.merchantRules["Claude"] ?? c; changed = true } }
        if changed { try? commit() }
    }

    /// Raised when store names or categories get better, so payments you already have are named again, once.
    static let namesVersion = 1

    /// Names payments you already have by today's rules: "SumUp Cafe Sonne" becomes Cafe Sonne. What you set yourself
    /// (a category, a rule for a store, a regular payment, a store you picked) stays and follows the new name.
    func nameAgain() {
        guard data.settings.namesVersion ?? 0 < Self.namesVersion, !data.transactions.isEmpty else { return }
        var moved: [String: String] = [:]                 // old name -> new name
        var ids: [String: (old: String, new: String)] = [:]
        for i in data.transactions.indices where ["enablebanking", "csv"].contains(data.transactions[i].source) {
            let t = data.transactions[i]
            // o2 is a phone contract, whatever the file it came from said.
            if t.merchant == "O2" || Categorize.identify(t.rawName, t.amount).0 == "O2", t.amount < 0, t.autoCategory != "phone" { data.transactions[i].autoCategory = "phone" }
            guard let b = Categorize.better(t.merchant, t.rawName, t.amount) else { continue }
            data.transactions[i].merchant = b.name
            if b.category != "other" { data.transactions[i].autoCategory = b.category }       // the bank may have known more
            moved[t.merchant] = b.name; ids[t.id] = (t.merchant, b.name)
        }
        let left = Set(data.transactions.map(\.merchant))
        for (old, new) in moved {
            let rule = data.merchantRules[old]
            if let rule, !left.contains(old), data.merchantRules[new] == nil { data.merchantRules[new] = rule; data.merchantRules[old] = nil }
            else if let rule, !left.contains(old), let other = data.merchantRules[new], other != rule {      // you had a rule for each: every payment keeps its own
                for i in data.transactions.indices where ids[data.transactions[i].id]?.old == old && data.transactions[i].categoryOverride == nil { data.transactions[i].categoryOverride = rule }
            }
            guard !left.contains(old) else { continue }
            for i in (data.regulars ?? []).indices {
                let id = data.regulars![i].id, to = id == old ? new : id.hasPrefix(old + "|") ? new + id.dropFirst(old.count) : id
                if to != id && !data.regulars!.contains(where: { $0.id == to }) { data.regulars![i].id = to }
            }
        }
        for i in (data.splits ?? []).indices { if let n = ids[data.splits![i].txId], data.splits![i].merchant == n.old { data.splits![i].merchant = n.new } }
        data.settings.namesVersion = Self.namesVersion
        if !moved.isEmpty { updateGroupBills() }
        try? commit()
    }

    /// Brings data saved by an earlier version up to date.
    func upgradeData() {
        renameOldStores()
        nameAgain()
        guard data.settings.insuranceMoved != true, !data.transactions.isEmpty else { return }
        // Health insurance used to share a category with pharmacies and gyms.
        let name = "Health insurance"
        for i in data.transactions.indices where data.transactions[i].merchant == name {
            data.transactions[i].autoCategory = "insurance"
            if data.transactions[i].categoryOverride == "health" { data.transactions[i].categoryOverride = nil }
        }
        if data.merchantRules[name] == "health" { data.merchantRules[name] = nil }
        // A health budget you'd already raised to cover insurance moves with it, so your total stays the same.
        if let h = data.budgets["health"], h >= 100, data.budgets["insurance"] == nil {
            data.budgets["insurance"] = min(h, 150)
            data.budgets["health"] = r2(h - min(h, 150))
        }
        data.settings.insuranceMoved = true
        try? commit()
    }
}
