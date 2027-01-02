// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// Two release channels come from one source tree. The default build is the direct (Developer ID) channel and
/// compiles PP_DIRECT code, such as reading Chrome's password store. `PP_MAS=1` builds the App Store channel without it,
/// so that code is not in the store binary at all.
let storeBuild = ProcessInfo.processInfo.environment["PP_MAS"] == "1"
let channelSettings: [SwiftSetting] = storeBuild ? [] : [.define("PP_DIRECT", .when(platforms: [.macOS]))]
/// The App Store app links nothing of the updater: the App Store updates it.
let updateLibrary: [Target.Dependency] = storeBuild ? [] : ["PasswordPieUpdate"]
/// Agent access (docs/AGENTS.md) is direct channel only: the App Store app links none of it.
let agentLibrary: [Target.Dependency] = storeBuild ? [] : ["PasswordPieAgent"]

let package = Package(
    name: "PasswordPie",
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [
        .library(name: "PasswordPieCore", targets: ["PasswordPieCore"]),
        .executable(name: "PasswordPie", targets: ["PasswordPie"]),
        .executable(name: "PasswordPieAutoFill", targets: ["PasswordPieAutoFill"]),
        .executable(name: "PasswordPieSafari", targets: ["PasswordPieSafari"]),
        .executable(name: "PasswordPieBrowserHost", targets: ["PasswordPieBrowserHost"]),
        .executable(name: "PasswordPieUpdater", targets: ["PasswordPieUpdater"]),
        .executable(name: "PasswordPieCLI", targets: ["PasswordPieCLI"])
    ].filter { !storeBuild || $0.name != "PasswordPieCLI" },
    targets: [
        .target(
            name: "CArgon2",
            path: "Sources/CArgon2",
            exclude: ["LICENSE"],
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-O3"])],
            linkerSettings: [
                .linkedLibrary("pthread")
            ]
        ),
        .target(
            name: "PasswordPieCore",
            dependencies: ["CArgon2"],
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings,
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("xml2"),
                .linkedLibrary("sqlite3", .when(platforms: [.macOS])),
                .linkedFramework("Security"),
                .linkedFramework("LocalAuthentication")
            ]
        ),
        // The socket, framing and peer check shared by the app, the Safari extension and the Chrome host. Foundation, Security, and
        // AppKit for starting the app (`AppLaunch`).
        // `KernelCode` (the kernel's own word on a running browser, `csops`) is PP_DIRECT only: the App Store build has no
        // Chrome host and none of it.
        .target(
            name: "PasswordPieBridge",
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings,
            linkerSettings: [.linkedFramework("Security")]
        ),
        // What an update is and whether one may be installed: versions, GitHub's release answer, the signature policy, the
        // swap. Foundation and Security only, and no networking API: the app links it for the schedule and the outcome.
        .target(
            name: "PasswordPieUpdate",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Security")]
        ),
        // The updater (Contents/MacOS/PasswordPieUpdater), the only code here that opens a network connection. Direct
        // channel only: `make mas-dev` does not put it in the bundle. It links none of the database code.
        .executableTarget(
            name: "PasswordPieUpdater",
            dependencies: ["PasswordPieUpdate"],
            path: "Sources/PasswordPieUpdater",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Agent access: the messages on agent.sock, references and .env.pp, the caller walk, the broker, the activity log
        // and output masking. Shared by the app (direct channel only) and the command-line tool. Foundation, Darwin and
        // Security; no networking API.
        .target(
            name: "PasswordPieAgent",
            dependencies: ["PasswordPieBridge"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Security")]
        ),
        // The `passwordpie` command-line tool (Contents/Helpers/passwordpie). Direct channel only: `make mas-dev` does not
        // put it in the bundle. It links none of the database code and holds no vault.
        .executableTarget(
            name: "PasswordPieCLI",
            dependencies: ["PasswordPieAgent", "PasswordPieBridge"],
            path: "Sources/PasswordPieCLI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "PasswordPie",
            dependencies: ["PasswordPieCore", "PasswordPieBridge"] + updateLibrary + agentLibrary,
            path: "Sources/PasswordPieApp",
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings,
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("SafariServices"),
            ] + (storeBuild ? [] : [.linkedFramework("UserNotifications")]) + [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/PasswordPieApp/Info.plist"
                ])
            ]
        ),
        // AutoFill credential provider app extension (PlugIns/PasswordPieAutoFill.appex): makes Passwords offer
        // PasswordPie for Export All Items to App. Entry point is NSExtensionMain, not main().
        .executableTarget(
            name: "PasswordPieAutoFill",
            path: "Sources/PasswordPieAutoFill",
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AuthenticationServices"),
                .unsafeFlags([
                    "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/PasswordPieAutoFill/Info.plist"
                ])
            ]
        ),
        // Safari Web Extension app extension (PlugIns/PasswordPieSafari.appex). Relays the extension's native messages to
        // the app over the bridge socket. The extension's own files go in its Contents/Resources (see the Makefile).
        .executableTarget(
            name: "PasswordPieSafari",
            dependencies: ["PasswordPieBridge"],
            path: "Sources/PasswordPieSafari",
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SafariServices"),
                .unsafeFlags([
                    "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/PasswordPieSafari/Info.plist"
                ])
            ]
        ),
        // Chrome native messaging host (Contents/MacOS/PasswordPieBrowserHost). Direct channel only: `make mas-dev` does
        // not put it in the bundle.
        .executableTarget(
            name: "PasswordPieBrowserHost",
            dependencies: ["PasswordPieBridge"],
            path: "Sources/PasswordPieBrowserHost",
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings
        ),
        .testTarget(
            name: "PasswordPieBridgeTests",
            dependencies: ["PasswordPieBridge"],
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings
        ),
        .testTarget(
            name: "PasswordPieAgentTests",
            dependencies: ["PasswordPieAgent", "PasswordPieBridge", "PasswordPieCLI"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PasswordPieUpdateTests",
            dependencies: ["PasswordPieUpdate", "PasswordPieUpdater", "PasswordPieBridge"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PasswordPieCoreTests",
            dependencies: ["PasswordPieCore"],
            // KeePassXC databases and key files, read by path (`#filePath`).
            exclude: ["Fixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings
        ),
        .testTarget(
            name: "PasswordPieAppTests",
            dependencies: ["PasswordPie", "PasswordPieBridge"],
            swiftSettings: [.swiftLanguageMode(.v5)] + channelSettings
        )
    ].filter { !storeBuild || !["PasswordPieAgent", "PasswordPieCLI", "PasswordPieAgentTests"].contains($0.name) }
)
