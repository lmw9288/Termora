import Foundation

public struct ParsedSSHHost: Identifiable, Equatable, Sendable {
    public let id: String
    public let alias: String
    public let hostName: String?
    public let user: String?
    public let port: Int
    public let identityFile: String?

    public init(
        alias: String,
        hostName: String? = nil,
        user: String? = nil,
        port: Int = 22,
        identityFile: String? = nil
    ) {
        self.id = alias
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFile = identityFile
    }

    public func toBastionProfile() -> BastionProfile {
        BastionProfile(
            name: alias,
            host: alias, // Keep ~/.ssh/config alias so SSH preserves HostkeyAlgorithms/ProxyJump/etc.
            port: port,
            username: user ?? "",
            identityFilePath: identityFile ?? ""
        )
    }
}

/// Parses non-wildcard `Host` blocks from `~/.ssh/config` for one-click Bastion import.
public enum SSHConfigParser {
    public static func loadDefaultConfig() -> [ParsedSSHHost] {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".ssh/config")
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return []
        }
        return parse(content)
    }

    public static func parse(_ configText: String) -> [ParsedSSHHost] {
        var hosts: [ParsedSSHHost] = []

        var currentAliases: [String] = []
        var currentHostName: String?
        var currentUser: String?
        var currentPort: Int = 22
        var currentIdentityFile: String?

        func flushCurrent() {
            for alias in currentAliases {
                guard !alias.contains("*"), !alias.contains("?"), !alias.hasPrefix("!") else { continue }
                hosts.append(ParsedSSHHost(
                    alias: alias,
                    hostName: currentHostName,
                    user: currentUser,
                    port: currentPort,
                    identityFile: currentIdentityFile
                ))
            }
            currentAliases = []
            currentHostName = nil
            currentUser = nil
            currentPort = 22
            currentIdentityFile = nil
        }

        for rawLine in configText.components(separatedBy: .newlines) {
            let trimmed = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace || $0 == "=" })
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }

            let key = parts[0].lowercased()
            let value = parts[1]

            switch key {
            case "host":
                flushCurrent()
                currentAliases = value.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            case "match":
                flushCurrent()
            case "hostname":
                if currentHostName == nil { currentHostName = value }
            case "user":
                if currentUser == nil { currentUser = value }
            case "port":
                if let p = Int(value), p > 0 { currentPort = p }
            case "identityfile":
                if currentIdentityFile == nil { currentIdentityFile = value }
            default:
                break
            }
        }
        flushCurrent()

        var seen = Set<String>()
        return hosts.filter { seen.insert($0.alias).inserted }
    }

    private static func stripComment(_ line: String) -> String {
        if let hash = line.firstIndex(of: "#") {
            return String(line[..<hash])
        }
        return line
    }
}

/// Strictly classifies read-only inspection commands eligible for optional auto-run in Agent mode.
public enum SafeCommandClassifier {
    private static let readOnlyBinaries: Set<String> = [
        "ls", "ll", "la", "pwd", "whoami", "id", "uname", "uptime", "date",
        "which", "whereis", "type", "file", "stat", "wc", "head", "tail",
        "cat", "grep", "egrep", "fgrep", "rg", "ag", "fd", "tree",
        "df", "du", "free", "vm_stat", "top", "ps", "pgrep", "lsof",
        "netstat", "ss", "ifconfig", "scutil", "sw_vers", "sysctl",
        "env", "printenv", "echo"
    ]

    private static let readOnlyGitSubcommands: Set<String> = [
        "status", "log", "diff", "branch", "show", "remote", "tag", "rev-parse"
    ]

    public static func isSafeReadOnly(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Reject shell control operators that could chain mutating or redirect commands
        let forbiddenSubstrings = [">", "<", ";", "&&", "||", "$(", "`", "\n", "sudo ", "rm ", "mv ", "cp ", "chmod ", "chown ", "kill "]
        for bad in forbiddenSubstrings {
            if trimmed.contains(bad) { return false }
        }

        // Allow simple single-stage or read-only piped commands (e.g. `ps aux | grep foo`)
        let segments = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !segments.isEmpty else { return false }

        for segment in segments {
            let tokens = segment.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let first = tokens.first else { return false }
            let bin = (first as NSString).lastPathComponent
            if bin == "git" {
                guard tokens.count >= 2, readOnlyGitSubcommands.contains(tokens[1]) else { return false }
                continue
            }
            if !readOnlyBinaries.contains(bin) {
                return false
            }
        }
        return true
    }
}
