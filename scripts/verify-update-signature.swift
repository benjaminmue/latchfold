#!/usr/bin/env swift
//
// Prüft die EdDSA-Signatur einer Datei gegen den öffentlichen Update-Schlüssel.
// Aufruf: swift scripts/verify-update-signature.swift <datei> <signatur-base64> <schlüssel-base64>
//
// Sparkles sign_update prüft eine Signatur nur gegen den privaten Schlüssel, mit dem es
// gerade arbeitet. Hier zählt der andere Vergleich: passt die Signatur zu dem öffentlichen
// Schlüssel, den die ausgelieferte App im Info.plist trägt? Ein Release, das mit einem
// anderen Schlüssel signiert ist, lehnt jede installierte App ab. Das fällt so vor dem
// Veröffentlichen auf und nicht erst bei den Benutzern.

import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    fail("usage: verify-update-signature.swift <file> <signature-base64> <public-key-base64>")
}
guard let content = FileManager.default.contents(atPath: arguments[1]) else { fail("cannot read \(arguments[1])") }
guard let signature = Data(base64Encoded: arguments[2]), signature.count == 64 else {
    fail("the signature is not base64 of 64 bytes")
}
guard let keyBytes = Data(base64Encoded: arguments[3]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
else { fail("the public key is not an Ed25519 key") }

guard key.isValidSignature(signature, for: content) else {
    fail("FAIL: the signature of \(arguments[1]) does not match the public update key")
}
print("OK: the signature of \(arguments[1]) matches the public update key")
