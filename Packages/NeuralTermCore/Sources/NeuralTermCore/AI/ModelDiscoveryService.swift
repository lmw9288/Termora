import Foundation

public struct DiscoveredModel: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let ownedBy: String?

    public init(id: String, ownedBy: String? = nil) {
        self.id = id
        self.ownedBy = ownedBy
    }
}

public enum ModelDiscoveryError: Error, LocalizedError {
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的 Base URL。"
        case .httpError(let code, let message):
            return "拉取模型失败 (\(code)): \(message)"
        case .emptyResponse:
            return "接口未返回可用模型。"
        }
    }
}

/// Fetches available model IDs from OpenAI-compatible `/models` endpoints
/// and Ollama `/api/tags` endpoints so users can pick models instead of typing them.
public enum ModelDiscoveryService {
    public static func fetchModels(baseURL: URL, apiKey: String) async throws -> [DiscoveredModel] {
        do {
            let openAIModels = try await fetchOpenAIModels(baseURL: baseURL, apiKey: apiKey)
            if !openAIModels.isEmpty {
                return openAIModels
            }
        } catch {
            // Fallback to Ollama native /api/tags if endpoint looks local or /v1/models isn't enabled
            if let ollamaModels = try? await fetchOllamaTags(baseURL: baseURL), !ollamaModels.isEmpty {
                return ollamaModels
            }
            throw error
        }

        if let ollamaModels = try? await fetchOllamaTags(baseURL: baseURL), !ollamaModels.isEmpty {
            return ollamaModels
        }
        throw ModelDiscoveryError.emptyResponse
    }

    public static func parseOpenAIModelsResponse(_ data: Data) throws -> [DiscoveredModel] {
        struct Payload: Decodable {
            struct Item: Decodable {
                let id: String
                let owned_by: String?
            }
            let data: [Item]?
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        var seen = Set<String>()
        var result: [DiscoveredModel] = []
        for item in decoded.data ?? [] where !item.id.isEmpty && !seen.contains(item.id) {
            seen.insert(item.id)
            result.append(DiscoveredModel(id: item.id, ownedBy: item.owned_by))
        }
        return result.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    public static func parseOllamaTagsResponse(_ data: Data) throws -> [DiscoveredModel] {
        struct Payload: Decodable {
            struct Item: Decodable {
                let name: String
            }
            let models: [Item]?
        }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        var seen = Set<String>()
        var result: [DiscoveredModel] = []
        for item in decoded.models ?? [] where !item.name.isEmpty && !seen.contains(item.name) {
            seen.insert(item.name)
            result.append(DiscoveredModel(id: item.name, ownedBy: "ollama"))
        }
        return result.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    private static func fetchOpenAIModels(baseURL: URL, apiKey: String) async throws -> [DiscoveredModel] {
        let endpoint = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ModelDiscoveryError.invalidURL
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data.prefix(256), encoding: .utf8) ?? ""
            throw ModelDiscoveryError.httpError(statusCode: http.statusCode, message: body)
        }
        return try parseOpenAIModelsResponse(data)
    }

    private static func fetchOllamaTags(baseURL: URL) async throws -> [DiscoveredModel] {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/api/tags"
        components?.query = nil
        guard let tagsURL = components?.url else {
            throw ModelDiscoveryError.invalidURL
        }
        var request = URLRequest(url: tagsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 5

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ModelDiscoveryError.emptyResponse
        }
        return try parseOllamaTagsResponse(data)
    }
}
