import Foundation
import Security

public enum SecretStoreError: Error, LocalizedError, Sendable {
    case keychainStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .keychainStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))"
        case .encodingFailed:
            return "Failed to encode secret as UTF-8"
        }
    }
}

/// Abstraction for secure local secret storage (backed by macOS Keychain in production).
public protocol SecretStore: Sendable {
    func load(account: String) throws -> String?
    func save(_ value: String, account: String) throws
    func delete(account: String) throws
}

/// Stores secrets securely in the macOS login Keychain using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
public struct KeychainSecretStore: SecretStore, Sendable {
    public let service: String

    public init(service: String = "dev.ccrec.app") {
        self.service = service
    }

    public func load(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainStatus(status)
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    public func save(_ value: String, account: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw SecretStoreError.encodingFailed
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw SecretStoreError.keychainStatus(updateStatus)
        }
        var addQuery = query
        for (k, v) in attributes {
            addQuery[k] = v
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SecretStoreError.keychainStatus(addStatus)
        }
    }

    public func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychainStatus(status)
        }
    }
}

/// Utilities for formatting, validating, and verifying Anthropic API keys.
public enum AnthropicAPIKey {
    public static let keychainAccount = "anthropic-api-key"

    public static let defaultModels: [String] = [
        "claude-sonnet-4-6",
        "claude-opus-4-6",
        "claude-haiku-4-5",
    ]

    /// Masks an API key for safe display (e.g. `sk-ant-api03-••••••abcd`).
    public static func masked(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "" }
        if key.count <= 8 {
            return String(repeating: "•", count: key.count)
        }
        let prefixLen = key.hasPrefix("sk-ant-") ? min(13, key.count - 4) : min(6, key.count - 4)
        let prefix = key.prefix(prefixLen)
        let suffix = key.suffix(4)
        return "\(prefix)••••••\(suffix)"
    }

    /// Returns true if the key has the standard Anthropic `sk-ant-` prefix.
    public static func hasExpectedPrefix(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("sk-ant-")
    }

    public enum VerifyResult: Equatable, Sendable {
        case valid(modelCount: Int)
        case unauthorized
        case httpError(Int, String)
        case networkError(String)
    }

    /// Validates an Anthropic API key without consuming any tokens by calling `GET /v1/models`.
    public static func verify(
        apiKey: String,
        endpoint: URL = URL(string: "https://api.anthropic.com/v1/models?limit=1")!,
        timeout: TimeInterval = 10
    ) async -> VerifyResult {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unauthorized }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue(trimmed, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .networkError("Non-HTTP response")
            }
            if http.statusCode == 200 {
                let count = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                    .flatMap { $0["data"] as? [Any] }?
                    .count ?? 0
                return .valid(modelCount: count)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return .unauthorized
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            return .httpError(http.statusCode, String(body.prefix(200)))
        } catch {
            return .networkError(error.localizedDescription)
        }
    }
}
