import AonsokuCoreGenerated
import XCTest
@testable import AonsokuKit

/// The core may upload only a file the app placed in its temporary folder:
/// never the library, the database or anything a payload names elsewhere.
final class HostUploadAdapterTests: XCTestCase {
    private var root: URL!
    private var outside: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("upload-tests-\(UUID().uuidString)")
        root = base.appendingPathComponent("tmp", isDirectory: true)
        outside = base.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    func testOnlyRegularFilesInsideTheTemporaryFolderAreSent() throws {
        let adapter = HostUploadAdapter(temporaryDirectory: root)
        let inside = root.appendingPathComponent("plugin.tar.gz")
        try Data("archive".utf8).write(to: inside)
        let secret = outside.appendingPathComponent("secret.db")
        try Data("secret".utf8).write(to: secret)
        let link = root.appendingPathComponent("link.tar.gz")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)

        XCTAssertNoThrow(try adapter.allowedFile(inside.path))
        XCTAssertThrowsError(try adapter.allowedFile(secret.path))
        XCTAssertThrowsError(try adapter.allowedFile(root.appendingPathComponent("../library/secret.db").path))
        XCTAssertThrowsError(try adapter.allowedFile(link.path))
        XCTAssertThrowsError(try adapter.allowedFile(root.path))
    }

    func testRefusesAFileOutsideBeforeAnyRequest() async {
        let adapter = HostUploadAdapter(temporaryDirectory: root)
        let request = HostUploadRequest(
            fieldName: "file", fileName: "x.tar.gz", filePath: "/etc/hosts", headers: ["Authorization": "Bearer t"],
            method: "POST", mimeType: nil, timeoutMs: 1_000, url: "http://127.0.0.1:9/v1/admin/plugins"
        )
        do {
            _ = try await adapter.uploadFile(request)
            XCTFail("uploaded a file outside the temporary folder")
        } catch {
            XCTAssertEqual(error as? HostUploadUploadFileError, .hostError(kind: .other))
        }
    }

    func testMultipartBodyCarriesTheFileUnderItsField() throws {
        let source = root.appendingPathComponent("plugin.tar.gz")
        try Data([0, 1, 2, 255]).write(to: source)
        let body = try HostUploadAdapter.writeBody(
            from: source, boundary: "B", field: "file", fileName: "my \"plugin\".tar.gz",
            mimeType: "application/gzip", in: root
        )
        let expected = Data("--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"my %22plugin%22.tar.gz\"\r\nContent-Type: application/gzip\r\n\r\n".utf8)
            + Data([0, 1, 2, 255]) + Data("\r\n--B--\r\n".utf8)
        XCTAssertEqual(try Data(contentsOf: body), expected)
    }
}
