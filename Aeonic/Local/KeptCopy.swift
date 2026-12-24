import CryptoKit
import Foundation
import Security

/// Where the lasting copy lives: iOS keeps an app's Keychain items when the app itself is deleted.
protocol KeptBox: Sendable {
    func get(_ name: String) -> Data?
    func set(_ data: Data?, _ name: String) -> Bool
}

struct KeychainBox: KeptBox {
    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Sprout.kept", kSecAttrAccount as String: name]
    }
    func get(_ name: String) -> Data? {
        var q = query(name); q[kSecReturnData as String] = true
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    func set(_ data: Data?, _ name: String) -> Bool {
        SecItemDelete(query(name) as CFDictionary)
        guard let data else { return true }
        var q = query(name)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly      // never leaves this iPhone
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// One copy of your data that stays on this iPhone when Aeonic is deleted, and comes back when it's installed again.
struct KeptCopy: Sendable {
    struct Info: Codable, Equatable { var savedAt: Date; var transactions: Int; var bytes: Int; var slot: String; var digest: String }
    let box: any KeptBox
    static let key = "keepAfterDelete"
    static var wanted: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static let limit = 8_000_000

    var info: Info? { box.get("info").flatMap { try? JSONDecoder().decode(Info.self, from: $0) } }

    /// Writes next to the last copy and reads it back before letting go of that one, so there's always a good copy.
    @discardableResult func save(_ data: LocalData) -> Bool {
        guard !data.transactions.isEmpty, let plain = try? JSONEncoder().encode(data),
              let small = try? (plain as NSData).compressed(using: .zlib) as Data, small.count < Self.limit else { return false }
        let old = info, slot = old?.slot == "a" ? "b" : "a", digest = Self.digest(small)
        guard box.set(small, slot), let back = box.get(slot), Self.digest(back) == digest,
              let i = try? JSONEncoder().encode(Info(savedAt: Date(), transactions: data.transactions.count, bytes: small.count, slot: slot, digest: digest)),
              box.set(i, "info") else { return false }
        if let old, old.slot != slot { _ = box.set(nil, old.slot) }
        return true
    }

    func load() -> LocalData? {
        guard let i = info, let small = box.get(i.slot), Self.digest(small) == i.digest,
              let plain = try? (small as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(LocalData.self, from: plain)
    }

    func forget() { for n in ["info", "a", "b"] { _ = box.set(nil, n) } }

    private static func digest(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}
