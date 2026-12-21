import Foundation

/// What started a check: the timer or launch, or the person (menu item, Settings button).
enum UpdateCheckKind { case automatic, manual }

/// What a check found.
enum UpdateDecision: Equatable {
    case upToDate
    case available(GitHubRelease, ReleaseVersion)
    /// Newer, but the person chose Skip This Version for it. Only automatic checks skip.
    case skipped(ReleaseVersion)
    /// The latest release's tag is not `v<version>-build.<n>`.
    case unparseable
}

/// Whether a URL may be downloaded from.
enum HostCheck { case allowed, rejected }

/// Whether an asset's advertised size is one the updater will download.
enum AssetSizeCheck { case acceptable, rejected }

/// The parts of GitHub's `GET /repos/{owner}/{repo}/releases/latest` the updater uses.
///
/// The asset name is a contract with `.github/workflows/release.yml` (`ZIP_NAME`), which uploads the zip and a
/// `shasum -a 256` file next to it. Foundation only, so `Tests/UpdateVersionTests.swift` can compile it on its own.
struct GitHubRelease: Codable, Equatable {
    struct Asset: Codable, Equatable {
        let name: String
        let size: Int
        /// `sha256:<hex>`, which GitHub computes on upload. Older assets have none.
        let digest: String?
        let browserDownloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name, size, digest
            case browserDownloadURL = "browser_download_url"
        }

        /// The lowercase hex SHA-256 from `digest`, or nil when there is none or it is not SHA-256.
        func expectedSHA256() -> String? {
            guard let digest, digest.hasPrefix("sha256:") else { return nil }
            return GitHubRelease.normalizedSHA256(String(digest.dropFirst("sha256:".count)))
        }
    }

    static let owner = "tal"
    static let repository = "cue-tip"
    static let appAssetName = "cue-tip-macOS-universal.zip"
    static var checksumAssetName: String { appAssetName + ".sha256" }
    /// The 0.1.0 zip is about 23 MB. Anything far bigger is not a cue-tip build.
    static let maxAssetBytes = 300_000_000
    /// A `shasum` line is about 100 bytes.
    static let maxChecksumBytes = 1_024

    static var latestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases/latest")!
    }

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(owner)/\(repository)/releases")!
    }

    /// `url` if it is an https page under this repository's releases on github.com, else the releases page.
    static func safeReleasePage(_ url: URL) -> URL {
        let prefix = "/\(owner)/\(repository)/releases"
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.port == nil, url.user == nil,
              url.path == prefix || url.path.hasPrefix(prefix + "/")
        else { return releasesPageURL }
        return url
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: URL
    let publishedAt: Date?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name, body, assets
        case htmlURL = "html_url"
        case publishedAt = "published_at"
    }

    static func decode(_ data: Data) throws -> GitHubRelease {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GitHubRelease.self, from: data)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    var version: ReleaseVersion? { ReleaseVersion(tag: tagName) }

    func appAsset() -> Asset? { assets.first { $0.name == Self.appAssetName } }

    func checksumAsset() -> Asset? { assets.first { $0.name == Self.checksumAssetName } }

    /// The zip's SHA-256 from the API's `digest`, when GitHub gave one.
    func expectedSHA256() -> String? { appAsset()?.expectedSHA256() }

    /// The hash in a `shasum -a 256` line (`<64 hex>  <name>`, or `*<name>` in binary mode),
    /// if the line names `expectedName`.
    static func parseShasumFile(_ text: String, expectedName: String) -> String? {
        guard let line = text.split(whereSeparator: \.isNewline).first else { return nil }
        let fields = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count == 2 else { return nil }
        var fileName = fields[1].trimmingCharacters(in: .whitespaces)
        if fileName.hasPrefix("*") { fileName.removeFirst() }
        guard fileName == expectedName else { return nil }
        return normalizedSHA256(String(fields[0]))
    }

    /// Lowercased, if it is exactly 64 hex digits.
    static func normalizedSHA256(_ hex: String) -> String? {
        let lower = hex.lowercased()
        guard lower.count == 64, lower.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        return lower
    }

    /// HTTPS to GitHub's own hosts only. Release downloads redirect from github.com to a
    /// `*.githubusercontent.com` host, which is allowed; anything else is refused.
    static func isAllowedDownloadHost(_ url: URL) -> HostCheck {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return .rejected }
        switch host {
        case "github.com", "api.github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com":
            return .allowed
        default:
            return host.hasSuffix(".githubusercontent.com") ? .allowed : .rejected
        }
    }

    static func checkSize(_ bytes: Int) -> AssetSizeCheck {
        bytes > 0 && bytes <= maxAssetBytes ? .acceptable : .rejected
    }

    /// Compares the latest release with the running version.
    /// - An automatic check treats a release without the zip as not there yet (it may still be uploading) and
    ///   honours Skip This Version. A manual check shows any newer release, so the release page is a click away.
    static func decide(release: GitHubRelease, current: ReleaseVersion, skippedTag: String?, kind: UpdateCheckKind) -> UpdateDecision {
        guard let latest = release.version else { return .unparseable }
        guard latest > current else { return .upToDate }
        switch kind {
        case .automatic:
            guard release.appAsset() != nil else { return .upToDate }
            if skippedTag == release.tagName { return .skipped(latest) }
            return .available(release, latest)
        case .manual:
            return .available(release, latest)
        }
    }
}
