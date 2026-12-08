import Foundation

struct ManagedClient: Sendable {
    let transport: ManagedTransport
    let credentials: ManagedSession
    let binding: ManagedAccountBinding?

    func request<Response: Decodable & Sendable>(
        _ path: String,
        method: ManagedMethod = .get,
        body: (any Encodable & Sendable)? = nil,
        headers: [String: String] = [:]
    ) async throws -> Response {
        let payload = try body.map { try JSONEncoder().encode($0) }
        let data = try await bytes(path, method: method, payload: payload, headers: headers)
        do { return try ManagedTransport.decoder().decode(Response.self, from: data) }
        catch { throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE") }
    }

    func bytes(
        _ path: String,
        method: ManagedMethod = .get,
        payload: Data? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        do {
            let token: String?
            if let binding { token = try await credentials.accessToken(for: binding) }
            else { token = nil }
            let response: Data
            do {
                response = try await transport.send(path, method: method, payload: payload, headers: headers, token: token)
            } catch let error as ManagedError where error.status == 401 && binding != nil {
                guard let binding else { throw error }
                let refreshed = try await credentials.accessToken(for: binding, rejected: token)
                response = try await transport.send(path, method: method, payload: payload, headers: headers, token: refreshed)
            }
            if let binding { try await credentials.check(binding) }
            return response
        } catch let error as ManagedError where error.representsAccountDeletion {
            if let binding { try await credentials.noteRemoteDeletion(binding.accountID) }
            throw error
        }
    }
}

struct ManagedTransport: Sendable {
    private struct ErrorPayload: Decodable {
        let code: String
        let requestID: String?
        let retryable: Bool?
    }

    let configuration: ManagedConfiguration
    private let session: URLSession

    init(configuration: ManagedConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        if let session {
            self.session = session
        } else {
            let options = URLSessionConfiguration.ephemeral
            options.httpCookieStorage = nil
            options.urlCache = nil
            options.timeoutIntervalForRequest = 25
            options.timeoutIntervalForResource = 180
            self.session = URLSession(configuration: options, delegate: ManagedNoRedirect(), delegateQueue: nil)
        }
    }

    func send(
        _ path: String,
        method: ManagedMethod,
        payload: Data? = nil,
        headers: [String: String] = [:],
        token: String? = nil
    ) async throws -> Data {
        var request = URLRequest(url: try route(path))
        request.httpMethod = method.rawValue
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if payload != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers where !["authorization", "cookie", "host"].contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let reply: (Data, URLResponse)
        do {
            reply = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ManagedError(status: nil, code: "NETWORK", retryable: true)
        }
        guard let response = reply.1 as? HTTPURLResponse else {
            throw ManagedError(status: nil, code: "UNSUPPORTED_RESPONSE")
        }
        if (200..<300).contains(response.statusCode) { return reply.0 }
        let envelope = try? Self.decoder().decode(ErrorPayload.self, from: reply.0)
        throw ManagedError(
            status: response.statusCode,
            code: envelope?.code ?? "HTTP_\(response.statusCode)",
            requestID: envelope?.requestID,
            retryable: envelope?.retryable ?? (response.statusCode >= 500)
        )
    }

    func route(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              let target = URL(string: path, relativeTo: configuration.baseURL)?.absoluteURL,
              target.scheme == configuration.baseURL.scheme, target.host == configuration.baseURL.host,
              target.port == configuration.baseURL.port, target.user == nil, target.password == nil else {
            throw ManagedError(status: nil, code: "INVALID_URL")
        }
        return target
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let text = try value.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: try value.singleValueContainer(), debugDescription: "Invalid service date")
        }
        return decoder
    }
}

private final class ManagedNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
