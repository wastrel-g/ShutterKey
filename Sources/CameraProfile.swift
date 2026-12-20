import AppKit

enum CameraProfile: CaseIterable, Sendable {
    case current
    case legacy

    var identifier: String {
        switch self {
        case .current: "app.shutterkey.mac.profile"
        case .legacy: "dev.oko.CameraLock.profile"
        }
    }

    var profileUUID: String {
        switch self {
        case .current: "4698CF5D-57FA-44C9-A89B-6625E12D22F4"
        case .legacy: "FB0D4FBA-B0EA-4A28-8BF9-B4483F591C6A"
        }
    }

    var restrictionUUID: String {
        switch self {
        case .current: "1EE30657-CCCC-44C3-97BA-B821094A9649"
        case .legacy: "1DFEF5BD-CE42-4177-9D0F-5F656152BBB6"
        }
    }

    // Keep system_profiler output out of the privileged command.
    var removalScript: String {
        let command = "/usr/bin/profiles remove -type configuration -identifier \(identifier) -forced"
        let question = localized(
            "Снять блокировку камеры для всех пользователей Mac?", "Unblock the camera for all users on this Mac?")
        return "do shell script \"\(command)\" with administrator privileges with prompt \"\(question)\""
    }

    static func installed() async -> Self? {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["-xml", "-timeout", "8", "SPConfigurationProfileDataType"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return matching(data)
        }.value
    }

    private typealias Record = [String: Any]

    static func matching(_ data: Data) -> Self? {
        guard let report = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Record],
            report.count == 1, let sections = report[0]["_items"] as? [Record]
        else { return nil }
        let profiles = sections.filter { $0["_name"] as? String == "spconfigprofile_section_deviceconfigprofiles" }
            .flatMap { $0["_items"] as? [Record] ?? [] }
        let candidates = profiles.filter { profile in
            allCases.contains { $0.identifier == profile["spconfigprofile_profile_identifier"] as? String }
        }
        guard candidates.count == 1, let record = candidates.first else { return nil }
        return allCases.first { $0.matches(record) }
    }

    private func matches(_ profile: Record) -> Bool {
        guard profile["spconfigprofile_profile_identifier"] as? String == identifier,
            profile["spconfigprofile_profile_uuid"] as? String == profileUUID,
            profile["spconfigprofile_install_source"] as? String == "Manual",
            profile["spconfigprofile_RemovalDisallowed"] as? String == "yes",
            let items = profile["_items"] as? [Record], items.count == 1,
            let restriction = items.first,
            restriction["_name"] as? String == CameraPolicy.domain,
            restriction["spconfigprofile_payload_identifier"] as? String == identifier + ".restrictions",
            restriction["spconfigprofile_payload_uuid"] as? String == restrictionUUID,
            let settings = restriction["spconfigprofile_payload_data"] as? String
        else { return false }
        // Reject additional restrictions even if both UUIDs match.
        return settings.range(
            of: #"^\s*\{\s*allowCamera\s*=\s*0\s*;\s*\}\s*$"#,
            options: .regularExpression) != nil
    }
}

enum RemovalResult: Equatable {
    case removed, cancelled, authenticationFailed, useSettings, failed, stillRestricted
}

@MainActor
enum ProfileRemoval {
    static func remove(
        gate: OwnerGate,
        isVerified: @MainActor () -> Bool,
        policy: @MainActor () -> CameraPolicy = CameraPolicy.read,
        inspect: @MainActor () async -> CameraProfile? = CameraProfile.installed,
        perform: @MainActor (CameraProfile) -> RemovalResult = runApprovedCommand
    ) async -> RemovalResult {
        guard !Task.isCancelled, isVerified(), policy() == .denied else { return .cancelled }
        switch await gate.request(.manageRestriction) {
        case .cancelled, .busy: return .cancelled
        case .failed: return .authenticationFailed
        case .granted: break
        }
        guard !Task.isCancelled, isVerified(), policy() == .denied else { return .cancelled }
        guard let profile = await inspect() else { return .useSettings }
        guard !Task.isCancelled, isVerified(), policy() == .denied else { return .cancelled }
        let result = perform(profile)
        guard result == .removed else { return result }
        // Profile removal can finish before preferences update.
        for delay in [100, 250, 500, 1000] {
            if policy() == .unmanaged { return .removed }
            try? await Task.sleep(for: .milliseconds(delay))
        }
        return policy() == .unmanaged ? .removed : .stillRestricted
    }

    private static func runApprovedCommand(_ profile: CameraProfile) -> RemovalResult {
        guard let script = NSAppleScript(source: profile.removalScript) else { return .failed }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if let number = error?[NSAppleScript.errorNumber] as? Int, number == -128 { return .cancelled }
        return error == nil ? .removed : .failed
    }
}
