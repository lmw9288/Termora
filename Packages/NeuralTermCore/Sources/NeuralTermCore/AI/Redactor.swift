import Foundation

/// Sanitizes terminal commands and outputs before sending context to an external LLM.
public struct SecretRedactor: Sendable {
    public struct Result: Equatable, Sendable {
        public let text: String
        public let redactionCount: Int

        public init(text: String, redactionCount: Int) {
            self.text = text
            self.redactionCount = redactionCount
        }
    }

    private struct Rule: Sendable {
        let pattern: String
        let replacement: String
    }

    private static let rules: [Rule] = [
        // PEM private key blocks
        Rule(
            pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            replacement: "[REDACTED_PRIVATE_KEY]"
        ),
        // Bearer / Authorization tokens
        Rule(
            pattern: #"(?i)(authorization:\s*bearer\s+)[A-Za-z0-9\-._~+/]+=*"#,
            replacement: "$1[REDACTED_TOKEN]"
        ),
        // OpenAI / Anthropic / GitHub / AWS common prefixes
        Rule(
            pattern: #"\bsk-(?:proj-|ant-)?[A-Za-z0-9\-_]{16,}\b"#,
            replacement: "[REDACTED_API_KEY]"
        ),
        Rule(
            pattern: #"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"#,
            replacement: "[REDACTED_GITHUB_TOKEN]"
        ),
        Rule(
            pattern: #"\bAKIA[0-9A-Z]{16}\b"#,
            replacement: "[REDACTED_AWS_KEY]"
        ),
        // Generic ENV-style secrets: PASSWORD=..., API_KEY=..., SECRET=..., TOKEN=...
        Rule(
            pattern: #"(?im)\b([A-Z0-9_]*(?:API_KEY|SECRET|TOKEN|PASSWORD|PASSWD|PRIVATE_KEY)[A-Z0-9_]*)\s*=\s*(['"]?)([^\s'"]{6,})\2"#,
            replacement: "$1=$2[REDACTED]$2"
        ),
    ]

    public init() {}

    public func redact(_ input: String) -> Result {
        var current = input
        var totalHits = 0

        for rule in Self.rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            let fullRange = NSRange(current.startIndex..<current.endIndex, in: current)
            let matches = regex.numberOfMatches(in: current, range: fullRange)
            if matches > 0 {
                totalHits += matches
                current = regex.stringByReplacingMatches(
                    in: current,
                    range: fullRange,
                    withTemplate: rule.replacement
                )
            }
        }

        return Result(text: current, redactionCount: totalHits)
    }
}
