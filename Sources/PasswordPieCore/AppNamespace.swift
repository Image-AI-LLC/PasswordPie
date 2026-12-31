import Foundation

/// The reverse-DNS namespace every PasswordPie identifier lives in: the bundle IDs, the App Group, the keychain services,
/// the in-app purchases. `com.passwordpie` since 2026-11-13; the direct build v0.1.0 shipped as `legacyID`.
public enum AppNamespace {
    /// The released app's, direct or App Store. App Store Connect's product IDs are in it whatever the build.
    public static let release = "com.passwordpie"
    /// PasswordPie Dev's, the app `make install` builds (`PP_DEV_EXTENSION`): its own preferences, keychain services and
    /// caches beside the released app's (docs/CHANNELS.md, "Your own build").
    public static let development = "com.passwordpie.dev"
    /// This build's, and the other of the two apps. `make install` writes the same ID into the bundle (`DEV_ID` in the
    /// Makefile).
    #if PP_DEV_EXTENSION
    public static let id = development
    public static let otherID = release
    public static let otherName = releaseName
    #else
    public static let id = release
    public static let otherID = development
    public static let otherName = developmentName
    #endif
    public static let releaseName = "PasswordPie"
    /// `DEV_NAME` in the Makefile, which `make install` writes into the bundle.
    public static let developmentName = "PasswordPie Dev"
    /// Team ID shared across macOS and iOS entitlements.
    public static let teamID = "2S468LUF8V"
    /// App Group identifier on iOS (`group.<id>`).
    public static let iOSAppGroupID = "group.\(id)"
    /// App Group identifier on macOS (`<team-id>.<release>`), matching `Entitlements/*.entitlements` and `BridgeConstants.appGroup`.
    public static let macOSAppGroupID = "\(teamID).\(release)"
    /// Platform-appropriate App Group identifier for this build.
    #if os(iOS)
    public static let appGroupID = iOSAppGroupID
    #else
    public static let appGroupID = macOSAppGroupID
    #endif
    /// Suffix for the shared Data Protection Keychain access group (`<AppIdentifierPrefix><sharedKeychainSuffix>`).
    public static let sharedKeychainSuffix = "\(id).shared"
    /// Full shared keychain access group identifier for a team prefix (e.g. `"2S468LUF8V."` or `"2S468LUF8V"`).
    public static func keychainAccessGroup(teamPrefix: String = "\(teamID).") -> String {
        let prefix = teamPrefix.hasSuffix(".") ? teamPrefix : "\(teamPrefix)."
        return "\(prefix)\(sharedKeychainSuffix)"
    }

    /// The name this copy shows for itself (its menus, About, the windows that ask something): PasswordPie Dev when its
    /// bundle is named so, PasswordPie otherwise. From the bundle and not from the build flag, so the name on screen is
    /// the one Finder and System Settings show, and a copy of the `make install` build renamed PasswordPie (the store
    /// video's, extension/store/video/README.md) looks like the release.
    public static func appName(bundleName: String?) -> String {
        bundleName == developmentName ? developmentName : releaseName
    }

    public static let appName = appName(bundleName: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
    /// Read once, by `LegacyMigration`, on the first launch after an upgrade. Nothing else may use it.
    public static let legacyID = "com.oldcai.passwordpie"

    /// The name an earlier build used for `name` (`com.passwordpie.keyfile` → its `legacyID` twin). Nil outside the
    /// released app's namespace, and for PasswordPie Dev's names, which begin the same way and never had an earlier one.
    public static func legacyName(for name: String) -> String? {
        if name == release { return legacyID }
        guard name != development, !name.hasPrefix(development + ".") else { return nil }
        guard name.hasPrefix(release + ".") else { return nil }
        return legacyID + name.dropFirst(release.count)
    }
}
