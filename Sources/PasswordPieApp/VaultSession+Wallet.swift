import Foundation
import PasswordPieCore

extension CryptoWallet {
    /// Password-only actions never use a database unlock or a local signing binding.
    func accepts(password: String, in entry: VaultEntry) -> Bool {
        guard !password.isEmpty, var key = try? Web3Keystore.decrypt(json: entry.value(for: Self.keystoreKey), password: password) else {
            return false
        }
        defer { Secp256k1.wipe(&key) }
        return (try? Secp256k1.address(privateKey: key)) == address
    }
}

extension VaultSession {
    /// Commit only against the same file and version that the editor displayed. In particular a
    /// stale editor cannot undo an intervening pause or replace a newly re-encrypted key.
    func saveWallet(_ entry: VaultEntry, replacing original: VaultEntry?, in path: String, bindingPassword: String?,
                    then done: @escaping (String?) -> Void) {
        let stale = "This wallet or its database changed. Reopen it and try again."
        guard !locked, !entry.trashed, let wallet = try? CryptoWallet(entry: entry),
              storedEntry(entry.id) == original, (listPaths[entry.id] ?? databaseURL.path) == path else { return done(stale) }
        if let original, (try? CryptoWallet(entry: original).address) != wallet.address { return done(stale) }
        #if PP_DIRECT
        let service = walletService
        let store = service?.store
        guard service?.beginChange(wallet.address) == true else { return done("Wallet signing is unavailable or busy.") }
        do {
            if original == nil || bindingPassword != nil {
                guard let ledger = service?.ledger else { throw WalletQuickSignStore.Problem.unavailable }
                try FileManager.default.createDirectory(at: ledger.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try ledger.enroll(address: wallet.address)
            }
            if let password = bindingPassword {
                guard let store, wallet.quickSign, !wallet.paused else { throw WalletQuickSignStore.Problem.unavailable }
                try store.enable(address: wallet.address, keystore: entry.value(for: CryptoWallet.keystoreKey), password: password)
            }
        } catch {
            service?.endChange(wallet.address)
            return done("Couldn’t set up local signing. Check storage or turn off quick signing.")
        }
        if let original, wallet.paused || !wallet.quickSign || original.value(for: CryptoWallet.keystoreKey) != entry.value(for: CryptoWallet.keystoreKey) {
            store?.revoke(original)
        }
        #endif
        func finish(_ saved: Bool) {
            #if PP_DIRECT
            if !saved, bindingPassword != nil { store?.revoke(entry) }
            service?.endChange(wallet.address)
            #endif
            done(saved ? nil : "Couldn’t save this wallet. Reopen the database and try again.")
        }
        if let original {
            changeEntry(entry.id, { [weak self] current in
                guard self?.listPaths[entry.id] == path, current == original else { return false }
                current = entry
                return true
            }, then: finish)
        } else {
            appendWallet(entry, to: path, then: finish)
        }
    }

    func trashWallet(_ entry: VaultEntry, then done: @escaping (Bool) -> Void) {
        guard !locked, CryptoWallet.isWallet(entry), storedEntry(entry.id) == entry else { return done(false) }
        #if PP_DIRECT
        let address = entry.value(for: CryptoWallet.addressKey)
        guard walletService?.beginChange(address) != false else { return done(false) }
        walletService?.store?.revoke(entry)
        let finish: (Bool) -> Void = { [weak self] saved in
            self?.walletService?.endChange(address)
            done(saved)
        }
        #else
        let finish = done
        #endif
        changeEntry(entry.id, { current in
            guard current == entry else { return false }
            current.trashed = true
            return true
        }, then: finish)
    }

    #if PP_DIRECT
    func setWalletPaused(_ paused: Bool, entry: VaultEntry, password: String, then done: @escaping (String?) -> Void) {
        guard !locked, var wallet = try? CryptoWallet(entry: entry), let path = listPaths[entry.id],
              wallet.paused != paused else { return done("Reopen the wallet and try again.") }
        guard paused || wallet.accepts(password: password, in: entry) else { return done("Incorrect wallet master password.") }
        var copy = entry
        wallet.paused = paused
        wallet.quickSign = false
        wallet.write(into: &copy, keystore: entry.value(for: CryptoWallet.keystoreKey))
        saveWallet(copy, replacing: entry, in: path, bindingPassword: nil, then: done)
    }
    #endif
}
