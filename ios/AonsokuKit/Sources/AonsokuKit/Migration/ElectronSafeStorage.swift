import CommonCrypto
import Foundation
import Security

/// Opens what Electron's `safeStorage` encrypted on a Mac (Chromium's
/// OSCrypt): base64 of `v10` followed by AES-128-CBC, with a key derived from
/// a password that macOS keeps in the login keychain.
enum ElectronSafeStorage {
    private static let version = Data("v10".utf8)
    private static let salt = Data("saltysalt".utf8)
    private static let iterations: UInt32 = 1_003
    private static let initializationVector = Data(repeating: 0x20, count: kCCBlockSizeAES128)

    /// The bytes behind `text`, or nil when `text` is not in this format or
    /// was encrypted with another password. A wrong password can also yield
    /// garbage, so callers still check that the result is what they expect.
    static func decrypt(_ text: String, password: Data) -> Data? {
        guard let data = Data(base64Encoded: text), data.starts(with: version) else { return nil }
        let encrypted = data.dropFirst(version.count)
        guard !encrypted.isEmpty, encrypted.count.isMultiple(of: kCCBlockSizeAES128),
              let key = key(from: password) else { return nil }
        return crypt(Data(encrypted), key: key, operation: CCOperation(kCCDecrypt))
    }

    /// The counterpart of `decrypt`, for tests and scratch data.
    static func encrypt(_ data: Data, password: Data) -> String? {
        guard let key = key(from: password),
              let encrypted = crypt(data, key: key, operation: CCOperation(kCCEncrypt))
        else { return nil }
        return (version + encrypted).base64EncodedString()
    }

    private static func key(from password: Data) -> Data? {
        var key = Data(count: kCCKeySizeAES128)
        let status = key.withUnsafeMutableBytes { key in
            password.withUnsafeBytes { password in
                salt.withUnsafeBytes { salt in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        password.bindMemory(to: CChar.self).baseAddress, password.count,
                        salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), iterations,
                        key.bindMemory(to: UInt8.self).baseAddress, key.count
                    )
                }
            }
        }
        return status == kCCSuccess ? key : nil
    }

    private static func crypt(_ input: Data, key: Data, operation: CCOperation) -> Data? {
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let capacity = output.count
        var length = 0
        let status = output.withUnsafeMutableBytes { output in
            input.withUnsafeBytes { input in
                key.withUnsafeBytes { key in
                    initializationVector.withUnsafeBytes { vector in
                        CCCrypt(
                            operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            key.baseAddress, key.count, vector.baseAddress,
                            input.baseAddress, input.count,
                            output.baseAddress, capacity, &length
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(length)
    }
}

/// Where Electron keeps the passwords of `safeStorage`: the generic passwords
/// of the service `<app name> Safe Storage` in the login keychain.
struct ElectronKeychain: Sendable {
    enum Failure: Error, Equatable {
        /// The user did not let this app read the password.
        case denied
        case failed(OSStatus)
    }

    /// The accounts that have a password. Reads their names only, which
    /// macOS allows without asking.
    var accounts: @Sendable () -> [String]
    /// An account's password. Another app stored it, so macOS asks the user
    /// first and this blocks until they answered. Throws `Failure`.
    var password: @Sendable (_ account: String) throws -> Data

    private static let service = "Aonsoku Safe Storage"
    /// Electron 39 keeps its password under the first, and copies it from the
    /// second, which earlier versions used.
    private static let knownAccounts = ["Aonsoku Key", "Aonsoku"]

    static let system = ElectronKeychain(
        accounts: {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecMatchLimit: kSecMatchLimitAll,
                kSecReturnAttributes: true,
            ]
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let items = result as? [[CFString: Any]] else { return [] }
            return inOrder(items.compactMap { $0[kSecAttrAccount] as? String })
        },
        password: { account in
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecMatchLimit: kSecMatchLimitOne,
                kSecReturnData: true,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            switch status {
            case errSecSuccess:
                guard let data = result as? Data else { throw Failure.failed(errSecDecode) }
                return data
            case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
                throw Failure.denied
            default:
                throw Failure.failed(status)
            }
        }
    )

    /// A keychain with one known password, for scratch data.
    static func fixed(_ password: Data) -> ElectronKeychain {
        ElectronKeychain(accounts: { [knownAccounts[0]] }, password: { _ in password })
    }

    /// The accounts worth trying, the likeliest first: each one read is
    /// another question for the user.
    static func inOrder(_ accounts: [String]) -> [String] {
        var seen = Set<String>()
        let unique = accounts.filter { seen.insert($0).inserted }
        return knownAccounts.filter(seen.contains) + unique.filter { !knownAccounts.contains($0) }.sorted()
    }
}
