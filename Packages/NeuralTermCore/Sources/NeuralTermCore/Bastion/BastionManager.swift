import Foundation

public struct BastionProfile: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var identityFilePath: String
    public var keepAliveSeconds: Int
    /// Optional SSH ProxyJump (-J) host spec.
    public var proxyJump: String
    /// Optional SSH Local Port Forwarding (-L) specs (space/comma separated, e.g. `15432:192.0.2.5:5432`).
    public var localForward: String

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = 22,
        username: String,
        identityFilePath: String = "",
        keepAliveSeconds: Int = 30,
        proxyJump: String = "",
        localForward: String = ""
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.identityFilePath = identityFilePath
        self.keepAliveSeconds = keepAliveSeconds
        self.proxyJump = proxyJump
        self.localForward = localForward
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.host = try c.decode(String.self, forKey: .host)
        self.port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        self.username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.identityFilePath = try c.decodeIfPresent(String.self, forKey: .identityFilePath) ?? ""
        self.keepAliveSeconds = try c.decodeIfPresent(Int.self, forKey: .keepAliveSeconds) ?? 30
        self.proxyJump = try c.decodeIfPresent(String.self, forKey: .proxyJump) ?? ""
        self.localForward = try c.decodeIfPresent(String.self, forKey: .localForward) ?? ""
    }

    public var sshCommandLine: String {
        var parts: [String] = ["ssh"]
        if keepAliveSeconds > 0 {
            parts.append("-o ServerAliveInterval=\(keepAliveSeconds)")
            parts.append("-o ServerAliveCountMax=3")
        }
        if port != 22 {
            parts.append("-p \(port)")
        }
        let keyPath = identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyPath.isEmpty {
            parts.append("-i \(shellEscape(keyPath))")
        }
        let jump = proxyJump.trimmingCharacters(in: .whitespacesAndNewlines)
        if !jump.isEmpty {
            parts.append("-J \(shellEscape(jump))")
        }
        let forwards = localForward
            .components(separatedBy: CharacterSet(charactersIn: ", \t"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for spec in forwards {
            parts.append("-L \(shellEscape(spec))")
        }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if user.isEmpty {
            parts.append(shellEscape(targetHost))
        } else {
            parts.append(shellEscape("\(user)@\(targetHost)"))
        }
        return parts.joined(separator: " ")
    }

    private func shellEscape(_ s: String) -> String {
        if s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil && !s.contains("'") {
            return s
        }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Lists standard local SSH private key filenames in `~/.ssh` (filenames only, never reads contents).
    public static func detectLocalSSHKeyNames() -> [String] {
        let sshDir = (NSHomeDirectory() as NSString).appendingPathComponent(".ssh")
        let candidates = ["id_ed25519", "id_ecdsa", "id_rsa", "id_ed25519_sk", "id_ecdsa_sk"]
        let fm = FileManager.default
        return candidates.filter { name in
            fm.fileExists(atPath: (sshDir as NSString).appendingPathComponent(name))
        }
    }
}

public enum BastionPromptKind: Equatable, Sendable {
    case mfa
    case password
    case disconnected
}

/// Detects authentication and disconnect prompts without interpreting JumpServer menus.
public enum BastionPromptDetector {
    public static func detect(in recentText: String) -> BastionPromptKind? {
        let lines = recentText.components(separatedBy: .newlines)
        let tail = lines.suffix(6).joined(separator: "\n").lowercased()
        let lastLine = (lines.last ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if lastLine.contains("[mfa auth]")
            || lastLine.contains("verification code")
            || lastLine.contains("otp")
            || lastLine.contains("authenticator")
            || lastLine.contains("动态码")
            || lastLine.contains("验证码") {
            return .mfa
        }

        if lastLine.hasSuffix("password:")
            || lastLine.contains("password:")
            || lastLine.contains("enter passphrase")
            || lastLine.hasSuffix("密码:") {
            return .password
        }

        if tail.contains("connection to ") && tail.contains(" closed")
            || tail.contains("broken pipe")
            || tail.contains("connection reset by peer") {
            return .disconnected
        }

        return nil
    }
}

/// Heuristic list of interactive/remote commands that should immediately enter Raw Passthrough Mode
/// even before Alternate Screen or termios flags change.
public enum InteractiveCommandClassifier {
    private static let remoteCommands: Set<String> = ["ssh", "sftp", "scp", "mosh", "telnet"]
    private static let interactiveCommands: Set<String> = [
        "ssh", "sftp", "scp", "mosh", "telnet", "socat",
        "tmux", "screen", "byobu",
        "vim", "nvim", "vi", "nano", "emacs", "micro",
        "htop", "btop", "top", "less", "more", "man",
        "fzf", "lazygit", "tig", "ranger", "yazi", "mc",
        "python", "python3", "ipython", "node", "irb", "ghci",
        "mysql", "psql", "sqlite3", "redis-cli", "mongosh",
        "claude", "codex", "opencode", "kimi"
    ]

    public static func isInteractiveOrRemote(_ commandLine: String) -> Bool {
        let trimmed = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Strip leading env assignments like FOO=bar ssh ...
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for token in tokens {
            if token.contains("=") && !token.hasPrefix("-") { continue }
            let binary = (token as NSString).lastPathComponent
            if interactiveCommands.contains(binary) {
                return true
            }
            if binary == "docker" || binary == "podman" || binary == "kubectl" {
                return tokens.contains("exec") || tokens.contains("attach") || tokens.contains("run")
            }
            return false
        }
        return false
    }

    public static func isRemoteCommand(_ commandLine: String) -> Bool {
        let tokens = commandLine.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        for token in tokens {
            if token.contains("=") && !token.hasPrefix("-") { continue }
            let binary = (token as NSString).lastPathComponent
            if remoteCommands.contains(binary) { return true }
            if binary == "docker" || binary == "podman" || binary == "kubectl" {
                return tokens.contains("exec") || tokens.contains("attach") || tokens.contains("run")
            }
            return false
        }
        return false
    }
}
