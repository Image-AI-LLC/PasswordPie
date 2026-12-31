import Foundation
import LocalAuthentication
import Security

/// What to show after a biometric prompt. Cancel returns nil so the caller stays quiet.
public enum TouchIDPromptMessage {
    #if os(iOS)
    public static func message(for code: LAError.Code, biometryType: LABiometryType? = nil) -> String? {
        let name = biometryName(for: biometryType ?? currentBiometryType())
        switch code {
        case .userCancel, .appCancel, .systemCancel, .userFallback:
            return nil
        case .biometryLockout:
            return "\(name) is locked. Use the master password."
        case .biometryNotEnrolled:
            return "Set up \(name) in Settings, then try again."
        case .authenticationFailed:
            return "\(name) didn't match."
        default:
            return "\(name) is not available."
        }
    }

    private static func currentBiometryType() -> LABiometryType {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType
    }

    private static func biometryName(for type: LABiometryType) -> String {
        switch type {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Biometrics"
        }
    }
    #else
    public static func message(for code: LAError.Code) -> String? {
        switch code {
        case .userCancel, .appCancel, .systemCancel, .userFallback:
            return nil
        case .biometryLockout:
            return "Touch ID is locked. Use the master password."
        case .biometryNotEnrolled:
            return "Set up Touch ID in System Settings, then try again."
        case .authenticationFailed:
            return "Touch ID didn't match."
        default:
            return "Touch ID is not available."
        }
    }
    #endif
}

/// Decisions for one database's Touch ID flag. The keychain call stays in `TouchIDSecretStore`.
public enum TouchIDEnrollment: Sendable {
    /// Where an in-flight Enable may write after Touch ID returns.
    public enum Commit: Equatable, Sendable {
        /// `showOnCurrentDatabase` is false when the open database changed during the prompt.
        /// The secret still belongs to `account`, the database Enable started on.
        case write(account: String, showOnCurrentDatabase: Bool)
        /// The same file is open, but its master password is no longer the one Enable captured.
        case rejectChangedPassword
    }

    public static func commit(
        capturedAccount: String,
        currentAccount: String,
        capturedSecret: Data,
        currentSecret: Data
    ) -> Commit {
        if currentAccount == capturedAccount, !currentSecret.isEmpty, currentSecret != capturedSecret {
            return .rejectChangedPassword
        }
        return .write(account: capturedAccount, showOnCurrentDatabase: currentAccount == capturedAccount)
    }

    /// The enable flag and the 7-day stamp stay until the secret is actually gone.
    public static func keepsPersistedFlag(deleteStatus: OSStatus) -> Bool {
        deleteStatus != errSecSuccess
    }

    /// Whether the lock screen may offer Touch ID for a database whose window is still open.
    public enum Offer: Equatable, Sendable {
        case available
        case noHardware
        case missingSecret
        case unreadable
    }

    public static func offer(hardware: Bool, probe: OSStatus) -> Offer {
        if !hardware { return .noHardware }
        if probe == errSecSuccess { return .available }
        #if os(iOS)
        if probe == errSecInteractionNotAllowed { return .available }
        #endif
        if probe == errSecItemNotFound { return .missingSecret }
        return .unreadable
    }

    /// A master-password unlock refreshes the saved secret. Only a successful save
    /// extends the 7-day window and clears the stale mark. A failure must not keep
    /// offering the password this unlock could not store.
    public enum Refresh: Equatable, Sendable {
        case refreshed
        case stale(OSStatus)
    }

    public static func refreshAfterMasterUnlock(saveStatus: OSStatus) -> Refresh {
        saveStatus == errSecSuccess ? .refreshed : .stale(saveStatus)
    }
}

/// Whether another file's saved secret may enter the merged list.
/// Each file keeps its own 7-day window. An expired secret is deleted, same as the current file.
public enum RememberedFile {
    public enum Access: Equatable, Sendable {
        /// `stampNow` is true when the secret predates the window and the window starts on this read.
        case load(stampNow: Bool)
        case skip
        case expire
    }

