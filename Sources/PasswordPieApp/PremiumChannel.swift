import Foundation
import PasswordPieCore

#if PP_DIRECT
typealias PremiumStore = DirectPremiumStore
#else
typealias PremiumStore = AppStorePremiumStore
#endif

/// Which `PremiumStore` this build's channel uses. Chosen at compile time, like everything else in docs/CHANNELS.md.
enum PremiumChannel {
    /// The store the app runs on, for `appHasPremium()`.
    @MainActor static weak var live: PremiumStore?

    /// Where Premium's tokens are kept. A debug build keeps its own, apart from the installed app's.
    static var keychainService: String {
        #if DEBUG
        "\(AppNamespace.id).account.dev"
        #else
        "\(AppNamespace.id).account"
        #endif
    }

    #if PP_DIRECT
    @MainActor
    static func makeStore(secrets: SecretStore? = nil) -> PremiumStore {
        let store = PremiumStore(
            secrets: secrets ?? KeychainSecrets(service: keychainService),
            verifyActivation: { EntitlementToken.verifyActivation($0, now: $1) }
        )
        if live == nil { live = store }
        return store
    }
    #else
    @MainActor
    static func makeStore(secrets: SecretStore? = nil) -> PremiumStore {
        var backend: PremiumBackend = StoreKitPremiumBackend()
        #if DEBUG
        if let preview = PremiumPreviewBackend.fromEnvironment() { backend = preview }
        #endif
        let store = PremiumStore(
            backend: backend,
            secrets: secrets ?? KeychainSecrets(service: keychainService),
            verify: { EntitlementToken.verifyActivation($0, now: $1) }
        )
        if live == nil { live = store }
        return store
    }
    #endif
}

/// **The seam that checks whether this Mac has Premium of its own** (used in the direct channel for AI agent standing
/// permissions longer than a single session: `8h` / `7d` / `30d`).
@MainActor
func appHasPremium() -> Bool {
    #if PP_DIRECT
    PremiumChannel.live?.ownPremium ?? false
    #else
    PremiumChannel.live?.hasPremium ?? false
    #endif
}

/// Whether a two-step code may go to the browser: always true, because two-step codes are free in both channels
/// (Safari and Chrome). Kept as a function so callers and tests preserve the boundary.
@MainActor
func browserCodeAllowed(appPremium: @MainActor () -> Bool = appHasPremium) -> Bool {
    _ = appPremium
    return true
}
