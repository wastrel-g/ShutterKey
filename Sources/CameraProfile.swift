import Foundation

enum ProfileSource: Equatable, Sendable {
    case checking
    case owned(CameraProfile)
    case external, managed, unreadable, conflict

    var owned: CameraProfile? {
        if case .owned(let profile) = self { return profile }
        return nil
    }
}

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
        return """
            try
                do shell script "\(command)" with administrator privileges with prompt "\(question)"
                return "submitted"
            on error number -128
                return "cancelled"
            end try
            """
    }

    static func installed() async -> ProfileSource {
        guard
            let report = try? await BoundedProcess.run(
                URL(fileURLWithPath: "/usr/sbin/system_profiler"),
                ["-xml", "-timeout", "8", "SPConfigurationProfileDataType"],
                until: .now + .seconds(12), outputLimit: 8 * 1024 * 1024),
            report.status == 0, !Task.isCancelled
        else { return .unreadable }
        return source(report.output)
    }

    private typealias Record = [String: Any]

    static func source(_ data: Data) -> ProfileSource {
        guard let report = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Record],
            report.count == 1, let sections = report[0]["_items"] as? [Record],
            sections.allSatisfy({ $0["_name"] is String && $0["_items"] is [Record] })
        else { return .unreadable }
        let device = sections.filter { $0["_name"] as? String == "spconfigprofile_section_deviceconfigprofiles" }
        guard device.count <= 1 else { return .conflict }
        guard let profiles = device.first?["_items"] as? [Record] else { return .external }
        guard profiles.allSatisfy({ $0["spconfigprofile_profile_identifier"] is String }) else {
            return .unreadable
        }
        let candidates = profiles.filter { profile in
            allCases.contains { $0.identifier == profile["spconfigprofile_profile_identifier"] as? String }
        }
        guard candidates.count <= 1 else { return .conflict }
        guard let record = candidates.first else {
            let managed = profiles.contains { record in
                guard record["spconfigprofile_install_source"] as? String == "MDM",
                    let items = record["_items"] as? [Record]
                else { return false }
                return items.contains {
                    $0["_name"] as? String == CameraPolicy.domain
                        && ($0["spconfigprofile_payload_data"] as? String)?.range(
                            of: #"\ballowCamera\s*=\s*0\s*;"#, options: .regularExpression) != nil
                }
            }
            return managed ? .managed : .external
        }
        if record["spconfigprofile_install_source"] as? String == "MDM" { return .managed }
        guard let profile = allCases.first(where: { $0.matches(record) }) else { return .unreadable }
        return .owned(profile)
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
    case submitted, cancelled
    case authentication(Approval)
    case changed(ProfileSource)
    case failed, uncertain
}

@MainActor
enum ProfileRemoval {
    static func remove(
        _ expected: CameraProfile, gate: OwnerGate,
        isVerified: @MainActor () -> Bool, policy: @MainActor () -> CameraPolicy = CameraPolicy.read,
        inspect: @MainActor () async -> ProfileSource = CameraProfile.installed,
        perform: @MainActor (CameraProfile) async -> RemovalResult = runApprovedCommand
    ) async -> RemovalResult {
        func valid() -> Bool { !Task.isCancelled && isVerified() && policy() == .denied }
        guard valid(), !gate.busy else { return .cancelled }
        let before = await inspect()
        guard valid() else { return .cancelled }
        guard before == .owned(expected) else { return .changed(before) }
        let approval = await gate.request(.manageRestriction)
        switch approval {
        case .cancelled, .busy: return .cancelled
        case .granted: break
        default: return .authentication(approval)
        }
        guard valid() else { return .cancelled }
        let after = await inspect()
        guard valid() else { return .cancelled }
        guard after == before else { return .changed(after) }
        return await perform(expected)
    }

    nonisolated static func runApprovedCommand(_ profile: CameraProfile) async -> RemovalResult {
        do {
            let result = try await BoundedProcess.run(
                URL(fileURLWithPath: "/usr/bin/osascript"), ["-e", profile.removalScript],
                until: .now + .seconds(120), outputLimit: 256)
            guard result.status == 0 else { return .failed }
            switch String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
            case "submitted": return .submitted
            case "cancelled": return .cancelled
            default: return .uncertain
            }
        } catch is CancellationError {
            return .cancelled
        } catch BoundedProcess.Failure.timeout {
            // macOS may still be applying an approved change. Do not retry automatically.
            return .uncertain
        } catch {
            return .failed
        }
    }
}
