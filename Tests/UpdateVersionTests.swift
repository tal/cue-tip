// From the repository root, run
// swiftc CueTip/Update/ReleaseVersion.swift CueTip/Update/GitHubRelease.swift Tests/UpdateVersionTests.swift -o /tmp/cue-tip-update-tests && /tmp/cue-tip-update-tests
import Foundation

@main
enum UpdateVersionTests {
    static func main() {
        tagParsing()
        bundleVersions()
        ordering()
        decoding()
        decisions()
        digests()
        hosts()
        sizes()
        releasePages()
        print("Update version tests passed")
    }

    static func version(_ tag: String) -> ReleaseVersion {
        guard let version = ReleaseVersion(tag: tag) else { fatalError("\(tag) should parse") }
        return version
    }

    static func tagParsing() {
        let parsed = version("v0.1.0-build.1")
        precondition(parsed.marketing == [0, 1, 0] && parsed.build == 1)
        precondition(version("v2-build.30").marketing == [2])
        precondition(version("v1.2.3.4-build.0").marketing == [1, 2, 3, 4])
        precondition(version("v0.2.0-build.9").tag == "v0.2.0-build.9")
        precondition(version("v0.2.0-build.9").display == "0.2.0 (build 9)")

        for rejected in ["builds/push/release/98aed142129b", "v0.1.0", "vv0.1.0-build.1", "0.1.0-build.1",
                         "v0.1.0-build.", "v0.1.0-build.x", "v0.2.0-beta-build.3", "v0..1-build.1", "v0.1.0-build.1 ",
                         "v.1-build.1", "v1.-build.1", "v-build.1", "v0.1.0-build.99999999999999999999999",
                         "v٣.0-build.1", ""] {
            precondition(ReleaseVersion(tag: rejected) == nil, "\(rejected) should not parse")
        }
    }