    public static func access(enabled: Bool, stale: Bool, unlockedAt: Date?, now: Date) -> Access {
        guard enabled, !stale else { return .skip }
        guard let unlockedAt else { return .load(stampNow: true) }
        return TouchIDWindow.isValid(unlockedAt: unlockedAt, now: now) ? .load(stampNow: false) : .expire
    }
}

#if os(macOS)
/// Login-keychain copy of one database's master password.
///
/// Biometric keychain access control (`kSecAccessControlBiometryCurrentSet`) returns
/// errSecMissingEntitlement (-34018) here: it requires the data-protection keychain,
/// which requires a provisioning profile. Callers must run Touch ID themselves, then
/// read this item. The item follows the app's signing identity, so later builds can
/// read and replace it only when they are signed with the same certificate.
/// Delete stays owned by the binary that created the item; a later build clears the
/// secret by replacing it.
public struct TouchIDSecretStore: Sendable {
    public let service: String

    public init(service: String = AppNamespace.id) {
        self.service = service
    }

    public func save(secret: Data, account: String) -> OSStatus {
        guard !secret.isEmpty else { return errSecParam }
        return withoutKeychainUI {
            let added = SecItemAdd(addQuery(secret: secret, account: account) as CFDictionary, nil)
            if added == errSecSuccess { return added }
            guard added == errSecDuplicateItem else { return added }
            let attrs = [kSecValueData as String: secret]
            return SecItemUpdate(lookup(account) as CFDictionary, attrs as CFDictionary)
        }
    }

    /// `errSecSuccess` when the secret is gone, including when it was already absent.
    public func delete(account: String) -> OSStatus {
        withoutKeychainUI {
            let deleted = SecItemDelete(lookup(account) as CFDictionary)
            if deleted == errSecSuccess || deleted == errSecItemNotFound { return errSecSuccess }
            let attrs = [kSecValueData as String: Data()]
            let updated = SecItemUpdate(lookup(account) as CFDictionary, attrs as CFDictionary)
            return updated == errSecSuccess ? errSecSuccess : deleted
        }
    }

    /// Whether a non-empty secret is stored. Does not return the secret.
    /// Reading the bytes is required: a blanked item (the delete fallback) must count as missing,
    /// and an existence-only query would still report that item as present.
    public func probe(account: String) -> OSStatus {
        load(account: account).status
    }

    public func load(account: String) -> (status: OSStatus, secret: Data?) {
        withoutKeychainUI {
            var query = lookup(account)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            guard status == errSecSuccess, let secret = item as? Data, !secret.isEmpty else {
                if status == errSecSuccess { return (errSecItemNotFound, nil) }
                return (status, nil)
            }
            return (status, secret)
        }
    }

    private func lookup(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func addQuery(secret: Data, account: String) -> [String: Any] {
        var query = lookup(account)
        query[kSecAttrLabel as String] = "PasswordPie"
        query[kSecValueData as String] = secret
        return query
    }

    /// Legacy keychain items ignore `kSecUseAuthenticationUI` and would otherwise
    /// raise a dialog when this build is not the item's owner.
    private func withoutKeychainUI<T>(_ body: () -> T) -> T {
        Self.setKeychainUserInteractionAllowed(false)
        defer { Self.setKeychainUserInteractionAllowed(true) }
        return body()
    }

    /// `SecKeychainSetUserInteractionAllowed` is deprecated with no replacement for legacy items,
    /// so it is resolved at runtime instead of called directly (which would warn at build time).
    /// If the symbol is ever removed, this becomes a no-op.
    private static let keychainInteractionSetter: (@convention(c) (DarwinBoolean) -> OSStatus)? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        guard let symbol = dlsym(rtldDefault, "SecKeychainSetUserInteractionAllowed") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (DarwinBoolean) -> OSStatus).self)
    }()

    private static func setKeychainUserInteractionAllowed(_ allowed: Bool) {
        _ = keychainInteractionSetter?(DarwinBoolean(allowed))
    }
}
#elseif os(iOS)
/// Data Protection Keychain copy of one database's secret (master password, Quick AutoFill key, or remembered key file).
///
/// Uses `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and optional shared `accessGroup` so the main app and AutoFill
/// extension can share secrets safely. Biometric items use either `.biometryCurrentSet` (no passcode fallback) or
/// `.userPresence` (biometry or device passcode fallback). Each `accessPolicy` occupies its own Keychain `kSecAttrService`
/// scope so a weaker item is never returned by a stricter store; callers switching policies must delete from the old
/// policy's store if they want the previous copy removed.
public struct TouchIDSecretStore: Sendable {
    public enum BiometricAccessPolicy: Equatable, Sendable {
        /// No `SecAccessControl` flag on the item itself; caller gates access or stores non-biometric shared items.
        case none
        /// Requires current enrolled biometry (`SecAccessControlCreateFlags.biometryCurrentSet`). No passcode fallback.
        case biometryCurrentSet
        /// Requires biometry or device passcode (`SecAccessControlCreateFlags.userPresence`).
        case userPresence

