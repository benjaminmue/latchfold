import CryptoKit
import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

/// Liefert eine Ausgabe fester Länge oder wirft, um die Prüfungen in `deriveKey` zu treffen.
struct BrokenKeyDerivation: KeyDerivation {
    enum Failure: Error, Equatable { case boom }

    let algorithm = KDFAlgorithm.argon2id
    var outputLength: Int?

    func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data {
        guard let outputLength else { throw Failure.boom }
        return Data(repeating: 7, count: outputLength)
    }
}

enum Fixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let password = "correct horse battery"
    static let kdf = FakeKeyDerivation()
    static let parameters = KDFParameters.argon2idDefault

    static func vault(seed: UInt64 = 1, recoveryCodeCount: Int = RecoveryCode.defaultSetSize) throws -> NewVault {
        var generator = SeededGenerator(seed: seed)
        return try VaultHeader.create(
            password: password, parameters: parameters, kdf: kdf,
            recoveryCodeCount: recoveryCodeCount, using: &generator
        )
    }

    /// Header als veränderbares JSON-Objekt, um beschädigte Dateien nachzustellen.
    static func json(of header: VaultHeader) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: header.encoded())
        return try #require(object as? [String: Any])
    }

    static func data(from json: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: json)
    }
}
