import Foundation

/// Decodes API replies with the shared date strategy.
enum ResponseDecoder {
    /// Decodes JSON with ISO 8601 dates.
    static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }
}
