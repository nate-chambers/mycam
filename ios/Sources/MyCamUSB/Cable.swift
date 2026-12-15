import Foundation
import Network
import CryptoKit

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        guard hex.count == 64 else { return nil }
        self.init()
        var start = hex.startIndex
        for _ in 0..<32 {
            let end = hex.index(start, offsetBy: 2)
            guard let byte = UInt8(hex[start..<end], radix: 16) else { return nil }
            append(byte)
            start = end
        }
    }

    mutating func appendLength(_ value: Int) {
        var big = UInt32(value).bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}

// The USB multiplexer opens a connection to iPhone loopback. The LAN cannot
// connect to this listener. All mutations run on the same queue as capture.
final class Cable {
    private let queue: DispatchQueue
    private let key = SymmetricKey(data: Data(hex: Pairing.key)!)
    private var listener: NWListener?
    private var peer: NWConnection?
    private var challenge = Data()
    private var timer: DispatchSourceTimer?
    private var pending = 0
    private(set) var connected = false
    var canSend: Bool { connected && pending < 3 }
    var onStatus: (Bool, String) -> Void = { _,_ in }
    var onMessage: ([String: Any]) -> Void = { _ in }

    init(queue: DispatchQueue) { self.queue = queue }

    func listen() {
        guard listener == nil else { return }
        do {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcp)
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 47441)
            params.allowLocalEndpointReuse = true
            let service = try NWListener(using: params)
            listener = service
            service.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            service.stateUpdateHandler = { [weak self, weak service] state in
                guard let self, self.listener === service else { return }
                if case .failed = state {
                    self.shutdown()
                    self.onStatus(false, "USB unavailable. Reopen MyCam.")
                }
            }
            service.start(queue: queue)
        } catch {
            onStatus(false, "Unable to start USB. Reopen MyCam.")
        }
    }

    func shutdown() {
        listener?.cancel()
        listener = nil
        disconnect()
    }

    private func disconnect() {
        let wasConnected = connected
        connected = false
        timer?.cancel()
        timer = nil
        pending = 0
        peer?.cancel()
        peer = nil
        if wasConnected { onStatus(false, "Waiting for PC") }
    }

    private func accept(_ conn: NWConnection) {
        guard peer == nil else { conn.cancel(); return }
        peer = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn, self.peer === conn else { return }
            switch state {
            case .ready:
                self.challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                self.send(["challenge": self.challenge.hex])
                self.readHeader(conn)
            case .failed, .cancelled: self.disconnect()
            default: break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak conn] in
            guard let self, self.peer === conn, !self.connected else { return }
            self.disconnect()
        }
    }

    private func readHeader(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, _ in
            guard let self, self.peer === conn else { return }
            guard let head, head.count == 4 else { self.disconnect(); return }
            let length = head.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...16384).contains(length) else { self.disconnect(); return }
            conn.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] payload, _, _, _ in
                guard let self, self.peer === conn else { return }
                guard let payload, payload.count == length,
                      let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
                else { self.disconnect(); return }
                if self.connected { self.onMessage(object) }
                else if !self.verify(object) { self.disconnect(); return }
                self.readHeader(conn)
            }
        }
    }

    private func verify(_ object: [String: Any]) -> Bool {
        guard let nonce = Data(hex: object["nonce"] as? String ?? ""),
              let proof = Data(hex: object["proof"] as? String ?? "") else { return false }
        let token = challenge + nonce
        guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data("pc".utf8) + token, using: key) else {
            onStatus(false, "Reinstall from this PC to pair")
            return false
        }
        let reply = HMAC<SHA256>.authenticationCode(for: Data("phone".utf8) + token, using: key)
        send(["proof": Data(reply).hex])
        connected = true
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [weak self] in self?.send(["type": "ping"]) }
        timer.resume()
        self.timer = timer
        onStatus(true, "USB connected")
        return true
    }

    func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        write(data, frame: false)
    }

    func write(_ data: Data, frame: Bool) {
        guard let peer else { return }
        if frame { pending += 1 }
        var packet = Data(capacity: data.count + 4)
        packet.appendLength(data.count)
        packet.append(data)
        peer.send(content: packet, completion: .contentProcessed { [weak self, weak peer] error in
            guard let self, let peer, peer === self.peer else { return }
            if frame { self.pending -= 1 }
            if error != nil { self.disconnect() }
        })
    }
}
