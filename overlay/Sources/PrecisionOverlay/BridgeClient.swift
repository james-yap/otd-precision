import Foundation

/// Connects to the OTD plugin's Unix socket, reconnecting whenever the driver restarts.
@MainActor
final class BridgeClient {
    var onConnect: (() -> Void)?

    private let path = NSHomeDirectory() + "/Library/Application Support/otd-precision/bridge.sock"
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var retryTimer: Timer?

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
        // The plugin never writes, so readable means the driver closed the connection.
        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.disconnect() } }
        source.setCancelHandler { close(socketFD) }
        source.resume()
        readSource = source
        onConnect?()
    }

    private func disconnect() {
        guard fd >= 0 else { return }
        readSource?.cancel()
        readSource = nil
        fd = -1
    }
}
