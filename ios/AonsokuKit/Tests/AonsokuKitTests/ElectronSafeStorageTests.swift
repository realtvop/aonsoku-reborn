import XCTest
@testable import AonsokuKit

final class ElectronSafeStorageTests: XCTestCase {
    private let password = Data("mock_password".utf8)
    private let vector = "djEweUopafM1zhCKOEqW7BggWSfeIyy1bcJNqYaFZBpM0tE="

    func testElectron39VectorAndWrongPassword() {
        let plaintext = Data("Aonsoku vector ✓".utf8)
        XCTAssertEqual(ElectronSafeStorage.decrypt(vector, password: password), plaintext)
        XCTAssertNotEqual(ElectronSafeStorage.decrypt(vector, password: Data("wrong".utf8)), plaintext)
    }

    func testRoundTripAndInvalidCiphertext() throws {
        let plaintext = Data(#"{"username":"desktop"}"#.utf8)
        let ciphertext = try XCTUnwrap(ElectronSafeStorage.encrypt(plaintext, password: password))
        XCTAssertEqual(ElectronSafeStorage.decrypt(ciphertext, password: password), plaintext)

        let bytes = try XCTUnwrap(Data(base64Encoded: vector))
        for invalid in ["%%%", Data(bytes.dropFirst(3)).base64EncodedString(),
                        Data(bytes.dropLast()).base64EncodedString()] {
            XCTAssertNil(ElectronSafeStorage.decrypt(invalid, password: password))
        }
    }

    func testKeychainAccountsAreDeduplicatedAndKnownAccountsComeFirst() {
        XCTAssertEqual(ElectronKeychain.inOrder(["zzz", "Aonsoku", "Aonsoku Key", "zzz"]),
                       ["Aonsoku Key", "Aonsoku", "zzz"])
    }
}
