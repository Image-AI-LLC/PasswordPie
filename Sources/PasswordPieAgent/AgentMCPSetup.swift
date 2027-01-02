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
        case terminalCommand(script: String, prefix: String)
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
        return [
            Host(
                kind: .claudeCode,
                name: "Claude Code",
                place: "In Terminal",
                setupHint: "MCP + instructions",
                text: claudeCommand,
                install: .terminalCommand(
                    script: claudeInstallScript(tool: tool),
                    prefix: "passwordpie-install-claude"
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
                    prefix: "passwordpie-install-codex"
                )
            ),
            Host(
                kind: .cursor,
                name: "Cursor",
                place: "In ~/.cursor/mcp.json, inside \"mcpServers\"",
                setupHint: "Opens Cursor to install",
                text: cursorSnippet,
                install: .openURL(cursorDeeplinkURL(tool: tool))
            ),
        ]
    }

    /// Official Cursor MCP install deeplink: opens Cursor directly (works via LaunchServices even under App Sandbox).
    /// Encodes `+` as `%2B` so Electron/JS `URLSearchParams` never turns it into a space.
    public static func cursorDeeplinkURL(tool: String) -> URL {
        let payload = "{\"args\":[\"mcp\"],\"command\":\(jsonString(tool))}"
        let base64 = Data(payload.utf8).base64EncodedString()
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedConfig = base64.addingPercentEncoding(withAllowedCharacters: allowed) ?? base64
        var components = URLComponents()
        components.scheme = "cursor"
        components.host = "anysphere.cursor-deeplink"
        components.path = "/mcp/install"
        components.percentEncodedQuery = "name=\(serverName)&config=\(encodedConfig)"
        return components.url!
    }

    public static func claudeInstallScript(tool: String) -> String {
        let quoted = shellQuoted(tool)
        let manualLine = "  claude mcp add --scope user \(serverName) -- \(quoted) mcp"
        return """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v claude >/dev/null 2>&1; then
          printf '%s\\n' "Claude Code CLI ('claude') was not found in PATH."
          printf '%s\\n' "Install Claude Code first, then run:"
          printf '%s\\n' \(shellQuoted(manualLine))
          exit 1
        fi
        if [ ! -x \(quoted) ]; then
          printf '%s\\n' "PasswordPie command-line tool was not found at:"
          printf '%s\\n' \(quoted)
          exit 1
        fi
        if claude mcp add --scope user \(serverName) -- \(quoted) mcp; then
          exit 0
        fi
        if claude mcp get \(serverName) >/dev/null 2>&1; then
          claude mcp remove --scope user \(serverName) >/dev/null 2>&1 || true
          claude mcp add --scope user \(serverName) -- \(quoted) mcp
        else
          exit 1
        fi
        """
    }

    public static func codexInstallScript(tool: String) -> String {
        let quoted = shellQuoted(tool)
        return """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v codex >/dev/null 2>&1; then
          printf '%s\\n' "Codex CLI ('codex') was not found in PATH."
          printf '%s\\n' "Install Codex first, or paste the snippet into ~/.codex/config.toml."
          exit 1
        fi
        if [ ! -x \(quoted) ]; then
          printf '%s\\n' "PasswordPie command-line tool was not found at:"
          printf '%s\\n' \(quoted)
          exit 1
        fi
        CODEX_CFG="${CODEX_HOME:-$HOME/.codex}/config.toml"
        BACKUP=""
        WAS_DISABLED=""
        if [ -f "$CODEX_CFG" ]; then
          BACKUP="$(mktemp "$(dirname "$CODEX_CFG")/.passwordpie-codex-bak.XXXXXX")"
          cp -p "$CODEX_CFG" "$BACKUP" || exit 1
          if /usr/bin/awk '
            /^\\[mcp_servers\\.("passwordpie"|passwordpie)\\][[:space:]]*$/ { in_sec=1; next }
            /^\\[/ { in_sec=0 }
            in_sec && /^[[:space:]]*enabled[[:space:]]*=[[:space:]]*false([[:space:]]*(#.*)?)$/ { found=1 }
            END { exit(found ? 0 : 1) }
          ' "$CODEX_CFG"; then
            WAS_DISABLED="1"
          fi
        fi
        cleanup() {
          [ -n "$BACKUP" ] && rm -f "$BACKUP"
          rm -f "$0"
        }
        trap cleanup EXIT
        if ! codex mcp add \(serverName) -- \(quoted) mcp; then
          if codex mcp get \(serverName) >/dev/null 2>&1; then
            codex mcp remove \(serverName) >/dev/null 2>&1 || true
            if ! codex mcp add \(serverName) -- \(quoted) mcp; then
              [ -n "$BACKUP" ] && cp -p "$BACKUP" "$CODEX_CFG"
              exit 1
            fi
          else
            exit 1
          fi
        fi
        if [ -f "$CODEX_CFG" ]; then
          UPDATED="$(mktemp "$(dirname "$CODEX_CFG")/.passwordpie-codex-out.XXXXXX")"
          /usr/bin/awk -v timeout="\(toolTimeoutSeconds)" -v keep_disabled="$WAS_DISABLED" '
            function emit_missing() {
              if (in_sec && !saw_timeout) {
                print "tool_timeout_sec = " timeout
              }
              if (in_sec && keep_disabled == "1" && !saw_enabled) {
                print "enabled = false"
              }
            }
            /^\\[mcp_servers\\.("passwordpie"|passwordpie)\\][[:space:]]*$/ {
              emit_missing()
              in_sec=1; saw_timeout=0; saw_enabled=0
              print; next
            }
            /^\\[/ {
              emit_missing()
              in_sec=0
              print; next
            }
            in_sec && /^[[:space:]]*tool_timeout_sec[[:space:]]*=/ {
              print "tool_timeout_sec = " timeout
              saw_timeout=1; next
            }
            in_sec && /^[[:space:]]*enabled[[:space:]]*=/ {
              saw_enabled=1
              print; next
            }
            { print }
            END { emit_missing() }
          ' "$CODEX_CFG" > "$UPDATED" && mv "$UPDATED" "$CODEX_CFG" || rm -f "$UPDATED"
        fi
        """
    }

    /// Read-only check of each host's standard user config file to show Configured vs Not installed.
    /// Explicitly disabled entries (`enabled = false` or `"disabled": true`) count as not configured.
    public static func isInstalled(_ kind: Kind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        switch kind {
        case .claudeCode:
            return hasJSONMCPServer(at: home.appendingPathComponent(".claude.json"))
        case .cursor:
            return hasJSONMCPServer(at: home.appendingPathComponent(".cursor/mcp.json"))
        case .codex:
            let config = home.appendingPathComponent(".codex/config.toml")
            guard let text = try? String(contentsOf: config, encoding: .utf8) else { return false }
            return hasEnabledCodexMCPServer(in: text)
        }
    }

    private static func hasEnabledCodexMCPServer(in toml: String) -> Bool {
        var inSection = false
        var foundSection = false
        for rawLine in toml.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                if line == "[mcp_servers.\(serverName)]" || line == "[mcp_servers.\"\(serverName)\"]" {
                    inSection = true
                    foundSection = true
                } else {
                    inSection = false
                }
                continue
            }
            if inSection {
                let uncommented = line.split(separator: "#", maxSplits: 1).first.map(String.init) ?? line
                let parts = uncommented.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 && parts[0] == "enabled" && parts[1] == "false" {
                    return false
                }
            }
        }
        return foundSection
    }

    private static func hasJSONMCPServer(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any] else { return false }
        if (entry["disabled"] as? Bool) == true || (entry["enabled"] as? Bool) == false {
            return false
        }
        return true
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
