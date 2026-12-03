import XCTest
@testable import AonsokuKit

final class DesktopAppDataReaderTests: XCTestCase {
    private let password = Data("mock_password".utf8)

    func testEncryptedSignInAndDocumentsShareOnePasswordRead() throws {
        let world = try ImportWorld(self)
        let attempts = LockedTestBox<[String]>([])
        let reader = makeReader(in: world, attempts: attempts) { [password] _ in password }
        XCTAssertNil(reader.signIn())

        var credentials = ElectronUserDataFixture.credentials
        credentials["serverUrl"] = "https://backup.test///"
        try world.electron.writeSignIn(credentials, password: password)
        let documents = ["app_store": #"{"state":{"data":{"primaryUrl":"https://primary.test/","fallbackUrl":"https://backup.test//"}},"version":1}"#]
        try world.electron.writeDocuments(documents, password: password)
        let before = try world.electron.snapshot()

        XCTAssertEqual(reader.signIn(), .encrypted)
        XCTAssertEqual(attempts.read { $0 }, [])
        let data = try reader.read()
        XCTAssertEqual(attempts.read { $0 }, ["Aonsoku Key"])
        XCTAssertEqual(data.credentials.serverUrl, "https://backup.test///")
        XCTAssertEqual(data.credentials.username, "desktop")
        XCTAssertEqual(data.primaryUrl, "https://primary.test")
        XCTAssertEqual(data.fallbackUrl, "https://backup.test")
        XCTAssertEqual(data.documents, documents)
        XCTAssertEqual(try world.electron.snapshot(), before)
    }

    func testPlainValuesWinAndUnrelatedAppStoreAddressesAreIgnored() throws {
        let world = try ImportWorld(self)
        let attempts = LockedTestBox<[String]>([])
        var credentials = ElectronUserDataFixture.credentials
        credentials["fallbackUrl"] = "https://own-backup.test///"
        let documents = ["app_store": #"{"state":{"data":{"primaryUrl":"https://old.test","fallbackUrl":"https://old-backup.test"}},"version":1}"#]
        let encrypted = try XCTUnwrap(ElectronSafeStorage.encrypt(Data("{}".utf8), password: password))
        try world.electron.writeJSON(["credentials": credentials, "encryptedCredentials": encrypted],
                                     to: "store/native-credentials.json")
        try world.electron.writeJSON(["preferences": documents, "encryptedPreferences": encrypted],
                                     to: "store/native-preferences.json")
        let reader = makeReader(in: world, attempts: attempts) { _ in throw ElectronKeychain.Failure.denied }
        XCTAssertEqual(reader.signIn(), .plain)
        let data = try reader.read()
        XCTAssertEqual(data.documents, documents)
        XCTAssertEqual(data.primaryUrl, "https://desktop.test")
        XCTAssertEqual(data.fallbackUrl, "https://own-backup.test")
        XCTAssertTrue(attempts.read { $0.isEmpty })
    }

    func testPlainSignInWithEncryptedDocumentsTakesThePassword() throws {
        let world = try ImportWorld(self)
        try world.electron.writeSignIn()
        try world.electron.writeDocuments(ElectronUserDataFixture.documents, password: password)
        let attempts = LockedTestBox<[String]>([])
        let reader = makeReader(in: world, attempts: attempts) { [password] _ in password }
        XCTAssertEqual(reader.signIn(), .encrypted)
        XCTAssertEqual(attempts.read { $0 }, [])
        XCTAssertEqual(try reader.read().documents, ElectronUserDataFixture.documents)
    }

    func testKeychainTriesTheSecondAccountButStopsOnDenial() throws {
        let world = try ImportWorld(self)
        try world.electron.writeSignIn(password: password)
        let attempts = LockedTestBox<[String]>([])
        let wrongPassword = Data("wrong".utf8)
        let fallback = makeReader(in: world, attempts: attempts) { [password] account in
            account == "Aonsoku Key" ? wrongPassword : password
        }
        XCTAssertEqual(try fallback.read().credentials.username, "desktop")
        XCTAssertEqual(attempts.read { $0 }, ["Aonsoku Key", "Aonsoku"])

        attempts.update { $0.removeAll() }
        let denied = makeReader(in: world, attempts: attempts) { _ in throw ElectronKeychain.Failure.denied }
        XCTAssertThrowsError(try denied.read()) {
            XCTAssertEqual($0 as? DesktopMigrationError, .keychainDenied)
        }
        XCTAssertEqual(attempts.read { $0 }, ["Aonsoku Key"])
        assertUnreadable(DesktopAppDataReader(location: world.location, keychain: .fixed(wrongPassword)))
    }

    func testDamagedCredentialsAreUnreadableButDamagedPreferencesAreOptional() throws {
        let world = try ImportWorld(self)
        let reader = DesktopAppDataReader(location: world.location, keychain: .fixed(password))
        try world.electron.writeSignIn(ElectronUserDataFixture.credentials.filter { $0.key != "password" })
        assertUnreadable(reader)
        let store = world.electron.root.appendingPathComponent("store")
        try Data("{".utf8).write(to: store.appendingPathComponent("native-credentials.json"))
        XCTAssertNil(reader.signIn())
        assertUnreadable(reader)

        try world.electron.writeSignIn(password: password)
        try Data("{".utf8).write(to: store.appendingPathComponent("native-preferences.json"))
        let data = try reader.read()
        XCTAssertEqual(data.credentials.username, "desktop")
        XCTAssertTrue(data.documents.isEmpty)
    }

    func testNativePlaybackWinsOverRendererQueue() throws {
        let world = try ImportWorld(self)
        try world.electron.writeSignIn()
        let documents = ElectronUserDataFixture.documents
        try world.electron.writeDocuments(documents, queueState: #"{"contextQueue":{"songs":[{"id":"renderer"}]}}"#)
        try world.electron.writePlayback(["contextQueue": ["songs": [["id": "native"]]]])
        let reader = DesktopAppDataReader(location: world.location, keychain: .fixed(password))
        let data = try reader.read()
        XCTAssertEqual(data.documents, documents)
        XCTAssertEqual(data.playback?.contextSongs.map(\.id), ["native"])

        try FileManager.default.removeItem(at: world.electron.root.appendingPathComponent("NativeAudio/playback-state.json"))
        XCTAssertEqual(try reader.read().playback?.contextSongs.map(\.id), ["renderer"])
    }

    private func makeReader(in world: ImportWorld, attempts: LockedTestBox<[String]>,
                            password: @escaping @Sendable (String) throws -> Data) -> DesktopAppDataReader {
        DesktopAppDataReader(location: world.location, keychain: ElectronKeychain(
            accounts: { ["Aonsoku Key", "Aonsoku"] },
            password: { account in
                attempts.update { $0.append(account) }
                return try password(account)
            }
        ))
    }

    private func assertUnreadable(_ reader: DesktopAppDataReader, line: UInt = #line) {
        XCTAssertThrowsError(try reader.read(), line: line) {
            XCTAssertEqual($0 as? DesktopMigrationError, .unreadable, line: line)
        }
    }
}
