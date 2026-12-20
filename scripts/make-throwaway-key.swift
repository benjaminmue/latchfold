// Legt ein Schlüsselpaar zum Wegwerfen an, um den Weg einer Veröffentlichung zu proben:
// Build mit Update-Schlüssel, Disk-Image, signierter Feed. Gebraucht vom CI und für lokale
// Proben. Mit dem Schlüssel, dem installierte Kopien vertrauen, hat es nichts zu tun: der
// entsteht nur über scripts/sparkle-generate-key.sh und liegt im Schlüsselbund.
//
// Schreibt den privaten Schlüssel in die erste Datei (nur für den Benutzer lesbar, im Format
// von `generate_keys -x`) und den öffentlichen in die zweite. Gibt nichts aus. Beide Dateien
// gehören in einen temporären Ordner und nie ins Repository.
//
// Aufruf: swift scripts/make-throwaway-key.swift <private-key-file> <public-key-file>
import CryptoKit
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-throwaway-key.swift <private-key-file> <public-key-file>\n".utf8))
    exit(2)
}
let key = Curve25519.Signing.PrivateKey()
let seed = Data(key.rawRepresentation.base64EncodedString().utf8)
let publicKey = Data((key.publicKey.rawRepresentation.base64EncodedString() + "\n").utf8)
guard FileManager.default.createFile(
    atPath: CommandLine.arguments[1], contents: seed, attributes: [.posixPermissions: 0o600]
), FileManager.default.createFile(atPath: CommandLine.arguments[2], contents: publicKey) else {
    FileHandle.standardError.write(Data("error: could not write the key files\n".utf8))
    exit(1)
}
