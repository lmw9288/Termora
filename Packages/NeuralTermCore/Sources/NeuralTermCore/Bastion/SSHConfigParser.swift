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

/// Conservatively classifies simple inspection commands eligible for optional auto-run in Agent mode.
public enum SafeCommandClassifier {
    // Resolve approved names to the macOS system volume so a shell alias, function,
    // or PATH entry cannot replace the executable used for an automatic run.
    private static let systemExecutables: [String: String] = [
        "ls": "/bin/ls",
        "pwd": "/bin/pwd",
        "whoami": "/usr/bin/whoami",
        "id": "/usr/bin/id",
        "uname": "/usr/bin/uname",
        "uptime": "/usr/bin/uptime",
        "date": "/bin/date",
        "which": "/usr/bin/which",
        "whereis": "/usr/bin/whereis",
        "file": "/usr/bin/file",
        "stat": "/usr/bin/stat",
        "wc": "/usr/bin/wc",
        "head": "/usr/bin/head",
        "tail": "/usr/bin/tail",
        "cat": "/bin/cat",
        "grep": "/usr/bin/grep",
        "egrep": "/usr/bin/egrep",
        "fgrep": "/usr/bin/fgrep",
        "df": "/bin/df",
        "du": "/usr/bin/du",
        "vm_stat": "/usr/bin/vm_stat",
        "ps": "/bin/ps",
        "pgrep": "/usr/bin/pgrep",
        "lsof": "/usr/sbin/lsof",
        "netstat": "/usr/sbin/netstat",
        "sw_vers": "/usr/bin/sw_vers",
        "git": "/usr/bin/git"
    ]

    /// Returns a normalized command only for a small, shell-syntax-free read-only subset.
    /// The normalized form uses absolute system paths and is the form callers should run.
    public static func normalizedReadOnlyCommand(_ command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 2_048,
              !trimmed.unicodeScalars.contains(where: isNewlineOrNUL) else {
            return nil
        }

        let rawSegments = trimmed.split(separator: "|", omittingEmptySubsequences: false)
        guard !rawSegments.isEmpty, rawSegments.count <= 8 else { return nil }

        var normalizedSegments: [String] = []
        for (segmentIndex, rawSegment) in rawSegments.enumerated() {
            let tokens = rawSegment.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty,
                  tokens.count <= 32,
                  tokens.allSatisfy({ token in
                      !token.isEmpty && token.unicodeScalars.allSatisfy(isSafeTokenScalar)
                  }),
                  let first = tokens.first,
                  let executable = approvedExecutable(for: first) else {
                return nil
            }

            let arguments = Array(tokens.dropFirst())
            guard !arguments.contains(where: isSensitivePathArgument) else { return nil }
            let normalized: String
            if executable.name == "git" {
                guard isSafeGitInvocation(arguments) else { return nil }
                // Disable configured paging, fsmonitor, and signature-verification commands.
                var safeArguments = [
                    executable.path, "--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false",
                    "-c", "log.showSignature=false"
                ]
                let subcommand = arguments[0]
                safeArguments.append(subcommand)
                if subcommand == "diff" || subcommand == "show" {
                    safeArguments.append(contentsOf: ["--no-ext-diff", "--no-textconv"])
                }
                safeArguments.append(contentsOf: arguments.dropFirst())
                normalized = safeArguments.joined(separator: " ")
            } else {
                guard areSafeArguments(
                    arguments,
                    for: executable.name,
                    hasPipedInput: segmentIndex > 0
                ) else { return nil }
                normalized = ([executable.path] + arguments).joined(separator: " ")
            }
            normalizedSegments.append(normalized)
        }

        return normalizedSegments.joined(separator: " | ")
    }

    public static func isSafeReadOnly(_ command: String) -> Bool {
        normalizedReadOnlyCommand(command) != nil
    }

