import Foundation

enum MenuAction: String {
    case block, resumeInstall, reopenProfile, cancelWaiting, verify, manage, profiles
    case enableLogin, disableLogin, approveLogin, cameraSettings, screenTime
    case updates, refreshUpdates, enableAutomatic, disableAutomatic, revealBackup, restore
    case cameraIcons, powerIcons, quit, dismiss
}

enum StatusIndicator: CaseIterable {
    case blocked, off, checking, active, activeWarning, warning
}

struct MenuState {
    var camera: CameraState
    var login: LoginState
    var source: ProfileSource = .checking
    var progress: ProfileSession.Progress = .idle
    var authorizing = false
    var notice: String?
    var expectsRestriction = false
    var update: UpdateState = .idle
    var automaticUpdates = false
    var allowsUnblock = true
    var cameraIcons = false
    var canRestore = false

    var busy: Bool { authorizing || update == .installing }
    var restrictionLost: Bool { expectsRestriction && camera.policy == .unmanaged }
    var waiting: Bool { progress == .waiting || progress == .expired }
    var removing: Bool { progress == .removing || progress == .delayed }

    var primary: MenuAction? {
        if removing { return progress == .delayed ? .profiles : nil }
        if camera.policy == .unverified { return .verify }
        if camera.policy == .unmanaged {
            if progress == .expired { return .reopenProfile }
            return waiting ? .resumeInstall : .block
        }
        guard camera.activity != .checking else { return nil }
        guard camera.isBlocked else { return .verify }
        switch source {
        case .owned: return allowsUnblock && !waiting ? .manage : nil
        case .checking: return nil
        case .external, .managed, .conflict: return .profiles
        case .unreadable: return .verify
        }
    }

    var shortcut: MenuAction? {
        guard !busy, notice == nil, !restrictionLost, camera.policy != .unverified,
            camera.activity != .active, let primary, [.block, .manage, .resumeInstall].contains(primary)
        else { return nil }
        return primary
    }

    var indicator: StatusIndicator {
        if camera.activity == .active {
            return camera.policy == .unmanaged && !restrictionLost ? .active : .activeWarning
        }
        if removing || camera.activity == .checking { return .checking }
        if camera.isBlocked { return .blocked }
        if restrictionLost || camera.policy != .unmanaged || camera.activity == .unknown { return .warning }
        return .off
    }

    var title: String {
        if progress == .removing { return localized("Снимаем блокировку", "Removing camera block") }
        if progress == .delayed { return localized("Снятие не подтверждено", "Removal not confirmed") }
        if camera.policy == .unverified {
            return localized("Не удалось прочитать запрет", "Could not read camera policy")
        }
        if camera.activity == .active {
            if camera.policy == .denied {
                return localized("Камера активна при запрете", "Camera active despite block")
            }
            if restrictionLost { return localized("Запрет снят, камера активна", "Block removed, camera in use") }
            return localized("Камера активна без запрета", "Camera in use, no restriction")
        }
        if camera.isBlocked { return localized("Камера заблокирована", "Camera blocked") }
        if camera.activity == .checking { return camera.activity.description }
        if camera.policy == .denied {
            return camera.activity == .idle
                ? localized("Камера видна при запрете", "Camera visible despite block")
                : localized("Блокировка не подтверждена", "Camera block unverified")
        }
        if progress == .expired { return localized("Установка не завершена", "Installation incomplete") }
        if waiting { return localized("Ожидание установки", "Waiting for installation") }
        if restrictionLost { return localized("Системный запрет снят", "Camera restriction removed") }
        return localized("Блокировка выключена", "Camera block off")
    }

    var detail: String {
        if update == .installing {
            return localized("Управление временно недоступно", "Controls temporarily unavailable")
        }
        if authorizing { return localized("Подождите", "Please wait") }
        if removing {
            return progress == .delayed
                ? localized("Проверить профиль в macOS", "Check the profile in macOS")
                : localized("Ждём ответа macOS", "Waiting for macOS")
        }
        switch primary {
        case .block, .reopenProfile: return localized("Установить профиль…", "Install Profile…")
        case .manage: return localized("Снять блокировку…", "Unblock Camera…")
        case .verify:
            if camera.isBlocked { return localized("Повторить проверку профиля", "Check Profile Again") }
            return localized("Проверить камеру ещё раз", "Check Camera Again")
        case .profiles: return localized("Открыть управление профилями", "Open Profiles in Settings")
        case .resumeInstall: return localized("Вернуться к установке", "Resume Installation")
        default:
            if camera.isBlocked && source.owned != nil {
                return localized("Для снятия откройте меню снова", "Reopen the menu to unblock")
            }
            return camera.isBlocked
                ? localized("Проверяем профиль", "Checking the profile")
                : localized("Проверяем видеовходы", "Checking video inputs")
        }
    }

    var hint: String {
        if update == .installing {
            return localized("Профиль камеры не изменится", "Your camera profile will stay in place")
        }
        if removing {
            return localized("Запрет может ещё действовать", "The block may still be active")
        }
        if camera.policy == .unverified { return camera.activity.description }
        if camera.policy == .unmanaged {
            if progress == .waiting {
                return localized("Дважды нажмите ShutterKey в «Загружено»", "Double-click ShutterKey in Downloaded")
            }
            if camera.activity == .unknown {
                return localized("Активность неизвестна. Для всех на Mac", "Activity unknown. Applies to all users")
            }
            return localized("Для всех на Mac. Подтвердите в macOS", "All Mac users. Confirm in Settings")
        }
        if camera.activity == .active { return localized("Сначала завершите видеозвонок", "End the video call first") }
        if !camera.isBlocked {
            return camera.activity == .checking
                ? localized("Системный запрет действует", "System restriction detected")
                : localized("Настройки → Управление профилями", "Settings → Profiles")
        }
        switch source {
        case .checking: return localized("Запрет подтверждён", "Camera restriction confirmed")
        case .owned: return localized("Для всех пользователей Mac", "Applies to all Mac users")
        case .external:
            return localized("Другой запрет. Уточните у администратора", "Other restriction. Ask your administrator")
        case .managed: return localized("Управляет организация", "Managed by your organization")
        case .conflict: return localized("Найдено несколько профилей", "Multiple profiles found")
        case .unreadable: return localized("Не удалось прочитать профиль", "Could not read the profile")
        }
    }

    var statusHelp: String {
        var label = "ShutterKey. " + title + ". " + camera.summary
        if shortcut != nil { label += "\n" + localized("⌥ + клик · ", "⌥-click · ") + detail }
        return label
    }
}
