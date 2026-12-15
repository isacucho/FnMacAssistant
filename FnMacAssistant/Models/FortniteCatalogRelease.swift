import Foundation

struct FortniteCatalogRelease: Codable, Equatable {
    let version: String
    let releaseDate: Date?
    let storefront: String
    let checkedAt: Date
}
