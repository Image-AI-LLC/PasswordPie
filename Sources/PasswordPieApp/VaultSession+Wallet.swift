import Foundation
import PasswordPieCore

extension VaultSession {
    /// Commit only against the same file and version that the editor displayed. In particular a
    /// stale editor cannot undo an intervening pause or replace a newly re-encrypted key.
    func saveWallet(_ entry: VaultEntry, replacing original: VaultEntry?, in path: String, bindingPassword: String?,
                    verified: Bool = false, stillValid: @escaping @MainActor () -> Bool = { true },
                    then done: @escaping (String?) -> Void) {
        let stale = "This wallet or its database changed. Reopen it and try again."
        let generation = catalogGeneration
        func current() -> Bool {
            generation == catalogGeneration && !locked && storedEntry(entry.id) == original &&
                (listPaths[entry.id] ?? databaseURL.path) == path && stillValid()
        }
        guard current(), !entry.trashed, let wallet = try? CryptoWallet(entry: entry) else { return done(stale) }
        if let original, (try? CryptoWallet(entry: original).address) != wallet.address { return done(stale) }
        #if PP_DIRECT
        guard let service = walletService, service.beginChange(wallet.address) else {
            return done("Wallet signing is unavailable or busy.")
        }
        let store = service.store
        var installBinding: (@MainActor () throws -> Void)?
        if original == nil || verified || bindingPassword != nil {
            do { try service.enroll(wallet.address) }
            catch {
                service.endChange(wallet.address)
                return done("Couldn’t open the local signing ledger. Check this Mac’s storage.")
            }
        }
        #endif
        func finish(_ savedPath: String?) {
            #if PP_DIRECT
            if generation == self.catalogGeneration { service.endChange(wallet.address) }
            #endif
            guard let savedPath else { return done("Couldn’t save this wallet. Reopen the database and try again.") }
            // A successful file write can still have merged a different key or a stricter policy.
            // Check the republished catalog, not the draft, before reporting success or binding.
            guard generation == self.catalogGeneration, !self.locked, self.listPaths[entry.id] == savedPath,
                  let stored = self.storedEntry(entry.id), !stored.trashed, stored.title == entry.title,
                  let actual = try? CryptoWallet(entry: stored), actual == wallet,
                  stored.value(for: CryptoWallet.keystoreKey).utf8.elementsEqual(entry.value(for: CryptoWallet.keystoreKey).utf8) else {
                #if PP_DIRECT
                if let original { store?.revoke(original) }
                #endif
                return done("Wallet conflict: the saved key or signing settings differ. Reopen the wallet to review them.")
            }
            #if PP_DIRECT
            if let installBinding {
                guard stillValid() else { return done(stale) }
                do { try installBinding() }
                catch { return done("Wallet saved, but quick signing couldn’t be enabled. Reopen the wallet and try again.") }
            }
            #endif
            done(nil)
        }
        func write() {
            #if PP_DIRECT
            if let original, wallet.paused || !wallet.quickSign || original.value(for: CryptoWallet.keystoreKey) != entry.value(for: CryptoWallet.keystoreKey) {
                store?.revoke(original)
            }
            #endif
            writeWallet(entry, replacing: original, in: path, then: finish)
        }
        #if PP_DIRECT
        if let password = bindingPassword {
            Task {
                do {
                    guard let store, wallet.quickSign, !wallet.paused else { throw WalletQuickSignStore.Problem.unavailable }
                    installBinding = try await store.prepare(address: wallet.address, keystore: entry.value(for: CryptoWallet.keystoreKey),
                                                              password: password, stillValid: current)
                    write()
                } catch {
                    if generation == self.catalogGeneration { service.endChange(wallet.address) }
                    done(current() ? "Couldn’t set up quick signing. Check storage or turn off quick signing." : stale)
                }
            }
            return
        }
        #endif
        write()
    }

    func trashWallet(_ entry: VaultEntry, then done: @escaping (Bool) -> Void) {
        guard !locked, CryptoWallet.isWallet(entry), storedEntry(entry.id) == entry else { return done(false) }
        let generation = catalogGeneration
        #if PP_DIRECT
        let address = entry.value(for: CryptoWallet.addressKey)
        guard walletService?.beginChange(address) != false else { return done(false) }
        walletService?.store?.revoke(entry)
        let finish: (Bool) -> Void = { [weak self] saved in
            guard let self else { return done(false) }
            if generation == self.catalogGeneration { self.walletService?.endChange(address) }
            let trashed = saved && generation == self.catalogGeneration && !self.locked
                && (self.storedEntry(entry.id)?.trashed ?? true)
            done(trashed)
        }
        #else
        let finish: (Bool) -> Void = { [weak self] saved in
            guard let self else { return done(false) }
            let trashed = saved && generation == self.catalogGeneration && !self.locked
                && (self.storedEntry(entry.id)?.trashed ?? true)
            done(trashed)
        }
        #endif
        changeEntry(entry.id, { current in
            guard current == entry else { return false }
            current.trashed = true
            return true
        }, then: finish)
    }

    #if PP_DIRECT
    @discardableResult
    func setWalletPaused(_ paused: Bool, entry: VaultEntry, password: String,
                         then done: @escaping (String?) -> Void) -> Task<Void, Never>? {
        let stale = "Reopen the wallet and try again."
        guard !locked, var wallet = try? CryptoWallet(entry: entry), let path = listPaths[entry.id],
              storedEntry(entry.id) == entry, wallet.paused != paused else { done(stale); return nil }
        let json = entry.value(for: CryptoWallet.keystoreKey)
        var copy = entry
        wallet.paused = paused
        wallet.quickSign = false
        wallet.write(into: &copy, keystore: json)
        if paused {
            saveWallet(copy, replacing: entry, in: path, bindingPassword: nil, then: done)
            return nil
        }
        let generation = catalogGeneration
        return Task {
            guard (try? await WalletKeyBuffer.open(json, password, wallet.address)) != nil else {
                return done("Incorrect wallet master password.")
            }
            guard !Task.isCancelled, generation == catalogGeneration else { return done(stale) }
            saveWallet(copy, replacing: entry, in: path, bindingPassword: nil, verified: true, then: done)
        }
    }
    #endif
}
