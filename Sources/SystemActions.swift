import AppKit
import CryptoKit
import LocalAuthentication
import ServiceManagement

enum ProtectedAction: CaseIterable {
    case quit, disableLogin, manageRestriction

    func policy(touchID: Bool, availabilityError: Int?) -> LAPolicy {
        guard self == .manageRestriction else { return .deviceOwnerAuthentication }
        // A locked sensor may not report its type.
        if availabilityError == LAError.Code.biometryLockout.rawValue {
            return .deviceOwnerAuthenticationWithBiometrics
        }
        let enrolled = touchID && availabilityError != LAError.Code.biometryNotEnrolled.rawValue
        return enrolled ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
    }

    var reason: String {
        switch self {
        case .quit: localized("Подтвердите выход из ShutterKey.", "Quit ShutterKey.")
        case .disableLogin:
            localized("Отключить запуск ShutterKey при входе в macOS.", "Stop opening ShutterKey at login.")
        case .manageRestriction:
            localized(
                "Снять блокировку камеры для всех пользователей Mac.", "Unblock the camera for all users on this Mac.")
        }
    }
}

enum Approval: Equatable { case granted, cancelled, failed, busy }

@MainActor
final class OwnerGate {
    private(set) var busy = false
    private let evaluate: @MainActor (ProtectedAction) async -> Approval

    init(evaluate: @escaping @MainActor (ProtectedAction) async -> Approval = OwnerGate.authenticate) {
        self.evaluate = evaluate
    }

    func request(_ action: ProtectedAction) async -> Approval {
        guard !Task.isCancelled else { return .cancelled }
        guard !busy else { return .busy }
        busy = true
        defer { busy = false }
        let result = await evaluate(action)
        return Task.isCancelled ? .cancelled : result
    }

    private static func authenticate(_ action: ProtectedAction) async -> Approval {
        let context = LAContext()
        context.localizedCancelTitle = localized("Отмена", "Cancel")
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        let policy = action.policy(touchID: context.biometryType == .touchID, availabilityError: error?.code)
        if policy == .deviceOwnerAuthenticationWithBiometrics {
            guard available else { return .failed }
            context.localizedFallbackTitle = ""
        } else if !context.canEvaluatePolicy(policy, error: nil) {
            return .failed
        }
        do {
            let success = try await context.evaluatePolicy(policy, localizedReason: action.reason)
            return success ? .granted : .failed
        } catch let error as LAError where [.appCancel, .userCancel, .systemCancel].contains(error.code) {
            return .cancelled
        } catch {
            return .failed
        }
    }
}

@MainActor
protocol LoginService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginService {}

enum LoginState: Equatable {
    case enabled, off, needsApproval, unavailable

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        // Locally signed builds can report .notFound before the first registration.
        case .notRegistered, .notFound: self = .off
        case .requiresApproval: self = .needsApproval
        @unknown default: self = .unavailable
        }
    }

    static var current: Self { LoginState(SMAppService.mainApp.status) }
}

enum SystemActionError: LocalizedError {
    case damagedProfile, profileHandler, settings, login

    var errorDescription: String? {
        switch self {
        case .damagedProfile: localized("Проверьте целостность сборки ShutterKey", "Check your copy of ShutterKey")
        case .profileHandler: localized("macOS не открыла профиль камеры", "macOS could not open the camera profile")
        case .settings: localized("Откройте «Системные настройки» вручную.", "Open System Settings manually.")
        case .login: localized("Проверьте «Объекты входа» в macOS", "Check Login Items in System Settings")
        }
    }
}

@MainActor
enum SystemActions {
    static func changeLogin(enabled: Bool, service: LoginService = SMAppService.mainApp) throws {
        let before = LoginState(service.status)
        do {
            if enabled && before == .off {
                try service.register()
            } else if !enabled && before == .enabled {
                try service.unregister()
            }
        } catch {
            if enabled && [.enabled, .requiresApproval].contains(service.status) { return }
            throw SystemActionError.login
        }
        let status = LoginState(service.status)
        guard enabled ? (status == .enabled || status == .needsApproval) : status == .off else {
            throw SystemActionError.login
        }
    }

    static func profileIsIntact(_ data: Data) -> Bool {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return digest == "92e024dc71477c1b83f5605ec77259dfc38a88b419bc6eb9c220b606edd19bac"
            || digest == "c13576c307611fab9db6de3134a960f4a9a651aca1fdd27de5ce21b42878358d"
    }

    static func profileHandler(for url: URL) -> URL? {
        NSWorkspace.shared.urlsForApplications(toOpen: url).first {
            $0.path.hasPrefix("/System/") && Bundle(url: $0)?.bundleIdentifier == "com.apple.mcx.ProfileHelper"
        }
    }

    static func presentProfile() async throws {
        guard
            let file = Bundle.main.url(
                forResource: localized("ShutterKey-Camera", "ShutterKey-Camera-en"), withExtension: "mobileconfig"),
            let data = try? Data(contentsOf: file), profileIsIntact(data)
        else {
            throw SystemActionError.damagedProfile
        }
        guard let handler = profileHandler(for: file) else { throw SystemActionError.profileHandler }
        do {
            let options = NSWorkspace.OpenConfiguration()
            options.addsToRecentItems = false
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: handler, configuration: options)
        } catch {
            throw SystemActionError.profileHandler
        }
    }

    enum Pane: String {
        case profiles = "com.apple.Profiles-Settings.extension"
        case camera = "com.apple.preference.security?Privacy_Camera"
        case screenTime = "com.apple.Screen-Time-Settings.extension"
    }

    static func open(_ pane: Pane) throws {
        guard let url = URL(string: "x-apple.systempreferences:" + pane.rawValue),
            let handler = NSWorkspace.shared.urlForApplication(toOpen: url),
            handler.path.hasPrefix("/System/"), Bundle(url: handler)?.bundleIdentifier == "com.apple.systempreferences",
            NSWorkspace.shared.open(url)
        else { throw SystemActionError.settings }
    }

    static func isEndingSession(_ event: NSAppleEventDescriptor?) -> Bool {
        // A quit reason alone can come from an ordinary app. The sender PID is OS-supplied.
        guard let event, event.eventID == kAEQuitApplication,
            let reason = event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue,
            [kAELogOut, kAEReallyLogOut, kAERestart, kAEShutDown].contains(reason),
            let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value,
            let app = NSRunningApplication(processIdentifier: sender)
        else { return false }
        return app.bundleURL?.path == "/System/Library/CoreServices/loginwindow.app"
    }
}
