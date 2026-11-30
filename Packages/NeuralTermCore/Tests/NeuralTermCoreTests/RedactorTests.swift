import Foundation
import Testing
@testable import NeuralTermCore

@Suite("Redactor & Integration Tests")
struct RedactorTests {
    @Test("Redacts common API keys, Bearer headers, and env secrets")
    func redactsSecrets() {
        let redactor = SecretRedactor()
        let sample = """
        export OPENAI_API_KEY="sk-proj-TEST-fixture"
        curl -H "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig" https://api.example.com
        GITHUB_TOKEN=ghp_TEST_FIXTURE_TOKEN_123
        """

        let result = redactor.redact(sample)
        #expect(result.redactionCount >= 3)
        #expect(!result.text.contains("sk-proj-TEST-fixture"))
        #expect(!result.text.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!result.text.contains("ghp_TEST_FIXTURE_TOKEN_123"))
    }

    @Test("ZshIntegration creates proxy files and cleans up")
    func zshIntegrationLifecycle() throws {
        let integration = ZshIntegration()
        let env = try integration.prepareEnvironment(baseEnvironment: ["HOME": "/Users/testuser"])
        #expect(env["ZDOTDIR"] == integration.zdotdirURL.path)
        #expect(env["NEURALTERM_ORIG_ZDOTDIR"] == "/Users/testuser")

        let zshrcPath = integration.zdotdirURL.appendingPathComponent(".zshrc").path
        let content = try String(contentsOfFile: zshrcPath, encoding: .utf8)
        #expect(content.contains("133;A"))
        #expect(content.contains("633;E"))
        #expect(FileManager.default.fileExists(atPath: zshrcPath))

        integration.cleanup()
        #expect(!FileManager.default.fileExists(atPath: zshrcPath))
    }
}
