import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import Testing
@testable import LatchFoldAppKit

/// Angriffe von aussen auf die laufende App: Links, die jede Website öffnen kann, Pakete von
/// anderswo und gefälschte Meldungen der Finder-Erweiterung. Geprüft wird jeweils, dass die
/// Anfrage abgelehnt wird und dass sich weder die Konfiguration noch ein Ordner ändert.
@Suite struct AdversarialTests {
    /// Links in genau der Schreibweise eines Angreifers, nicht über `BridgeRequest` gebaut.
    @Test func hostileLinksAreRejectedAndChangeNothing() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let locked = try await world.lockFolder().summary
        let open = try await world.unlockedFolder("Open")
        let plain = try world.makeFolder("Plain")
        let saves = world.store.saveCount.value
        let before = await world.service.folders()

        let folder = locked.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let home = world.home.path
        let hostile: [(String, RequestRejection)] = [
            // Form: fremdes Schema, Zusätze, unbekannte oder doppelte Parameter.
            ("latchfold://remove-protection:80?path=\(folder)", .malformedURL),
            ("latchfold://user:secret@remove-protection?path=\(folder)", .malformedURL),
            ("latchfold://remove-protection/extra?path=\(folder)", .malformedURL),
            ("latchfold://remove-protection?path=\(folder)#now", .malformedURL),
            ("latchfold://remove-protection?path=\(folder)&force=1", .malformedURL),
            ("latchfold://remove-protection?PATH=\(folder)", .malformedURL),
            ("latchfold://remove-protection?path=", .malformedURL),
            ("latchfold://remove-protection", .malformedURL),
            ("latchfold:remove-protection?path=\(folder)", .malformedURL),
            ("latchfold:///remove-protection?path=\(folder)", .malformedURL),
            ("latchfold://unlock?path=\(folder)", .malformedURL),
            ("latchfold://open?path=\(folder)", .malformedURL),
            // Ein kodierter Bindestrich ist dieselbe Aktion, kein Weg an der Prüfung vorbei.
            ("latchfold://lock%2Dnow?path=\(folder)", .notUnlocked),
            ("latchfolds://lock-now?path=\(folder)", .malformedURL),
            // Pfad: kodierte Sprünge, Nullzeichen, Zeilenumbruch, relative und übergrosse Pfade.
            ("latchfold://remove-protection?path=\(folder)%2F..%2FTax%202026", .pathNotStandardized),
            ("latchfold://remove-protection?path=%2F%2E%2E%2F%2E%2E%2Fetc", .pathNotStandardized),
            ("latchfold://change-password?path=\(folder)%00.latchfold", .pathNotStandardized),
            ("latchfold://lock?path=%2F" + String(repeating: "A", count: 1 << 20), .pathNotStandardized),
            ("latchfold://lock?path=%2F" + String(repeating: "a%2F", count: 5000), .pathNotStandardized),
            ("latchfold://lock?path=Plain", .relativePath),
            ("latchfold://lock?path=file%3A%2F%2F%2Fetc", .relativePath),
            ("latchfold://lock?path=%7E%2FDocuments", .relativePath),
            // Ort: Wurzel, Benutzerordner, Library mit der eigenen Konfiguration, Fremdes.
            ("latchfold://lock?path=%2F", .forbiddenLocation),
            ("latchfold://lock?path=\(home.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")", .forbiddenLocation),
            ("latchfold://lock?path=\(home)/Library/Application%20Support/LatchFold", .notADirectory),
            ("latchfold://lock?path=\(plain.path)%0A", .notADirectory),
            ("latchfold://lock?path=\(folder)", .notADirectory),
            ("latchfold://lock?path=\(folder).latchfold", .alreadyProtected),
            ("latchfold://lock?path=\(open.path)", .alreadyProtected),
            ("latchfold://lock-now?path=\(folder)", .notUnlocked),
            ("latchfold://lock-now?path=\(plain.path)", .notRegistered),
            ("latchfold://remove-protection?path=\(plain.path)", .notRegistered),
            ("latchfold://new-recovery-codes?path=%2Fetc", .notRegistered),
        ]
        for (text, rejection) in hostile {
            let url = try #require(URL(string: text), "\(text.prefix(80))")
            #expect(await world.service.route(.url(url)) == .rejected(rejection), "\(text.prefix(120))")
        }

