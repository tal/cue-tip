import Foundation

/// A release's marketing version and build number, as in the tag `v0.2.0-build.9`.
///
/// The tag format is a contract with `.github/workflows/release.yml`, which names releases
/// `v<MARKETING_VERSION>-build.<run number>` and sets the same run number as `CFBundleVersion`.
/// Foundation only, so `Tests/UpdateVersionTests.swift` can compile it on its own.
struct ReleaseVersion: Comparable, CustomStringConvertible {
    /// The dotted marketing version's parts, such as `[0, 2, 0]`.
    let marketing: [Int]
    let build: Int

    init?(marketing: [Int], build: Int) {
        guard !marketing.isEmpty, marketing.allSatisfy({ $0 >= 0 }), build >= 0 else { return nil }
        self.marketing = marketing
        self.build = build
    }

    /// Parses `v<dotted numbers>-build.<number>`. Anything else, such as `v0.1.0`, `vv0.1.0-build.1`,
    /// a prerelease suffix or a stray tag like `builds/push/release/…`, is nil.
    init?(tag: String) {
        let pattern = #"^v(\d+(?:\.\d+)*)-build\.(\d+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let marketingRange = Range(match.range(at: 1), in: tag),
              let buildRange = Range(match.range(at: 2), in: tag),
              let build = Int(tag[buildRange])
        else { return nil }
        self.init(shortVersion: String(tag[marketingRange]), build: String(build))
    }

    /// From `CFBundleShortVersionString` (`0.2.0`) and `CFBundleVersion` (`9`).
    init?(shortVersion: String, build: String) {
        let parts = shortVersion.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, build.allSatisfy(\.isASCIIDigit), let buildNumber = Int(build) else { return nil }
        self.init(marketing: numbers, build: buildNumber)
    }

    /// The running app's version, from its Info.plist values.
    static func current(_ info: [String: Any]) -> ReleaseVersion? {
        guard let short = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String
        else { return nil }
        return ReleaseVersion(shortVersion: short, build: build)
    }

    /// `0.2.0`.
    var marketingString: String { marketing.map(String.init).joined(separator: ".") }

    /// `0.2.0 (build 9)`, for people.
    var display: String { "\(marketingString) (build \(build))" }

    /// `v0.2.0-build.9`.
    var tag: String { "v\(marketingString)-build.\(build)" }

    var description: String { display }

    /// Marketing versions compare part by part, with missing parts as zero (1.0 == 1.0.0, 0.10 > 0.9).
    /// Within an equal marketing version the build number decides.
    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        switch compareMarketing(lhs.marketing, rhs.marketing) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return lhs.build < rhs.build
        }
    }

    static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        compareMarketing(lhs.marketing, rhs.marketing) == .orderedSame && lhs.build == rhs.build
    }

    private static func compareMarketing(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }
}

private extension Character {
    /// Only 0–9: `Int("٣")` and other Unicode digits must not slip through.
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
