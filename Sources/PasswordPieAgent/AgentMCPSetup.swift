import Foundation

/// The configuration and one-click installer descriptors the Agents pane uses to connect `passwordpie mcp`
/// to Claude Code, Codex, Antigravity and Grok Build. The app never edits another app's settings files directly:
/// each Install action hands off to the agent's own installer (CLI command in Terminal or Grok Build's `cursor://`
/// deeplink with CLI fallback).
/// See docs/AGENTS.md, "MCP server".
public enum AgentMCPSetup {
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        case claudeCode
        case codex
        case antigravity
        case grokBuild
    }

    public enum InstallMethod: Equatable, Sendable {
        /// Launches a short shell script in Terminal.app so the user sees the agent's own CLI install output.
        case terminalCommand(script: String, prefix: String)
        /// Opens a desktop deeplink when a handler app is installed; otherwise launches a Terminal installer script.
        case openURLOrTerminal(url: URL, script: String, prefix: String)
    }

    public struct TerminalScript: Equatable, Sendable {
        public var script: String
        public var prefix: String

        public init(script: String, prefix: String) {
            self.script = script
            self.prefix = prefix
        }
    }

    public struct Host: Equatable, Sendable, Identifiable {
        public var kind: Kind
        public var name: String
        /// Where the manual snippet goes: "In Terminal", or the configuration file.
        public var place: String
        /// Default tilde-shortened config file modified by Install / Uninstall.
        public var configPath: String
        /// Short copy shown under the host when not yet installed.
        public var setupHint: String
        /// Manual command or snippet copied by the Copy button.
        public var text: String
        /// One-click install hand-off for the Install button.
        public var install: InstallMethod
        /// One-click uninstall hand-off for the Uninstall button.
        public var uninstall: TerminalScript

        public var id: String { name }

        public init(
            kind: Kind,
            name: String,
            place: String,
            configPath: String,
            setupHint: String,
            text: String,
            install: InstallMethod,
            uninstall: TerminalScript
        ) {
            self.kind = kind
            self.name = name
            self.place = place
            self.configPath = configPath
            self.setupHint = setupHint
            self.text = text
            self.install = install
            self.uninstall = uninstall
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
        let jsonSnippet = "\"\(serverName)\": { \"command\": \(jsonString(tool)), \"args\": [\"mcp\"] }"
        return [
            Host(
                kind: .claudeCode,
                name: "Claude Code",
                place: "In Terminal",
                configPath: "~/.claude.json",
                setupHint: "MCP + instructions",
                text: claudeCommand,
                install: .terminalCommand(
                    script: claudeInstallScript(tool: tool),
                    prefix: "passwordpie-install-claude"
                ),
                uninstall: TerminalScript(
                    script: claudeUninstallScript(),
                    prefix: "passwordpie-uninstall-claude"
                )
            ),
            Host(
                kind: .codex,
                name: "Codex",
                place: "In ~/.codex/config.toml",
                configPath: "~/.codex/config.toml",
                setupHint: "MCP server",
                text: codexSnippet,
                install: .terminalCommand(
                    script: codexInstallScript(tool: tool),
                    prefix: "passwordpie-install-codex"
                ),
                uninstall: TerminalScript(
                    script: codexUninstallScript(),
                    prefix: "passwordpie-uninstall-codex"
                )
            ),
            Host(
                kind: .antigravity,
                name: "Antigravity",
                place: "In ~/.gemini/config/mcp_config.json, inside \"mcpServers\"",
                configPath: "~/.gemini/config/mcp_config.json",
                setupHint: "MCP server",
                text: jsonSnippet,
                install: .terminalCommand(
                    script: antigravityInstallScript(tool: tool),
                    prefix: "passwordpie-install-antigravity"
                ),
                uninstall: TerminalScript(
                    script: antigravityUninstallScript(),
                    prefix: "passwordpie-uninstall-antigravity"
                )
            ),
            Host(
                kind: .grokBuild,
                name: "Grok Build",
                place: "In ~/.cursor/mcp.json, inside \"mcpServers\"",
                configPath: "~/.cursor/mcp.json",
                setupHint: "Opens Grok Build or Terminal",
                text: jsonSnippet,
                install: .openURLOrTerminal(
                    url: grokBuildDeeplinkURL(tool: tool),
                    script: grokBuildInstallScript(tool: tool),
                    prefix: "passwordpie-install-grok-build"
                ),
                uninstall: TerminalScript(
                    script: grokBuildUninstallScript(),
                    prefix: "passwordpie-uninstall-grok-build"
                )
            ),
        ]
    }

    /// Official Grok Build (formerly Cursor) desktop MCP install deeplink: opens the desktop app directly
    /// (works via LaunchServices even under App Sandbox). Encodes `+` as `%2B` so Electron/JS `URLSearchParams`
    /// never turns it into a space.
    public static func grokBuildDeeplinkURL(tool: String) -> URL {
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

    public static func antigravityInstallScript(tool: String) -> String {
        let quoted = shellQuoted(tool)
        return """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v agy >/dev/null 2>&1; then
          printf '%s\\n' "Antigravity CLI ('agy') was not found in PATH."
          printf '%s\\n' "Install Antigravity CLI first, or paste the snippet into ~/.gemini/config/mcp_config.json."
          exit 1
        fi
        if [ ! -x \(quoted) ]; then
          printf '%s\\n' "PasswordPie command-line tool was not found at:"
          printf '%s\\n' \(quoted)
          exit 1
        fi
        agy mcp add \(serverName) -- \(quoted) mcp
        """
    }

    public static func grokBuildInstallScript(tool: String) -> String {
        let quoted = shellQuoted(tool)
        return """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v grok >/dev/null 2>&1; then
          printf '%s\\n' "Grok Build CLI ('grok') was not found in PATH."
          printf '%s\\n' "Install Grok Build first, or paste the snippet into ~/.cursor/mcp.json."
          exit 1
        fi
        if [ ! -x \(quoted) ]; then
          printf '%s\\n' "PasswordPie command-line tool was not found at:"
          printf '%s\\n' \(quoted)
          exit 1
        fi
        grok mcp add \(serverName) -- \(quoted) mcp
        """
    }

    public static func claudeUninstallScript() -> String {
        """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v claude >/dev/null 2>&1; then
          printf '%s\\n' "Claude Code CLI ('claude') was not found in PATH."
          printf '%s\\n' "Remove '\(serverName)' from ~/.claude.json manually."
          exit 1
        fi
        if claude mcp remove --scope user \(serverName); then
          exit 0
        fi
        claude mcp remove \(serverName)
        """
    }

    public static func codexUninstallScript() -> String {
        """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        if ! command -v codex >/dev/null 2>&1; then
          printf '%s\\n' "Codex CLI ('codex') was not found in PATH."
          printf '%s\\n' "Remove [mcp_servers.\(serverName)] from ~/.codex/config.toml manually."
          exit 1
        fi
        codex mcp remove \(serverName)
        """
    }

    public static func antigravityUninstallScript() -> String {
        """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        \(jsonRemoveHelperShell)
        REMOVED=0
        if command -v agy >/dev/null 2>&1; then
          if agy mcp remove \(serverName); then
            REMOVED=1
          fi
        fi
        for CFG in "$HOME/.gemini/config/mcp_config.json" "$HOME/.gemini/antigravity/mcp_config.json"; do
          if remove_json_mcp_server "$CFG" \(shellQuoted(serverName)); then
            printf 'Removed %s from %s\\n' \(shellQuoted(serverName)) "$CFG"
            REMOVED=1
          fi
        done
        if [ "$REMOVED" = "0" ]; then
          printf '%s\\n' "PasswordPie was not found in Antigravity MCP configuration."
        fi
        """
    }

    public static func grokBuildUninstallScript() -> String {
        """
        #!/bin/sh
        trap 'rm -f "$0"' EXIT
        export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
        \(jsonRemoveHelperShell)
        REMOVED=0
        FAILED=0
        GROK_CFG="${GROK_HOME:-$HOME/.grok}/config.toml"
        if [ -f "$GROK_CFG" ] && grep -Eq '^[[:space:]]*\\[mcp_servers\\.("?\(serverName)"?)\\]' "$GROK_CFG"; then
          if command -v grok >/dev/null 2>&1; then
            if grok mcp remove \(serverName); then
              REMOVED=1
            else
              FAILED=1
            fi
          else
            printf '%s\\n' "Grok Build CLI ('grok') was not found in PATH."
            printf '%s\\n' "Remove [mcp_servers.\(serverName)] from $GROK_CFG manually."
            FAILED=1
          fi
        fi
        if remove_json_mcp_server "$HOME/.cursor/mcp.json" \(serverName); then
          printf 'Removed %s from %s\\n' \(serverName) "$HOME/.cursor/mcp.json"
          REMOVED=1
        fi
        if [ "$FAILED" = "1" ]; then
          exit 1
        fi
        if [ "$REMOVED" = "0" ]; then
          printf '%s\\n' "PasswordPie was not found in Grok Build MCP configuration."
        fi
        """
    }

    /// Shell function using macOS built-in JXA (`osascript -l JavaScript`) to remove one key from `mcpServers`
    /// in a JSON config file while preserving symlinks, permissions, and atomic replacement.
    /// Exits 0 when the key was removed, 1 when absent or unreadable/unwritable.
    private static let jsonRemoveHelperShell = """
    remove_json_mcp_server() {
      CFG_PATH="$1"
      SRV_NAME="$2"
      [ -f "$CFG_PATH" ] || return 1
      REAL_PATH="$(/bin/realpath "$CFG_PATH" 2>/dev/null || printf '%s' "$CFG_PATH")"
      OUT_TMP="$(mktemp "$(dirname "$REAL_PATH")/.passwordpie-mcp-out.XXXXXX")" || return 1
      cp -p "$REAL_PATH" "$OUT_TMP" || { rm -f "$OUT_TMP"; return 1; }
      if /usr/bin/osascript -l JavaScript -e 'ObjC.import("Foundation");function run(a){var d=$.NSData.dataWithContentsOfFile(a[0]);if(!d)throw 0;var s=$.NSString.alloc.initWithDataEncoding(d,$.NSUTF8StringEncoding);if(!s)throw 0;var o=JSON.parse(ObjC.unwrap(s));if(!o||typeof o!=="object"||!o.mcpServers||typeof o.mcpServers!=="object"||!Object.prototype.hasOwnProperty.call(o.mcpServers,a[1]))throw 0;delete o.mcpServers[a[1]];return JSON.stringify(o,null,2);}' -- "$REAL_PATH" "$SRV_NAME" > "$OUT_TMP" 2>/dev/null; then
        mv "$OUT_TMP" "$REAL_PATH" && return 0
      fi
      rm -f "$OUT_TMP"
      return 1
    }
    """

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

    private enum ServerState {
        case absent
        case enabled
        case disabled
    }

    /// Read-only check of each host's standard user config file to show Configured vs Not installed.
    /// Explicitly disabled entries (`enabled = false`, `"disabled": true`, or Grok's `disabled_mcp_servers`)
    /// count as not configured and override fallback config files.
    public static func isInstalled(_ kind: Kind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        activeConfigPath(kind, home: home) != nil
    }

    /// True when the host's CLI installer should run instead of a desktop deeplink — e.g. Grok Build has
    /// `passwordpie` disabled in `~/.grok/config.toml`, which the `cursor://` deeplink would not clear.
    public static func prefersTerminalInstall(_ kind: Kind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard kind == .grokBuild else { return false }
        return tomlMCPServerState(at: home.appendingPathComponent(".grok/config.toml"), checkDisabledList: true) == .disabled
    }

    /// Tilde-shortened config path where `passwordpie` is currently active for `kind`, or `nil` when not configured.
    public static func activeConfigPath(_ kind: Kind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        switch kind {
        case .claudeCode:
            return jsonMCPServerState(at: home.appendingPathComponent(".claude.json")) == .enabled ? "~/.claude.json" : nil
        case .codex:
            return tomlMCPServerState(at: home.appendingPathComponent(".codex/config.toml"), checkDisabledList: false) == .enabled
                ? "~/.codex/config.toml"
                : nil
        case .antigravity:
            switch jsonMCPServerState(at: home.appendingPathComponent(".gemini/config/mcp_config.json")) {
            case .enabled: return "~/.gemini/config/mcp_config.json"
            case .disabled: return nil
            case .absent:
                return jsonMCPServerState(at: home.appendingPathComponent(".gemini/antigravity/mcp_config.json")) == .enabled
                    ? "~/.gemini/antigravity/mcp_config.json"
                    : nil
            }
        case .grokBuild:
            let toml = tomlMCPServerState(at: home.appendingPathComponent(".grok/config.toml"), checkDisabledList: true)
            let json = jsonMCPServerState(at: home.appendingPathComponent(".cursor/mcp.json"))
            switch toml {
            case .disabled:
                return nil
            case .enabled:
                return json == .enabled ? "~/.grok/config.toml & ~/.cursor/mcp.json" : "~/.grok/config.toml"
            case .absent:
                return json == .enabled ? "~/.cursor/mcp.json" : nil
            }
        }
    }

    private static func tomlMCPServerState(at url: URL, checkDisabledList: Bool) -> ServerState {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .absent }
        return tomlMCPServerState(in: text, checkDisabledList: checkDisabledList)
    }

    private static func tomlMCPServerState(in toml: String, checkDisabledList: Bool) -> ServerState {
        var inTopLevel = true
        var inDisabledList = false
        var disabledListBuffer = ""
        var inSection = false
        var foundSection = false
        var sectionDisabled = false

        for rawLine in toml.components(separatedBy: .newlines) {
            let uncommented = stripTOMLComment(rawLine).trimmingCharacters(in: .whitespaces)
            if uncommented.isEmpty { continue }

            if inDisabledList {
                disabledListBuffer += " " + uncommented
                if hasUnquotedClosingBracket(uncommented) {
                    inDisabledList = false
                    if tomlStringArrayContains(disabledListBuffer, value: serverName) {
                        return .disabled
                    }
                    disabledListBuffer = ""
                }
                continue
            }

            if uncommented.hasPrefix("[") {
                inTopLevel = false
                if uncommented == "[mcp_servers.\(serverName)]" || uncommented == "[mcp_servers.\"\(serverName)\"]" {
                    inSection = true
                    foundSection = true
                    sectionDisabled = false
                } else {
                    inSection = false
                }
                continue
            }

            if inTopLevel && checkDisabledList {
                let parts = uncommented.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 && parts[0] == "disabled_mcp_servers" && parts[1].hasPrefix("[") {
                    if hasUnquotedClosingBracket(parts[1]) {
                        if tomlStringArrayContains(parts[1], value: serverName) {
                            return .disabled
                        }
                    } else {
                        inDisabledList = true
                        disabledListBuffer = parts[1]
                    }
                    continue
                }
            }

            if inSection {
                let parts = uncommented.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 && ((parts[0] == "enabled" && parts[1] == "false") || (parts[0] == "disabled" && parts[1] == "true")) {
                    sectionDisabled = true
                }
            }
        }
        guard foundSection else { return .absent }
        return sectionDisabled ? .disabled : .enabled
    }

    /// Strips a `#` comment outside TOML string literals.
    private static func stripTOMLComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var result = ""
        for ch in line {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if inDouble {
                if ch == "\\" { escaped = true } else if ch == "\"" { inDouble = false }
                result.append(ch)
            } else if inSingle {
                if ch == "'" { inSingle = false }
                result.append(ch)
            } else if ch == "\"" {
                inDouble = true
                result.append(ch)
            } else if ch == "'" {
                inSingle = true
                result.append(ch)
            } else if ch == "#" {
                break
            } else {
                result.append(ch)
            }
        }
        return result
    }

    /// True when `text` contains a `]` outside TOML string literals.
    private static func hasUnquotedClosingBracket(_ text: String) -> Bool {
        var inDouble = false
        var inSingle = false
        var escaped = false
        for ch in text {
            if escaped { escaped = false; continue }
            if inDouble {
                if ch == "\\" { escaped = true } else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if ch == "'" { inSingle = false }
            } else if ch == "\"" {
                inDouble = true
            } else if ch == "'" {
                inSingle = true
            } else if ch == "]" {
                return true
            }
        }
        return false
    }

    /// Checks whether a TOML string array literal (e.g. `["a", "passwordpie"]`) contains `value`.
    private static func tomlStringArrayContains(_ text: String, value: String) -> Bool {
        guard let open = text.firstIndex(of: "["),
              let close = text.lastIndex(of: "]"),
              open < close else { return false }
        let inner = text[text.index(after: open)..<close]
        for rawItem in inner.split(separator: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespaces)
            if item == "\"\(value)\"" || item == "'\(value)'" {
                return true
            }
        }
        return false
    }

    private static func jsonMCPServerState(at url: URL) -> ServerState {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any] else { return .absent }
        if (entry["disabled"] as? Bool) == true || (entry["enabled"] as? Bool) == false {
            return .disabled
        }
        return .enabled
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
