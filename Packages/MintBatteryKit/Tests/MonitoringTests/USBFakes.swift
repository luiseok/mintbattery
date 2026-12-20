import Foundation
import Measurement
import os
@testable import Monitoring

/// Devices that the test plugs in and out.
final class FakeUSB: USBDeviceSource {
    private struct State {
        var attached: [USBAttachment]? = []
        var connections: UInt32 = 0
        var sessions: [FakeSession] = []
        var results: [String: USBReadResult] = [:]
        var gates: [String: Gate] = [:]
        var details: [String: DeviceDetails] = [:]
        var detailGates: [String: Gate] = [:]
        var listGate: Gate?
        var listeners: [AsyncStream<Void>.Continuation] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Also for a device that is there: like a cable that was out for a moment.
    func plugIn(_ udid: String) {
        state.withLock {
            $0.connections += 1
            $0.attached = [USBAttachment(udid: udid, connection: $0.connections)]
                + ($0.attached ?? []).filter { $0.udid != udid }
        }
        announce()
    }

    func unplug(_ udid: String) {
        state.withLock { $0.attached?.removeAll { $0.udid == udid } }
        announce()
    }

    /// Breaks the promise that each device is listed once.
    func listTwice(_ udid: String) {
        state.withLock {
            $0.connections += 1
            $0.attached?.append(USBAttachment(udid: udid, connection: $0.connections))
        }
    }

    /// The list cannot be read until the next `plugIn`.
    func loseList() { state.withLock { $0.attached = nil } }

    private func announce() {
        let listeners = state.withLock { $0.listeners }
        listeners.forEach { $0.yield() }
    }

    /// What `udid` answers from now on.
    func answer(_ udid: String, _ result: USBReadResult) { state.withLock { $0.results[udid] = result } }

    func answerDetails(_ udid: String, _ details: DeviceDetails?) { state.withLock { $0.details[udid] = details } }

    /// Holds up the questions for details that begin from now on.
    func holdDetails(_ udid: String, at gate: Gate?) { state.withLock { $0.detailGates[udid] = gate } }

    /// Holds up the next list. It is as old as its beginning.
    func holdNextList(at gate: Gate) { state.withLock { $0.listGate = gate } }

    /// Holds up the reads of `udid` that begin from now on.
    func hold(_ udid: String, at gate: Gate?) { state.withLock { $0.gates[udid] = gate } }

    func sessions(_ udid: String) -> [FakeSession] {
        state.withLock { $0.sessions.filter { $0.attachment.udid == udid } }
    }

    /// The reads of all sessions with `udid`.
    func reads(_ udid: String) -> Int { sessions(udid).map(\.reads).reduce(0, +) }

    fileprivate func read(_ udid: String) async -> USBReadResult {
        let (result, gate) = state.withLock { ($0.results[udid] ?? .failed, $0.gates[udid]) }
        await gate?.pass()
        return result
    }

    fileprivate func readDetails(_ udid: String) async -> DeviceDetails? {
        let (details, gate) = state.withLock { ($0.details[udid], $0.detailGates[udid]) }
        await gate?.pass()
        return details
    }

    func attachedDevices() async -> [USBAttachment]? {
        let (attached, gate) = state.withLock { state in
            defer { state.listGate = nil }
            return (state.attached, state.listGate)
        }
        await gate?.pass()
        return attached
    }

    func session(for attachment: USBAttachment) -> any USBSession {
        let session = FakeSession(attachment, source: self)
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        state.withLock { $0.listeners.append(continuation) }
        return stream
    }
}

final class FakeSession: USBSession {
    let attachment: USBAttachment
    private let source: FakeUSB
    private let state = OSAllocatedUnfairLock(initialState: (reads: 0, detailReads: 0, running: 0, overlapped: false, closed: 0))

    init(_ attachment: USBAttachment, source: FakeUSB) {
        self.attachment = attachment
        self.source = source
    }

    var reads: Int { state.withLock { $0.reads } }
    var detailReads: Int { state.withLock { $0.detailReads } }
    /// Whether two reads ever ran at the same time.
    var overlapped: Bool { state.withLock { $0.overlapped } }
    var closed: Int { state.withLock { $0.closed } }

    func read() async -> USBReadResult {
        state.withLock {
            $0.reads += 1
            $0.running += 1
            if $0.running > 1 { $0.overlapped = true }
        }
        defer { state.withLock { $0.running -= 1 } }
        return await source.read(attachment.udid)
    }

    func readDetails() async -> DeviceDetails? {
        state.withLock {
            $0.detailReads += 1
            $0.running += 1
            if $0.running > 1 { $0.overlapped = true }
        }
        defer { state.withLock { $0.running -= 1 } }
        return await source.readDetails(attachment.udid)
    }

    func close() { state.withLock { $0.closed += 1 } }
}
