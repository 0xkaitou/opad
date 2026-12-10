import Foundation

struct TUIAppEntry: Codable, Equatable, Identifiable {
    var name: String
    var command: String
    var host: String?
    /// A PNG in Documents/icons/ ("foo" or "foo.png"); without one, "<slugified name>.png" there is used if present.
    var icon: String? = nil

    var id: String { name }
    var appID: String { TUICommandBuilder.appID(for: command) }
}

/// Pure helpers for building SSH PTY exec commands and evaluating TUI exit lifecycle (Section 13.4).
enum TUICommandBuilder {
    /// Upstream Omarchy app id convention: `org.omarchy.<cmd>`.
    static func appID(for command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        var binary = "tui"
        for token in tokens {
            if token == "env" || token == "exec" || token == "sudo" { continue }
            if token.contains("=") && !token.hasPrefix("/") && !token.hasPrefix(".") { continue }
            let base = (token as NSString).lastPathComponent
            let cleaned = base.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
            if !cleaned.isEmpty {
                binary = cleaned
                break
            }
        }
        return "org.omarchy." + binary
    }

    /// R24b t-N4: what to call a TUI in messages: its tile title, else its catalog name, else its binary. Never the
    /// shell wrapper (the restored About tile used to print three lines of `stty size` plumbing).
    static func displayName(command: String, title: String?, catalog: [TUIAppEntry]) -> String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry = catalog.first(where: { $0.command.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) { return entry.name }
        let id = appID(for: command)
        if let entry = catalog.first(where: { $0.appID == id }) { return entry.name }
        return String(id.dropFirst("org.omarchy.".count))
    }

    /// Wraps a TUI command so the remote user's login environment is loaded first without
    /// a login banner or lingering shell prompt, exiting with the exact command exit code.
    static func loginExecCommand(for rawCommand: String) -> String {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "false" }
        // Single-quote safely for POSIX `sh -lc`, preserving login PATH while exiting immediately after command ends.
        let escaped = trimmed.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "sh -lc '\(escaped)'"
    }
}

enum TUIExitDisposition: Equatable {
    case autoClose
    case keepOpenWithError(exitCode: Int)

    static let fastFailureThresholdSeconds: TimeInterval = 2.0

    /// Clean exit (0) always auto-closes; non-zero exit within 2s keeps the tile open
    /// so errors like `command not found: lazygit` remain readable.
    static func evaluate(exitCode: Int, elapsedSeconds: TimeInterval) -> Self {
        if exitCode == 0 { return .autoClose }
        if elapsedSeconds < fastFailureThresholdSeconds {
            return .keepOpenWithError(exitCode: exitCode)
        }
        return .autoClose
    }
}

enum TUIAppCatalog {
    /// Width-adaptive Fastfetch (System > About and the Fastfetch app). Omarchy's /etc/fastfetch config draws a
    /// 54-col logo with 2+6 padding beside 54-col boxes and disables line wrap, so it needs 116 cols; a tile at 50/50
    /// or 2x2 got the logo and a sliver of info. Fewer cols swap in the builtin small Arch logo (72-115) or no logo
    /// (<72). It starts with `fastfetch` so the app id stays `org.omarchy.fastfetch` (launch-or-focus, float rule).
    static let fastfetchCommand = #"fastfetch $(c=$(stty size 2>/dev/null | cut -d' ' -f2); c=${c:-80}; if [ "$c" -ge 116 ]; then :; elif [ "$c" -ge 72 ]; then echo --logo arch_small --logo-type builtin --logo-padding-top 2 --logo-padding-left 2 --logo-padding-right 2; else echo --logo none; fi) && printf '\nPress Enter to close…' && read -r _"#

    private static let resourceName = "stock-tui-apps"
    private static let resourceSubdirectory = "Catalog"

    static let bundled: [TUIAppEntry] = loadBundled(from: Bundle.main)

    static func loadBundled(from bundle: Bundle) -> [TUIAppEntry] {
        let candidates: [URL?] = [
            bundle.url(forResource: resourceName, withExtension: "json", subdirectory: resourceSubdirectory),
            bundle.url(forResource: resourceName, withExtension: "json"),
            bundle.bundleURL.appendingPathComponent(resourceSubdirectory).appendingPathComponent(resourceName + ".json")
        ]
        for case let url? in candidates {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([TUIAppEntry].self, from: data),
               !decoded.isEmpty {
                return decoded
            }
        }
        for candidate in Bundle.allBundles {
            if let url = candidate.url(forResource: resourceName, withExtension: "json", subdirectory: resourceSubdirectory)
                ?? candidate.url(forResource: resourceName, withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([TUIAppEntry].self, from: data),
               !decoded.isEmpty {
                return decoded
            }
        }
        return [
            TUIAppEntry(name: "Activity Monitor", command: "btop")
        ]
    }

    static func merged(
        stock: [TUIAppEntry] = bundled,
        userApps: [TUIAppEntry]?,
        removed: [String]? = nil
    ) -> [TUIAppEntry] {
        let removedKeys = Set((removed ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let users = (userApps ?? []).filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var userByKey: [String: TUIAppEntry] = [:]
        var userOrder: [String] = []
        for app in users {
            let key = app.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if userByKey[key] == nil { userOrder.append(key) }
            userByKey[key] = app
        }

        var result: [TUIAppEntry] = []
        var usedUserKeys = Set<String>()

        for app in stock {
            let key = app.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let override = userByKey[key] {
                if !removedKeys.contains(key) { result.append(override) }
                usedUserKeys.insert(key)
            } else if !removedKeys.contains(key) {
                result.append(app)
            }
        }

        for key in userOrder where !usedUserKeys.contains(key) && !removedKeys.contains(key) {
            if let app = userByKey[key] {
                result.append(app)
            }
        }

        return result
    }
}

extension Desktop {
    struct TUILocation: Equatable {
        var workspace: Int?
        var isScratchpad: Bool
        var tile: Tile
    }

    /// Finds an already-running TUI tile by its `org.omarchy.<cmd>` app ID (and optional host ID).
    func findTUITile(appID: String, hostID: String? = nil) -> TUILocation? {
        if let pad = scratchpad, pad.tile.kind == .terminal, pad.tile.tuiAppID == appID,
           (hostID == nil || pad.tile.address == hostID) {
            return TUILocation(workspace: nil, isScratchpad: true, tile: pad.tile)
        }
        for (index, space) in spaces.enumerated() {
            if let tile = space.root?.tiles.first(where: {
                $0.kind == .terminal && $0.tuiAppID == appID && (hostID == nil || $0.address == hostID)
            }) {
                return TUILocation(workspace: index, isScratchpad: false, tile: tile)
            }
        }
        return nil
    }

    /// Closes a specific tile by ID whether it lives in a workspace or the scratchpad.
    @discardableResult mutating func closeTile(id: UUID) -> Bool {
        if scratchpad?.tile.id == id {
            scratchpad = nil
            return true
        }
        for index in spaces.indices {
            guard let root = spaces[index].root,
                  root.tiles.contains(where: { $0.id == id }) else { continue }
            if spaces[index].focus == id {
                spaces[index].close()
            } else {
                spaces[index].root = root.replacing(id) { _ in nil }
                if spaces[index].root == nil {
                    spaces[index].focus = nil
                    spaces[index].monocle = false
                }
            }
            return true
        }
        return false
    }
}
