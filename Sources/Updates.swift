import Foundation

enum UpdateState: Equatable, Sendable {
    case idle, checking
    case current(ReleaseVersion)
    case available(UpdateRelease)
    case downloading(Int)
    case verifying, waiting, installing, restored
    case failed(UpdateFailure)

    var title: String {
        switch self {
        case .idle: localized("Проверить обновления", "Check for Updates")
        case .checking: localized("Проверяем обновления", "Checking for Updates")
        case .current(let version): localized("Версия \(version) актуальна", "Version \(version) Is Up to Date")
        case .available(let release): localized("Обновить до \(release.version)", "Update to \(release.version)")
        case .downloading(let percent): localized("Загрузка обновления", "Downloading Update") + " \(percent)%"
        case .verifying: localized("Проверяем файл обновления", "Verifying Update")
        case .waiting: localized("Обновление ждёт перезапуска", "Update Awaiting Restart")
        case .installing: localized("Установка обновления", "Installing Update")
        case .restored: localized("Прежняя версия восстановлена", "Previous Version Restored")
        case .failed(let reason):
            switch reason {
            case .network: localized("Не удалось загрузить обновление", "Update Download Failed")
            case .integrity: localized("Обновление не прошло проверку", "Update Not Verified")
            case .location: localized("Нет доступа к папке приложения", "App Folder Not Writable")
            case .incompatible: localized("Обновление несовместимо с Mac", "Incompatible Update")
            case .installation: localized("Сбой установки обновления", "Update Installation Failed")
            case .relaunch: localized("Не удалось перезапустить ShutterKey", "ShutterKey Could Not Restart")
            case .recovery: localized("Незавершённое обновление", "Incomplete Update")
            case .timeout: localized("Установка заняла слишком долго", "Update Timed Out")
            case .busy: localized("Другая копия обновляет ShutterKey", "Another Copy Is Updating")
            }
        }
    }

    var hint: String {
        switch self {
        case .idle: localized("Источник обновлений · GitHub", "Update source · GitHub")
        case .current: localized("Установлена последняя версия", "No updates available")
        case .checking: localized("Запрашиваем версию на GitHub", "Contacting GitHub")
        case .downloading: localized("Отменить загрузку", "Cancel Download")
        case .verifying: localized("Отменить обновление", "Cancel Update")
        case .installing: localized("ShutterKey перезапустится", "ShutterKey will restart")
        case .restored: localized("Выйдите и снова откройте ShutterKey", "Quit and reopen ShutterKey")
        case .waiting: localized("Установить позже", "Install Later")
        case .available: localized("Установить и перезапустить ShutterKey", "Install and restart ShutterKey")
        case .failed(let reason):
            switch reason {
            case .network: localized("Проверить сеть и повторить обновление", "Check your connection and try again")
            case .location:
                localized("Перенесите в доступную папку «Программы»", "Move to a writable Applications folder")
            case .incompatible: localized("Проверьте версию macOS и процессор", "Check the macOS version and processor")
            case .recovery: localized("Показать резервную копию", "Show Backup in Finder")
            case .busy: localized("Дождитесь окончания и повторите", "Wait for it to finish and try again")
            default: localized("Проверить обновления ещё раз", "Check for updates again")
            }
        }
    }

    var help: String {
        if self == .waiting {
            return localized(
                "После настройки ShutterKey перезапустится. Нажмите, чтобы отложить.",
                "ShutterKey will restart after setup. Click to postpone.")
        }
        return hint
    }

    var symbol: String {
        switch self {
        case .idle, .checking, .downloading, .verifying, .installing: "arrow.triangle.2.circlepath"
        case .current, .restored: "checkmark.circle.fill"
        case .waiting: "clock"
        case .failed: "exclamationmark.triangle"
        case .available: "arrow.down.circle.fill"
        }
    }

    var animates: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing: true
        default: false
        }
    }

    var actionable: Bool {
        switch self {
        case .current, .checking, .installing, .restored: false
        default: true
        }
    }

    var cancellable: Bool {
        switch self {
        case .downloading, .verifying, .waiting: true
        default: false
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
        let data = try await fetch(release.version.archive, limit: release.size, exact: true, progress: progress)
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

    static func fetch(
        _ url: URL, limit: Int, exact: Bool = false, progress: @Sendable (Int) async -> Void = { _ in }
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
        return try await read(bytes, limit: limit, exact: exact, progress: progress)
    }

    static func read<Bytes: AsyncSequence>(
        _ bytes: Bytes, limit: Int, exact: Bool, progress: @Sendable (Int) async -> Void
    ) async throws -> Data where Bytes.Element == UInt8 {
        var data = Data()
        data.reserveCapacity(limit)
        var lastPercent = 0
        for try await byte in bytes {
            guard data.count < limit else { throw UpdateFailure.integrity }
            data.append(byte)
            if data.count.isMultiple(of: 16384) {
                try Task.checkCancellation()
                let percent = 100 * data.count / limit
                if percent > lastPercent && percent < 100 {
                    lastPercent = percent
                    await progress(percent)
                }
            }
        }
        try Task.checkCancellation()
        guard !data.isEmpty, !exact || data.count == limit else { throw UpdateFailure.network }
        if exact { await progress(100) }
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
