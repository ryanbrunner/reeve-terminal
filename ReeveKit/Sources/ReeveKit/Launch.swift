import Foundation

/// How a card's terminal starts Claude Code.
public enum Launch {
    /// The events whose hooks report back to Reeve.
    public static let hookedEvents = ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Notification", "Stop", "SessionEnd"]

    /// Settings layered over the person's own with `--settings`: one hook per
    /// event, posting its payload to Reeve. The port and card come from the
    /// environment, so the settings never change and a resumed session posts
    /// to whichever Reeve started it. The card rides in the URL rather than
    /// being looked up by session, because `/clear` starts a new session in
    /// the same terminal. Reeve's answer is the hook's output: empty, except
    /// where VIBES MODE answers a question for nobody. `-m 5` and `|| true`
    /// keep a Reeve that has gone away from holding Claude up or showing it an
    /// error.
    ///
    /// Claude may read and write the review files in `reviewsDir` without
    /// asking, since that is how it answers a person's review comments.
    public static func hookSettings(reviewsDir: String? = nil) -> String {
        let hook: [String: Any] = [
            "type": "command",
            "command": "[ -n \"$REEVE_HOOK_PORT\" ] && curl -s -m 5 --data-binary @- \"http://127.0.0.1:$REEVE_HOOK_PORT/hook/$REEVE_CARD_ID\" 2>/dev/null || true",
        ]
        var hooks: [String: Any] = [:]
        for event in hookedEvents {
            var matcher: [String: Any] = ["hooks": [hook]]
            if ["PreToolUse", "PermissionRequest", "PostToolUse"].contains(event) { matcher["matcher"] = "*" }
            hooks[event] = [matcher]
        }
        var settings: [String: Any] = ["hooks": hooks]
        if let reviewsDir {
            // `//` makes a rule's path absolute.
            let files = "/" + (reviewsDir.hasSuffix("/") ? reviewsDir : reviewsDir + "/") + "*.json"
            settings["permissions"] = ["allow": ["Read(\(files))", "Edit(\(files))"]]
        }
        let data = try! JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// The models a card can be started on, as `--model` aliases.
    public static let models = ["fable", "opus", "sonnet", "haiku"]
    /// The effort levels a card can be started at, as `--effort` takes them.
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]

    /// `claude`'s arguments for a card: a new session under the card's id, in
    /// the mode the card was started in, or the card's session picked up again.
    /// The card's model and effort come along on a resume too, so a card woken
    /// after a restart keeps them. A prompt goes in either way: a resumed
    /// session takes it as its next turn.
    /// With `gloss`, the command for a Gloss Reeve can host, a card started in
    /// Design is told, every time it starts, to take feedback through Gloss.
    /// `extra` comes after the card's own flags and before the prompt: a
    /// steward's tool restriction and brief (`Steward.arguments`).
    public static func claudeArguments(for card: Card, prompt: String? = nil, reviewsDir: String? = nil, gloss: String? = nil, extra: [String] = []) -> [String] {
        var args = card.hasConversation
            ? ["--resume", card.sessionId.uuidString.lowercased()]
            : ["--session-id", card.sessionId.uuidString.lowercased()]
        args += ["--settings", hookSettings(reviewsDir: reviewsDir)]
        if let model = card.model { args += ["--model", model] }
        if let effort = card.effort { args += ["--effort", effort] }
        if let gloss, card.startMode == .design { args += ["--append-system-prompt", Gloss.designFeedback(gloss: gloss)] }
        // Only a fresh session: a resumed one is wherever the person left it,
        // and plan mode again would undo an approved plan.
        if let mode = card.startMode, !card.hasConversation {
            args += ["--permission-mode", mode.permissionMode]
        }
        args += extra
        if let prompt, !prompt.isEmpty {
            // A fresh design session hands its brief to `/design`.
            let mode = card.hasConversation ? nil : card.startMode
            args.append(mode?.firstPrompt(prompt) ?? prompt)
        }
        return args
    }

    /// A shell command line that runs `executable` with `args`, each quoted.
    public static func commandLine(_ executable: String, _ args: [String]) -> String {
        ([executable] + args).map(shellQuote).joined(separator: " ")
    }

    /// What a card's login shell runs: `claude`, with `cliDirectory` (where the
    /// app keeps `reeve`) put first on PATH. Done here rather than in the
    /// environment, so the person's profile, which runs first, can't put
    /// another `reeve` ahead of it.
    public static func shellCommand(_ claude: String, _ args: [String], cliDirectory: String?) -> String {
        let exec = "exec " + commandLine(claude, args)
        guard let cliDirectory else { return exec }
        return "export PATH=\(shellQuote(cliDirectory)):\"$PATH\"; " + exec
    }

    public static func shellQuote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isLetter || $0.isNumber || "-_./=:@%+".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The environment a card's shell starts with: Reeve's own, minus what
    /// would make `claude` think it is running inside another Claude Code
    /// session, plus what the hooks need, and `GLOSS_HOST`, so a `gloss open`
    /// in the card shows the page in its Preview tab rather than a window.
    public static func environment(base: [String: String], hookPort: UInt16, cardId: UUID) -> [String: String] {
        var env = base.filter { key, _ in
            !(key == "CLAUDECODE" || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDE_PID" || key == "CLAUDE_EFFORT")
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Reeve"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["REEVE_HOOK_PORT"] = String(hookPort)
        env["REEVE_CARD_ID"] = cardId.uuidString
        env["GLOSS_HOST"] = Gloss.hostURL(port: hookPort, cardId: cardId)
        return env
    }
}
