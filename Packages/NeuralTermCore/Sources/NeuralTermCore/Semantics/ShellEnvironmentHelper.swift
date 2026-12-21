import Foundation

public struct GitRepoStatus: Equatable, Sendable {
    public let branch: String
    public let isDirty: Bool

    public init(branch: String, isDirty: Bool) {
        self.branch = branch
        self.isDirty = isDirty
    }
}

/// Lightweight, non-blocking inspector for Git status and zsh history / local completions.
public enum ShellEnvironmentHelper {
    public static func inspectGitStatus(in directory: String) async -> GitRepoStatus? {
        await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: directory) else { return nil }

            guard let branch = runGit(["rev-parse", "--abbrev-ref", "HEAD"], cwd: directory)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !branch.isEmpty else {
                return nil
            }

            let statusOut = runGit(["status", "--porcelain", "--untracked-files=no"], cwd: directory) ?? ""
            let dirty = !statusOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return GitRepoStatus(branch: branch, isDirty: dirty)
        }.value
    }

    public static func inspectGitBranches(in directory: String) async -> [String] {
        await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: directory) else { return [] }
            guard let out = runGit(["for-each-ref", "--format=%(refname:short)", "refs/heads"], cwd: directory) else {
                return []
            }
            return out.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }.value
    }

    public static func loadPathCommandsAsync() async -> [String] {
        await Task.detached(priority: .utility) {
            let builtins = ["alias", "bg", "cd", "clear", "echo", "env", "exec", "exit", "export", "fg", "history", "jobs", "kill", "pwd", "set", "source", "type", "ulimit", "umask", "unalias", "unset", "which"]
            var seen = Set<String>(builtins)
            let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            let fm = FileManager.default
            for dir in pathEnv.split(separator: ":").map(String.init) where !dir.isEmpty {
                guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for item in items where !item.hasPrefix(".") {
                    seen.insert(item)
                }
                if seen.count >= 4000 { break }
            }
            return seen.sorted()
        }.value
    }

    /// Computes Fish-style inline ghost suffix (from history) and candidate completion tokens while typing.
    public static func liveSuggestions(
        for input: String,
        cwd: String,
        history: [String],
        pathCommands: [String],
        sshHosts: [String],
        gitBranches: [String]
    ) -> (ghostSuffix: String?, candidates: [String]) {
        let trimmedLead = input.trimmingCharacters(in: .whitespaces)
        guard !trimmedLead.isEmpty,
              !trimmedLead.hasPrefix("#"),
              !input.contains("\n") else {
            return (nil, [])
        }

        // 1. Fish-style inline ghost suffix from most recent matching history entry
        var ghostSuffix: String?
        if input.count >= 2 {
            for past in history.reversed() where past.count > input.count && past.hasPrefix(input) {
                ghostSuffix = String(past.dropFirst(input.count))
                break
            }
        }

        // 2. Token-level candidates
        let endsWithSpace = input.last == " "
        let tokens = input.split(separator: " ", omittingEmptySubsequences: true).map(String.init)

        // First token (command name completion)
        if tokens.count == 1 && !endsWithSpace {
            let cmdPrefix = tokens[0]
            guard cmdPrefix.count >= 2 else { return (ghostSuffix, []) }
            if cmdPrefix.contains("/") || cmdPrefix.hasPrefix(".") || cmdPrefix.hasPrefix("~") {
                return (ghostSuffix, completePath(prefix: input, cwd: cwd))
            }
            let lower = cmdPrefix.lowercased()
            let cmdHits = pathCommands.filter { $0.lowercased().hasPrefix(lower) && $0 != cmdPrefix }
            return (ghostSuffix, Array(cmdHits.prefix(10)))
        }

        // Argument token completion
        let currentArg = endsWithSpace ? "" : (tokens.last ?? "")
        var candidates: [String] = []
        var seen = Set<String>()

        func appendUnique(_ item: String) {
            guard !item.isEmpty, seen.insert(item).inserted else { return }
            candidates.append(item)
        }

        if let firstCmd = tokens.first?.lowercased() {
            if firstCmd == "ssh" || firstCmd == "scp" || firstCmd == "sftp" {
                for host in sshHosts where currentArg.isEmpty || host.lowercased().hasPrefix(currentArg.lowercased()) {
                    appendUnique(host)
                }
            } else if firstCmd == "git", tokens.count >= 2 {
                let sub = tokens[1].lowercased()
                if ["checkout", "switch", "merge", "rebase", "branch", "diff", "cherry-pick"].contains(sub),
                   (tokens.count == 2 && endsWithSpace) || tokens.count >= 3 {
                    for br in gitBranches where currentArg.isEmpty || br.lowercased().hasPrefix(currentArg.lowercased()) {
                        appendUnique(br)
                    }
                } else if tokens.count == 2 && !endsWithSpace {
                    let gitSubcommands = ["add", "branch", "checkout", "cherry-pick", "clone", "commit", "diff", "fetch", "init", "log", "merge", "pull", "push", "rebase", "reset", "restore", "show", "stash", "status", "switch", "tag"]
                    for subCmd in gitSubcommands where subCmd.hasPrefix(currentArg.lowercased()) {
                        appendUnique(subCmd)
                    }
                }
            }
        }

        if !currentArg.isEmpty || endsWithSpace {
            // Skip path listing on trailing empty space unless user typed `/` or `./` or `cd `
            let shouldSuggestPaths = !currentArg.isEmpty || (tokens.first?.lowercased() == "cd")
            if shouldSuggestPaths {
                for pathMatch in completePath(prefix: input, cwd: cwd) {
                    appendUnique(pathMatch)
                }
            }
        }

        return (ghostSuffix, Array(candidates.prefix(12)))
    }

    public static func loadZshHistory(limit: Int = 200) -> [String] {
        let histPath = (NSHomeDirectory() as NSString).appendingPathComponent(".zsh_history")
        guard let data = FileManager.default.contents(atPath: histPath) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var commands: [String] = []
        var currentExtendedCommand: String?

        func extendedHistoryCommand(from line: String) -> String? {
            guard line.hasPrefix(": "), let separator = line.firstIndex(of: ";") else { return nil }
            let metadata = line[line.index(line.startIndex, offsetBy: 2)..<separator]
            let fields = metadata.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 2,
                  Int64(fields[0]) != nil,
                  Int(fields[1]) != nil else {
                return nil
            }
            return String(line[line.index(after: separator)...])
        }

        let lines = text.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            // The final empty component comes from the history file's trailing newline.
            if line.isEmpty && index == lines.count - 1 { continue }
            if let command = extendedHistoryCommand(from: line) {
                if let currentExtendedCommand {
                    commands.append(currentExtendedCommand)
                }
                currentExtendedCommand = command
            } else if currentExtendedCommand != nil {
                currentExtendedCommand = (currentExtendedCommand ?? "") + "\n" + line
            } else if !line.isEmpty {
                commands.append(line)
            }
        }
        if let currentExtendedCommand {
            commands.append(currentExtendedCommand)
        }

        var seen = Set<String>()
        var result: [String] = []

        for command in commands.reversed() {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(trimmed)
            if result.count >= limit { break }
        }
        return result.reversed()
    }

    /// Completes the trailing path token inside `cwd` for Tab autocomplete in the Input Editor.
    public static func completePath(prefix: String, cwd: String) -> [String] {
        let token = prefix.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let expanded: String
        if token.hasPrefix("~") {
            expanded = (token as NSString).expandingTildeInPath
        } else if token.hasPrefix("/") {
            expanded = token
        } else {
            expanded = (cwd as NSString).appendingPathComponent(token)
        }

        let fm = FileManager.default
        let searchDir: String
        let filePrefix: String

        var isDir: ObjCBool = false
        if token.isEmpty || token.hasSuffix("/") {
            searchDir = expanded
            filePrefix = ""
        } else if fm.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue, token.hasSuffix("/") {
            searchDir = expanded
            filePrefix = ""
        } else {
            searchDir = (expanded as NSString).deletingLastPathComponent
            filePrefix = (expanded as NSString).lastPathComponent
        }

        guard let items = try? fm.contentsOfDirectory(atPath: searchDir) else { return [] }
        let matches = items.filter { item in
            if filePrefix.isEmpty { return !item.hasPrefix(".") }
            return item.lowercased().hasPrefix(filePrefix.lowercased())
        }.sorted()

        return matches.prefix(12).map { item in
            let full = (searchDir as NSString).appendingPathComponent(item)
            var subIsDir: ObjCBool = false
            let suffix = (fm.fileExists(atPath: full, isDirectory: &subIsDir) && subIsDir.boolValue) ? "/" : ""
            if token.contains("/") {
                let dirPart = (token as NSString).deletingLastPathComponent
                let joined = dirPart.isEmpty ? item : (dirPart == "/" ? "/\(item)" : "\(dirPart)/\(item)")
                return joined + suffix
            }
            return item + suffix
        }
    }

    private static func runGit(_ args: [String], cwd: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