        var flags: SecAccessControlCreateFlags? {
            switch self {
            case .none: return nil
            case .biometryCurrentSet: return .biometryCurrentSet
            case .userPresence: return .userPresence
            }
        }
    }

    public let service: String
    public let accessGroup: String?
    public let accessPolicy: BiometricAccessPolicy

    public init(
        service: String = AppNamespace.id,
        accessGroup: String? = nil,
        accessPolicy: BiometricAccessPolicy = .none
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.accessPolicy = accessPolicy
    }

    public func save(secret: Data, account: String) -> OSStatus {
        guard !secret.isEmpty else { return errSecParam }
        let scope = lookup(account)
        guard scope.status == errSecSuccess, var query = scope.query else {
            return scope.status
        }
        query[kSecAttrLabel as String] = "PasswordPie"
        query[kSecValueData as String] = secret

        if let flags = accessPolicy.flags {
            guard let accessControl = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                flags,
                nil
            ) else {
                return errSecParam
            }
            query[kSecAttrAccessControl as String] = accessControl
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }

        let added = SecItemAdd(query as CFDictionary, nil)
        if added == errSecSuccess { return added }
        guard added == errSecDuplicateItem else { return added }

        // Never update a biometric/ACL-protected item or downgrade an existing policy silently.
        guard accessPolicy == .none else { return errSecDuplicateItem }
        guard let existingQuery = scope.query else { return errSecParam }
        let context = LAContext()
        context.interactionNotAllowed = true
        var attrQuery = existingQuery
        attrQuery[kSecReturnAttributes as String] = true
        attrQuery[kSecReturnData as String] = true
        attrQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        attrQuery[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let attrStatus = SecItemCopyMatching(attrQuery as CFDictionary, &item)
        guard attrStatus == errSecSuccess,
              let attrs = item as? [String: Any],
              (attrs[kSecAttrAccessible as String] as? String) == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String) else {
            return errSecDuplicateItem
        }
        let updateAttrs = [kSecValueData as String: secret]
        return SecItemUpdate(existingQuery as CFDictionary, updateAttrs as CFDictionary)
    }

    /// `errSecSuccess` when the secret is gone, including when it was already absent.
    public func delete(account: String) -> OSStatus {
        let scope = lookup(account)
        guard scope.status == errSecSuccess, let query = scope.query else {
            return scope.status
        }
        let deleted = SecItemDelete(query as CFDictionary)
        return (deleted == errSecSuccess || deleted == errSecItemNotFound) ? errSecSuccess : deleted
    }

    /// Checks whether a secret exists without displaying authentication UI.
    /// For `.none` items, reads the bytes so a blanked item counts as missing.
    /// For biometric-protected items, `errSecInteractionNotAllowed` indicates the item exists and requires auth.
    public func probe(account: String) -> OSStatus {
        let context = LAContext()
        context.interactionNotAllowed = true
        return load(account: account, context: context).status
    }

    public func load(account: String) -> (status: OSStatus, secret: Data?) {
        load(account: account, context: nil)
    }

    public func load(account: String, context: LAContext?) -> (status: OSStatus, secret: Data?) {
        let scope = lookup(account)
        guard scope.status == errSecSuccess, var query = scope.query else {
            return (scope.status, nil)
        }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context {
            query[kSecUseAuthenticationContext as String] = context
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let secret = item as? Data, !secret.isEmpty else {
            if status == errSecSuccess { return (errSecItemNotFound, nil) }
            return (status, nil)
        }
        return (status, secret)
    }

    /// Saves a `RememberedKeyFile` in this keychain store (typically initialized with the shared access group and `.none` policy).
    @discardableResult
    public func save(keyFile: RememberedKeyFile, account: String) -> OSStatus {
        save(secret: keyFile.encoded, account: account)
    }

    /// Loads and decodes a `RememberedKeyFile` from this keychain store.
    public func loadKeyFile(account: String, context: LAContext? = nil) -> (status: OSStatus, keyFile: RememberedKeyFile?) {
        let result = load(account: account, context: context)
        guard result.status == errSecSuccess, let data = result.secret else {
            return (result.status, nil)
        }
        guard let keyFile = RememberedKeyFile(stored: data) else {
            return (errSecDecode, nil)
        }
        return (errSecSuccess, keyFile)
    }

    private var keychainService: String {
        switch accessPolicy {
        case .none:
            return service
        case .biometryCurrentSet:
            return "\(service).biometry-current-set"
        case .userPresence:
            return "\(service).user-presence"
        }
    }

    private func lookup(_ account: String) -> (status: OSStatus, query: [String: Any]?) {
        let resolvedGroup = resolveAccessGroup()
        guard resolvedGroup.status == errSecSuccess, let group = resolvedGroup.group, !group.isEmpty else {
            return (resolvedGroup.status == errSecSuccess ? errSecParam : resolvedGroup.status, nil)
        }
        return (errSecSuccess, [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: group
        ])
    }

    private func resolveAccessGroup() -> (status: OSStatus, group: String?) {
        if let accessGroup {
            // An explicit empty string must fail closed rather than omitting kSecAttrAccessGroup.
            return accessGroup.isEmpty ? (errSecParam, nil) : (errSecSuccess, accessGroup)
        }
        return Self.resolveDefaultAccessGroup()
    }

    private static let defaultAccessGroupLock = NSLock()
    private static var cachedDefaultAccessGroup: String?

    /// Resolves the app's default Data Protection Keychain access group so `SecItemCopyMatching`, `SecItemUpdate`,
    /// and `SecItemDelete` never widen across unrelated entitled groups when `accessGroup` is nil.
    private static func resolveDefaultAccessGroup() -> (status: OSStatus, group: String?) {
        defaultAccessGroupLock.lock()
        defer { defaultAccessGroupLock.unlock() }
        if let cachedDefaultAccessGroup {
            return (errSecSuccess, cachedDefaultAccessGroup)
        }
        let probeService = "\(AppNamespace.id).access-group-probe"
        let probeAccount = UUID().uuidString
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: probeService,
            kSecAttrAccount as String: probeAccount
        ]
        var addQuery = baseQuery
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        addQuery[kSecValueData as String] = Data([0])
        addQuery[kSecReturnAttributes as String] = true

        var result: CFTypeRef?
        let status = SecItemAdd(addQuery as CFDictionary, &result)
        let group = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String
        if status == errSecSuccess {
            var deleteQuery = baseQuery
            if let group, !group.isEmpty {
                deleteQuery[kSecAttrAccessGroup as String] = group
            }
            _ = SecItemDelete(deleteQuery as CFDictionary)
        }
        guard status == errSecSuccess, let group, !group.isEmpty else {
            return (status == errSecSuccess ? errSecParam : status, nil)
        }
        cachedDefaultAccessGroup = group
        return (errSecSuccess, group)
    }
}
#endif
