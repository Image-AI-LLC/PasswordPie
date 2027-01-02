import Foundation

/// The configuration and one-click installer descriptors the Agents pane uses to connect `passwordpie mcp`
/// to Claude Code, Codex and Cursor. The app never edits another app's settings files directly: each Install
/// action hands off to the agent's own installer (CLI command in Terminal or Cursor's `cursor://` deeplink).
/// See docs/AGENTS.md, "MCP server".
public enum AgentMCPSetup {
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        case claudeCode
        case codex
        case cursor
    }

    public enum InstallMethod: Equatable, Sendable {
        /// Opens a URL directly via macOS LaunchServices (`open` / `NSWorkspace.shared.open`).
        case openURL(URL)
        /// Launches a short shell script in Terminal.app so the user sees the agent's own CLI install output.
        case terminalCommand(script: String, fileName: String)
    }

    public struct Host: Equatable, Sendable, Identifiable {
        public var kind: Kind
        public var name: String
        /// Where the manual snippet goes: "In Terminal", or the configuration file.
        public var place: String
        /// Short copy shown under the host when not yet installed.
        public var setupHint: String
        /// Manual command or snippet copied by the Copy button.
        public var text: String
        /// One-click install hand-off for the Install / Reinstall button.
        public var install: InstallMethod

        public var id: String { name }

        public init(kind: Kind, name: String, place: String, setupHint: String, text: String, install: InstallMethod) {
            self.kind = kind
            self.name = name
            self.place = place
            self.setupHint = setupHint
            self.text = text
            self.install = install
        }
    }

    /// The server's name in each agent's configuration.
    public static let serverName = "passwordpie"
    /// Long enough for the approval window (2 minutes), an unlock wait (1 minute) and the longest run (1 hour).
    public static let toolTimeoutSeconds = 3900

    /// `tool` is the absolute path of the `passwordpie` binary.
    public static func hosts(tool: String) -> [Host] {
        let quoted = shellQuoted(tool)
        let claudeCommand = "claude mcp add --scope user \(serverName) -- \(quoted) mcp"
        let codexSnippet = "[mcp_servers.\(serverName)]\ncommand = \(tomlString(tool))\nargs = [\"mcp\"]\ntool_timeout_sec = \(toolTimeoutSeconds)"
        let cursorSnippet = "\"\(serverName)\": { \"command\": \(jsonString(tool)), \"args\": [\"mcp\"] }"
        let cursorInstall: InstallMethod
        if let url = cursorDeeplinkURL(tool: tool) {
            cursorInstall = .openURL(url)
        } else {
            cursorInstall = .terminalCommand(
                script: "#!/bin/sh\necho 'Add this entry to ~/.cursor/mcp.json inside \"mcpServers\":'\necho '\(cursorSnippet.replacingOccurrences(of: "'", with: "'\\''"))'\n",
                fileName: "passwordpie-install-cursor.command"
            )
        }
        return [
            Host(
                kind: .claudeCode,
                name: "Claude Code",
                place: "In Terminal",
                setupHint: "MCP + instructions",
                text: claudeCommand,
                install: .terminalCommand(
                    script: claudeInstallScript(tool: tool),
                    fileName: "passwordpie-install-claude.command"
                )
            ),
            Host(
                kind: .codex,
                name: "Codex",
                place: "In ~/.codex/config.toml",
                setupHint: "MCP server",
                text: codexSnippet,
                install: .terminalCommand(
                    script: codexInstallScript(tool: tool),
                    fileName: "passwordpie-install-codex.command"
                )
            ),
            Host(
                kind: .cursor,
                name: "Cursor",
                place: "In ~/.cursor/mcp.json, inside \"mcpServers\"",
                setupHint: "Opens Cursor to install",
                text: cursorSnippet,
                install: cursorInstall
            ),
        ]
    }

    /// Official Cursor MCP install deeplink: opens Cursor directly (works via LaunchServices even under App Sandbox).
    public static func cursorDeeplinkURL(tool: String) -> URL? {
        let payload: [String: Any] = ["command": tool, "args": ["mcp"]]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        let encoded = data.base64EncodedString()
        var components = URLComponents()
        components.scheme = "cursor"
        components.host = "anysphere.cursor-deeplink"
        components.path = "/mcp/install"
        components.queryItems = [
            URLQueryItem(name: "name", value: serverName),
            URLQueryItem(name: "config", value: encoded),
        ]
        return components.url
    }

    public static func claudeInstallScript(tool: String) -> String {
        let quoted = shellQuoted(tool)
        return """
        #!/bin/sh
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v claude >/dev/null 2>&1; then
          echo "Claude Code CLI ('claude') was not found in PATH."
          echo "Install Claude Code first, then run:"
          echo "  claude mcp add --scope user \(serverName) -- \(quoted) mcp"
          exit 1
        fi
        claude mcp remove --scope user \(serverName) >/dev/null 2>&1 || true
        claude mcp add --scope user \(serverName) -- \(quoted) mcp
        """
    }

    public static func codexInstallScript(tool: String) -> String {
        let quoted = shellQuoted(tool)
        return """
        #!/bin/sh
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v codex >/dev/null 2>&1; then
          echo "Codex CLI ('codex') was not found in PATH."
          echo "Install Codex first, or paste the snippet into ~/.codex/config.toml."
          exit 1
        fi
        codex mcp remove \(serverName) >/dev/null 2>&1 || true
        codex mcp add \(serverName) -- \(quoted) mcp
        """
    }

    /// Read-only check of each host's standard user config file to show Connected vs Not installed.
    public static func isInstalled(_ kind: Kind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        switch kind {
        case .claudeCode:
            return hasJSONMCPServer(at: home.appendingPathComponent(".claude.json"))
        case .cursor:
            return hasJSONMCPServer(at: home.appendingPathComponent(".cursor/mcp.json"))
        case .codex:
            let config = home.appendingPathComponent(".codex/config.toml")
            guard let text = try? String(contentsOf: config, encoding: .utf8) else { return false }
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            return lines.contains("[mcp_servers.\(serverName)]") || lines.contains("[mcp_servers.\"\(serverName)\"]")
        }
    }

    private static func hasJSONMCPServer(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["mcpServers"] as? [String: Any] else { return false }
        return servers[serverName] != nil
    }

    /// A path as a shell word: as it is when it is plain, else in single quotes.
    public static func shellQuoted(_ text: String) -> String {
        let plain = !text.isEmpty && text.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "-_./=:@%+,".unicodeScalars.contains($0)
        }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func jsonString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
    }

    /// A TOML basic string; the escapes are JSON's.
    static func tomlString(_ text: String) -> String { jsonString(text) }
}
