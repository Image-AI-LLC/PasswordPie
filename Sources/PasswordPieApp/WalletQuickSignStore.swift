#if PP_DIRECT
import CryptoKit
import Foundation
import LocalAuthentication
import PasswordPieCore
import Security

@MainActor
protocol WalletBindingBacking: AnyObject {
    func save(_ value: Data, account: String) throws
    func load(_ account: String) throws -> Data
    func delete(_ account: String) throws
}

/// Only a random wrapping key lives in the login Keychain. Neither the wallet password nor the
/// unwrapped signing key is a Keychain password. The sealed copy lives on this Mac, not in KDBX.
@MainActor
final class WalletQuickSignStore: WalletQuickSignBinding {
    enum Problem: Error { case unavailable, wrongWallet }
    private let folder: URL
    private let backing: WalletBindingBacking
    private var revoked = Set<String>()

    init(folder: URL, backing: WalletBindingBacking) {
        self.folder = folder
        self.backing = backing
    }

    static func live(beside ledger: URL) -> WalletQuickSignStore? {
        #if DEBUG
        guard !ChromeSnapshotSource.inTestProcess else { return nil }
        #endif
        let directory = ledger.deletingLastPathComponent().appendingPathComponent(AppNamespace.id + ".wallet-bindings")
        return WalletQuickSignStore(folder: directory, backing: WalletKeychain())
    }

    private func account(_ address: String, _ keystore: String) -> String {
        let digest = SHA256.hash(data: Data(keystore.utf8))
        return address.lowercased() + "-" + Data(digest).ethereumHex
    }

    /// A policy/display check never asks the Keychain for decryption material. A missing Keychain
    /// item when the owner actually confirms falls back to the wallet password, never to a cached key.
    func available(address: String, keystore: String) -> Bool {
        guard EthereumAddress.isValid(address) else { return false }
        let id = account(address, keystore)
        return !revoked.contains(id) && FileManager.default.fileExists(atPath: folder.appendingPathComponent(id).path)
    }

    /// Verify and seal before the database write. Only install the binding once the saved
    /// wallet is known to match the owner's edit, including any merge with the file on disk.
    func prepare(address: String, keystore: String, password: String,
                 stillValid: @MainActor () -> Bool = { true }) async throws -> @MainActor () throws -> Void {
        let id = account(address, keystore)
        let (box, wrap) = try await Task.detached(priority: .userInitiated) { () throws -> (Data, SymmetricKey) in
            var key = try Web3Keystore.decrypt(json: keystore, password: password)
            defer { Secp256k1.wipe(&key) }
            guard try Secp256k1.address(privateKey: key) == address else { throw Problem.wrongWallet }
            let wrap = SymmetricKey(size: .bits256)
            guard let box = try AES.GCM.seal(key, using: wrap, authenticating: Data(id.utf8)).combined else {
                throw Problem.unavailable
            }
            return (box, wrap)
        }.value
        // The editor or unlocked session can disappear while deriving the key.
        guard !Task.isCancelled, stillValid() else { throw Problem.unavailable }
        return { try self.install(box, wrappedBy: wrap, account: id) }
    }

    private func install(_ box: Data, wrappedBy wrap: SymmetricKey, account id: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var bytes = wrap.withUnsafeBytes { Data($0) }
        defer { Secp256k1.wipe(&bytes) }
        try backing.save(bytes, account: id)
        do {
            try box.write(to: folder.appendingPathComponent(id), options: .atomic)
            revoked.remove(id)
        } catch {
            try? backing.delete(id)
            throw error
        }
    }

    /// Called only after fresh owner confirmation of a specific, still-eligible transaction.
    func privateKey(address: String, keystore: String) throws -> Data {
        guard available(address: address, keystore: keystore) else { throw Problem.unavailable }
        let id = account(address, keystore)
        let sealed = try Data(contentsOf: folder.appendingPathComponent(id))
        guard sealed.count == 60 else { throw Problem.unavailable }
        var bytes = try backing.load(id)
        defer { Secp256k1.wipe(&bytes) }
        guard bytes.count == 32 else { throw Problem.unavailable }
        var key = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: bytes), authenticating: Data(id.utf8))
        guard (try? Secp256k1.address(privateKey: key)) == address else {
            Secp256k1.wipe(&key)
            throw Problem.wrongWallet
        }
        return key
    }

    func revoke(_ entry: VaultEntry) {
        guard let wallet = try? CryptoWallet(entry: entry) else { return }
        let id = account(wallet.address, entry.value(for: CryptoWallet.keystoreKey))
        revoked.insert(id)
        // Either deletion renders the other half useless. Try both even on failure.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id))
        try? backing.delete(id)
    }
}

@MainActor
private final class WalletKeychain: WalletBindingBacking {
    private func lookup(_ id: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppNamespace.id + ".wallet-quick-sign",
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: context
        ]
    }

    func save(_ value: Data, account: String) throws {
        var query = lookup(account)
        query[kSecValueData as String] = value
        query[kSecAttrLabel as String] = "PasswordPie · Wallet Quick Sign"
        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(lookup(account) as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        }
        guard status == errSecSuccess else { throw WalletQuickSignStore.Problem.unavailable }
    }

    func load(_ account: String) throws -> Data {
        var query = lookup(account)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let bytes = value as? Data else {
            throw WalletQuickSignStore.Problem.unavailable
        }
        return bytes
    }

    func delete(_ account: String) throws {
        let query = lookup(account) as CFDictionary
        let status = SecItemDelete(query)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        // An older build may own deletion while still allowing an update.
        guard SecItemUpdate(query, [kSecValueData as String: Data()] as CFDictionary) == errSecSuccess else {
            throw WalletQuickSignStore.Problem.unavailable
        }
    }
}
#endif
