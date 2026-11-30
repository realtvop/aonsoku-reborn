import XCTest
@testable import AonsokuKit

@MainActor
final class DesktopMigrationTests: XCTestCase {
    private let password = Data("mock_password".utf8)

    func testFirstLaunchOffersMigrationOnlyWithADesktopSignIn() throws {
        let desktop = try ImportWorld(self)
        let absent = try AppModelFixture(account: nil, isolateStorage: true)
        let app = try makeApp(in: desktop)
        for model in [absent.model, app.model] {
            model.start()
            assertNoOffer(model)
        }

        for encrypted in [false, true] {
            try desktop.electron.writeSignIn(password: encrypted ? password : nil)
            let model = app.relaunch()
            model.start()

            XCTAssertTrue(model.desktopMigration.isAvailable)
            XCTAssertTrue(model.desktopMigration.isPresented)
            XCTAssertEqual(model.desktopMigration.phase, .offer)
            XCTAssertEqual(model.desktopMigration.asksForKeychain, encrypted)
        }
    }

    func testClosingTheOfferPersistsAndManualSignInWithdrawsIt() async throws {
        let desktop = try ImportWorld(self)
        try desktop.electron.writeSignIn()
        let app = try makeApp(in: desktop)
        let original = app.model
        original.start()
        original.desktopMigration.close()
        XCTAssertFalse(original.desktopMigration.isPresented)
        XCTAssertTrue(original.desktopMigration.isAvailable)

        let relaunched = app.relaunch()
        relaunched.start()
        XCTAssertFalse(relaunched.desktopMigration.isPresented)
        XCTAssertTrue(relaunched.desktopMigration.isAvailable)
        relaunched.desktopMigration.present()
        XCTAssertTrue(relaunched.desktopMigration.isPresented)
        XCTAssertEqual(relaunched.desktopMigration.phase, .offer)

        try await app.signInAsBob()
        defer { relaunched.signOut() }
        XCTAssertEqual(relaunched.session.account?.username, "bob")
        assertNoOffer(relaunched)
    }

    func testExistingAccountOwnerOrSyncedLibrarySuppressesTheOffer() throws {
        let desktop = try ImportWorld(self)
        try desktop.electron.writeSignIn()
        let reader = DesktopAppDataReader(location: desktop.location, keychain: .fixed(password))
        let owner = LibraryAccountIdentity(serverUrl: "https://old.test", username: "alice")
        for app in [
            try AppModelFixture(isolateStorage: true, desktopApp: reader),
            try AppModelFixture(account: nil, owner: owner, isolateStorage: true, desktopApp: reader),
            try AppModelFixture(account: nil, libraryData: true, isolateStorage: true, desktopApp: reader),
        ] {
            let model = app.model
            model.start()
            assertNoOffer(model)
            if model.session.isSignedIn { model.signOut() }
        }
    }

    func testMigrationAdoptsAccountDataQueueAndDownloads() async throws {
        let desktop = try ImportWorld(self)
        try desktop.electron.writeSignIn(password: password)
        try desktop.electron.writeDocuments(ElectronUserDataFixture.documents, password: password)
        try desktop.electron.writePlayback([
            "contextQueue": ["songs": [makeSong("song").toDict()]],
            "userQueue": [makeSong("next").toDict()], "currentTime": 22,
        ])
        try desktop.electron.addSong("song")
        let app = try makeApp(in: desktop)
        let model = app.model
        model.downloads.desktopAvailableCapacity = { _ in Int64.max / 4 }
        model.start()
        await model.desktopMigration.migrate()
        defer { if model.session.isSignedIn { model.signOut() } }

        let identity = LibraryAccountIdentity(serverUrl: "https://desktop.test", username: "desktop")
        XCTAssertEqual(model.session.account.map(LibraryAccountIdentity.init(account:)), identity)
        XCTAssertEqual(app.libraryOwner, identity)
        XCTAssertEqual(model.settings.settings.languageCode, "fr")
        XCTAssertEqual(model.pinned.items, [PinnedItem(itemId: "album", kind: .album)])
        XCTAssertEqual(model.history.songs.map(\.id), ["played"])
        let lyrics = try XCTUnwrap(app.preferences.getString("lyrics.selections.v1"))
        let choices = try JSONDecoder().decode([String: [String: String]].self, from: Data(lyrics.utf8))
        XCTAssertEqual(choices["played"]?["key"], "candidate")
        let playback = app.services.audio.playbackSnapshot()
        XCTAssertEqual(playback.queue?.currentSongId, "song")
        XCTAssertEqual(playback.queue?.userQueue.map(\.id), ["next"])
        XCTAssertEqual(playback.currentTime, 22)
        XCTAssertEqual(model.desktopMigration.phase, .finished(DesktopMigrationSummary(
            username: "desktop", serverUrl: "https://desktop.test", queuedSongs: 2, playedSongs: 1, pinnedItems: 1
        )))
        XCTAssertFalse(model.desktopMigration.isAvailable)
        #if os(macOS)
        let downloads = try app.services.library.cacheMetaRepository().getAll(type: "audio")
        XCTAssertEqual(downloads.map(\.id), ["song"])
        XCTAssertEqual(downloads.first?.source, CacheSource.explicit.rawValue)
        #endif

        model.signOut()
        let relaunched = app.relaunch()
        relaunched.start()
        assertNoOffer(relaunched)
    }

    func testKeychainDenialLeavesNoAccountAndCanBeRetriedWithAnEmptyCache() async throws {
        let desktop = try ImportWorld(self)
        try desktop.electron.writeSignIn(password: password)
        let allow = LockedTestBox(false)
        let keychain = ElectronKeychain(
            accounts: { ["Aonsoku Key"] },
            password: { [password] _ in
                guard allow.read({ $0 }) else { throw ElectronKeychain.Failure.denied }
                return password
            }
        )
        let app = try makeApp(in: desktop, keychain: keychain)
        let model = app.model
        model.start()
        await model.desktopMigration.migrate()
        XCTAssertEqual(model.desktopMigration.phase, .failed(.keychainDenied))
        XCTAssertTrue(model.desktopMigration.isAvailable)
        XCTAssertEqual(model.session.state, .signedOut)
        XCTAssertNil(app.storedCredentials)
        XCTAssertNil(app.libraryOwner)
        XCTAssertNil(app.preferences.getString(SessionStore.accountStorageKey))
        XCTAssertNil(app.preferences.getString(DesktopMigrationStore.answeredKey))

        allow.update { $0 = true }
        await model.desktopMigration.migrate()
        defer { if model.session.isSignedIn { model.signOut() } }
        XCTAssertEqual(model.session.account?.username, "desktop")
        XCTAssertEqual(model.desktopMigration.phase, .finished(DesktopMigrationSummary(
            username: "desktop", serverUrl: "https://desktop.test", queuedSongs: 0, playedSongs: 0, pinnedItems: 0
        )))
        #if os(macOS)
        XCTAssertEqual(model.downloads.desktopImport, .empty(isPicked: false))
        #endif
    }

    private func makeApp(in world: ImportWorld, keychain: ElectronKeychain? = nil) throws -> AppModelFixture {
        let reader = DesktopAppDataReader(location: world.location, keychain: keychain ?? .fixed(password))
        return try AppModelFixture(account: nil, isolateStorage: true, desktopApp: reader)
    }

    private func assertNoOffer(_ model: AppModel, line: UInt = #line) {
        XCTAssertFalse(model.desktopMigration.isAvailable, line: line)
        XCTAssertFalse(model.desktopMigration.isPresented, line: line)
    }
}
