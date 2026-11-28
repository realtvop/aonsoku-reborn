import CoreGraphics
import ImageIO
import XCTest
@testable import AonsokuKit

final class ImageCacheTests: XCTestCase {
    override func tearDown() {
        ImageCacheURLProtocolStub.handler = nil
        super.tearDown()
    }

    func testCacheIdentityIsURLSafeStableAndDistinct() {
        let first = ImageCacheUtils.cacheId(for: "cover/+=one")
        XCTAssertEqual(first, ImageCacheUtils.cacheId(for: "cover/+=one"))
        XCTAssertNotEqual(first, ImageCacheUtils.cacheId(for: "cover-two"))
        XCTAssertFalse(first.contains("/"))
        XCTAssertFalse(first.contains("+"))
        XCTAssertFalse(first.contains("="))
    }

    func testImageMIMETypesChooseCompatibleExtensions() {
        XCTAssertEqual(ImageCacheUtils.fileExtension(for: "image/jpeg"), "jpg")
        XCTAssertEqual(ImageCacheUtils.fileExtension(for: "image/png"), "png")
        XCTAssertEqual(ImageCacheUtils.fileExtension(for: "image/webp"), "webp")
        XCTAssertEqual(ImageCacheUtils.fileExtension(for: "image/gif"), "gif")
        XCTAssertEqual(
            ImageCacheUtils.fileExtension(for: "image/jpeg; charset=utf-8"),
            "jpg"
        )
        XCTAssertEqual(
            ImageCacheUtils.fileExtension(for: "application/octet-stream"),
            "jpg"
        )
    }

    func testLookupAndDeletionUseOnlyKnownExtensions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aonsoku-image-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        let cacheId = ImageCacheUtils.cacheId(for: "cover-1")
        let webp = directory.appendingPathComponent("\(cacheId).webp")
        let unrelated = directory.appendingPathComponent("\(cacheId).txt")
        try Data("cover".utf8).write(to: webp)
        try Data("keep".utf8).write(to: unrelated)

        XCTAssertEqual(
            ImageCacheUtils.coverImageURL(in: directory, cacheId: cacheId),
            webp
        )
        XCTAssertTrue(
            ImageCacheUtils.removeCoverImageFiles(in: directory, cacheId: cacheId)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: webp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testFailedCoverUpgradePreservesExistingFileAndMetadata() async throws {
        let database = try TemporaryDatabase()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageCacheURLProtocolStub.self]
        ImageCacheURLProtocolStub.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }
        let manager = ImageCacheManager(
            db: database.manager.dbPool,
            session: URLSession(configuration: configuration),
            credentialsProvider: {
                ServerCredentials(
                    serverUrl: "https://music.test",
                    username: "user",
                    password: "password",
                    authType: "password",
                    protocolVersion: "1.16.1",
                    serverType: "navidrome",
                    fallbackUrl: nil
                )
            }
        )
        let coverArtId = "failed-upgrade-\(UUID().uuidString)"
        let originalData = Data("original-cover".utf8)
        let originalURL = try manager.storeCoverImage(
            coverArtId: coverArtId,
            data: originalData,
            contentType: "image/png",
            coverSize: "300"
        )
        defer { _ = try? manager.deleteCoverImage(coverArtId: coverArtId) }

        do {
            _ = try await manager.downloadCoverImage(
                coverArtId: coverArtId,
                size: "900"
            )
            XCTFail("Expected the upgrade download to fail")
        } catch {}

