import Foundation

/// Zufallsbytes aus einem übergebenen Generator.
///
/// Produktiver Code übergibt `SystemRandomNumberGenerator`, der auf Apple-Plattformen
/// kryptografisch sicher ist. Tests übergeben einen Generator mit festem Startwert.
enum RandomBytes {
    static func make(count: Int, using generator: inout some RandomNumberGenerator) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices {
            bytes[index] = generator.next()
        }
        return Data(bytes)
    }
}
