import Foundation

enum CameraPolicy: Equatable {
    case unmanaged
    case unverified
    case denied

    // Only a managed Boolean can identify a system restriction.
    static func resolve(value: CFPropertyList?, forced: Bool) -> Self {
        guard let value else { return forced ? .unverified : .unmanaged }
        guard CFGetTypeID(value) == CFBooleanGetTypeID(), let allowed = value as? Bool else {
            return .unverified
        }
        if allowed { return .unmanaged }
        return forced ? .denied : .unverified
    }

    static let domain = "com.apple.applicationaccess"
    static let key = "allowCamera"

    static func read() -> Self {
        let domain = domain as CFString
        let key = key as CFString
        return resolve(
            value: CFPreferencesCopyAppValue(key, domain),
            forced: CFPreferencesAppValueIsForced(key, domain))
    }
}

enum CameraActivity: Equatable {
    case idle
    case active
    case unavailable
    case unknown
    case checking

    static func resolve(_ observations: [Bool?]?) -> Self {
        guard let observations else { return .unknown }
        if observations.isEmpty { return .unavailable }
        if observations.contains(true) { return .active }
        if observations.contains(nil) { return .unknown }
        return .idle
    }

    var description: String {
        switch self {
        case .idle: localized("Камера не используется", "Camera idle")
        case .active: localized("Камера используется", "Camera in use")
        case .unavailable, .unknown: localized("Активность камеры неизвестна", "Camera activity unknown")
        case .checking: localized("Проверяем блокировку", "Checking camera block")
        }
    }
}

struct CameraState: Equatable {
    var policy: CameraPolicy
    var activity: CameraActivity

    var isBlocked: Bool { policy == .denied && activity == .unavailable }

    var summary: String {
        switch (policy, activity) {
        case (.denied, .active): localized("Камера активна при установленном запрете", "Camera active while restricted")
        case (.denied, .idle):
            localized("Установлен запрет, но камера видна системе", "Camera still visible despite the restriction")
        case (.denied, .unknown):
            localized("Не удалось проверить действие запрета", "Could not verify the camera restriction")
        case (.denied, .checking): activity.description
        case (.denied, .unavailable): localized("macOS запрещает доступ к камере", "macOS blocks camera access")
        case (.unverified, _): localized("Запрет не подтверждён. ", "Restriction unverified. ") + activity.description
        case (.unmanaged, _): localized("Общего запрета нет. ", "No camera restriction. ") + activity.description
        }
    }
}