    static func bundleVersions() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "1"]
        precondition(ReleaseVersion.current(info) == version("v0.1.0-build.1"))
        precondition(ReleaseVersion.current(["CFBundleShortVersionString": "0.1.0"]) == nil)
        precondition(ReleaseVersion(shortVersion: "0.1.0", build: "1a") == nil)
        precondition(ReleaseVersion(shortVersion: "0.1.0-beta", build: "1") == nil)
        precondition(ReleaseVersion(shortVersion: "", build: "1") == nil)
    }

    static func ordering() {
        // The build decides within a marketing version.
        precondition(version("v0.1.0-build.1") < version("v0.1.0-build.2"))
        // The marketing version decides first, even against a higher build.
        precondition(version("v0.1.0-build.50") < version("v0.2.0-build.3"))
        precondition(version("v0.9-build.1") < version("v0.10-build.1"))
        precondition(version("v1.0-build.4") == version("v1.0.0-build.4"))
        precondition(!(version("v1.0-build.4") < version("v1.0.0-build.4")))
        precondition(version("v1.0.1-build.4") > version("v1.0-build.4"))
        precondition(version("v1.0.0-build.5") > version("v1.0-build.4"))
    }

    static let latestJSON = """
    {
      "url": "https://api.github.com/repos/tal/cue-tip/releases/1",
      "html_url": "https://github.com/tal/cue-tip/releases/tag/v0.2.0-build.9",
      "tag_name": "v0.2.0-build.9",
      "name": "cue-tip 0.2.0 (build 9)",
      "draft": false,
      "prerelease": false,
      "published_at": "2026-12-21T10:11:12Z",
      "body": "- Adds auto-update",
      "assets": [
        {
          "name": "cue-tip-macOS-universal.zip",
          "size": 22500000,
          "digest": "sha256:ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
          "content_type": "application/zip",
          "browser_download_url": "https://github.com/tal/cue-tip/releases/download/v0.2.0-build.9/cue-tip-macOS-universal.zip"
        },
        {
          "name": "cue-tip-macOS-universal.zip.sha256",
          "size": 94,
          "digest": null,
          "browser_download_url": "https://github.com/tal/cue-tip/releases/download/v0.2.0-build.9/cue-tip-macOS-universal.zip.sha256"
        }
      ]
    }
    """

    static func release(_ json: String = latestJSON) -> GitHubRelease {
        do { return try GitHubRelease.decode(Data(json.utf8)) } catch { fatalError("decode failed: \(error)") }
    }

    static func decoding() {
        let decoded = release()
        precondition(decoded.tagName == "v0.2.0-build.9")
        precondition(decoded.name == "cue-tip 0.2.0 (build 9)")
        precondition(decoded.htmlURL.absoluteString == "https://github.com/tal/cue-tip/releases/tag/v0.2.0-build.9")
        precondition(decoded.publishedAt == Date(timeIntervalSince1970: 1_797_847_872))
        precondition(decoded.assets.count == 2)
        precondition(decoded.appAsset()?.size == 22_500_000)
        precondition(decoded.checksumAsset()?.name == "cue-tip-macOS-universal.zip.sha256")
        precondition(decoded.version == version("v0.2.0-build.9"))

        // Cached in defaults and read back after a 304.
        let roundTrip = try? GitHubRelease.decode(decoded.encoded())
        precondition(roundTrip == decoded)

        // body, name and published_at may be null.
        let sparse = release("""
        {"tag_name": "v0.1.0-build.1", "html_url": "https://github.com/tal/cue-tip/releases/tag/v0.1.0-build.1",
         "name": null, "body": null, "published_at": null, "assets": []}
        """)
        precondition(sparse.body == nil && sparse.appAsset() == nil && sparse.expectedSHA256() == nil)
    }

    static func decisions() {
        let latest = release()
        let older = version("v0.1.0-build.1")
        let same = version("v0.2.0-build.9")

        precondition(GitHubRelease.decide(release: latest, current: same, skippedTag: nil, kind: .automatic) == .upToDate)
        precondition(GitHubRelease.decide(release: latest, current: version("v0.3.0-build.2"), skippedTag: nil, kind: .manual) == .upToDate)
        precondition(GitHubRelease.decide(release: latest, current: older, skippedTag: nil, kind: .automatic)
                     == .available(latest, same))

        // Skip This Version only hides it from automatic checks.
        precondition(GitHubRelease.decide(release: latest, current: older, skippedTag: "v0.2.0-build.9", kind: .automatic)
                     == .skipped(same))
        precondition(GitHubRelease.decide(release: latest, current: older, skippedTag: "v0.2.0-build.9", kind: .manual)
                     == .available(latest, same))
        // A skip of an older tag does not hide a newer one.
        precondition(GitHubRelease.decide(release: latest, current: older, skippedTag: "v0.1.5-build.4", kind: .automatic)
                     == .available(latest, same))

        let stray = release(latestJSON.replacingOccurrences(of: "\"tag_name\": \"v0.2.0-build.9\"",
                                                             with: "\"tag_name\": \"builds/push/release/98aed142129b\""))
        precondition(GitHubRelease.decide(release: stray, current: older, skippedTag: nil, kind: .automatic) == .unparseable)

        // A release whose zip is not uploaded (yet) is not offered automatically.
        let bare = release("""
        {"tag_name": "v0.2.0-build.9", "html_url": "https://github.com/tal/cue-tip/releases/tag/v0.2.0-build.9", "assets": []}
        """)
        precondition(GitHubRelease.decide(release: bare, current: older, skippedTag: nil, kind: .automatic) == .upToDate)
        if case .available = GitHubRelease.decide(release: bare, current: older, skippedTag: nil, kind: .manual) {} else {
            preconditionFailure("a manual check shows a newer release even without its zip")
        }
    }

    static func digests() {
        let expected = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
        precondition(release().expectedSHA256() == expected)

        let line = "\(expected)  cue-tip-macOS-universal.zip\n"
        precondition(GitHubRelease.parseShasumFile(line, expectedName: GitHubRelease.appAssetName) == expected)
        precondition(GitHubRelease.parseShasumFile("\(expected.uppercased()) *cue-tip-macOS-universal.zip",
                                                   expectedName: GitHubRelease.appAssetName) == expected)
        precondition(GitHubRelease.parseShasumFile("\(expected)  other.zip", expectedName: GitHubRelease.appAssetName) == nil)
        precondition(GitHubRelease.parseShasumFile("abc  cue-tip-macOS-universal.zip", expectedName: GitHubRelease.appAssetName) == nil)
        precondition(GitHubRelease.parseShasumFile("", expectedName: GitHubRelease.appAssetName) == nil)
        precondition(GitHubRelease.parseShasumFile(expected, expectedName: GitHubRelease.appAssetName) == nil)

        precondition(GitHubRelease.normalizedSHA256(String(repeating: "g", count: 64)) == nil)
        precondition(GitHubRelease.normalizedSHA256(String(repeating: "a", count: 63)) == nil)

        let md5 = release(latestJSON.replacingOccurrences(of: "sha256:ABCDEF", with: "md5:ABCDEF"))
        precondition(md5.expectedSHA256() == nil)
    }

    static func hosts() {
        func check(_ string: String) -> HostCheck { GitHubRelease.isAllowedDownloadHost(URL(string: string)!) }
        precondition(check("https://github.com/tal/cue-tip/releases/download/v1-build.1/a.zip") == .allowed)
        precondition(check("https://objects.githubusercontent.com/github-production-release-asset/1") == .allowed)
        precondition(check("https://release-assets.githubusercontent.com/github-production-release-asset/1") == .allowed)
        precondition(check("https://something.githubusercontent.com/x") == .allowed)
        precondition(check("http://github.com/tal/cue-tip") == .rejected)
        precondition(check("https://github.com.evil.example/x") == .rejected)
        precondition(check("https://evilgithubusercontent.com/x") == .rejected)
        precondition(check("https://githubusercontent.com.evil.example/x") == .rejected)
        precondition(check("file:///tmp/cue-tip.zip") == .rejected)
    }

    static func releasePages() {
        func page(_ string: String) -> String { GitHubRelease.safeReleasePage(URL(string: string)!).absoluteString }
        let fallback = GitHubRelease.releasesPageURL.absoluteString
        let good = "https://github.com/tal/cue-tip/releases/tag/v0.2.0-build.2"
        precondition(page(good) == good)
        precondition(page("https://github.com/tal/cue-tip/releases") == "https://github.com/tal/cue-tip/releases")
        precondition(page("file:///Applications/Calculator.app") == fallback)
        precondition(page("http://github.com/tal/cue-tip/releases/tag/v1") == fallback)
        precondition(page("https://evil.example/tal/cue-tip/releases/tag/v1") == fallback)
        precondition(page("https://github.com.evil.example/tal/cue-tip/releases") == fallback)
        precondition(page("https://github.com/other/repo/releases/tag/v1") == fallback)
        precondition(page("https://github.com/tal/cue-tip/releases-evil") == fallback)
        precondition(page("https://github.com/tal/cue-tip-evil/releases") == fallback)
        precondition(page("cuetip-evil://x") == fallback)
    }

    static func sizes() {
        precondition(GitHubRelease.checkSize(22_500_000) == .acceptable)
        precondition(GitHubRelease.checkSize(GitHubRelease.maxAssetBytes) == .acceptable)
        precondition(GitHubRelease.checkSize(GitHubRelease.maxAssetBytes + 1) == .rejected)
        precondition(GitHubRelease.checkSize(0) == .rejected)
        precondition(GitHubRelease.checkSize(-5) == .rejected)
    }
}
