import CryptoKit
import Foundation

public struct ReleaseAsset: Codable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: URL
    public let size: Int

    public init(name: String, browserDownloadURL: URL, size: Int) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }
}

public struct GitHubReleasePayload: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let draft: Bool
    public let prerelease: Bool
    public let publishedAt: String?
    public let assets: [ReleaseAsset]

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        htmlURL: URL,
        draft: Bool = false,
        prerelease: Bool = false,
        publishedAt: String? = nil,
        assets: [ReleaseAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

public struct ReleaseSourceMetadata: Codable, Equatable, Sendable {
    public let version: String
    public let tag: String?
    public let architecture: String?
    public let minimumMacOS: String?
    public let executableSHA256: String?
    public let artifacts: [String: String]?

    public init(
        version: String,
        tag: String? = nil,
        architecture: String? = nil,
        minimumMacOS: String? = nil,
        executableSHA256: String? = nil,
        artifacts: [String: String]? = nil
    ) {
        self.version = version
        self.tag = tag
        self.architecture = architecture
        self.minimumMacOS = minimumMacOS
        self.executableSHA256 = executableSHA256
        self.artifacts = artifacts
    }
}

public struct UpdateRelease: Codable, Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let dmgAsset: ReleaseAsset
    public let releaseSourceAsset: ReleaseAsset?
    public let checksumsAsset: ReleaseAsset?
    public let publishedAt: Date?

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        notes: String,
        htmlURL: URL,
        dmgAsset: ReleaseAsset,
        releaseSourceAsset: ReleaseAsset? = nil,
        checksumsAsset: ReleaseAsset? = nil,
        publishedAt: Date? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.dmgAsset = dmgAsset
        self.releaseSourceAsset = releaseSourceAsset
        self.checksumsAsset = checksumsAsset
        self.publishedAt = publishedAt
    }
}

public enum ReleaseCheckResult: Equatable, Sendable {
    case upToDate
    case notModified
    case updateAvailable(UpdateRelease)
    case rateLimited(retryAfter: Date)
}

public enum UpdateClientError: Error, LocalizedError, Equatable, Sendable {
    case invalidResponse
    case httpError(Int)
    case checksumMismatch(filename: String, expected: String, actual: String)
    case missingChecksum(filename: String)
    case incompatibleMacOS(required: String, current: String)
    case missingAsset(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Received an invalid response from GitHub Releases."
        case .httpError(let code):
            return "GitHub Releases returned HTTP \(code)."
        case .checksumMismatch(let filename, _, _):
            return "SHA-256 verification failed for \(filename)."
        case .missingChecksum(let filename):
            return "No SHA-256 checksum found for \(filename)."
        case .incompatibleMacOS(let required, let current):
            return "This update requires macOS \(required) or later (current: \(current))."
        case .missingAsset(let name):
            return "Release asset \(name) was not found."
        case .network(let message):
            return message
        }
    }
}

/// Fetches GitHub release metadata with ETag caching and verifies downloaded artifacts.
public final class GitHubReleaseClient: Sendable {
    public static let defaultEndpoint = URL(string: "https://api.github.com/repos/vivekhaldar/margins/releases/latest")!
    public static let defaultRateLimitFallbackInterval: TimeInterval = 4 * 3600

    public let endpointURL: URL
    public let session: URLSession

    public init(endpointURL: URL = defaultEndpoint, session: URLSession = .shared) {
        self.endpointURL = endpointURL
        self.session = session
    }

