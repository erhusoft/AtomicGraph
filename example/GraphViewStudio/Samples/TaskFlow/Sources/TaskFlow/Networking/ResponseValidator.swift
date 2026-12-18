import Foundation

/// Checks status codes.
enum ResponseValidator {
    /// Throws for 4xx and 5xx.
    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw NetworkError.invalidResponse }
        if http.statusCode == 401 { throw NetworkError.unauthorized }
        if http.statusCode >= 400 { throw NetworkError.server(http.statusCode) }
    }
}

enum NetworkError: Error { case invalidResponse, unauthorized, timedOut, server(Int) }
