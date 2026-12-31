import Darwin
import Foundation

final class RuntimeServer {
    private let store = SecureStore()
    private let capability = UUID().uuidString + UUID().uuidString
    private var serverFD: Int32 = -1
    private var running = false
    private let queue = DispatchQueue.global(qos: .utility)
    private let connectionSlots = DispatchSemaphore(value: 8)
    private var handler: ((RuntimeRequest) async -> RuntimeResponse)?

    private var socketURL: URL {
        store.directory.appendingPathComponent("runtime.sock")
    }

    private var endpointURL: URL {
        store.directory.appendingPathComponent("runtime-endpoint.json")
    }

    func start(handler: @escaping (RuntimeRequest) async -> RuntimeResponse) throws {
        guard !running else { return }
        self.handler = handler
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: socketURL)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = socketURL.path
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw NSError(domain: "PearOpsRuntime", code: 1, userInfo: [NSLocalizedDescriptionKey: "Runtime socket path is too long."])
        }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            path.withCString { source in
                let sourceBytes = UnsafeRawBufferPointer(start: source, count: path.utf8.count + 1)
                bytes.copyBytes(from: sourceBytes)
            }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        serverFD = fd
        running = true
        guard chmod(socketURL.path, 0o600) == 0 else {
            stop()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let endpoint = RuntimeEndpoint(socketPath: socketURL.path, capability: capability)
        let endpointData = try JSONEncoder().encode(endpoint)
        try endpointData.write(to: endpointURL, options: .atomic)
        guard chmod(endpointURL.path, 0o600) == 0 else {
            stop()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        queue.async { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        guard running else { return }
        running = false
        if serverFD >= 0 { close(serverFD); serverFD = -1 }
        try? FileManager.default.removeItem(at: socketURL)
        try? FileManager.default.removeItem(at: endpointURL)
    }

    deinit { stop() }

    private func acceptLoop() {
        while running {
            connectionSlots.wait()
            let client = accept(serverFD, nil, nil)
            if client < 0 {
                connectionSlots.signal()
                if running { continue }
                return
            }
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            queue.async { [weak self] in self?.handle(client: client) }
        }
    }

    private func handle(client: Int32) {
        defer {
            close(client)
            connectionSlots.signal()
        }
        guard let request = readRequest(from: client) else {
            write(response: RuntimeResponse(ok: false, status: 400, data: nil, error: "INVALID_REQUEST"), to: client)
            return
        }
        guard request.capability == capability else {
            write(response: RuntimeResponse(ok: false, status: 403, data: nil, error: "LOCAL_AUTHORIZATION_REQUIRED"), to: client)
            return
        }
        guard let decoded = try? JSONDecoder().decode(RuntimeRequest.self, from: request.body) else {
            write(response: RuntimeResponse(ok: false, status: 400, data: nil, error: "INVALID_JSON"), to: client)
            return
        }
        guard let handler else {
            write(response: RuntimeResponse(ok: false, status: 503, data: nil, error: "RUNTIME_NOT_READY"), to: client)
            return
        }
        let semaphore = DispatchSemaphore(value: 0)
        var result = RuntimeResponse(ok: false, status: 500, data: nil, error: "RUNTIME_FAILED")
        Task {
            result = await handler(decoded)
            semaphore.signal()
        }
        semaphore.wait()
        write(response: result, to: client)
    }

    private func readRequest(from client: Int32) -> HTTPRequest? {
        let delimiter = Data("\r\n\r\n".utf8)
        let maximumHeaderSize = 16 * 1024
        let maximumBodySize = 1_000_000
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var contentLength: Int?
        while true {
            if let end = data.range(of: delimiter)?.upperBound {
                if end > maximumHeaderSize { return nil }
                if contentLength == nil {
                    let headerText = String(decoding: data[..<end], as: UTF8.self)
                    for line in headerText.split(separator: "\r\n") {
                        let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                        if parts.count == 2, parts[0].lowercased() == "content-length" {
                            contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
                        }
                    }
                    guard let length = contentLength, length >= 0, length <= maximumBodySize else { return nil }
                }
                if data.count >= end + (contentLength ?? 0) { break }
            } else if data.count > maximumHeaderSize {
                return nil
            }
            let count = Darwin.read(client, &buffer, buffer.count)
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maximumHeaderSize + maximumBodySize { return nil }
        }
        guard let end = data.range(of: delimiter) else { return nil }
        let header = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        let lines = header.split(separator: "\r\n")
        guard let first = lines.first, first.split(separator: " ").count >= 2 else { return nil }
        var capabilityValue: String?
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[0].lowercased() == "x-pear-ops-capability" {
                capabilityValue = parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        let bodyStart = end.upperBound
        let bodyEnd = bodyStart + (contentLength ?? 0)
        guard bodyEnd <= data.count else { return nil }
        return HTTPRequest(capability: capabilityValue ?? "", body: Data(data[bodyStart..<bodyEnd]))
    }

    private func write(response: RuntimeResponse, to client: Int32) {
        let body = (try? JSONEncoder().encode(response)) ?? Data("{\"ok\":false,\"status\":500}".utf8)
        guard body.count <= 1_000_000 else {
            let fallback = Data("HTTP/1.1 413 Payload Too Large\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
            fallback.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { _ = send(client, base, fallback.count, 0) }
            }
            return
        }
        let reason = response.status == 200 ? "OK" : response.status == 400 ? "Bad Request" : response.status == 401 ? "Unauthorized" : response.status == 403 ? "Forbidden" : "Error"
        let header = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var output = Data(header.utf8)
        output.append(body)
        output.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var written = 0
            while written < output.count {
                let count = send(client, base.advanced(by: written), output.count - written, 0)
                if count <= 0 { break }
                written += count
            }
        }
    }
}

private struct HTTPRequest {
    let capability: String
    let body: Data
}

struct RuntimeEndpoint: Codable {
    let socketPath: String
    let capability: String
}
