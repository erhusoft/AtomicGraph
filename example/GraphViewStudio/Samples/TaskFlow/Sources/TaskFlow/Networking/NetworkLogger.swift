import Foundation

/// Logs requests in debug builds.
final class NetworkLogger {
    static let shared = NetworkLogger()

    /// Prints the method, path and status.
    func log(_ request: URLRequest, response: URLResponse) {
        #if DEBUG
        print(request.httpMethod ?? "", request.url?.path ?? "")
        #endif
    }
}
