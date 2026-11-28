import Perception
import XCTest
@testable import AonsokuKit

@MainActor
final class SettingsStoreTests: XCTestCase {
    func testPerceptionInvalidatesAndCanSubscribeAgainAfterSettingsChange() throws {
        let database = try TemporaryDatabase()
        let store = SettingsStore(preferences: PreferencesService(db: database.manager.dbPool))
        store.load()

        for mode in [ThemeMode.dark, .light] {
            let changed = expectation(description: "Observed theme changed")
            withPerceptionTracking {
                _ = store.settings.appearance.themeMode
            } onChange: {
                changed.fulfill()
            }
            store.update { $0.appearance.themeMode = mode }
            wait(for: [changed], timeout: 1)
        }
    }

    func testLoadUsesDefaultsForMissingOrCorruptSettings() throws {
        let database = try TemporaryDatabase()
        let preferences = PreferencesService(db: database.manager.dbPool)
        let store = SettingsStore(preferences: preferences)

        store.load()
        XCTAssertEqual(store.settings, AppSettings())

        preferences.setString("not json", for: SettingsStore.storageKey)
        store.load()
        XCTAssertEqual(store.settings, AppSettings())
    }

    func testUpdatePersistsAndNotifiesButLoadDoesNotNotify() throws {
        let database = try TemporaryDatabase()
        let preferences = PreferencesService(db: database.manager.dbPool)
        let store = SettingsStore(preferences: preferences)
        var changes: [(AppSettings, AppSettings)] = []
        store.onChange { changes.append(($0, $1)) }

        store.load()
        XCTAssertTrue(changes.isEmpty)
        store.update {
            $0.appearance.themeMode = .dark
            $0.cache.coverArtConcurrency = 7
        }
        store.update { $0.appearance.themeMode = .dark }

        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].0.appearance.themeMode, .system)
        XCTAssertEqual(changes[0].1.appearance.themeMode, .dark)
        let restored = SettingsStore(preferences: preferences)
        restored.load()
        XCTAssertEqual(restored.settings, store.settings)
    }

    func testResetKeepsLanguage() throws {
        let database = try TemporaryDatabase()
        let store = SettingsStore(
            preferences: PreferencesService(db: database.manager.dbPool)
        )
        store.update {
            $0.languageCode = "ja"
            $0.appearance.themeMode = .dark
        }

        store.reset()

        XCTAssertEqual(store.settings.languageCode, "ja")
        XCTAssertEqual(store.settings.appearance.themeMode, .system)
    }

    func testDownloadConcurrencyDefaultsValidationAndPersistence() throws {
        let database = try TemporaryDatabase()
        let preferences = PreferencesService(db: database.manager.dbPool)
        let store = SettingsStore(preferences: preferences)
        preferences.setString(#"{"cache":{"lruQuota":1234}}"#, for: SettingsStore.storageKey)
        store.load()
        XCTAssertEqual(store.settings.cache.lruQuota, 1234)
        XCTAssertEqual(store.settings.cache.downloadConcurrency, 2)
        XCTAssertEqual(preferences.audioDownloadConcurrency, 2)

        for limit in [1, 2, 4, 8] {
            store.update { $0.cache.downloadConcurrency = limit }
            let restored = SettingsStore(preferences: preferences)
            restored.load()
            XCTAssertEqual(restored.settings.cache.downloadConcurrency, limit)
            XCTAssertEqual(preferences.audioDownloadConcurrency, limit)
        }
        for invalid in [-1, 0, 3, 7, 9, 100] {
            preferences.setString(
                "{\"cache\":{\"downloadConcurrency\":\(invalid)}}",
                for: SettingsStore.storageKey
            )
            store.load()
            XCTAssertEqual(store.settings.cache.downloadConcurrency, 2)
        }
        store.update { $0.cache.downloadConcurrency = 8 }
        store.reset()
        XCTAssertEqual(store.settings.cache.downloadConcurrency, 2)
        XCTAssertEqual(preferences.audioDownloadConcurrency, 2)
    }

    func testLibraryLayoutDefaultsToEveryCategoryButRadio() throws {
        let database = try TemporaryDatabase()
        let preferences = PreferencesService(db: database.manager.dbPool)
        let store = SettingsStore(preferences: preferences)
        // Settings saved before the layout existed.
        preferences.setString(#"{"content":{"hideRadiosSection":true}}"#, for: SettingsStore.storageKey)
        store.load()

        let content = store.settings.content
        XCTAssertEqual(content.libraryOrder, [])
        XCTAssertEqual(content.hiddenLibraryCategories, [])
        XCTAssertEqual(content.libraryCategories, LibraryCategory.allCases)
        XCTAssertEqual(
            content.visibleLibraryCategories,
            [.artists, .songs, .albums, .favorites, .genres, .downloads]
        )
    }

    func testLibraryOrderPutsArrangedCategoriesFirstAndIgnoresUnknownOnes() {
        var content = ContentSettings(
            hideRadiosSection: false,
            libraryOrder: ["downloads", "playlists", "albums", "downloads"]
        )

        XCTAssertEqual(
            content.libraryCategories,
            [.downloads, .albums, .artists, .songs, .favorites, .genres, .radios]
        )

        content.setLibraryOrder([.genres, .songs])
        XCTAssertEqual(
            content.libraryOrder,
            ["genres", "songs", "artists", "albums", "favorites", "radios", "downloads"]
        )

        // The default order is stored as no order, so it follows later defaults.
        content.setLibraryOrder(LibraryCategory.allCases)
        XCTAssertEqual(content.libraryOrder, [])
        XCTAssertEqual(content.libraryCategories, LibraryCategory.allCases)
    }

    func testHidingLibraryCategoriesKeepsTheirOrderAndRadioUsesItsSetting() throws {
        let database = try TemporaryDatabase()
        let preferences = PreferencesService(db: database.manager.dbPool)
        let store = SettingsStore(preferences: preferences)
        store.load()

        store.update {
            $0.content.setLibraryOrder([.albums, .favorites, .artists])
            $0.content.setHidden(true, for: .favorites)
            $0.content.setHidden(true, for: .favorites)
            $0.content.setHidden(true, for: .genres)
            $0.content.setHidden(false, for: .radios)
        }

        let content = store.settings.content
        XCTAssertEqual(content.hiddenLibraryCategories, ["favorites", "genres"])
        XCTAssertFalse(content.hideRadiosSection)
        XCTAssertTrue(content.isHidden(.favorites))
        XCTAssertFalse(content.isHidden(.radios))
        XCTAssertEqual(content.visibleLibraryCategories, [.albums, .artists, .songs, .radios, .downloads])

        store.update {
            $0.content.setHidden(false, for: .favorites)
            $0.content.setHidden(true, for: .radios)
        }
        XCTAssertEqual(store.settings.content.hiddenLibraryCategories, ["genres"])
        XCTAssertTrue(store.settings.content.hideRadiosSection)
        XCTAssertEqual(
            store.settings.content.visibleLibraryCategories,
            [.albums, .favorites, .artists, .songs, .downloads]
        )

        let restored = SettingsStore(preferences: preferences)
        restored.load()
        XCTAssertEqual(restored.settings.content, store.settings.content)

        store.reset()
        XCTAssertEqual(store.settings.content, ContentSettings())
    }
}
