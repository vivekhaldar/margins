import Foundation
import Security

/// Any server speaking the OpenAI Chat Completions API: OpenAI, OpenRouter, Azure-compatible
/// gateways, Ollama, LM Studio, vLLM…
public final class OpenAICompatibleProvider: ModelProvider {
    public let kind: ProviderKind = .openAICompatible
    public let displayName: String
    private let baseURL: URL
    private let apiKey: String?
    private let session: URLSession

    public init(displayName: String, baseURL: URL, apiKey: String?, session: URLSession = .shared) {
        self.displayName = displayName
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
    }

    private func req(_ path: String) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path))
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty { r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        r.timeoutInterval = 300
        return r
    }

    public func availableModels() async throws -> [ModelInfo] {
        let (data, resp) = try await session.data(for: req("models"))
        try check(resp, data)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = obj?["data"] as? [[String: Any]] ?? []
        return list.compactMap { ($0["id"] as? String).map { ModelInfo(id: $0) } }.sorted { $0.id < $1.id }
    }

    public enum ResponseFormatMode: Sendable, Equatable {
        case strictJSONSchema
        case jsonObject
        case unconstrained
    }

    public func generate(_ request: GenerationRequest) async throws -> String {
        guard let model = request.model, !model.isEmpty else {
            throw ProviderError.notConfigured("Choose a model for \(displayName).")
        }
        let modes: [ResponseFormatMode] = request.outputSchema == nil
            ? [.unconstrained]
            : [.strictJSONSchema, .jsonObject, .unconstrained]
        var lastError: Error?
        for (index, mode) in modes.enumerated() {
            do {
                return try await sendCompletion(request, model: model, formatMode: mode)
            } catch let error as SchemaRejectionError {
                lastError = error.underlying
                if index == modes.count - 1 { throw error.underlying }
            }
        }
        throw lastError ?? ProviderError.protocolError("\(displayName) returned no response.")
    }

    private struct SchemaRejectionError: Error {
        let underlying: ProviderError
    }

    private func sendCompletion(
        _ request: GenerationRequest, model: String, formatMode: ResponseFormatMode
    ) async throws -> String {
        var r = req("chat/completions")
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: Self.requestBody(request, model: model, formatMode: formatMode))
        let (data, resp) = try await session.data(for: r)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            let err = ProviderError.protocolError(
                "\(displayName) HTTP \(h.statusCode): \(String(decoding: data.prefix(400), as: UTF8.self))"
            )
            if formatMode != .unconstrained, Self.isSchemaRejection(statusCode: h.statusCode, data: data) {
                throw SchemaRejectionError(underlying: err)
            }
            throw err
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let choices = obj?["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            throw ProviderError.protocolError("Unexpected response: \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        return content
    }

    static func isSchemaRejection(statusCode: Int, data: Data) -> Bool {
        guard statusCode == 400 || statusCode == 422 else { return false }
        let text = String(decoding: data.prefix(800), as: UTF8.self).lowercased()
        let hints = ["response_format", "json_schema", "json_object", "strict", "structured output", "unsupported"]
        return hints.contains { text.contains($0) }
    }

    static func requestBody(
        _ request: GenerationRequest, model: String, formatMode: ResponseFormatMode = .strictJSONSchema
    ) throws -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": request.system],
                         ["role": "user", "content": request.prompt]],
        ]
        if let json = request.outputSchema {
            switch formatMode {
            case .strictJSONSchema:
                guard let schema = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                    throw ProviderError.protocolError("Output schema must be a JSON object.")
                }
                body["response_format"] = [
                    "type": "json_schema",
                    "json_schema": ["name": request.outputSchemaName, "strict": true, "schema": schema],
                ]
            case .jsonObject:
                body["response_format"] = ["type": "json_object"]
            case .unconstrained:
                break
            }
        }
        return body
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw ProviderError.protocolError("\(displayName) HTTP \(h.statusCode): \(String(decoding: data.prefix(400), as: UTF8.self))")
        }
    }
}

/// API keys live in the login Keychain, never in preferences or documents.
public enum Keychain {
    static let service = "com.vivekhaldar.margins"

    public static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    public static func set(_ value: String, for account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if value.isEmpty {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let attributes = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(q as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
