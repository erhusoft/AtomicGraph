import Foundation

/// Turns an endpoint into a URL request.
enum RequestBuilder {
    /// Adds the base URL, query and headers.
    static func make(_ endpoint: Endpoint) throws -> URLRequest {
        var request = URLRequest(url: try baseURL().appendingPathComponent(endpoint.path))
        request.httpMethod = endpoint.method
        request.httpBody = endpoint.body
        return request
    }

    /// The API host for the current environment.
    static func baseURL() throws -> URL {
        return Environment.current.apiURL
    }
}
