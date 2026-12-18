import Foundation

/// Sends requests to the TaskFlow API, adding auth and retrying failures.
final class APIClient {
    static let shared = APIClient()
    private let session = URLSession.shared
    private let retry = RetryPolicy.standard

    /// Builds, signs and sends a request, then decodes the reply.
    func send<T: Decodable>(_ endpoint: Endpoint) async throws -> T {
        var request = try RequestBuilder.make(endpoint)
        request = try await AuthInterceptor.shared.sign(request)
        let data = try await retry.run { try await self.perform(request) }
        return try ResponseDecoder.decode(data)
    }

    /// One attempt, mapping HTTP errors.
    private func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try ResponseValidator.validate(response)
        NetworkLogger.shared.log(request, response: response)
        return data
    }

    /// Uploads an attachment.
    func upload(_ file: URL, to endpoint: Endpoint) async throws {
        let request = try RequestBuilder.make(endpoint)
        _ = try await session.upload(for: request, fromFile: file)
    }
}
