import Foundation

// Shapes of the JSON the Aeonic server returns. Keys arrive in snake_case and are
// converted by the decoder (by_cat -> byCat, safe_per_day -> safePerDay, ...).

struct Category: Codable, Identifiable, Hashable {
    let id: String
    let label: String
    let group: String
    var icon: String?       // your own categories only
    var color: String?
    var custom: Bool?
}

struct StoreStat: Codable, Identifiable, Hashable {
    var id: String { merchant }
    let merchant: String
    var raw: String?            // the bank's text, for the logo
    let category: String
    let total: Double
    let count: Int
    let avg: Double?
    let share: Double?
}

struct Summary: Codable {
    let income: Double
    let spent: Double
    let saved: Double
    let withdrawn: Double?
    let byCat: [String: Double]
    let stores: [StoreStat]
}

struct WeekInfo: Codable {
    let start: String
    let end: String
    let spent: Double
    let allowance: Double
}

struct Goal: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let target: Double
    let saved: Double
    let due: String?
}

struct BankAccount: Codable, Identifiable, Hashable {
    var id: String { uid }
    let uid: String
    let bank: String?
    let name: String?
    let ibanEnd: String?
    let validUntil: String?
    let lastSync: String?
    let lastError: String?
    let expired: Bool?
}

struct CashWallet: Codable {
    let balance: Double
    let withdrawn: Double
    let spent: Double
    let unlogged30d: Double
    let set: Bool

    // The decoder turns "unlogged_30d" into "unlogged30D" (it capitalises the "d" after the digits), so map
    // that spelling explicitly. Missing this one key used to make the whole Overview fail to load.
    enum CodingKeys: String, CodingKey {
        case balance, withdrawn, spent, set
        case unlogged30d = "unlogged30D"
    }
}

struct BalanceAccount: Codable, Hashable {
    let bank: String?
    let name: String?
    let ibanEnd: String?
    let amount: Double
    let kind: String?
    let asOf: String?
}

struct Balance: Codable {
    let total: Double?
    let accounts: [BalanceAccount]
    let asOf: String?
}

struct AppState: Codable {
    let demo: Bool
    let month: String
    let today: String
    let categories: [Category]
    let summary: Summary
    let budgets: [String: Double]
    let spendBudget: Double
    let totalBudget: Double?    // one limit for the month, if you set one
    let categoryBudget: Double? // your Needs and Wants budgets added up
    let daysLeft: Int
    let safePerDay: Double?
    let remaining: Double
    let week: WeekInfo
    let goals: [Goal]
    let ebConfigured: Bool?
    let ebAccounts: [BankAccount]?
    let cash: CashWallet
    let balance: Balance?
    let hasData: Bool
    // Bills (rent, phone, insurance, subscriptions, uni) vs everyday spending, this month.
    let billsSpent: Double?
    let everydaySpent: Double?
    let billsBudget: Double?
    let everydayBudget: Double?
    let owedToYou: Double?      // your friends' part of bills you split
    let incomeForMonth: Double? // money for this month, counting the last 10 days of the month before

    /// Categories you can pick or budget for (Pending is set by Aeonic until the bank books a payment).
    var choices: [Category] { categories.filter { $0.id != "pending" } }
    func label(for category: String) -> String {
        categories.first { $0.id == category }?.label ?? category.capitalized
    }
}

struct Challenge: Codable, Identifiable, Hashable {
    let id: String
    let key: String
    let type: String      // "max" or "min"
    let target: Double
    let unit: String      // "eur", "count", "days"
    let last: Double
    let title: String
    let detail: String
    let value: Double?
    let status: String?   // on_track, in_progress, over, met, missed
}

struct PlanWeek: Codable {
    let week: String
    let start: String
    let end: String
    let complete: Bool?
    let challenges: [Challenge]
    let met: Int?
}

struct Plan: Codable {
    let current: PlanWeek
    let last: PlanWeek
}

struct Transaction: Codable, Identifiable, Hashable {
    let id: String
    let date: String
    let amount: Double
    let rawName: String
    let merchant: String
    let source: String
    let pending: Int
    let category: String
    var fullAmount: Double?     // what you paid, when `amount` is only your part of a split bill
    var splitPeople: Int?
    var splitGroup: String?     // the group it's shared in
    var splitGroupId: String?
}

/// A bill you paid for several people.
struct SplitBill: Codable, Identifiable, Hashable {
    let id: String
    let txId: String
    let merchant: String
    let category: String
    let date: String
    let total: Double
    let people: Int
    let owed: Double
    let paidBack: Double
    let left: Double
    let with: String?
    var manual: Bool?       // added by hand, not part of a payment
    var note: String?
    var lentCash: Bool?
    var group: String?      // the group it's shared in
    var loose: Bool?        // never was in a group
}

