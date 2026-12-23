import Foundation
import Security

// One Keychain item per origin. Changing the server must not silently send the
// previous server's bearer token to a different host (or an HTTP downgrade).
extension BrokerOrigin {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "VisionClaude.LiveBroker",
         kSecAttrAccount as String: url.absoluteString]
    }

    func savedToken() -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveToken(_ token: String) throws {
        let values: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: Data(token.utf8)
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LiveIssue("Could not save the broker token to Keychain.") }
    }

    func forgetToken() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw LiveIssue("Could not delete the broker token.")
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct LiveBroker {
    private let origin: BrokerOrigin
    private let token: String

    init(origin: BrokerOrigin, token: String? = nil) throws {
        guard let token = token ?? origin.savedToken(), (32...256).contains(token.utf8.count),
              token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw LiveIssue("In Settings, check and save your live broker token first.")
        }
        self.origin = origin
        self.token = token
    }

    func check(_ model: LiveModel) async throws {
        let response = try await request("models")
        guard let list = response["models"] as? [String], list.contains(model.rawValue) else {
            throw LiveIssue("This broker has no key configured for \(model.name).")
        }
    }

    func answer(model: LiveModel, sdp: String, mode: String) async throws -> String {
        guard mode.utf16.count <= 4096 else { throw LiveIssue("Shorten the mode instructions to 4,096 characters.") }
        let response = try await request("session", payload: ["model": model.rawValue, "sdp": sdp, "mode": mode])
        guard let answer = response["sdp"] as? String, answer.hasPrefix("v=0") else {
            throw LiveIssue("The broker did not return a WebRTC answer.")
        }
        return answer
    }

    private func request(_ route: String, payload: [String: String]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: origin.url.appendingPathComponent("live").appendingPathComponent(route))
        request.timeoutInterval = payload == nil ? 8 : 25
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let payload {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(payload)
        }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LiveIssue("Check the address. Use the live broker, not the Claude channel.")
        }
        guard (200...299).contains(http.statusCode) else {
            switch object["error"] as? String {
            case "unauthorized": throw LiveIssue("Check the live broker token in Settings.")
            case "model_not_configured": throw LiveIssue("Add the selected provider key to the broker.")
            case "provider_access": throw LiveIssue("Check the provider key and model access on the broker.")
            case "provider_limit": throw LiveIssue("Provider quota or rate limit reached.")
            case "start_limit": throw LiveIssue("Too many calls. Try again in a minute.")
            case "provider_timeout": throw LiveIssue("The provider took too long to respond.")
            default: throw LiveIssue("Could not negotiate media. Check the broker and model access.")
            }
        }
        return object
    }
}
