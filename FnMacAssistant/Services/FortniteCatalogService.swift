import Foundation

/// Reads public iOS catalog metadata. A catalog entry does not establish download availability for an Apple Account.
struct FortniteCatalogService {
    static let appStoreID = 6483539426

    enum CatalogError: LocalizedError {
        case invalidStorefront
        case unexpectedResponse
        case requestFailed(Int)

        var errorDescription: String? {
            switch self {
            case .invalidStorefront:
                "Enter a two-letter App Store storefront code."
            case .unexpectedResponse:
                "Apple returned an unexpected Fortnite catalog response."
            case .requestFailed(let status):
                "The App Store catalog returned HTTP \(status)."
            }
        }
    }

    private struct LookupResponse: Decodable {
        struct Entry: Decodable {
            let trackId: Int
            let kind: String
            let version: String?
            let currentVersionReleaseDate: String?
        }

        let results: [Entry]
    }

    private let load: (URLRequest) async throws -> (Data, URLResponse)
    private let now: () -> Date

    init(
        load: @escaping (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await URLSession.shared.data(for: request)
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.load = load
        self.now = now
    }

    func latestRelease(storefront: String) async throws -> FortniteCatalogRelease? {
        let country = storefront.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard country.utf8.count == 2, country.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw CatalogError.invalidStorefront
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "itunes.apple.com"
        components.path = "/lookup"
        components.queryItems = [
            URLQueryItem(name: "id", value: String(Self.appStoreID)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "entity", value: "software"),
            // Ignoring the local cache still allows Apple's CDN to serve an older listing.
            URLQueryItem(name: "_", value: UUID().uuidString)
        ]
        guard let url = components.url else {
            throw CatalogError.unexpectedResponse
        }

        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await load(request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CatalogError.unexpectedResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw CatalogError.requestFailed(httpResponse.statusCode)
        }
        guard let result = try? JSONDecoder().decode(LookupResponse.self, from: data) else {
            throw CatalogError.unexpectedResponse
        }
        if result.results.isEmpty {
            return nil
        }
        guard let entry = result.results.first(where: { $0.trackId == Self.appStoreID && $0.kind == "software" }),
              let version = entry.version?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else {
            throw CatalogError.unexpectedResponse
        }

        let releaseDate = entry.currentVersionReleaseDate.flatMap { date in
            (try? Date.ISO8601FormatStyle().parse(date)) ??
                (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(date))
        }
        return FortniteCatalogRelease(version: version, releaseDate: releaseDate, storefront: country, checkedAt: now())
    }
}