/// Friends you share costs with, and who owes whom right now.
struct GroupInfo: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let me: String
    let link: String?          // friends have it on their phones too
    let myName: String         // what they see you as
    let members: [GroupPerson]
    let expenses: [GroupBill]
    let payments: [GroupPaid]
    let debts: [GroupOwes]
    let getBack: Double
    let owe: Double
    let lastUsed: String
    let matches: [GroupMatch]
    func name(_ id: String) -> String { members.first { $0.id == id }?.name ?? "Someone" }
    /// Nobody else is in it yet.
    var alone: Bool { !members.contains { $0.id != me && !$0.gone } }
    /// Friends who don't have it on their phone yet, so they can't see what you add.
    var waiting: [String] { members.filter { $0.id != me && !$0.gone && (link == nil || !$0.joined) }.map(\.name) }
    /// Has people in it, but none of them can see it: the link was never made.
    var onlyHere: Bool { link == nil && !alone }
    var friends: String {
        let n = members.filter { $0.id != me && !$0.gone }.map(\.name)
        return n.isEmpty ? "Only you so far" : n.count > 3 ? n.prefix(2).joined(separator: ", ") + " and \(n.count - 2) more" : n.joined(separator: ", ")
    }
}
struct GroupPerson: Codable, Identifiable, Hashable { let id: String; let name: String; let gone: Bool; let joined: Bool; var paypal: String?; let balance: Double }
/// What a link leads to, before you join.
struct GroupInvite: Codable, Hashable { let name: String; let group: String?; var me: String?; let people: [Person]; struct Person: Codable, Identifiable, Hashable { let id: String; let name: String; let joined: Bool } }
struct GroupNews: Codable { let news: [String]; let changed: Bool; let error: String? }
/// One bill in a group. `effect` is what it does for you: above zero you get money back, below zero you owe.
struct GroupBill: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let rawName: String
    let category: String
    let date: String
    let total: Double
    let payer: String
    let shares: [String: Double]
    let weights: [String: Int]?
    let txId: String?
    let effect: Double
    var added: String?
}
struct GroupPaid: Codable, Identifiable, Hashable { let id: String; let from: String; let to: String; let amount: Double; let date: String; let cash: Bool; let bank: Bool }
struct GroupOwes: Codable, Hashable { let from: String; let to: String; let amount: Double }
/// A bank payment that looks like someone settling up.
struct GroupMatch: Codable, Hashable { let from: String; let to: String; let owed: Double; let txId: String; let amount: Double; let date: String }

struct SplitList: Codable { let total: Double; let splits: [SplitBill]; var borrows: [FriendBuy]? }

/// Something a friend paid for you.
struct FriendBuy: Codable, Identifiable, Hashable {
    let id: String
    let merchant: String
    let category: String
    let date: String
    let total: Double
    let people: Int
    let share: Double
    let left: Double
    let with: String?
}

struct Tip: Codable, Hashable {
    let level: String
    let title: String
    let detail: String
    let savingMonth: Double
}

struct ReportCategory: Codable, Hashable {
    let category: String
    let label: String
    let spent: Double
    let weeklyBudget: Double
}

struct Biggest: Codable, Hashable {
    let merchant: String
    let amount: Double
    let date: String
}

struct Report: Codable {
    let week: String
    let start: String
    let end: String
    let complete: Bool
    let spent: Double
    let allowance: Double
    let prevSpent: Double
    let everydaySpent: Double?
    let billsSpent: Double?
    let avg4Spent: Double?
    let categories: [ReportCategory]
    let stores: [StoreStat]
    let biggest: Biggest?
    let newStores: [String]
    let txCount: Int
    let advice: [Tip]
    let challenges: PlanWeek?
    let coach: String?
}

struct ReportSummary: Codable, Identifiable, Hashable {
    var id: String { week }
    let week: String
    let start: String
    let end: String
    let spent: Double
    let allowance: Double
    let hasCoach: Bool
}

/// Something you pay again and again, and when it's next expected.
struct RegularPayment: Codable, Identifiable, Hashable {
    struct Paid: Codable, Hashable { let date: String; let amount: Double }
    let id: String
    let name: String
    var raw: String?        // the bank's text, for the logo
    let category: String
    let amount: Double
    let every: String
    let last: String?
    let next: String
    let state: String       // due, late, on_its_way or ended
    let monthly: Double
    let varies: Bool
    let guessed: Bool
    let own: Bool
    let history: [Paid]

    /// How often it's paid until that day.
    func times(until end: String) -> Int {
        guard let e = Every(rawValue: every) else { return 0 }
        var n = 0, d = max(next, Day.today)
        while d <= end { n += 1; d = e.next(after: d, day: Day.day(d)) }
        return n
    }
}

struct RegularList: Codable { let payments: [RegularPayment]; let removed: Int }

struct Recurring: Codable, Identifiable, Hashable {
    var id: String { merchant }
    let merchant: String
    let monthly: Double
    let category: String
    let last: String
}

struct StoresResponse: Codable {
    let start: String
    let end: String
    let spent: Double
    let stores: [StoreStat]
}

struct BankOption: Codable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let country: String
    let maxDays: Int?
}

struct PairStatus: Codable {
    let open: Bool
    let code: String?
    let expiresIn: Int?
    let devices: [PairedDevice]
    let lan: Bool
}

struct PairedDevice: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let paired: String
}

struct OK: Codable { let ok: Bool? }
struct URLResponseBody: Codable { let url: String }
struct TokenResponse: Codable { let token: String }
struct SyncResult: Codable { let added: Int; let errors: [String] }
struct FinishResult: Codable { let bank: String; let accounts: Int; let sync: SyncResult }
struct CoachResult: Codable { let coach: String }

struct MonthTotal: Codable, Identifiable, Hashable {
    var id: String { month }
    let month: String
    let spent: Double
    let income: Double
    let saved: Double
    let count: Int
}

struct BudgetSuggestion: Codable, Identifiable, Hashable {
    var id: String { category }
    let category: String
    let label: String
    let current: Double
    let suggested: Double
    let avg: Double
    let reason: String
}
