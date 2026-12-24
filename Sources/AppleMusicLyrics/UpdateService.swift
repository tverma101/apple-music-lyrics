import Foundation

struct SemanticVersion: Comparable, Equatable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingPrefix("v")
        let core = normalized.split(separator: "-", maxSplits: 1).first ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              let patch = Int(parts[2]),
              major >= 0, minor >= 0, patch >= 0 else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// An update notification, not an authorization to execute downloaded code.
/// The destination is derived from the fixed fork and the stable version, not
/// from a provider-controlled link in the response.
struct AppUpdate: Equatable {
    let version: SemanticVersion
    var releasePageURL: URL { UpdateService.releasePageURL(for: version) }
}

enum UpdateServiceError: LocalizedError, Equatable {
    case invalidCurrentVersion
    case invalidResponse
    case releaseDataInvalid
    case downloadUnavailable
    case checksumUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidCurrentVersion: return "无法读取当前应用版本。"
        case .invalidResponse: return "更新服务器返回了无效响应。"
        case .releaseDataInvalid: return "无法解析最新版本信息。"
        case .downloadUnavailable: return "最新版本没有可用的 macOS 安装镜像。"
        case .checksumUnavailable: return L("最新版本未提供校验和文件。", "The latest release has no checksum file.")
        }
    }
}

final class UpdateService: @unchecked Sendable {
    private static let repository = "tverma101/apple-music-lyrics"
    static let latestReleaseURL = URL(
        string: "https://api.github.com/repos/\(repository)/releases/latest"
    )!

    static func releasePageURL(for version: SemanticVersion) -> URL {
        URL(string: "https://github.com/\(repository)/releases/tag/v\(version)")!
    }

    private let session: URLSession
    private let currentVersion: SemanticVersion?

    init(
        session: URLSession = .shared,
        currentVersion: String? = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String
    ) {
        self.session = session
        self.currentVersion = currentVersion.flatMap(SemanticVersion.init)
    }

    func checkForUpdate() async throws -> AppUpdate? {
        guard currentVersion != nil else { throw UpdateServiceError.invalidCurrentVersion }
        var request = request(for: Self.latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        // GitHub returns 404 before this public repository has a stable release.
        // Never fall back to the upstream project's installers.
        if (response as? HTTPURLResponse)?.statusCode == 404 { return nil }
        try Self.validate(response)
        return try availableUpdate(from: data)
    }

    func availableUpdate(from data: Data) throws -> AppUpdate? {
        guard let currentVersion else { throw UpdateServiceError.invalidCurrentVersion }
        let release: GitHubRelease
        do {
            release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        } catch {
            throw UpdateServiceError.releaseDataInvalid
        }
        guard !release.draft, !release.prerelease,
              let version = SemanticVersion(release.tagName),
              release.tagName == "v\(version)",
              version > currentVersion else { return nil }

        let assetName = "Apple-Music-Lyrics-\(version)-macos-universal.dmg"
        // Confirm that the expected assets exist on this fork. These checks
        // are only release metadata, not independent publisher verification.
        guard release.assets.contains(where: {
            $0.name == assetName && Self.isForkAssetURL($0.downloadURL, version: version, name: $0.name)
        }) else { throw UpdateServiceError.downloadUnavailable }
        guard release.assets.contains(where: {
            $0.name == "SHA256SUMS.txt" && Self.isForkAssetURL($0.downloadURL, version: version, name: $0.name)
        }) else { throw UpdateServiceError.checksumUnavailable }

        // This fork lacks a pinned publisher signing identity or update key.
        // Never fetch an installer, mount a DMG, replace the running app, or
        // relaunch downloaded code on the strength of these metadata alone.
        return AppUpdate(version: version)
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(
            "Apple-Music-Lyrics/\(currentVersion?.description ?? "unknown")",
            forHTTPHeaderField: "User-Agent"
        )
        request.timeoutInterval = 30
        return request
    }

    private static func validate(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse,
              (200...299).contains(response.statusCode) else {
            throw UpdateServiceError.invalidResponse
        }
    }

    private static func isForkAssetURL(_ url: URL, version: SemanticVersion, name: String) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "github.com"
            && url.user == nil && url.password == nil && url.port == nil
            && url.query == nil && url.fragment == nil
            && url.path == "/\(repository)/releases/download/v\(version)/\(name)"
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft
        case prerelease
        case assets
    }
}

private struct GitHubReleaseAsset: Decodable {
    let name: String
    let downloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case downloadURL = "browser_download_url"
    }
}

private extension String {
    func trimmingPrefix(_ prefix: String) -> String {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }
}
