import Foundation
import LatchFoldBridge
import Testing

@Suite struct BridgeRequestTests {
    @Test(arguments: BridgeAction.allCases)
    func roundTripsEveryAction(action: BridgeAction) throws {
        let request = BridgeRequest(action: action, path: "/Users/test/Tax 2026 & Söhne?#")
        let url = try #require(request.url)
        #expect(url.scheme == "latchfold")
        #expect(url.host == action.rawValue)
        #expect(!url.absoluteString.contains(" "))
        #expect(BridgeRequest(url: url) == request)
    }

    @Test func actionNamesAreLowercaseAndHaveMenuTitles() {
        #expect(BridgeAction.allCases.map(\.rawValue)
            == ["lock", "lock-now", "change-password", "new-recovery-codes", "remove-protection"])
        #expect(BridgeAction.lockNow.titleKey == "menu.lock-now")
        #expect(BridgeAction.allCases.allSatisfy { $0.rawValue == $0.rawValue.lowercased() })
    }

    @Test func schemeAndHostIgnoreCase() throws {
        let url = try #require(URL(string: "LatchFold://LOCK-NOW?path=/a"))
        #expect(BridgeRequest(url: url) == BridgeRequest(action: .lockNow, path: "/a"))
    }

    @Test(arguments: [
        "https://lock?path=/a",
        "latchfold://destroy?path=/a",
        "latchfold://?path=/a",
        "latchfold:lock?path=/a",
        "latchfold://lock",
        "latchfold://lock?path=",
        "latchfold://lock?path",
        "latchfold://lock?file=/a",
        "latchfold://lock?path=/a&path=/b",
        "latchfold://lock?path=/a&force=1",
        "latchfold://lock/extra?path=/a",
        "latchfold://user@lock?path=/a",
        "latchfold://user:secret@lock?path=/a",
        "latchfold://lock:80?path=/a",
        "latchfold://lock?path=/a#fragment",
        "file:///Users/test/Tax.latchfold",
    ])
    func rejectsEverythingElse(text: String) throws {
        #expect(BridgeRequest(url: try #require(URL(string: text))) == nil)
    }
}

@Suite struct FinderMessageTests {
    @Test(arguments: [
        (FinderMessage.hello, "hello"),
        (.visibility(path: "/a/Tax 2026", isVisible: true), "begin:/a/Tax 2026"),
        (.visibility(path: "/a/b:c", isVisible: false), "end:/a/b:c"),
    ])
    func encodesAndDecodes(message: FinderMessage, text: String) {
        #expect(message.encoded == text)
        #expect(FinderMessage(encoded: text) == message)
    }

    @Test(arguments: ["", "Hello", "begin:", "begin:relative", "end:", "end:relative/path", "open:/a", "/a"])
    func rejectsUnknownText(text: String) {
        #expect(FinderMessage(encoded: text) == nil)
    }

}

@Suite struct BridgeChannelTests {
    @Test func releaseAppAndExtensionShareTheKnownNames() {
        for identifier in ["ch.bebamu.latchfold", "ch.bebamu.latchfold.finder"] {
            let channel = BridgeChannel(bundleIdentifier: identifier)
            #expect(channel.appIdentifier == "ch.bebamu.latchfold")
            #expect(channel.finderMessageName.rawValue == "ch.bebamu.latchfold.finder")
            #expect(channel.folderStateName.rawValue == "ch.bebamu.latchfold.state")
        }
    }

    @Test func debugBuildNeverSharesANameWithTheRelease() {
        let release = BridgeChannel(bundleIdentifier: "ch.bebamu.latchfold")
        let releaseNames = [release.finderMessageName, release.folderStateName]
        for identifier in ["ch.bebamu.latchfold.debug", "ch.bebamu.latchfold.debug.finder", nil] {
            let channel = BridgeChannel(bundleIdentifier: identifier)
            #expect(channel != release)
            #expect(!releaseNames.contains(channel.finderMessageName))
            #expect(!releaseNames.contains(channel.folderStateName))
        }
        #expect(BridgeChannel(bundleIdentifier: "ch.bebamu.latchfold.debug.finder")
            == BridgeChannel(bundleIdentifier: "ch.bebamu.latchfold.debug"))
    }

    @Test func currentChannelFollowsTheMainBundle() {
        #expect(BridgeChannel.current == BridgeChannel(bundleIdentifier: Bundle.main.bundleIdentifier))
    }
}