    public static func currentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static func selectRelease(
        from payload: GitHubReleasePayload,
        currentVersion: SemanticVersion,
        architecture: String = currentArchitecture(),
        skippedVersion: SemanticVersion? = nil
    ) -> UpdateRelease? {
        guard !payload.draft, !payload.prerelease else { return nil }
        guard let version = SemanticVersion(parsing: payload.tagName) else { return nil }
        guard version > currentVersion else { return nil }
        if let skippedVersion, skippedVersion == version { return nil }

        let expectedName = "Margins-\(version)-\(architecture).dmg"
        let dmgAsset = payload.assets.first { $0.name == expectedName }
            ?? payload.assets.first {
                $0.name.hasPrefix("Margins-") && $0.name.hasSuffix("-\(architecture).dmg")
            }
        guard let dmgAsset else { return nil }

        let releaseSourceAsset = payload.assets.first { $0.name == "RELEASE-SOURCE.json" }
        let checksumsAsset = payload.assets.first { $0.name == "SHA256SUMS.txt" }
        let title = (payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? "Margins \(version)"
        let publishedDate = payload.publishedAt.flatMap { parseISO8601($0) }

        return UpdateRelease(
            version: version,
            tagName: payload.tagName,
            title: title,
            notes: payload.body ?? "",
            htmlURL: payload.htmlURL,
            dmgAsset: dmgAsset,
            releaseSourceAsset: releaseSourceAsset,
            checksumsAsset: checksumsAsset,
            publishedAt: publishedDate
        )
    }

    public static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard let spaceIndex = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let hash = String(line[..<spaceIndex]).lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            var filename = line[spaceIndex...].trimmingCharacters(in: .whitespaces)
            if filename.hasPrefix("*") { filename.removeFirst() }
            guard !filename.isEmpty else { continue }
            result[filename] = hash
        }
        return result
    }

    public static func verifyMinimumMacOS(
        _ metadata: ReleaseSourceMetadata,
        currentOS: SemanticVersion = .currentMacOSVersion()
    ) throws {
        guard let rawMinimum = metadata.minimumMacOS,
              let required = SemanticVersion(parsing: rawMinimum) else { return }
        guard currentOS >= required else {
            throw UpdateClientError.incompatibleMacOS(required: rawMinimum, current: currentOS.description)
        }
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies a file's SHA-256 against `RELEASE-SOURCE.json` and/or `SHA256SUMS.txt`.
    /// When both sources contain an entry for `filename`, both must match the actual digest.
    public static func verifyArtifactSHA256(
        fileURL: URL,
        filename: String,
        releaseSource: ReleaseSourceMetadata?,
        checksumsText: String?
    ) throws {
        let actual = try sha256Hex(ofFile: fileURL)
        var checkedAny = false

        if let expected = releaseSource?.artifacts?[filename]?.lowercased() {
            checkedAny = true
            if actual != expected {
                throw UpdateClientError.checksumMismatch(filename: filename, expected: expected, actual: actual)
            }
        }
        if let checksumsText {
            let map = parseSHA256Sums(checksumsText)
            if let expected = map[filename]?.lowercased() {
                checkedAny = true
                if actual != expected {
                    throw UpdateClientError.checksumMismatch(filename: filename, expected: expected, actual: actual)
                }
            }
        }
        guard checkedAny else {
            throw UpdateClientError.missingChecksum(filename: filename)
        }
    }

    public static func rateLimitRetryDate(from response: HTTPURLResponse, now: Date = Date()) -> Date {
        if let resetHeader = response.value(forHTTPHeaderField: "X-RateLimit-Reset"),
           let epoch = TimeInterval(resetHeader),
           epoch > now.timeIntervalSince1970 {
            return Date(timeIntervalSince1970: epoch)
        }
        if let retryAfter = response.value(forHTTPHeaderField: "Retry-After"),
           let seconds = TimeInterval(retryAfter), seconds > 0 {
            return now.addingTimeInterval(seconds)
        }
        return now.addingTimeInterval(defaultRateLimitFallbackInterval)
    }

    public func fetchLatestRelease(
        etag: String?,
        currentVersion: SemanticVersion,
        architecture: String = currentArchitecture(),
        skippedVersion: SemanticVersion? = nil,
        currentOS: SemanticVersion = .currentMacOSVersion()
    ) async throws -> (result: ReleaseCheckResult, etag: String?) {
        var request = URLRequest(url: endpointURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Margins/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, rawResponse) = try await session.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw UpdateClientError.invalidResponse
        }
        let responseETag = response.value(forHTTPHeaderField: "ETag") ?? etag

        if response.statusCode == 304 {
            return (.notModified, responseETag)
        }
        if response.statusCode == 403 || response.statusCode == 429 {
            return (.rateLimited(retryAfter: Self.rateLimitRetryDate(from: response)), etag)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw UpdateClientError.httpError(response.statusCode)
        }

        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        guard let release = Self.selectRelease(
            from: payload,
            currentVersion: currentVersion,
            architecture: architecture,
            skippedVersion: skippedVersion
        ) else {
            return (.upToDate, responseETag)
        }

        if let sourceAsset = release.releaseSourceAsset {
            let metadata = try await fetchReleaseSourceMetadata(from: sourceAsset.browserDownloadURL)
            do {
                try Self.verifyMinimumMacOS(metadata, currentOS: currentOS)
            } catch UpdateClientError.incompatibleMacOS {
                return (.upToDate, responseETag)
            }
        }
        return (.updateAvailable(release), responseETag)
    }

    public func fetchReleaseSourceMetadata(from url: URL) async throws -> ReleaseSourceMetadata {
        let data = try await fetchData(from: url)
        return try JSONDecoder().decode(ReleaseSourceMetadata.self, from: data)
    }

    public func fetchData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Margins-Updater", forHTTPHeaderField: "User-Agent")
        let (data, rawResponse) = try await session.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw UpdateClientError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw UpdateClientError.httpError(response.statusCode)
        }
        return data
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}
