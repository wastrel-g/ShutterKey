import Foundation

enum MenuAction: String {
    case block, resumeInstall, reopenProfile, manage, login, approveLogin
    case cameraSettings, screenTime, updates, quit, dismiss
}

struct MenuState {
    var camera: CameraState
    var login: LoginState
    var includeLogin = false
    var pending = false
    var busy = false
    var notice: String?
    var expectsRestriction = false
    var update: UpdateState = .idle

    var restrictionLost: Bool {
        expectsRestriction && camera.policy == .unmanaged
    }

    var primary: MenuAction {
        if camera.policy == .denied { return .manage }
        return pending ? .resumeInstall : .block
    }

    var combineSetup: Bool {
        primary == .block && login == .off && includeLogin && !restrictionLost
    }

    var shortcut: MenuAction? {
        guard !busy, notice == nil, !combineSetup else { return nil }
        if camera.isBlocked { return .manage }
        guard camera.policy == .unmanaged else { return nil }
        return primary
    }

    var title: String {
        if camera.activity == .active { return localized("Камера используется", "Camera in use") }
        if camera.isBlocked { return localized("Камера заблокирована", "Camera blocked") }
        if camera.policy == .denied { return localized("Блокировка не подтверждена", "Camera block unverified") }
        if pending { return localized("Ожидание установки", "Waiting for installation") }
        if restrictionLost { return localized("Системный запрет снят", "Camera restriction removed") }
        if camera.policy == .unverified { return localized("Блокировка не подтверждена", "Camera block unverified") }
        return localized("Блокировка выключена", "Camera block off")
    }

    var detail: String {
        if busy { return localized("Подождите", "Please wait") }
        switch primary {
        case .manage:
            return camera.isBlocked
                ? localized("Снять блокировку", "Unblock camera")
                : localized("Снять системный запрет", "Remove camera restriction")
        case .resumeInstall:
            return localized("Дважды нажмите ShutterKey в «Загружено»", "Double-click ShutterKey in Downloaded")
        default:
            if restrictionLost { return localized("Восстановить блокировку", "Restore camera block") }
            return combineSetup
                ? localized("Заблокировать и включить автозапуск", "Block camera and open at login")
                : localized("Заблокировать камеру", "Block camera")
        }
    }
}
