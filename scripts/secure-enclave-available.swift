// Beantwortet mit dem Exit-Code, ob dieser Mac eine Secure Enclave hat (0 = ja).
//
// Gebraucht von scripts/check-coverage.sh und vom CI: virtuelle Macs haben keine, und dort
// können die Tests, die einen echten Schlüssel der Secure Enclave anlegen, nicht laufen.
//
// Aufruf: swift scripts/secure-enclave-available.swift
import CryptoKit
import Foundation

exit(SecureEnclave.isAvailable ? 0 : 1)
