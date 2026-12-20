import Foundation
import os

/// Stands in for the system's USB service and the devices behind it, over the same protocol. No
/// real device is ever asked.
final class FakeUSBService: Sendable {
    /// What a made-up device does. Holds only property lists, which never change.
    struct Device: @unchecked Sendable {
        var connection = 1
        /// Listed as well, before `connection`, as can happen between unplugging and plugging in.
        var otherConnection: Int?
        var identity: [String: Any] = [
            "DeviceName": "Test Phone", "ProductType": "iPhone16,1", "ProductVersion": "26.1",
            "SerialNumber": "TESTDEVICE01",
        ]
        /// By the name or the class of the entry.
        var registry: [String: [String: Any]] = [:]
        /// The pair record that the Mac has.
        var record: Data? = FakeUSBService.xml(["HostID": "TESTHOST"])
        /// The only one with whom the device begins a session.
        var trustedHost: String? = "TESTHOST"
        /// Errors that lockdown answers requests with.
        var errors: [String: String] = [:]
        /// Requests that get no answer. The connection stays open until the device is unplugged.
        var ignored: Set<String> = []
        /// Requests at which the connection ends.
        var dropped: Set<String> = []
        /// Sent as they are instead of an answer.
        var raw: [String: Data] = [:]
    }

    private struct State {
        var devices: [String: Device] = [:]
        var sockets: [String: [Int32]] = [:]
        var requests: [String] = []
        var listeners: [Int32] = []
        var open = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let server: Int32
    let path: String

    init() throws {
        path = NSTemporaryDirectory() + "mb-\(UUID().uuidString.prefix(8)).sock"
        server = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { path.utf8CString.withUnsafeBytes($0.copyMemory) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(server, 64) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(server, nil, nil)
                guard client >= 0 else { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                state.withLock { $0.open += 1 }
                Thread.detachNewThread { [self] in
                    serve(client)
                    state.withLock {
                        $0.open -= 1
                        $0.listeners.removeAll { $0 == client }
                        for udid in $0.sockets.keys { $0.sockets[udid]?.removeAll { $0 == client } }
                        close(client)
                    }
                }
            }
        }
    }

    // MARK: - For the tests

    func reset() {
        for udid in state.withLock({ Array($0.devices.keys) }) { unplug(udid) }
        state.withLock { $0.requests = [] }
    }

    func plugIn(_ udid: String, _ device: Device) {
        unplug(udid)
        state.withLock { $0.devices[udid] = device }
        announce(attached(udid, device.connection))
    }

    /// Ends all connections to the device, as the real service does.
    func unplug(_ udid: String) {
        let device: Device? = state.withLock {
            $0.sockets[udid]?.forEach { shutdown($0, SHUT_RDWR) }
            return $0.devices.removeValue(forKey: udid)
        }
        if let device { announce(["MessageType": "Detached", "DeviceID": device.connection]) }
    }

    /// The pair record that the Mac has now.
    func record(_ udid: String) -> Data? { state.withLock { $0.devices[udid]?.record } }

    /// What was asked of devices, in this order.
    var requests: [String] { state.withLock { $0.requests } }
    var openConnections: Int { state.withLock { $0.open } }
    /// Whether somebody listens to what is plugged in.
    var isWatched: Bool { state.withLock { !$0.listeners.isEmpty } }

    // MARK: - The service

    private func attached(_ udid: String, _ connection: Int) -> [String: Any] {
        let properties: [String: Any] = [
            "ConnectionType": "USB", "DeviceID": connection, "ProductID": 4776, "SerialNumber": udid,
        ]
        return ["MessageType": "Attached", "DeviceID": connection, "Properties": properties]
    }

    private func announce(_ message: [String: Any]) {
        let listeners = state.withLock { $0.listeners }
        for listener in listeners { sendMessage(message, tag: 0, to: listener) }
    }

