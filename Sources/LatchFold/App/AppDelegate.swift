import AppKit
import LatchFoldAppKit
import LatchFoldCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?

    /// Der Controller entsteht vor dem Ende des Starts: eine URL oder ein Paket, das die App
    /// erst gestartet hat, trifft schon vor `applicationDidFinishLaunching` ein.
    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
            if EndToEndHook.runIfRequested() { return }
        #endif
        NSApp.mainMenu = MainMenu.make()
        controller = AppController(locations: Self.storage())
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller?.start(showSettings: LaunchReason.isUserLaunch)
    }

    /// URLs der Finder-Erweiterung und doppelt geklickte Pakete kommen beide hier an.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            controller?.submit(url.isFileURL ? .file(url) : .url(url))
        }
    }

    /// Erneutes Öffnen aus Programme oder Spotlight, während die App schon läuft.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            controller?.submit(.launch)
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Beim Beenden, Abmelden und Ausschalten wird zuerst alles gesperrt.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        Task {
            await controller.lockEverything()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private static func storage() -> StorageLocations {
        #if DEBUG
            // Der Prüf-Build arbeitet nie mit der echten Konfiguration, auch nicht aus Versehen.
            guard let isolated = EndToEndHook.isolatedStorage else {
                EndToEndHook.refuseWithoutStorage()
            }
            return isolated
        #else
            let fallback = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/LatchFold", isDirectory: true)
            return (try? StorageLocations.standard()) ?? StorageLocations(directory: fallback)
        #endif
    }
}
