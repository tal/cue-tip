import Foundation

/// What asking GitHub for the latest release returned.
enum FetchResult {
    case modified(GitHubRelease, etag: String?)
    /// The release is unchanged since the ETag sent. Does not count against the rate limit.
    case notModified
    /// GitHub refused (403/429); don't ask again before `until`.
    case rateLimited(until: Date)
}

/// One unauthenticated request to GitHub's Releases API. No token, no telemetry: the only header that says anything
/// about this Mac is `User-Agent: cue-tip/<version>`, which GitHub requires.
struct UpdateChecker {
    /// Unauthenticated requests get 60 an hour per IP. With a 403/429 and no header that says how long, wait this.
    static let defaultBackoff: TimeInterval = 3_600

    private let session: URLSession
    private let userAgent: String

    init(version: ReleaseVersion?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
        userAgent = "cue-tip/\(version?.marketingString ?? "dev")"
    }

    func fetchLatest(etag: String?, now: Date = Date()) async throws -> FetchResult {
        var request = URLRequest(url: GitHubRelease.latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw UpdateError.network("No HTTP response") }

        switch http.statusCode {
        case 200:
            do {
                return .modified(try GitHubRelease.decode(data), etag: http.value(forHTTPHeaderField: "ETag"))
            } catch {
                throw UpdateError.network("GitHub sent a release cue-tip could not read")
            }
        case 304:
            return .notModified
        case 403, 429:
            return .rateLimited(until: Self.backoff(http, now: now))
        case 404:
            // No published release yet (drafts and prereleases are not "latest").
            throw UpdateError.noRelease
        default:
            throw UpdateError.network("GitHub answered \(http.statusCode)")
        }
    }

    /// The zip's SHA-256: GitHub's `digest` when the API gave one, else the hash in the release's `.sha256` asset,
    /// fetched with this session and redirected only to GitHub's hosts.
    func expectedSHA256(of asset: GitHubRelease.Asset, in release: GitHubRelease) async throws -> String {
        if let digest = asset.expectedSHA256() { return digest }
        guard let file = release.checksumAsset(), file.size <= GitHubRelease.maxChecksumBytes,
              GitHubRelease.isAllowedDownloadHost(file.browserDownloadURL) == .allowed
        else { throw UpdateError.digestMismatch }
        var request = URLRequest(url: file.browserDownloadURL)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: GitHubRedirectsOnly())
        } catch {
            try Task.checkCancellation()
            throw UpdateError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.network("checksum download answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        guard data.count <= GitHubRelease.maxChecksumBytes,
              let hash = GitHubRelease.parseShasumFile(String(decoding: data, as: UTF8.self), expectedName: GitHubRelease.appAssetName)
        else { throw UpdateError.digestMismatch }
        return hash
    }

    /// When GitHub says to try again: `Retry-After` seconds, else the `X-RateLimit-Reset` epoch, else an hour.
    /// Capped at a day so a bad header cannot switch checking off.
    static func backoff(_ response: HTTPURLResponse, now: Date) -> Date {
        let longest = now.addingTimeInterval(86_400)
        if let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init), retry > 0 {
            return min(now.addingTimeInterval(retry), longest)
        }
        if let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init) {
            let date = Date(timeIntervalSince1970: reset)
            if date > now { return min(date, longest) }
        }
        return now.addingTimeInterval(defaultBackoff)
    }
}

/// Follows a redirect only to GitHub's hosts. A refused redirect ends the request with the redirect response itself.
private final class GitHubRedirectsOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let allowed = request.url.map(GitHubRelease.isAllowedDownloadHost) == .allowed
        completionHandler(allowed ? request : nil)
    }
}