@Suite struct FolderStateBroadcastTests {
    @Test func roundTripsThroughUserInfo() {
        let broadcast = FolderStateBroadcast(unlockedPaths: ["/b", "/a"])
        #expect(broadcast.unlockedPaths == ["/a", "/b"])
        #expect(broadcast.userInfo == ["unlocked": ["/a", "/b"]])
        #expect(FolderStateBroadcast(userInfo: broadcast.userInfo) == broadcast)
    }

    @Test func rejectsForeignUserInfo() {
        #expect(FolderStateBroadcast(userInfo: nil) == nil)
        #expect(FolderStateBroadcast(userInfo: [:]) == nil)
        #expect(FolderStateBroadcast(userInfo: ["unlocked": "/a"]) == nil)
        #expect(FolderStateBroadcast(userInfo: ["unlocked": [1, 2]]) == nil)
    }
}

@Suite struct FinderStateTests {
    let state = FinderState(unlockedPaths: ["/Users/test/Tax 2026", "/Volumes/Stick/Fotos"])

    @Test func classifiesItems() {
        #expect(state.kind(ofPath: "/Users/test/Tax 2026", isDirectory: true) == .unlockedFolder)
        #expect(state.kind(ofPath: "/Users/test/Tax 2026/sub", isDirectory: true) == .other)
        #expect(state.kind(ofPath: "/Users/test/Tax 2026 old", isDirectory: true) == .plainFolder)
        #expect(state.kind(ofPath: "/Users/test/Plain", isDirectory: true) == .plainFolder)
        #expect(state.kind(ofPath: "/Users/test/Plain", isDirectory: false) == .other)
        #expect(state.kind(ofPath: "/Users/test/Secret.latchfold", isDirectory: true) == .lockedPackage)
        #expect(state.kind(ofPath: "/Users/test/notes.latchfold", isDirectory: false) == .other)
        #expect(FinderState().kind(ofPath: "/Users/test/Tax 2026", isDirectory: true) == .plainFolder)
    }

    @Test func menuFollowsTheKind() {
        #expect(state.menuActions(forPath: "/Users/test/Plain", isDirectory: true) == [.lock])
        #expect(state.menuActions(forPath: "/Users/test/Secret.latchfold", isDirectory: true)
            == [.changePassword, .newRecoveryCodes, .removeProtection])
        #expect(state.menuActions(forPath: "/Users/test/Tax 2026", isDirectory: true)
            == [.lockNow, .changePassword, .newRecoveryCodes, .removeProtection])
        #expect(state.menuActions(forPath: "/Users/test/Tax 2026/sub", isDirectory: true).isEmpty)
        #expect(state.menuActions(forPath: "/Users/test/file.txt", isDirectory: false).isEmpty)
    }

    @Test func badgeOnlyOnUnlockedFolders() {
        #expect(state.badgeIdentifier(forPath: "/Users/test/Tax 2026") == FinderState.unlockedBadgeIdentifier)
        #expect(state.badgeIdentifier(forPath: "/Users/test/Tax 2026/sub") == nil)
        #expect(state.badgeIdentifier(forPath: "/Users/test/Plain") == nil)

        // Mit jeder Meldung: alle entsperrten neu, und weg, was nicht mehr entsperrt ist.
        let next = FinderState(unlockedPaths: ["/Users/test/Tax 2026", "/Users/test/B"])
        let updates = next.badgeUpdates(since: FinderState(unlockedPaths: ["/Users/test/Tax 2026", "/Users/test/A"]))
        #expect(updates.map(\.path) == ["/Users/test/B", "/Users/test/Tax 2026", "/Users/test/A"])
        #expect(updates.map(\.identifier) == ["unlocked", "unlocked", ""])
        #expect(FinderState().badgeUpdates(since: FinderState()).isEmpty)
    }

    @Test func watchesRootAndEveryMountpoint() {
        #expect(FinderState().watchedDirectories == ["/"])
        #expect(state.watchedDirectories == ["/", "/Users/test/Tax 2026", "/Volumes/Stick/Fotos"])
    }

    @Test func reportsVisibilityOnlyInsideUnlockedFolders() {
        #expect(state.visibilityMessage(forPath: "/Users/test/Tax 2026", isVisible: true)
            == .visibility(path: "/Users/test/Tax 2026", isVisible: true))
        #expect(state.visibilityMessage(forPath: "/Users/test/Tax 2026/sub", isVisible: false)
            == .visibility(path: "/Users/test/Tax 2026/sub", isVisible: false))
        #expect(state.visibilityMessage(forPath: "/Users/test", isVisible: true) == nil)
        #expect(state.unlockedRoot(containing: "/Volumes/Stick/Fotos/2026") == "/Volumes/Stick/Fotos")
        #expect(state.unlockedRoot(containing: "/Volumes/Stick") == nil)
    }
}
