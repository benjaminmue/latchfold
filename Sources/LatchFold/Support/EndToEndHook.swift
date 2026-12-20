#if DEBUG
    import AppKit
    import LatchFoldAppKit
    import LatchFoldCore

    /// Prüfhaken für `scripts/e2e-check.sh`. Nur in Debug-Builds enthalten, im Release fehlt
    /// diese Datei vollständig. Er arbeitet ausschliesslich mit einer eigenen Ablage aus
    /// `LATCHFOLD_E2E_STORAGE` und rührt die echte Konfiguration nie an.
    ///
    /// Aufruf: `LatchFold --e2e <befehl> [<ordner>]`. Ein Befehl pro Prozess, das Ergebnis steht
    /// auf der Standardausgabe, der Exit-Code ist 0 bei Erfolg.
    enum EndToEndHook {
        private static let environment = ProcessInfo.processInfo.environment

        static var isolatedStorage: StorageLocations? {
            environment["LATCHFOLD_E2E_STORAGE"].map { StorageLocations(directory: URL(fileURLWithPath: $0)) }
        }

        /// Hält fest, was die laufende App aus einer Anfrage gemacht hat, damit das Skript
        /// abgelehnte URLs nachweisen kann.
        static func record(_ presentation: Presentation) {
            log("\(presentation)")
        }

        /// Schreibt eine Zeile ins Protokoll des Prüfskripts.
        static func log(_ line: String) {
            guard let path = environment["LATCHFOLD_E2E_LOG"],
                  let handle = FileHandle(forWritingAtPath: path)
            else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("\(line)\n".utf8))
        }

        @MainActor static func runIfRequested() -> Bool {
            let arguments = CommandLine.arguments
            guard let flag = arguments.firstIndex(of: "--e2e"), arguments.count > flag + 1 else { return false }
            guard let storage = isolatedStorage else {
                refuseWithoutStorage()
            }
            let command = arguments[flag + 1]
            let path = arguments.count > flag + 2 ? arguments[flag + 2] : ""
            let service = FolderService(environment: .live(
                locations: storage, touchIDKeys: { _ in nil }, finderEventsAvailable: { false }, publish: { $0.post() },
                refreshFinder: { _ in }
            ))
            Task {
                do {
                    try await service.start()
                    finish(try await run(command, path: path, service: service), code: 0)
                } catch {
                    finish("error: \(error)", code: 1)
                }
            }
            return true
        }

        /// Ohne eigene Ablage läuft der Prüf-Build nicht, weder als Befehl noch als App.
        static func refuseWithoutStorage() -> Never {
            finish("LATCHFOLD_E2E_STORAGE is not set: the debug build never uses the real settings", code: 2)
        }

        private static func finish(_ line: String, code: Int32) -> Never {
            print(line)
            exit(code)
        }

        private static func run(_ command: String, path: String, service: FolderService) async throws -> String {
            let password = environment["LATCHFOLD_E2E_PASSWORD"] ?? ""
            switch command {
            case "setup":
                try await service.setInitialAppPassword(password, confirmation: password)
                return "app password set"
            case "lock":
                let folder = URL(fileURLWithPath: path)
                let vault = try await service.makeVault(
                    password: password, confirmation: password, folderName: folder.lastPathComponent,
                    allowTouchID: false
                )
                let locked = try await service.lock(folder: folder, vault: vault)
                return "locked \(locked.revealURL.path) codes=\(vault.recoveryCodes.count)"
            case "snapshots":
                return try await EndToEndSnapshots.run(
                    service: service, workFolder: URL(fileURLWithPath: path), password: password
                )
            case "list":
                return await service.folders().map { "\($0.path) \($0.state.rawValue)" }.joined(separator: "\n")
            default:
                return try await run(command, on: folderID(atPath: path, service: service),
                                     password: password, service: service)
            }
        }

        private static func run(
            _ command: String, on id: UUID, password: String, service: FolderService
        ) async throws -> String {
            switch command {
            case "wrong-password":
                return "\(try await service.authenticate(folder: id, with: .password(password + " wrong")))"
            case "lock-now":
                return "\(try await service.lockNow(folder: id))"
            case "unlock":
                return "unlocked \(try await service.open(grant(id, password, service)).path)"
            case "remove-protection":
                return "restored \(try await service.removeProtection(grant(id, password, service)).path)"
            default:
                throw HookError.unknownCommand(command)
            }
        }

        private static func folderID(atPath path: String, service: FolderService) async throws -> UUID {
            let wanted = FolderPath.canonical(path)
            guard let folder = await service.folders().first(where: { $0.path == wanted }) else {
                throw HookError.unknownFolder(path)
            }
            return folder.id
        }

        private static func grant(_ id: UUID, _ password: String, _ service: FolderService) async throws -> Grant {
            guard case .granted(let grant, _) = try await service.authenticate(folder: id, with: .password(password))
            else { throw HookError.passwordRejected }
            return grant
        }

        private enum HookError: Error {
            case unknownCommand(String)
            case unknownFolder(String)
            case passwordRejected
        }
    }
#endif
