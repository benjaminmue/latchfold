import Foundation

extension Data {
    /// Kleingeschriebene Hex-Darstellung, zwei Zeichen je Byte.
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
