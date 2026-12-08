// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum GitHubAPI {
    static let baseURL = URL(string: "https://api.github.com")!

    static func listReleases(owner: String, repo: String, baseURL: URL) async throws -> [GitHubRelease] {
        let url = buildURL(
            baseURL: baseURL,
            path: "/repos/\(owner)/\(repo)/releases",
            queryItems: [URLQueryItem(name: "per_page", value: "30")]
        )
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([GitHubRelease].self, from: data)
    }

    static func fetchLatestRelease(owner: String, repo: String, baseURL: URL) async throws -> GitHubRelease {
        let url = buildURL(
            baseURL: baseURL,
            path: "/repos/\(owner)/\(repo)/releases/latest",
            queryItems: nil
        )
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GitHubRelease.self, from: data)
    }

    static func fetchLatestReleaseHash(owner: String, repo: String, baseURL: URL) async throws -> ReleaseHashPayload {
        let url = buildURL(
            baseURL: baseURL,
            path: "/repos/\(owner)/\(repo)/releases/latest/sha256",
            queryItems: nil
        )
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateError.httpError(http.statusCode)
        }

        let decoder = JSONDecoder()
        return try decoder.decode(ReleaseHashPayload.self, from: data)
    }

    private static func buildURL(
        baseURL: URL,
        path: String,
        queryItems: [URLQueryItem]?
    ) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        components?.queryItems = queryItems
        return components?.url ?? baseURL.appendingPathComponent(path)
    }
}

struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let draft: Bool
    let prerelease: Bool
    let htmlURL: String
    let body: String?
    let publishedAt: Date?
    let assets: [GitHubAsset]
    let sha256: String?
    let digest: String?
    let size: Int64?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case draft
        case prerelease
        case htmlURL = "html_url"
        case body
        case publishedAt = "published_at"
        case assets
        case sha256
        case digest
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decode(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        draft = try container.decode(Bool.self, forKey: .draft)
        prerelease = try container.decode(Bool.self, forKey: .prerelease)
        htmlURL = try container.decode(String.self, forKey: .htmlURL)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        publishedAt = try container.decodeIfPresent(Date.self, forKey: .publishedAt)
        assets = try container.decodeIfPresent([GitHubAsset].self, forKey: .assets) ?? []
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        digest = try container.decodeIfPresent(String.self, forKey: .digest)

        if let intSize = try container.decodeIfPresent(Int64.self, forKey: .size) {
            size = intSize
        } else if let stringSize = try container.decodeIfPresent(String.self, forKey: .size),
                  let parsed = Int64(stringSize) {
            size = parsed
        } else {
            size = nil
        }
    }
}

struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: String
    let sha256: String?
    let digest: String?
    let size: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case sha256
        case digest
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        browserDownloadURL = try container.decode(String.self, forKey: .browserDownloadURL)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        digest = try container.decodeIfPresent(String.self, forKey: .digest)

        if let intSize = try container.decodeIfPresent(Int64.self, forKey: .size) {
            size = intSize
        } else if let stringSize = try container.decodeIfPresent(String.self, forKey: .size),
                  let parsed = Int64(stringSize) {
            size = parsed
        } else {
            size = nil
        }
    }
}

struct ReleaseHashPayload: Decodable {
    let version: String
    let sha256: String
    let size: Int64?
    let assetName: String

    enum CodingKeys: String, CodingKey {
        case version
        case sha256
        case size
        case assetName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(String.self, forKey: .version)
        sha256 = try container.decode(String.self, forKey: .sha256)
        assetName = try container.decode(String.self, forKey: .assetName)

        if let intSize = try container.decodeIfPresent(Int64.self, forKey: .size) {
            size = intSize
        } else if let stringSize = try container.decodeIfPresent(String.self, forKey: .size),
                  let parsed = Int64(stringSize) {
            size = parsed
        } else {
            size = nil
        }
    }
}
