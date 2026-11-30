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

    @Test("ModelDiscoveryService parses OpenAI /models and Ollama /api/tags payloads")
    func parsesModelPayloads() throws {
        let openAIJSON = """
        {
          "object": "list",
          "data": [
            {"id": "gpt-4o", "owned_by": "openai"},
            {"id": "gpt-4o-mini", "owned_by": "openai"},
            {"id": "gpt-4o", "owned_by": "openai"}
          ]
        }
        """
        let openAIModels = try ModelDiscoveryService.parseOpenAIModelsResponse(Data(openAIJSON.utf8))
        #expect(openAIModels.map(\.id) == ["gpt-4o", "gpt-4o-mini"])

        let ollamaJSON = """
        {
          "models": [
            {"name": "qwen2.5-coder:7b"},
            {"name": "llama3.2:latest"}
          ]
        }
        """
        let ollamaModels = try ModelDiscoveryService.parseOllamaTagsResponse(Data(ollamaJSON.utf8))
        #expect(ollamaModels.map(\.id) == ["llama3.2:latest", "qwen2.5-coder:7b"])
    }

    @Test("OpenAICompatibleProvider normalizes endpoints and parses SSE, reasoning, and non-SSE payloads")
    func parsesProviderResponses() {
        let u1 = OpenAICompatibleProvider.chatCompletionsEndpoint(for: URL(string: "http://127.0.0.1:11434")!)
        #expect(u1.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")

        let u2 = OpenAICompatibleProvider.chatCompletionsEndpoint(for: URL(string: "https://api.openai.com/v1")!)
        #expect(u2.absoluteString == "https://api.openai.com/v1/chat/completions")

        let u3 = OpenAICompatibleProvider.chatCompletionsEndpoint(for: URL(string: "https://proxy.example.com/v1/chat/completions")!)
        #expect(u3.absoluteString == "https://proxy.example.com/v1/chat/completions")

        let sseReasoning = #"{"choices":[{"delta":{"reasoning_content":"checking","content":null}}]}"#
        let r1 = OpenAICompatibleProvider.extractChunks(from: Data(sseReasoning.utf8))
        #expect(r1.thinking == "checking")
        #expect(r1.content == nil)

        let nonSSE = #"{"choices":[{"message":{"content":"lsof -i :8080"}}]}"#
        let r2 = OpenAICompatibleProvider.extractChunks(from: Data(nonSSE.utf8))
        #expect(r2.content == "lsof -i :8080")
    }

    @Test("OpenAICompatibleProvider omits temperature for fixed-sampling models and recognizes Copilot/OpenAI rejection errors")
    func handlesUnsupportedTemperature() {
        #expect(OpenAICompatibleProvider.shouldOmitTemperature(forModel: "gpt-5"))
        #expect(OpenAICompatibleProvider.shouldOmitTemperature(forModel: "copilot/gpt-5-mini"))
        #expect(OpenAICompatibleProvider.shouldOmitTemperature(forModel: "o3-mini"))
        #expect(OpenAICompatibleProvider.shouldOmitTemperature(forModel: "o4-mini"))
        #expect(OpenAICompatibleProvider.shouldOmitTemperature(forModel: "deepseek-reasoner"))
        #expect(!OpenAICompatibleProvider.shouldOmitTemperature(forModel: "gpt-4o-mini"))
        #expect(!OpenAICompatibleProvider.shouldOmitTemperature(forModel: "claude-3.7-sonnet"))

        let copilotErr = "Copilot: Unsupported parameter: 'temperature' is not supported with this model. (HTTP 400, invalid_request_body, request id 00000)"
        #expect(OpenAICompatibleProvider.isUnsupportedTemperatureError(copilotErr))
        #expect(!OpenAICompatibleProvider.isUnsupportedTemperatureError("Invalid API key provided"))
    }
}
