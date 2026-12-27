import Foundation
import Network

/// One direct connection between two phones. Carries messages and clip files.
final class Link {
    var onReady: (() -> Void)?
    var onMessage: ((Message) -> Void)?
    /// The file is a temporary one; move it before returning.
    var onFile: ((FileHeader, URL) -> Void)?
    var onClose: (() -> Void)?

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "goalcam.link")
    private var closed = false
    private var outgoing: [(FileHeader, URL)] = []
    private var sending = false
    private var incoming: (header: FileHeader, url: URL, handle: FileHandle, got: Int64)?

    private enum Kind: UInt8 { case message = 1, fileStart, chunk, fileEnd }
    private static let chunkSize = 256 * 1024
    private static let maxFrame = 1024 * 1024
    private static let maxFile: Int64 = 1_000_000_000

    /// Peer to peer lets the phones reach each other with no Wi-Fi network.
    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 3
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let p = NWParameters(tls: nil, tcp: tcp)
        p.includePeerToPeer = true
        p.prohibitedInterfaceTypes = [.cellular]
        return p
    }

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                DispatchQueue.main.async { self.onReady?() }
                self.readFrame()
            case .failed, .cancelled: self.finish()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func close() { queue.async { self.finish() } }

    func send(_ message: Message) {
        guard let body = try? JSONEncoder().encode(message) else { return }
        connection.send(content: Self.frame(.message, body), completion: .contentProcessed { _ in })
    }

    func send(file url: URL, header: FileHeader) {
        queue.async { self.outgoing.append((header, url)); self.sendNextFile() }
    }

    private static func frame(_ kind: Kind, _ body: Data) -> Data {
        var d = Data([kind.rawValue])
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { d.append(contentsOf: $0) }
        d.append(body)
        return d
    }

    private func sendNextFile() {
        guard !sending, !closed, !outgoing.isEmpty else { return }
        let (header, url) = outgoing.removeFirst()
        guard let handle = try? FileHandle(forReadingFrom: url), let head = try? JSONEncoder().encode(header) else {
            return sendNextFile()
        }
        sending = true
        connection.send(content: Self.frame(.fileStart, head), completion: .contentProcessed { [weak self] _ in
            self?.sendChunk(handle)
        })
    }

    private func sendChunk(_ handle: FileHandle) {
        guard !closed else { try? handle.close(); return }
        let data = (try? handle.read(upToCount: Self.chunkSize)) ?? nil
        guard let data, !data.isEmpty else {
            try? handle.close()
            connection.send(content: Self.frame(.fileEnd, Data()), completion: .contentProcessed { [weak self] _ in
                self?.sending = false
                self?.sendNextFile()
            })
            return
        }
        connection.send(content: Self.frame(.chunk, data), completion: .contentProcessed { [weak self] error in
            if error != nil { try? handle.close(); self?.finish() } else { self?.sendChunk(handle) }
        })
    }

    private func readFrame() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] head, _, _, error in
            guard let self else { return }
            guard error == nil, let head, head.count == 5, let kind = Kind(rawValue: head[head.startIndex]) else {
                return self.finish()
            }
            let length = head.dropFirst().reduce(0) { $0 << 8 | Int($1) }
            guard length <= Self.maxFrame else { return self.finish() }
            guard length > 0 else { self.handle(kind, Data()); return self.readFrame() }
            self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard error == nil, let body, body.count == length else { return self.finish() }
                self.handle(kind, body)
                self.readFrame()
            }
        }
    }

    private func handle(_ kind: Kind, _ body: Data) {
        switch kind {
        case .message:
            guard let m = try? JSONDecoder().decode(Message.self, from: body) else { return }
            DispatchQueue.main.async { self.onMessage?(m) }
        case .fileStart:
            dropIncoming()
            guard let h = try? JSONDecoder().decode(FileHeader.self, from: body),
                  h.bytes > 0, h.bytes <= Self.maxFile else { return finish() }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            incoming = (h, url, handle, 0)
        case .chunk:
            guard var f = incoming else { return }
            f.got += Int64(body.count)
            guard f.got <= f.header.bytes, (try? f.handle.write(contentsOf: body)) != nil else { return finish() }
            incoming = f
        case .fileEnd:
            guard let f = incoming else { return }
            guard f.got == f.header.bytes else { return finish() }
            try? f.handle.close()
            incoming = nil
            DispatchQueue.main.async { self.onFile?(f.header, f.url) }
        }
    }

    private func dropIncoming() {
        guard let f = incoming else { return }
        try? f.handle.close()
        try? FileManager.default.removeItem(at: f.url)
        incoming = nil
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        dropIncoming()
        connection.cancel()
        DispatchQueue.main.async { self.onClose?() }
    }
}
