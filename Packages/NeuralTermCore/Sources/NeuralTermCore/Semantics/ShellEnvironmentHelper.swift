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

    public static func loadZshHistory(limit: Int = 200) -> [String] {
        let histPath = (NSHomeDirectory() as NSString).appendingPathComponent(".zsh_history")
        guard let data = FileManager.default.contents(atPath: histPath) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var seen = Set<String>()
        var result: [String] = []

        for rawLine in text.components(separatedBy: .newlines).reversed() {
            let cmd: String
            if rawLine.hasPrefix(":"), let semi = rawLine.firstIndex(of: ";") {
                cmd = String(rawLine[rawLine.index(after: semi)...])
            } else {
                cmd = rawLine
            }
            let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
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
