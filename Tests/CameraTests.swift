import Foundation

extension TestDriver {
    func cameraRegressions() async throws {
        let inventory = CameraInventory.read()
        if let inventory { check(inventory.inputs.count == inventory.activity.count, "one activity per input") }
        check(CameraInventory.direction(inputs: [1], outputs: []) == .input, "external video input")
        check(CameraInventory.direction(inputs: [1], outputs: [0]) == .input, "virtual duplex video")
        check(CameraInventory.direction(inputs: [], outputs: [0, 0]) == .output, "output-only device")
        check(CameraInventory.direction(inputs: nil, outputs: [0]) == .unknown, "unreadable input")
        check(CameraInventory.direction(inputs: [], outputs: []) == .unknown, "no stream data")
        check(CameraInventory.direction(inputs: [], outputs: [nil]) == .unknown, "unknown direction")
        check(CameraVerification.classify(nil) == .inconclusive, "failed inventory")
        check(
            CameraVerification.classify(.init(inputs: [], unknown: true, activity: [])) == .inconclusive,
            "unknown hardware cannot confirm a block")
        check(
            CameraVerification.classify(.init(inputs: [], unknown: false, activity: [])) == .hidden,
            "only output devices remain")
        check(
            CameraVerification.classify(.init(inputs: [42], unknown: true, activity: [nil])) == .visible,
            "one video input is enough")
        var policy = CameraPolicy.denied
        var activity = CameraActivity.idle
        var clock = ContinuousClock.now
        var calls = 0
        var inFlight = 0
        var peak = 0
        var cancelledOnEntry = 0
        var holdNext = false
        var suspended: CheckedContinuation<Void, Never>?
        let monitor = CameraMonitor(
            readPolicy: { policy }, activity: { activity },
            verify: {
                if Task.isCancelled { cancelledOnEntry += 1 }
                inFlight += 1
                peak = max(peak, inFlight)
                calls += 1
                defer { inFlight -= 1 }
                if holdNext {
                    holdNext = false
                    await withCheckedContinuation { suspended = $0 }
                }
                return .hidden
            }, now: { clock }, pollInterval: .milliseconds(40))
        monitor.start()
        monitor.refreshAfterChange(delays: [])
        check(await monitor.verifyRestriction(), "establish a fresh confirmation")
        check(monitor.lastConfirmation == clock, "freshness uses monotonic time")
        clock += .seconds(121)
        monitor.checkFreshness()
        check(!monitor.confirmed && monitor.state.activity == .checking, "expired confirmation hidden immediately")
        check(await monitor.verifyRestriction(), "fresh result replaces expired confirmation")
        holdNext = true
        monitor.refresh(recheck: true)
        check(!monitor.state.isBlocked && monitor.state.activity == .checking, "explicit check hides prior result")
        await waitFor { suspended != nil }
        let beforeBurst = calls
        for index in 0..<8 {
            activity = index.isMultiple(of: 2) ? .unavailable : .idle
            monitor.refresh()
        }
        suspended?.resume()
        suspended = nil
        await waitFor { monitor.confirmed }
        check(calls == beforeBurst + 1 && peak == 1 && cancelledOnEntry == 0, "one helper for a burst of events")
        policy = .unmanaged
        await waitFor { monitor.state.policy == .unmanaged }
        check(!monitor.confirmed && monitor.state.policy == .unmanaged, "missed notification after follow-up polls")
        policy = .denied
        monitor.refresh()
        let beforeStop = calls
        monitor.stop()
        try await Task.sleep(for: .milliseconds(50))
        check(calls == beforeStop && inFlight == 0 && !monitor.confirmed, "no probes after stop")

        let sleep = URL(fileURLWithPath: "/bin/sleep")
        let begin = ContinuousClock.now
        do {
            _ = try await BoundedProcess.run(sleep, ["5"], until: .now + .milliseconds(80))
            check(false, "timeout must fail")
        } catch BoundedProcess.Failure.timeout {
            check(begin.duration(to: .now) < .seconds(2), "hung tool is stopped")
        }
        let child = Task { try await BoundedProcess.run(sleep, ["5"], until: .now + .seconds(4)) }
        try await Task.sleep(for: .milliseconds(60))
        child.cancel()
        do {
            _ = try await child.value
            check(false, "cancelled tool must fail")
        } catch is CancellationError {
            check(begin.duration(to: .now) < .seconds(2), "cancellation reaches child")
        }
        let echo = URL(fileURLWithPath: "/bin/echo")
        let short = try await BoundedProcess.run(echo, ["ok"], until: .now + .seconds(2), outputLimit: 3)
        check(short.status == 0 && short.output == Data("ok\n".utf8), "bounded process captures full output")
        do {
            _ = try await BoundedProcess.run(echo, ["ok"], until: .now + .seconds(2), outputLimit: 1)
            check(false, "partial output must never be trusted")
        } catch BoundedProcess.Failure.excessOutput { check(true, "discard oversized output") }
    }
}