        #expect(world.store.saveCount.value == saves)
        #expect(await world.service.folders() == before)
        #expect(world.exists(world.package().url) && world.exists(plain))
    }

    /// Auch ein angenommener Link tut nichts von selbst: er führt nur zu dem Fenster, das nach
    /// dem Passwort fragt. Ohne Passwort bleibt alles, wie es ist.
    @Test func acceptedLinksOnlyLeadToThePasswordPanel() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let locked = try await world.lockFolder().summary
        let saves = world.store.saveCount.value
        for action in [BridgeAction.changePassword, .newRecoveryCodes, .removeProtection] {
            let url = try #require(BridgeRequest(action: action, path: locked.path).url)
            guard case .folderPanel(_, let folder) = await world.service.route(.url(url)) else {
                Issue.record("expected the password panel for \(action)")
                continue
            }
            #expect(folder.id == locked.id && folder.state == .locked)
        }
        #expect(world.store.saveCount.value == saves)
        #expect(await world.service.folders().map(\.state) == [.locked])
        #expect(world.exists(world.package().url) && !world.exists(URL(fileURLWithPath: locked.path)))
    }

    /// Ein Paket von anderswo, dessen Header kein gewöhnlicher, gültiger Header ist: es wird
    /// nicht aufgenommen, weder per Doppelklick noch per Link, und nichts wird gespeichert.
    @Test func hostilePackagesAreNeverAdopted() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let donor = try TestWorld()
        try await donor.setUp()
        try await donor.lockFolder("Donor")
        let genuine = donor.package("Donor").url.appendingPathComponent("header.json")
        let files = FileManager.default
        let saves = world.store.saveCount.value

        func shell(_ name: String) throws -> URL {
            let package = world.home.appendingPathComponent(name + ".latchfold", isDirectory: true)
            try files.createDirectory(at: package.appendingPathComponent("data.sparsebundle"), withIntermediateDirectories: true)
            return package
        }
        let header = { (package: URL) in package.appendingPathComponent("header.json") }

        let linked = try shell("Linked")
        try files.createSymbolicLink(at: header(linked), withDestinationURL: genuine)
        let endless = try shell("Endless")
        try files.createSymbolicLink(atPath: header(endless).path, withDestinationPath: "/dev/zero")
        let piped = try shell("Piped")
        #expect(mkfifo(header(piped).path, 0o600) == 0)
        let huge = try shell("Huge")
        try (Data(contentsOf: genuine) + Data(repeating: 0x20, count: 1 << 20)).write(to: header(huge))
        // Gültiges JSON mit tausend Slots: jeder kostete je Wiederherstellungscode eine Ableitung.
        let crowded = try shell("Crowded")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: genuine)) as? [String: Any])
        let slots = try #require(json["slots"] as? [[String: Any]])
        let recovery = try #require(slots.last)
        json["slots"] = slots + (0 ..< 1000).map { index in recovery.merging(["id": "extra-\(index)"]) { $1 } }
        try JSONSerialization.data(withJSONObject: json).write(to: header(crowded))
        // Kostenparameter jenseits der Grenzen.
        let costly = try shell("Costly")
        var kdf = try #require(json["kdf"] as? [String: Any])
        kdf["memoryKiB"] = Int.max
        json["slots"] = slots
        json["kdf"] = kdf
        try JSONSerialization.data(withJSONObject: json).write(to: header(costly))

        for package in [linked, endless, piped, huge, crowded, costly] {
            let name = package.lastPathComponent
            #expect(await world.service.route(.file(package)) == .rejected(.notAPackage), "\(name)")
            let link = try #require(BridgeRequest(action: .changePassword, path: package.path).url)
            #expect(await world.service.route(.url(link)) == .rejected(.notAPackage), "\(name)")
        }
        #expect(await world.service.folders().isEmpty)
        #expect(world.store.saveCount.value == saves)
    }

    /// Jeder Prozess des Benutzers kann Meldungen der Finder-Erweiterung fälschen. Sie halten
    /// höchstens die Frist der Nichtbenutzung an. Ruhezustand und Bildschirmsperre sperren
    /// trotzdem, und Unsinn als Pfad ändert nichts.
    @Test func forgedFinderMessagesCannotKeepAFolderOpen() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        let service = world.service
        let visible = await service.visiblePaths[folder.id]

        for path in ["/", "/etc", folder.path + " 2/x", folder.location, String(repeating: "/a", count: 1 << 16)] {
            await service.handle(FinderMessage.visibility(path: path, isVisible: true))
        }
        #expect(await service.visiblePaths[folder.id] == visible)
        for text in ["", "begin:", "begin:relative", "end:~/x", "unlock:" + folder.path, String(repeating: "x", count: 1 << 20)] {
            #expect(FinderMessage(encoded: text) == nil)
        }

        // Dauerhaft "sichtbar" gemeldet: die Frist läuft nicht, die Sperre beim Ruhezustand schon.
        await service.handle(FinderMessage.visibility(path: folder.path + "/forged", isVisible: true))
        world.advance(by: 24 * 3600)
        await service.runDueChecks()
        #expect(await service.folders().first?.state == .unlocked)
        await service.handle(SystemEvent.willSleep)
        #expect(await service.folders().first?.state == .locked)
    }

    /// Der Zähler der Fehlversuche lässt sich über keinen Link und keine Meldung zurücksetzen:
    /// ein blockierter Ordner bleibt blockiert, auch mit dem richtigen Passwort.
    @Test func aBlockedFolderStaysBlockedWhateverArrives() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let locked = try await world.lockFolder().summary
        for _ in 0 ..< 5 {
            _ = try await world.service.authenticate(folder: locked.id, with: .password("wrong password 1"))
        }
        let until = TestWorld.start.addingTimeInterval(3600)

        for action in BridgeAction.allCases {
            let url = try #require(BridgeRequest(action: action, path: locked.path).url)
            _ = await world.service.route(.url(url))
        }
        await world.service.handle(FinderMessage.hello)
        await world.service.handle(FinderMessage.visibility(path: locked.path, isVisible: true))
        guard case .folderPanel(.open, let shown) = await world.service.route(.file(world.package().url)) else {
            Issue.record("expected the unlock panel")
            return
        }
        #expect(shown.state == .blocked && shown.blockedUntil == until)

        #expect(try await world.service.authenticate(folder: locked.id, with: .password(TestWorld.password))
            == .blocked(until: until, failures: 5))
        #expect(try world.store.load().registry.folder(withID: locked.id)?.lockout.totalFailures == 5)
    }
}
