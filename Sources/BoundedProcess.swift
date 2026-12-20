import Darwin
import Foundation

/// Capture only bounded, complete output. A child inheriting stdout must not keep us waiting.
struct BoundedProcess: Sendable {
    enum Failure: Error { case timeout, excessOutput, incompleteOutput, interrupted }

    let status: Int32
    let output: Data

    static func run(
        _ executable: URL, _ arguments: [String], until deadline: ContinuousClock.Instant,
        outputLimit: Int = 0
    ) async throws -> Self {
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let pipe = outputLimit > 0 ? Pipe() : nil
        if let pipe {
            let fd = pipe.fileHandleForReading.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.incompleteOutput }
            child.standardOutput = pipe
        } else {
            child.standardOutput = FileHandle.nullDevice
        }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw Failure.timeout }
        try child.run()
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var eof = pipe == nil
        do {
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw Failure.timeout }
                let running = child.isRunning
                if let pipe, !eof {
                    let count = read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                    if count > 0 {
                        guard output.count + count <= outputLimit else { throw Failure.excessOutput }
                        output.append(buffer, count: count)
                        continue
                    }
                    if count == 0 { eof = true }
                    if count == -1 && errno != EAGAIN && errno != EINTR { throw Failure.incompleteOutput }
                }
                if !running {
                    guard eof else { throw Failure.incompleteOutput }
                    guard child.terminationReason == .exit else { throw Failure.interrupted }
                    return Self(status: child.terminationStatus, output: output)
                }
                try await Task.sleep(until: min(deadline, .now + .milliseconds(25)), clock: .continuous)
            }
        } catch {
            if child.isRunning {
                child.terminate()
                // Give only this child time to exit, even if the caller cancelled.
                await Task.detached {
                    for _ in 0..<10 where child.isRunning {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                    for _ in 0..<10 where child.isRunning {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }.value
            }
            throw error
        }
    }
}
