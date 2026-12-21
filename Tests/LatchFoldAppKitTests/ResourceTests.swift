import Foundation
import LatchFoldBridge
import LatchFoldEngine
import Testing

/// Prüft, was nur zusammen stimmt: Texte in beiden Sprachen, Schlüssel im Code, Angaben im
/// Info.plist. Die Dateien liegen im Repo neben den Quellen.
@Suite struct ResourceTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func strings(_ path: String) throws -> [String: String] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    private static func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    /// Platzhalter eines Textes in fester Reihenfolge, etwa `%1$d` und `%@`.
    private static func placeholders(in text: String) -> [String] {
        text.matches(of: /%(\d+\$)?[@d]/).map { String($0.output.0) }.sorted()
    }

    @Test(arguments: ["Resources", "Resources/Extension"])
    func bothLanguagesHaveTheSameKeysAndPlaceholders(directory: String) throws {
        let english = try Self.strings(directory + "/en.lproj/Localizable.strings")
        let german = try Self.strings(directory + "/de.lproj/Localizable.strings")
        #expect(Set(english.keys) == Set(german.keys))
        for (key, text) in english {
            #expect(Self.placeholders(in: text) == Self.placeholders(in: german[key] ?? ""), "\(key)")
            #expect(!text.isEmpty && german[key]?.isEmpty == false, "\(key)")
        }
    }

    /// Jeder Schlüssel, den die App nachschlägt, hat einen Text, und kein Text ist verwaist.
    @Test func everyKeyUsedByTheAppExists() throws {
        let english = try Self.strings("Resources/en.lproj/Localizable.strings")
        let sources = Self.root.appendingPathComponent("Sources/LatchFold")
        var used = Set<String>()
        for case let file as URL in try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            where file.pathExtension == "swift" {
            let code = try String(contentsOf: file, encoding: .utf8)
            used.formUnion(code.matches(of: /"([a-zA-Z]+(\.[a-zA-Z]+)+\.?)"/).map { String($0.output.1) })
        }
        // Zusammengesetzte Schlüssel: Bereiche der Einstellungen sowie Einzahl und Mehrzahl.
        let known = Set(english.keys.map { key in
            for suffix in [".one", ".other"] where key.hasSuffix(suffix) {
                return String(key.dropLast(suffix.count))
            }
            return key.hasPrefix("settings.section.") ? "settings.section." : key
        })
        #expect(known.subtracting(used) == [])
        let prefixes = ["button.", "menu.", "password.", "touchid.", "codes.", "working.", "wizard.", "panel.",
                        "lockNow.", "failure.", "recovery.", "state.", "config.", "firstRun.", "settings."]
        let lookedUp = used.filter { key in prefixes.contains { key.hasPrefix($0) } }
        #expect(lookedUp.subtracting(known) == [])
    }

    /// Die Ablehnung für Cloud-Ordner: mit Namen des Dienstes und ohne, in beiden Sprachen,
    /// mit Grund und Ausweg. Die frühere Warnung, die das Sperren noch zuliess, gibt es nicht mehr.
    @Test(arguments: [
        ("en", "LatchFold cannot lock folders in ", "conflicting copies", "your home folder"),
        ("de", "LatchFold kann keine Ordner in ", "Konfliktkopien", "deinen Benutzerordner"),
    ])
    func syncedFoldersAreRefusedInWords(language: String, start: String, reason: String, advice: String) throws {
        let texts = try Self.strings("Resources/\(language).lproj/Localizable.strings")
        let named = try #require(texts["failure.syncedLocation"])
        let generic = try #require(texts["failure.syncedLocation.generic"])
        #expect(named.hasPrefix(start + "%@") && Self.placeholders(in: generic).isEmpty)
        for text in [named, generic] {
            #expect(text.hasPrefix(start) && text.contains(reason) && text.contains(advice))
        }
        #expect(texts["wizard.notice.sync"] == nil)
    }

    /// Die Ablehnung eines Ordners, der sich nachher nicht löschen liesse: je Hindernis ein Text
    /// für einen Eintrag und einer für den Ordner selbst, in beiden Sprachen, mit der Zusage,
    /// dass nichts verändert wurde, und dem Ort, an dem der Benutzer es behebt. Bleibt trotzdem
    /// etwas vom Original liegen, nennen die Texte Ordner und Pfad.
    @Test(arguments: [
        ("en", "Nothing was changed.", "Finder › Get Info, then try again.", "Check it and remove it yourself"),
        ("de", "Es wurde nichts verändert.", "Finder › Informationen, dann versuche es erneut.", "Prüfe ihn und entferne ihn selbst"),
    ])
    func foldersThatCannotBeRemovedAreRefusedInWords(language: String, promise: String, place: String, advice: String) throws {
        let texts = try Self.strings("Resources/\(language).lproj/Localizable.strings")
        for obstacle in RemovalObstacle.allCases {
            let item = try #require(texts["failure.cannotRemove.item.\(obstacle.rawValue)"])
            let folder = try #require(texts["failure.cannotRemove.folder.\(obstacle.rawValue)"])
            #expect(Self.placeholders(in: item) == ["%@"] && Self.placeholders(in: folder).isEmpty, "\(obstacle)")
            for text in [item, folder] {
                #expect(text.contains(promise) && text.hasSuffix(place), "\(obstacle)")
            }
        }
        for key in ["failure.originalRemains", "recovery.originalRemains.text"] {
            let text = try #require(texts[key])
            #expect(Self.placeholders(in: text) == ["%1$@", "%2$@"] && text.contains(advice), "\(key)")
        }
    }

    @Test func extensionTextsCoverEveryMenuAction() throws {
        let texts = try Self.strings("Resources/Extension/en.lproj/Localizable.strings")
        #expect(Set(texts.keys) == Set(BridgeAction.allCases.map(\.titleKey) + ["badge.unlocked"]))
    }

    /// Schweizer Rechtschreibung und kein Geviertstrich, in keiner Sprache.
    @Test func textsFollowTheWritingRules() throws {
        for path in ["Resources/en.lproj/Localizable.strings", "Resources/de.lproj/Localizable.strings",
                     "Resources/Extension/en.lproj/Localizable.strings",
                     "Resources/Extension/de.lproj/Localizable.strings",
                     "Resources/de.lproj/InfoPlist.strings"] {
            let text = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
            #expect(!text.contains("\u{2014}"), "\(path)")
            #expect(!text.contains("\u{DF}"), "\(path)")
        }
    }

    @Test func appBundleDeclaresSchemeAndPackageType() throws {
        let info = try Self.plist("Resources/Info.plist")
        #expect(info["CFBundleIdentifier"] as? String == "ch.bebamu.latchfold")
        // App, Erweiterung und der oberste Abschnitt im CHANGELOG tragen dieselbe Version.
        let changelog = try String(contentsOf: Self.root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let newest = changelog.split(separator: "\n").first { $0.hasPrefix("## ") }?
            .dropFirst(3).split(separator: " ").first.map(String.init)
        let version = try #require(info["CFBundleShortVersionString"] as? String)
        #expect(version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil)
        #expect(newest == version)
        #expect(try Self.plist("Resources/Extension/Info.plist")["CFBundleShortVersionString"] as? String == version)
        #expect(info["LSUIElement"] as? Bool == true)

        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]])?.first?["CFBundleURLSchemes"] as? [String]
        #expect(schemes == [BridgeRequest.scheme])

        let exported = try #require((info["UTExportedTypeDeclarations"] as? [[String: Any]])?.first)
        #expect(exported["UTTypeIdentifier"] as? String == "ch.bebamu.latchfold.vault")
        #expect((exported["UTTypeConformsTo"] as? [String])?.contains("com.apple.package") == true)
        let tags = exported["UTTypeTagSpecification"] as? [String: [String]]
        #expect(tags?["public.filename-extension"] == [VaultPackage.pathExtension])

        let document = try #require((info["CFBundleDocumentTypes"] as? [[String: Any]])?.first)
        #expect(document["LSHandlerRank"] as? String == "Owner")
        #expect(document["LSItemContentTypes"] as? [String] == ["ch.bebamu.latchfold.vault"])
    }

    /// Die App trägt genau eine Ausnahme der Hardened Runtime: ohne sie lädt ein ad hoc
    /// signiertes Programm Sparkle nicht. Jede weitere wäre eine Lockerung und fällt hier auf.
    @Test func appCarriesOnlyTheEntitlementSparkleNeeds() throws {
        let entitlements = try Self.plist("Resources/LatchFold.entitlements")
        #expect(entitlements["com.apple.security.cs.disable-library-validation"] as? Bool == true)
        #expect(entitlements.count == 1)
    }

    /// Updates: Feed bei GitHub über HTTPS, Signatur für Feed und Update verlangt, kein
    /// Systemprofil, keine Installer-Pakete, kein JavaScript in den Hinweisen zur Version.
    @Test func updateFeedIsSignedAndSendsNoProfile() throws {
        let info = try Self.plist("Resources/Info.plist")
        #expect(info["SUFeedURL"] as? String
            == "https://github.com/benjaminmue/latchfold/releases/latest/download/appcast.xml")
        // Den Schlüssel setzt scripts/build-app.sh aus Resources/SparklePublicKey.txt ein.
        #expect(info["SUPublicEDKey"] as? String == "SPARKLE_PUBLIC_KEY")
        #expect(info["SUScheduledCheckInterval"] as? Int == 7 * 24 * 60 * 60)
        for key in ["SUEnableAutomaticChecks", "SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed",
                    "SURequireFeedBundleIdentifier"] {
            #expect(info[key] as? Bool == true, "\(key)")
        }
        for key in ["SUEnableSystemProfiling", "SUAllowsPackageUpdates", "SUEnableJavaScript"] {
            #expect(info[key] as? Bool == false, "\(key)")
        }
    }

    @Test func extensionBundleIsASandboxedFinderSyncExtension() throws {
        let info = try Self.plist("Resources/Extension/Info.plist")
        #expect((info["CFBundleIdentifier"] as? String)?.hasPrefix("ch.bebamu.latchfold.") == true)
        let attributes = info["NSExtension"] as? [String: Any]
        #expect(attributes?["NSExtensionPointIdentifier"] as? String == "com.apple.FinderSync")
        #expect(attributes?["NSExtensionPrincipalClass"] as? String == "FinderSync")
        let entitlements = try Self.plist("Resources/Extension/LatchFoldFinder.entitlements")
        #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(entitlements.count == 1)
    }
}