    private func serve(_ client: Int32) {
        while let (request, tag) = receiveMessage(client) {
            let devices = state.withLock { $0.devices }
            switch request["MessageType"] as? String {
            case "ListDevices":
                let list = devices.flatMap { udid, device in
                    [device.otherConnection, device.connection].compactMap(\.self).map { attached(udid, $0) }
                }
                sendMessage(["DeviceList": list], tag: tag, to: client)
            case "Listen":
                sendMessage(["MessageType": "Result", "Number": 0], tag: tag, to: client)
                state.withLock { $0.listeners.append(client) }
            case "ReadBUID": sendMessage(["BUID": "TESTBUID"], tag: tag, to: client)
            case "ReadPairRecord":
                if let udid = request["PairRecordID"] as? String, let record = devices[udid]?.record {
                    sendMessage(["PairRecordData": record], tag: tag, to: client)
                } else {
                    sendMessage(["MessageType": "Result", "Number": 2], tag: tag, to: client)
                }
            case "SavePairRecord":
                if let udid = request["PairRecordID"] as? String, let record = request["PairRecordData"] as? Data {
                    state.withLock { $0.devices[udid]?.record = record }
                }
                sendMessage(["MessageType": "Result", "Number": 0], tag: tag, to: client)
            case "Connect":
                guard let id = request["DeviceID"] as? Int, let port = request["PortNumber"] as? Int,
                      let udid = devices.first(where: { $0.value.connection == id })?.key else {
                    sendMessage(["MessageType": "Result", "Number": 2], tag: tag, to: client)
                    return
                }
                state.withLock { $0.sockets[udid, default: []].append(client) }
                sendMessage(["MessageType": "Result", "Number": 0], tag: tag, to: client)
                let isLockdown = UInt16(truncatingIfNeeded: port).byteSwapped == 62_078
                while let request = receiveRequest(client), answer(request, isLockdown, udid, client) {}
                return
            default: sendMessage(["MessageType": "Result", "Number": 1], tag: tag, to: client)
            }
        }
    }

    /// Returns false when the connection is to end.
    private func answer(_ request: [String: Any], _ isLockdown: Bool, _ udid: String, _ client: Int32) -> Bool {
        let name = request["Request"] as? String ?? ""
        let detail = request["Key"] as? String ?? request["EntryName"] as? String ?? request["EntryClass"] as? String
        let label = [name, detail].compactMap(\.self).joined(separator: " ")
        guard let device = state.withLock({
            $0.requests.append(label)
            return $0.devices[udid]
        }) else { return false }
        if device.dropped.contains(label) { return false }
        if device.ignored.contains(label) { return true }
        if let raw = device.raw[label] { return sendAll(raw, to: client) }

        var reply: [String: Any] = ["Request": name]
        if let error = device.errors[label] {
            reply["Error"] = error
        } else if isLockdown {
            switch name {
            case "QueryType": reply["Type"] = "com.apple.mobile.lockdown"
            case "GetValue":
                if let value = device.identity[detail ?? ""] { reply["Value"] = value } else { reply["Error"] = "MissingValue" }
            case "Pair":
                let host = (request["PairRecord"] as? [String: Any])?["HostID"] as? String
                state.withLock { $0.devices[udid]?.trustedHost = host }
            case "StartSession" where request["HostID"] as? String != device.trustedHost: reply["Error"] = "InvalidHostID"
            case "StartSession":
                reply["SessionID"] = "TESTSESSION"
                reply["EnableSessionSSL"] = false
            case "StartService": reply["Port"] = 50_000
            default: break
            }
        } else if name == "IORegistry" {
            guard let entry = device.registry[detail ?? ""] else { return send(["Status": "Failure"], to: client) }
            reply = ["Status": "Success", "Diagnostics": ["IORegistry": entry]]
        } else {
            reply = ["Status": "Success"]
        }
        return send(reply, to: client)
    }

    // MARK: - Bytes

    static func xml(_ value: Any) -> Data { data(value, .xml) }

    static func data(_ value: Any, _ format: PropertyListSerialization.PropertyListFormat) -> Data {
        (try? PropertyListSerialization.data(fromPropertyList: value, format: format, options: 0)) ?? Data()
    }

    static func frame(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data }

    private func send(_ reply: [String: Any], to client: Int32) -> Bool {
        sendAll(Self.frame(Self.xml(reply)), to: client)
    }

    private func receiveRequest(_ client: Int32) -> [String: Any]? {
        guard let head = receive(4, from: client) else { return nil }
        let length = head.reduce(0) { $0 << 8 | Int($1) }
        return receive(length, from: client).flatMap(Self.dictionary)
    }

    private func sendMessage(_ message: [String: Any], tag: UInt32, to client: Int32) {
        let payload = Self.xml(message)
        let header = [UInt32(payload.count + 16), 1, 8, tag]
        _ = sendAll(header.map(\.littleEndian).withUnsafeBytes { Data($0) } + payload, to: client)
    }

    private func receiveMessage(_ client: Int32) -> (request: [String: Any], tag: UInt32)? {
        guard let header = receive(16, from: client) else { return nil }
        let numbers = header.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        return receive(Int(numbers[0]) - 16, from: client).flatMap(Self.dictionary).map { ($0, numbers[3]) }
    }

    private static func dictionary(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private func sendAll(_ data: Data, to client: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(client, bytes.baseAddress! + sent, bytes.count - sent)
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    private func receive(_ count: Int, from client: Int32) -> Data? {
        guard count >= 0 else { return nil }
        var data = Data(count: count)
        let isComplete = data.withUnsafeMutableBytes { bytes in
            var received = 0
            while received < count {
                let size = Darwin.read(client, bytes.baseAddress! + received, count - received)
                guard size > 0 else { return false }
                received += size
            }
            return true
        }
        return isComplete ? data : nil
    }
}
