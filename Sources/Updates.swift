import Foundation

struct ReleaseVersion: Comparable, CustomStringConvertible, Sendable {
    private let parts: [Int]

    init?(_ value: String) {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        var result: [Int] = []
        for field in fields {
            guard field.utf8.count <= 6, let part = Int(field), part >= 0, String(part) == field else {
                return nil
            }
            result.append(part)
        }
        parts = result
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }

    var download: URL {
        URL(string: "https://github.com/wastrel-g/ShutterKey/releases/download/v\(self)/ShutterKey.dmg")!
    }
}

enum UpdateState: Equatable, Sendable {
    case idle, checking, current, failed
    case available(ReleaseVersion)

    var title: String {
        switch self {
        case .idle: localized("Проверить обновления", "Check for Updates")
        case .checking: localized("Проверка обновлений", "Checking for Updates")
        case .current: localized("Установлена последняя версия", "ShutterKey Is Up to Date")
        case .failed: localized("Повторить проверку", "Retry Update Check")
        case .available(let version): localized("Скачать ShutterKey \(version)", "Download ShutterKey \(version)")
        }
    }

    var symbol: String {
        switch self {
        case .idle, .checking: "arrow.triangle.2.circlepath"
        case .current: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        case .available: "arrow.down.circle.fill"
        }
    }
}

enum UpdateCheck {
    static let endpoint = URL(string: "https://api.github.com/repos/wastrel-g/ShutterKey/releases/latest")!
    static let maximumBytes = 512 * 1024

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
        }
        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    static func result(data: Data, current: ReleaseVersion) -> UpdateState {
        guard data.count <= maximumBytes,
            let release = try? JSONDecoder().decode(Release.self, from: data),
            !release.draft, !release.prerelease, release.tagName.first == "v",
            let version = ReleaseVersion(String(release.tagName.dropFirst())),
            release.assets.filter({ $0.name == "ShutterKey.dmg" && $0.state == "uploaded" && $0.size > 0 }).count == 1
        else { return .failed }
        return version > current ? .available(version) : .current
    }

    static func check(current: ReleaseVersion) async -> UpdateState {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ShutterKey", forHTTPHeaderField: "User-Agent")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                http.url == endpoint, http.expectedContentLength <= maximumBytes
            else { return .failed }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maximumBytes else { return .failed }
                data.append(byte)
            }
            return result(data: data, current: current)
        } catch { return .failed }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }
}