    private static func isNewlineOrNUL(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0, 10, 13, 0x85, 0x2028, 0x2029:
            return true
        default:
            return false
        }
    }

    private static func isSafeTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 48...57, 65...90, 97...122, 45, 46, 47, 95, 61, 44, 58, 43, 64:
            return true
        default:
            return false
        }
    }

    private static func approvedExecutable(for token: String) -> (name: String, path: String)? {
        if let path = systemExecutables[token] {
            return (token, path)
        }
        guard let name = systemExecutables.first(where: { $0.value == token })?.key else { return nil }
        return (name, token)
    }

    private static func areSafeArguments(_ arguments: [String], for executable: String, hasPipedInput: Bool) -> Bool {
        switch executable {
        case "date":
            return arguments.isEmpty || arguments == ["-u"]
        case "cat", "head", "tail", "wc":
            if executable == "tail" && arguments.contains(where: isFollowTailOption) { return false }
            return hasPipedInput || hasExplicitFileOperand(arguments, for: executable)
        case "grep", "egrep", "fgrep":
            return isSafeGrepInvocation(arguments, hasPipedInput: hasPipedInput)
        case "lsof":
            return !arguments.contains(where: isRepeatLsofOption)
        default:
            return true
        }
    }

    private static func isFollowTailOption(_ argument: String) -> Bool {
        if argument.hasPrefix("--") {
            return argument == "--follow" || argument.hasPrefix("--follow=")
        }
        guard argument.hasPrefix("-") else { return false }
        return argument.dropFirst().contains { $0 == "f" || $0 == "F" }
    }

    private static func isRepeatLsofOption(_ argument: String) -> Bool {
        guard (argument.hasPrefix("-") || argument.hasPrefix("+")), !argument.hasPrefix("--") else {
            return false
        }
        return argument.dropFirst().contains("r")
    }

    private static func hasExplicitFileOperand(_ arguments: [String], for executable: String) -> Bool {
        let valueOptions: Set<String> = executable == "head" || executable == "tail"
            ? ["-n", "-c", "--lines", "--bytes"]
            : []
        var foundFile = false
        var index = 0

        while index < arguments.count {
            let argument = arguments[index]
            if argument == "-" { return false }
            if argument == "--" {
                let remaining = Array(arguments.dropFirst(index + 1))
                return !remaining.contains("-") && (foundFile || !remaining.isEmpty)
            }
            if valueOptions.contains(argument) {
                guard index + 1 < arguments.count, arguments[index + 1] != "-" else { return false }
                index += 2
                continue
            }
            if argument.hasPrefix("--lines=") || argument.hasPrefix("--bytes=") {
                index += 1
                continue
            }
            if argument.hasPrefix("-") {
                index += 1
                continue
            }
            foundFile = true
            index += 1
        }
        return foundFile
    }

    private static func isSafeGrepInvocation(_ arguments: [String], hasPipedInput: Bool) -> Bool {
        let booleanOptions: Set<Character> = [
            "E", "F", "G", "i", "I", "v", "w", "x", "c", "l", "L", "q", "s", "n", "H", "h", "Z", "o", "b"
        ]
        let safeLongOptions: Set<String> = [
            "--ignore-case", "--invert-match", "--word-regexp", "--line-regexp", "--count",
            "--files-with-matches", "--files-without-match", "--line-number", "--no-filename",
            "--with-filename", "--color=never", "--color=always", "--color=auto", "--text", "--null"
        ]
        var hasPatternOption = false
        var positional: [String] = []
        var index = 0

        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                positional.append(contentsOf: arguments.dropFirst(index + 1))
                break
            }
            if argument == "-e" || argument == "-f" {
                guard index + 1 < arguments.count else { return false }
                if argument == "-f" && arguments[index + 1] == "-" { return false }
                hasPatternOption = true
                index += 2
                continue
            }
            if argument.hasPrefix("--regexp=") || argument.hasPrefix("--file=") {
                hasPatternOption = true
                index += 1
                continue
            }
            if argument.hasPrefix("--") {
                guard safeLongOptions.contains(argument) else { return false }
                index += 1
                continue
            }
            if argument.hasPrefix("-") && argument != "-" {
                let flags = argument.dropFirst()
                if argument.hasPrefix("-e"), flags.count > 1 {
                    hasPatternOption = true
                } else if argument.hasPrefix("-f"), flags.count > 1 {
                    hasPatternOption = true
                } else if !flags.allSatisfy(booleanOptions.contains) {
                    return false
                }
                index += 1
                continue
            }
            positional.append(argument)
            index += 1
        }

        if !hasPatternOption {
            guard !positional.isEmpty else { return false }
            positional.removeFirst() // The first positional value is the search pattern.
        }
        guard !positional.contains("-") else { return false }
        return hasPipedInput || !positional.isEmpty
    }

    private static func isSensitivePathArgument(_ argument: String) -> Bool {
        let lowered = argument.lowercased()
        let components = lowered.split(separator: "/")
        let sensitiveComponents: Set<String> = [
            ".aws", ".ssh", ".netrc", ".npmrc", ".pypirc", ".pgpass", ".kube", ".docker",
            "credentials", "credential", "secrets", "secret", "key", "id_rsa", "id_ed25519", "id_ecdsa"
        ]
        let sensitiveMarkers = [
            "credential", "secret", "token", "api_key", "apikey", "access_key", "private_key",
            "id_rsa", "id_ed25519", "id_ecdsa"
        ]
        if sensitiveComponents.contains(lowered) || sensitiveMarkers.contains(where: { lowered.contains($0) }) {
            return true
        }
        let sensitiveExtensions: Set<String> = ["pem", "key", "p12", "pfx", "jks", "keystore"]
        let hasSensitiveExtension = components.contains { component in
            guard let ext = component.split(separator: ".").last else { return false }
            return sensitiveExtensions.contains(String(ext))
        }
        guard argument.contains("/") || argument.hasPrefix(".") || hasSensitiveExtension else {
            return false
        }
        return components.contains { component in
            let value = String(component)
            return sensitiveComponents.contains(value)
                || sensitiveMarkers.contains(where: { value.contains($0) })
                || value == ".env"
                || value == ".envrc"
                || value.hasPrefix(".env.")
                || value.split(separator: ".").last.map { sensitiveExtensions.contains(String($0)) } == true
                || value.hasPrefix("id_rsa.")
                || value.hasPrefix("id_ed25519.")
                || value.hasPrefix("id_ecdsa.")
        }
    }

    private static func isSafeGitInvocation(_ arguments: [String]) -> Bool {
        guard let subcommand = arguments.first else { return false }
        let options = Array(arguments.dropFirst())

        switch subcommand {
        case "status":
            let safeOptions: Set<String> = [
                "--short", "-s", "--branch", "-b", "--porcelain", "--porcelain=v1",
                "--porcelain=v2", "--untracked-files=no", "--untracked-files=normal"
            ]
            return options.allSatisfy(safeOptions.contains)
        case "log":
            let safeOptions: Set<String> = ["--oneline", "--decorate", "--stat", "--no-color"]
            return options.allSatisfy(safeOptions.contains)
        case "diff":
            let safeOptions: Set<String> = [
                "--stat", "--name-only", "--name-status", "--cached", "--staged", "--check", "--no-color"
            ]
            return options.allSatisfy(safeOptions.contains)
        case "show":
            return options.isEmpty
        case "branch":
            let safeOptions: Set<String> = ["-a", "-r", "--all", "--remotes", "--show-current", "--list"]
            return options.allSatisfy(safeOptions.contains)
        case "remote":
            return options.isEmpty
        case "tag":
            return options.isEmpty || options == ["-l"] || options == ["--list"]
        case "rev-parse":
            let safeOptions: Set<String> = [
                "--show-toplevel", "--show-prefix", "--git-dir", "--is-inside-work-tree",
                "--is-bare-repository"
            ]
            return !options.isEmpty && options.allSatisfy(safeOptions.contains)
        default:
            return false
        }
    }
}
