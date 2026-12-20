import Foundation
import LatchFoldCore
import Sodium

/// Argon2id (Version 1.3) über libsodium. Die produktive Schlüsselableitung.
///
/// libsodium rechnet immer mit einer Spur. Ein Header, der eine andere Parallelität verlangt,
/// wird abgelehnt und nicht stillschweigend anders gerechnet.
public struct Argon2idKeyDerivation: LatchFoldCore.KeyDerivation {
    public let algorithm = KDFAlgorithm.argon2id

    public init() {}

    public func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data {
        guard parameters.parallelism == 1 else {
            throw KDFError.parallelismOutOfRange(allowed: 1...1)
        }
        // `Sodium` ist nicht für Nebenläufigkeit ausgezeichnet. Der Wert entsteht deshalb hier
        // und nicht als gemeinsame Konstante.
        let derived = Sodium().pwHash.hash(
            outputLength: KDFParameters.derivedKeyLength,
            passwd: Bytes(secret),
            salt: Bytes(salt),
            opsLimit: parameters.iterations,
            memLimit: parameters.memoryKiB * 1024,
            alg: .Argon2ID13
        )
        // libsodium nennt keinen Grund. Übrig bleiben zu wenig Arbeitsspeicher oder Werte
        // ausserhalb seiner Grenzen, etwa ein Salt mit falscher Länge.
        guard let derived else {
            throw KDFError.derivationFailed(status: -1)
        }
        return Data(derived)
    }
}
