import Foundation

/// Generates and cleans up an isolated temporary ZDOTDIR wrapper so Termora
/// can inject OSC 133 (command boundaries), OSC 633;E (exact command line),
/// and OSC 7 (working directory) without modifying the user's ~/.zshrc.
public struct ZshIntegration: Sendable {
    public let zdotdirURL: URL

    public init(sessionID: UUID = UUID()) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("neuralterm-zsh-\(sessionID.uuidString)", isDirectory: true)
        self.zdotdirURL = base
    }

    /// Writes proxy startup scripts (.zshenv, .zprofile, .zshrc, .zlogin) into `zdotdirURL`
    /// and returns the environment dictionary additions needed for the child `zsh` process.
    public func prepareEnvironment(baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) throws -> [String: String] {
        let fm = FileManager.default
        try fm.createDirectory(at: zdotdirURL, withIntermediateDirectories: true)

        let origZdotdir = baseEnvironment["ZDOTDIR"] ?? NSHomeDirectory()

        try zshenvScript.write(to: zdotdirURL.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
        try zprofileScript.write(to: zdotdirURL.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
        try zshrcScript.write(to: zdotdirURL.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try zloginScript.write(to: zdotdirURL.appendingPathComponent(".zlogin"), atomically: true, encoding: .utf8)

        var env = baseEnvironment
        env["NEURALTERM_ORIG_ZDOTDIR"] = origZdotdir
        env["ZDOTDIR"] = zdotdirURL.path
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["TERM_PROGRAM"] = "Termora"
        return env
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: zdotdirURL)
    }

    private var zshenvScript: String {
        #"""
        # Termora ZDOTDIR proxy: load user's .zshenv if present
        if [[ -n "$NEURALTERM_ORIG_ZDOTDIR" && -f "$NEURALTERM_ORIG_ZDOTDIR/.zshenv" ]]; then
            source "$NEURALTERM_ORIG_ZDOTDIR/.zshenv"
        fi
        """#
    }

    private var zprofileScript: String {
        #"""
        if [[ -n "$NEURALTERM_ORIG_ZDOTDIR" && -f "$NEURALTERM_ORIG_ZDOTDIR/.zprofile" ]]; then
            source "$NEURALTERM_ORIG_ZDOTDIR/.zprofile"
        fi
        """#
    }

    private var zloginScript: String {
        #"""
        if [[ -n "$NEURALTERM_ORIG_ZDOTDIR" && -f "$NEURALTERM_ORIG_ZDOTDIR/.zlogin" ]]; then
            source "$NEURALTERM_ORIG_ZDOTDIR/.zlogin"
        fi
        """#
    }

    private var zshrcScript: String {
        #"""
        # Restore user's ZDOTDIR first so nested tools behave normally
        _neuralterm_orig_zdotdir="$NEURALTERM_ORIG_ZDOTDIR"
        if [[ -n "$_neuralterm_orig_zdotdir" ]]; then
            export ZDOTDIR="$_neuralterm_orig_zdotdir"
        else
            unset ZDOTDIR
        fi
        unset NEURALTERM_ORIG_ZDOTDIR

        if [[ -n "$_neuralterm_orig_zdotdir" && -f "$_neuralterm_orig_zdotdir/.zshrc" ]]; then
            source "$_neuralterm_orig_zdotdir/.zshrc"
        fi

        # --- Termora Semantic Shell Integration (OSC 133 + OSC 633;E + OSC 7) ---
        if [[ -z "${NEURALTERM_SHELL_INTEGRATION_LOADED:-}" ]]; then
            export NEURALTERM_SHELL_INTEGRATION_LOADED=1
            autoload -Uz add-zsh-hook

            __neuralterm_in_command=0

            __neuralterm_escape_value() {
                local s="$1"
                s="${s//\\/\\\\}"
                s="${s//;/\\x3b}"
                s="${s//$'\n'/\\n}"
                s="${s//$'\r'/\\r}"
                s="${s//$'\a'/}"
                s="${s//$'\e'/}"
                printf '%s' "$s"
            }

            __neuralterm_emit_cwd() {
                local encoded="${PWD// /%20}"
                printf '\e]7;file://%s%s\a' "${HOST:-localhost}" "$encoded"
            }

            __neuralterm_precmd() {
                local last_exit=$?
                # Always send a completion boundary when zsh is about to show a
                # prompt. Themes and user hooks can reset shell variables between
                # preexec and precmd; conditioning this marker on our flag leaves
                # completed commands looking like they are still running.
                printf '\e]133;D;%d\a' "$last_exit"
                __neuralterm_in_command=0
                __neuralterm_emit_cwd

                if [[ "$PROMPT" != *"133;A"* ]]; then
                    local esc=$'\e'
                    local bel=$'\a'
                    PROMPT="%{${esc}]133;A${bel}%}${PROMPT}%{${esc}]133;B${bel}%}"
                fi
            }

            __neuralterm_preexec() {
                local cmd_escaped
                cmd_escaped="$(__neuralterm_escape_value "$1")"
                __neuralterm_in_command=1
                printf '\e]633;E;%s\a' "$cmd_escaped"
                printf '\e]133;C\a'
            }

            add-zsh-hook precmd __neuralterm_precmd
            add-zsh-hook preexec __neuralterm_preexec
        fi
        """#
    }
}
