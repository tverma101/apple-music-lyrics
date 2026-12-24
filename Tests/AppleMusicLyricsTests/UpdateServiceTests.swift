import Foundation
import XCTest
@testable import AppleMusicLyrics

final class UpdateServiceTests: XCTestCase {
    func testSemanticVersionComparison() throws {
        XCTAssertEqual(SemanticVersion("v1.5.1"), SemanticVersion("1.5.1"))
        XCTAssertLessThan(try XCTUnwrap(SemanticVersion("1.5.1")), try XCTUnwrap(SemanticVersion("1.6.0")))
        XCTAssertLessThan(try XCTUnwrap(SemanticVersion("1.9.9")), try XCTUnwrap(SemanticVersion("2.0.0")))
        XCTAssertNil(SemanticVersion("development"))
        XCTAssertNil(SemanticVersion("1.5"))
    }

    func testOffersForkReleasePageWhenStableArtifactsAreListed() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        let update = try XCTUnwrap(service.availableUpdate(from: releaseJSON(tag: "v1.6.0")))

        XCTAssertEqual(update.version, SemanticVersion("1.6.0"))
        XCTAssertEqual(
            update.releasePageURL.absoluteString,
            "https://github.com/tverma101/apple-music-lyrics/releases/tag/v1.6.0"
        )
    }

    func testIgnoresCurrentAndPrereleaseVersions() throws {
        let service = UpdateService(currentVersion: "1.5.1")

        XCTAssertNil(try service.availableUpdate(from: releaseJSON(tag: "v1.5.1")))
        XCTAssertNil(try service.availableUpdate(
            from: releaseJSON(tag: "v1.6.0", prerelease: true)
        ))
    }

    func testRejectsUntrustedDownloadHost() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        let data = releaseJSON(
            tag: "v1.6.0",
            downloadBaseURL: "https://downloads.example.com/releases/v1.6.0"
        )

        XCTAssertThrowsError(try service.availableUpdate(from: data)) { error in
            XCTAssertEqual(error as? UpdateServiceError, .downloadUnavailable)
        }
    }

    func testRejectsDownloadFromAnotherGitHubRepository() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        let data = releaseJSON(
            tag: "v1.6.0",
            downloadBaseURL: "https://github.com/other/apple-music-lyrics/releases/download/v1.6.0"
        )

        XCTAssertThrowsError(try service.availableUpdate(from: data)) { error in
            XCTAssertEqual(error as? UpdateServiceError, .downloadUnavailable)
        }
    }

    func testRejectsDownloadFromUpstreamRepository() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        let data = releaseJSON(
            tag: "v1.6.0",
            downloadBaseURL: "https://github.com/Takpap/apple-music-lyrics/releases/download/v1.6.0"
        )

        XCTAssertThrowsError(try service.availableUpdate(from: data)) { error in
            XCTAssertEqual(error as? UpdateServiceError, .downloadUnavailable)
        }
    }

    func testNoPublishedReleaseIsNotAnUpdateFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoPublishedReleaseProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let service = UpdateService(session: session, currentVersion: "1.5.1")
        let update = try await service.checkForUpdate()

        XCTAssertNil(update)
    }

    func testReleasePageIsNeverTakenFromUntrustedResponse() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        let update = try XCTUnwrap(service.availableUpdate(from: releaseJSON(
            tag: "v1.6.0",
            htmlURL: "https://example.invalid/malicious-page"
        )))
        XCTAssertEqual(update.releasePageURL.absoluteString,
                       "https://github.com/tverma101/apple-music-lyrics/releases/tag/v1.6.0")
    }

    func testIgnoresNoncanonicalReleaseTags() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        XCTAssertNil(try service.availableUpdate(from: releaseJSON(tag: "v1.6.0-test")))
    }

    func testRejectsMissingChecksumMetadataWithoutFetchingIt() throws {
        let service = UpdateService(currentVersion: "1.5.1")
        XCTAssertThrowsError(try service.availableUpdate(from: releaseJSON(tag: "v1.6.0", includeChecksum: false))) { error in
            XCTAssertEqual(error as? UpdateServiceError, .checksumUnavailable)
        }
    }

    func testUpdateCheckFetchesOnlyReleaseMetadata() async throws {
        ManualReleaseMetadataProtocol.requests = []
        defer { ManualReleaseMetadataProtocol.requests = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ManualReleaseMetadataProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let service = UpdateService(session: session, currentVersion: "1.5.1")
        let discovered = try await service.checkForUpdate()
        let update = try XCTUnwrap(discovered)
        XCTAssertEqual(update.releasePageURL.absoluteString,
                       "https://github.com/tverma101/apple-music-lyrics/releases/tag/v1.6.0")
        XCTAssertEqual(ManualReleaseMetadataProtocol.requests, [
            "https://api.github.com/repos/tverma101/apple-music-lyrics/releases/latest"
        ])
    }

    private func releaseJSON(
        tag: String,
        prerelease: Bool = false,
        downloadBaseURL: String? = nil,
        htmlURL: String? = nil,
        includeChecksum: Bool = true
    ) -> Data {
        let baseURL = downloadBaseURL
            ?? "https://github.com/tverma101/apple-music-lyrics/releases/download/\(tag)"
        let version = String(tag.drop(while: { $0 == "v" }))
        var assets = [
            [
                "name": "Apple-Music-Lyrics-\(version)-macos-universal.zip",
                "browser_download_url": "\(baseURL)/Apple-Music-Lyrics-\(version)-macos-universal.zip"
            ],
            [
                "name": "Apple-Music-Lyrics-\(version)-macos-universal.dmg",
                "browser_download_url": "\(baseURL)/Apple-Music-Lyrics-\(version)-macos-universal.dmg"
            ],
        ]
        if includeChecksum {
            assets.append(["name": "SHA256SUMS.txt", "browser_download_url": "\(baseURL)/SHA256SUMS.txt"])
        }
        let object: [String: Any] = [
            "tag_name": tag,
            "html_url": htmlURL ?? "https://github.com/tverma101/apple-music-lyrics/releases/tag/\(tag)",
            "draft": false,
            "prerelease": prerelease,
            "assets": assets
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }
}

// Exercise the actual update-check request without consulting GitHub.
private final class NoPublishedReleaseProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://api.github.com/repos/tverma101/apple-music-lyrics/releases/latest"
        )
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 404,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"message":"Not Found"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A fake release feed only. Any request for an artifact is an error.
private final class ManualReleaseMetadataProtocol: URLProtocol {
    static var requests: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.requests.append(url.absoluteString)
        guard url == UpdateService.latestReleaseURL else {
            XCTFail("An update check must never fetch an installer or checksum.")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        let release = """
        {
          "tag_name": "v1.6.0", "draft": false, "prerelease": false,
          "html_url": "https://example.invalid/not-the-fork",
          "assets": [
            {"name": "Apple-Music-Lyrics-1.6.0-macos-universal.dmg", "browser_download_url": "https://github.com/tverma101/apple-music-lyrics/releases/download/v1.6.0/Apple-Music-Lyrics-1.6.0-macos-universal.dmg"},
            {"name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/tverma101/apple-music-lyrics/releases/download/v1.6.0/SHA256SUMS.txt"}
          ]
        }
        """
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(release.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
