import Foundation

/// Connects to the OTD plugin's Unix socket, reconnecting whenever the driver restarts.
@MainActor
final class BridgeClient {
    var onConnect: (() -> Void)?
    /// Whether the plugin's Hold to Drag binding is held; reported false when the connection drops.
    var onDragHeld: ((Bool) -> Void)?
    var onPenDrag: ((CGPoint) -> Void)?

    private let path = NSHomeDirectory() + "/Library/Application Support/otd-precision/bridge.sock"
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var retryTimer: Timer?
    private var pending = Data()

    func start() {
        connect()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.connect() }
        }
    }

    func send(_ line: String) {
        guard fd >= 0 else { return }
        let bytes = Array((line + "\n").utf8)
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        if written < 0 { disconnect() }
    }

    private func connect() {
        guard fd < 0 else { return }
        let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return }

        var noSigPipe: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(socketFD)
            return
        }

        fd = socketFD
        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.receive() } }
        source.setCancelHandler { close(socketFD) }
        source.resume()
        readSource = source
        onConnect?()
    }

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count > 0 else {
            disconnect()
            return
        }
        pending.append(contentsOf: buffer[..<count])
        var center: CGPoint?
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if let drag = message["drag"] as? Bool {
                onDragHeld?(drag)
            } else if let point = message["center"] as? [Double], point.count == 2 {
                center = CGPoint(x: point[0], y: point[1])
            }
        }
        if let center { onPenDrag?(center) }
    }

    private func disconnect() {
        guard fd >= 0 else { return }
        readSource?.cancel()
        readSource = nil
        fd = -1
        pending.removeAll()
        onDragHeld?(false)
    }
}