        XCTAssertEqual(manager.resolveCoverImage(coverArtId: coverArtId), originalURL)
        XCTAssertEqual(try Data(contentsOf: originalURL), originalData)
        let metadata = try CacheMetaRepository(
            db: database.manager.dbPool
        ).getByKey("cover:\(coverArtId)")
        XCTAssertEqual(metadata?.coverSize, "300")
        XCTAssertEqual(metadata?.sizeBytes, originalData.count)
    }

    func testConcurrentCoverDownloadsCannotReplaceLargerArtworkWithSmallerArtwork() async throws {
        let database = try TemporaryDatabase()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageCacheURLProtocolStub.self]
        let session = URLSession(configuration: configuration)
        let credentials: @Sendable () -> ServerCredentials? = {
            ServerCredentials(
                serverUrl: "https://music.test",
                username: "user",
                password: "password",
                authType: "password",
                protocolVersion: "1.16.1",
                serverType: "navidrome",
                fallbackUrl: nil
            )
        }
        let smallManager = ImageCacheManager(
            db: database.manager.dbPool,
            session: session,
            credentialsProvider: credentials
        )
        let largeManager = ImageCacheManager(
            db: database.manager.dbPool,
            session: session,
            credentialsProvider: credentials
        )
        let coverArtId = "concurrent-size-\(UUID().uuidString)"
        defer { _ = try? smallManager.deleteCoverImage(coverArtId: coverArtId) }

        ImageCacheURLProtocolStub.handler = { request in
            let components = try XCTUnwrap(
                URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
            )
            let size = try XCTUnwrap(
                components.queryItems?.first(where: { $0.name == "size" })?.value
            )
            Thread.sleep(forTimeInterval: size == "300" ? 0.1 : 0.01)
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, Data("cover-\(size)".utf8))
        }

        let smallTask = Task {
            try await smallManager.downloadCoverImage(
                coverArtId: coverArtId,
                size: "300"
            )
        }
        try await Task.sleep(for: .milliseconds(5))
        let largeTask = Task {
            try await largeManager.downloadCoverImage(
                coverArtId: coverArtId,
                size: "900"
            )
        }
        _ = try await (smallTask.value, largeTask.value)

        let finalURL = try XCTUnwrap(
            smallManager.resolveCoverImage(coverArtId: coverArtId)
        )
        XCTAssertEqual(try Data(contentsOf: finalURL), Data("cover-900".utf8))
        let metadata = try CacheMetaRepository(
            db: database.manager.dbPool
        ).getByKey("cover:\(coverArtId)")
        XCTAssertEqual(metadata?.coverSize, "900")
    }

    func testClearRejectsAnOlderInFlightCoverDownload() async throws {
        let database = try TemporaryDatabase()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageCacheURLProtocolStub.self]
        let manager = ImageCacheManager(
            db: database.manager.dbPool,
            session: URLSession(configuration: configuration),
            credentialsProvider: {
                ServerCredentials(
                    serverUrl: "https://music.test",
                    username: "user",
                    password: "password",
                    authType: "password",
                    protocolVersion: "1.16.1",
                    serverType: "navidrome",
                    fallbackUrl: nil
                )
            }
        )
        let coverArtId = "clear-race-\(UUID().uuidString)"
        let requestStarted = expectation(description: "cover request started")
        let releaseResponse = DispatchSemaphore(value: 0)
        ImageCacheURLProtocolStub.handler = { request in
            requestStarted.fulfill()
            releaseResponse.wait()
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, Data("stale-cover".utf8))
        }

        let download = Task {
            try await manager.downloadCoverImage(
                coverArtId: coverArtId,
                size: "900"
            )
        }
        await fulfillment(of: [requestStarted], timeout: 1)
        _ = try manager.clearCoverImages()
        releaseResponse.signal()

        do {
            _ = try await download.value
            XCTFail("Expected the stale download to be cancelled")
        } catch is CancellationError {}
        XCTAssertNil(manager.resolveCoverImage(coverArtId: coverArtId))
        XCTAssertNil(
            try CacheMetaRepository(db: database.manager.dbPool)
                .getByKey("cover:\(coverArtId)")
        )
    }

    func testAccountClearBetweenGenerationAndCredentialsRejectsOldRequest() async throws {
        let database = try TemporaryDatabase()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageCacheURLProtocolStub.self]
        let credentialsRequested = expectation(description: "credentials requested")
        let releaseCredentials = DispatchSemaphore(value: 0)
        let coverArtId = "credential-race-\(UUID().uuidString)"
        let manager = ImageCacheManager(
            db: database.manager.dbPool,
            session: URLSession(configuration: configuration),
            credentialsProvider: {
                credentialsRequested.fulfill()
                releaseCredentials.wait()
                return ServerCredentials(
                    serverUrl: "https://old-account.test",
                    username: "old-user",
                    password: "old-password",
                    authType: "password",
                    protocolVersion: "1.16.1",
                    serverType: "navidrome",
                    fallbackUrl: nil
                )
            }
        )
        ImageCacheURLProtocolStub.handler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, Data("old-account-cover".utf8))
        }

        let download = Task {
            try await manager.downloadCoverImage(
                coverArtId: coverArtId,
                size: "900"
            )
        }
        await fulfillment(of: [credentialsRequested], timeout: 1)
        _ = try manager.deleteCoverImage(coverArtId: coverArtId)
        releaseCredentials.signal()

        do {
            _ = try await download.value
            XCTFail("Expected the old account download to be cancelled")
        } catch is CancellationError {}
        XCTAssertNil(manager.resolveCoverImage(coverArtId: coverArtId))
    }

    func testStoreRejectsArtworkCapturedBeforeCacheClear() throws {
        let database = try TemporaryDatabase()
        let manager = ImageCacheManager(
            db: database.manager.dbPool,
            session: .shared,
            credentialsProvider: { nil }
        )
        let coverArtId = "stale-store-\(UUID().uuidString)"
        let publication = manager.publicationToken(for: coverArtId)
        _ = try manager.clearCoverImages()

        XCTAssertThrowsError(
            try manager.storeCoverImage(
                coverArtId: coverArtId,
                data: Data("stale-cover".utf8),
                contentType: "image/png",
                coverSize: "800",
                expectedPublication: publication
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(manager.resolveCoverImage(coverArtId: coverArtId))
        XCTAssertNil(
            try CacheMetaRepository(db: database.manager.dbPool)
                .getByKey("cover:\(coverArtId)")
        )
    }

    func testDeletingOneCoverDoesNotCancelAnotherCoverPublication() throws {
        let database = try TemporaryDatabase()
        let manager = ImageCacheManager(
            db: database.manager.dbPool,
            session: .shared,
            credentialsProvider: { nil }
        )
        let deletedId = "deleted-\(UUID().uuidString)"
        let retainedId = "retained-\(UUID().uuidString)"
        let publication = manager.publicationToken(for: retainedId)
        _ = try manager.deleteCoverImage(coverArtId: deletedId)

        let url = try manager.storeCoverImage(
            coverArtId: retainedId,
            data: Data("retained-cover".utf8),
            contentType: "image/png",
            coverSize: "800",
            expectedPublication: publication
        )
        defer { _ = try? manager.deleteCoverImage(coverArtId: retainedId) }

        XCTAssertEqual(try Data(contentsOf: url), Data("retained-cover".utf8))
        XCTAssertEqual(manager.resolveCoverImage(coverArtId: retainedId), url)
    }

    func testDownloadRejectsPublicationCapturedBeforeRequestWasQueued() async throws {
        let database = try TemporaryDatabase()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageCacheURLProtocolStub.self]
        let coverArtId = "queued-download-\(UUID().uuidString)"
        let manager = ImageCacheManager(
            db: database.manager.dbPool,
            session: URLSession(configuration: configuration),
            credentialsProvider: {
                ServerCredentials(
                    serverUrl: "https://old-account.test",
                    username: "old-user",
                    password: "old-password",
                    authType: "password",
                    protocolVersion: "1.16.1",
                    serverType: "navidrome",
                    fallbackUrl: nil
                )
            }
        )
        ImageCacheURLProtocolStub.handler = { request in
            let response = HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "image/png"]
            )!
            return (response, Data("old-account-cover".utf8))
        }
        let publication = manager.publicationToken(for: coverArtId)
        _ = try manager.clearCoverImages()

        do {
            _ = try await manager.downloadCoverImage(
                coverArtId: coverArtId,
                size: "800",
                expectedPublication: publication
            )
            XCTFail("Expected the queued download to be cancelled")
        } catch is CancellationError {}
        XCTAssertNil(manager.resolveCoverImage(coverArtId: coverArtId))
    }

    func testOriginalRequestOmitsSizeAndCannotBeDowngradedByThumbnail() async throws {
        let fixture = try TemporaryDatabase()
        let requests = LockedTestBox<[URL]>([])
        let data = try makePNG(width: 16, height: 24)
        let client = HTTPClient { request in
            requests.update { $0.append(request.url!) }
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!)
        }
        let cache = ImageCacheManager(db: fixture.manager.dbPool, client: client,
            credentialsProvider: {
                ServerCredentials(serverUrl: "https://fixture.invalid", username: "fixture", password: "fixture",
                    authType: "token", protocolVersion: "1.16.0", serverType: "subsonic", fallbackUrl: nil)
            })
        let id = "original-\(UUID().uuidString)"
        defer { _ = try? cache.deleteCoverImage(coverArtId: id) }
        _ = try await cache.downloadCoverImage(coverArtId: id, size: "original")
        let url = try XCTUnwrap(requests.read { $0.first })
        XCTAssertFalse(URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.contains { $0.name == "size" })
        XCTAssertEqual(cache.readCoverImage(coverArtId: id)?.quality, "original")
        XCTAssertEqual(cache.readCoverImage(coverArtId: id)?.data, data)
        _ = try cache.storeCoverImage(coverArtId: id, data: Data([0]), contentType: "image/png", coverSize: "700")
        XCTAssertEqual(cache.readCoverImage(coverArtId: id)?.quality, "original")
        XCTAssertEqual(cache.readCoverImage(coverArtId: id)?.data, data)
    }
}

/// A solid red PNG, drawn without UIKit so the test runs on macOS too.
private func makePNG(width: Int, height: Int) throws -> Data {
    let context = try XCTUnwrap(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
        data, "public.png" as CFString, 1, nil
    ))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
}

private final class ImageCacheURLProtocolStub: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            XCTFail("ImageCacheURLProtocolStub handler was not configured")
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
