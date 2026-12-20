import Foundation

enum UpdateState: Equatable, Sendable {
    case idle, checking
    case current(ReleaseVersion)
    case available(UpdateRelease)
    case downloading(Int)
    case waiting, installing
    case failed(UpdateFailure)

    var title: String {
        switch self {
        case .idle: localized("Проверить обновления", "Check for Updates")
        case .checking: localized("Проверяем обновления", "Checking for Updates")
        case .current(let version): localized("Версия \(version) актуальна", "Version \(version) Is Up to Date")
        case .available(let release): localized("Обновить до \(release.version)", "Update to \(release.version)")
        case .downloading(let percent): localized("Загружаем", "Downloading") + " \(percent)%"
        case .waiting: localized("Обновление готово", "Update Ready")
        case .installing: localized("Установка обновления", "Installing Update")
        case .failed(let reason):
            switch reason {
            case .network: localized("Повторить проверку", "Retry Update Check")
            case .integrity: localized("Ошибка проверки", "Update Not Verified")
            case .location: localized("Нет доступа к папке", "Folder Not Writable")
            case .incompatible: localized("Нужна новая macOS", "Newer macOS Required")
            case .installation: localized("Сбой установки", "Installation Failed")
            case .relaunch: localized("Не удалось перезапустить", "Relaunch Failed")
            case .recovery: localized("Проверьте установку", "Check Installation")
            }
        }
    }

    var help: String {
        switch self {
        case .idle: localized("Проверить версию на GitHub", "Check the latest release on GitHub")
        case .current, .checking, .downloading, .installing: title
        case .waiting:
            localized(
                "Обновление начнётся после завершения настройки или авторизации",
                "Installation will begin after setup or authentication finishes")
        case .available:
            localized("Установить обновление и перезапустить ShutterKey", "Install the update and restart ShutterKey")
        case .failed(let reason):
            switch reason {
            case .network: localized("Не удалось загрузить обновление. Повторить", "Download failed. Try again")
            case .integrity:
                localized("Обновление не прошло проверку. Проверить ещё раз", "Update verification failed. Check again")
            case .location:
                localized(
                    "Перенесите ShutterKey в доступную для записи папку «Программы»",
                    "Move ShutterKey to a writable Applications folder")
            case .incompatible: localized("Обновите macOS и повторите проверку", "Update macOS and try again")
            case .installation, .relaunch:
                localized("Прежняя версия сохранена. Повторить проверку", "Previous version retained. Check again")
            case .recovery:
                localized(
                    "Оставьте приложение открытым и проверьте папку «Программы»",
                    "Keep the app open and check the Applications folder")
            }
        }
    }

    var symbol: String {
        switch self {
        case .idle, .checking, .downloading, .installing: "arrow.triangle.2.circlepath"
        case .current: "checkmark.circle.fill"
        case .waiting: "clock"
        case .failed: "exclamationmark.triangle"
        case .available: "arrow.down.circle.fill"
        }
    }

    var animates: Bool {
        switch self {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    var actionable: Bool {
        switch self {
        case .current, .waiting, .failed(.recovery): false
        default: !animates
        }
    }
}

enum UpdateCheck {
    static let endpoint = URL(
        string: "https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.update.json")!

    static func latest() async throws -> UpdateRelease {
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: UpdateRelease.publicKeyField) as? String,
            let key = Data(base64Encoded: encoded)
        else { throw UpdateFailure.integrity }
        return try await latest(publicKey: key)
    }

    static func latest(publicKey: Data) async throws -> UpdateRelease {
        let data = try await fetch(endpoint, limit: UpdateRelease.maximumManifestSize)
        return try UpdateRelease.verified(data, publicKey: publicKey)
    }

    static func archive(_ release: UpdateRelease, progress: @Sendable (Int) async -> Void) async throws -> Data {
        let data = try await fetch(release.version.archive, limit: release.size, progress: progress)
        try release.verifyArchive(data)
        return data
    }

    static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("ShutterKey", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
            return false
        }
        switch url.host {
        case "github.com":
            return url == endpoint || url.path.hasPrefix("/wastrel-g/ShutterKey/releases/download/v")
        case "release-assets.githubusercontent.com", "objects.githubusercontent.com": return true
        default: return false
        }
    }

    private static func fetch(
        _ url: URL, limit: Int, progress: @Sendable (Int) async -> Void = { _ in }
    ) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = url == endpoint ? 25 : 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request(for: url), delegate: Redirects())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            let final = http.url, allowed(final)
        else { throw UpdateFailure.network }
        guard http.expectedContentLength <= limit else { throw UpdateFailure.integrity }
        var data = Data()
        data.reserveCapacity(limit)
        var lastPercent = 0
        for try await byte in bytes {
            guard data.count < limit else { throw UpdateFailure.integrity }
            data.append(byte)
            if data.count.isMultiple(of: 16384) {
                try Task.checkCancellation()
                let percent = 100 * data.count / limit
                if percent > lastPercent {
                    lastPercent = percent
                    await progress(percent)
                }
            }
        }
        guard !data.isEmpty else { throw UpdateFailure.network }
        return data
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, allowed(url) else { return nil }
            return request
        }
    }
}
