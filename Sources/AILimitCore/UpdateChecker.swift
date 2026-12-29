import Foundation

/// Asks GitHub for the latest published release, only when the user requests it.
public struct UpdateChecker: Sendable {
    public struct Release: Sendable, Equatable { public let version: String; public let page: URL }
    private static let repository = "ChoBazzi/ai-limit"
    private let http: any HTTPTransport
    public init(http: any HTTPTransport) { self.http = http }

    /// Nil when nothing has been published yet.
    public func latest() async throws -> Release? {
        let response = try await http.send(HTTPRequest("https://api.github.com/repos/\(Self.repository)/releases/latest",
                                                       headers: ["Accept": "application/vnd.github+json", "User-Agent": "AI-Limit"]))
        if response.status == 404 { return nil }
        let json = try JSON(data: response.checked(now: Date()))
        guard let tag = json["tag_name"].string, let page = json["html_url"].string.flatMap(URL.init(string:)),
              page.scheme == "https", page.host == "github.com", page.path.hasPrefix("/\(Self.repository)/releases/") else { throw UsageError.malformed }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard Self.components(version) != nil else { throw UsageError.malformed }
        return Release(version: version, page: page)
    }
    public static func isNewer(_ version: String, than current: String) -> Bool {
        guard let version = components(version), let current = components(current) else { return false }
        for index in 0..<max(version.count, current.count) {
            let (left, right) = (index < version.count ? version[index] : 0, index < current.count ? current[index] : 0)
            if left != right { return left > right }
        }
        return false
    }
    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.contains { $0 == nil || $0! < 0 } ? nil : parts.compactMap { $0 }
    }
}
