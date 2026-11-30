import Foundation
import Network

// MARK: - HTTP 抽象

public struct HTTPRequest {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    public var jsonObject: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }
}

public struct HTTPResponse {
    public var status: Int
    public var contentType: String
    public var body: Data
    public var extraHeaders: [String: String]

    public init(status: Int, contentType: String = "application/json; charset=utf-8", body: Data = Data(), extraHeaders: [String: String] = [:]) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
    }

    public static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
            ?? Data("{}".utf8)
        return HTTPResponse(status: status, body: data)
    }

    public static func error(_ message: String, status: Int = 400) -> HTTPResponse {
        json(["error": message], status: status)
    }
}

// MARK: - 本地 HTTP 服务（仅监听 127.0.0.1）

public final class LocalAPIServer {
    public typealias Handler = (HTTPRequest) async -> HTTPResponse

    public private(set) var boundPort: UInt16?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.local.servicemanager.api")
    private var handler: Handler?

    public init() {}

    /// 启动并等待监听就绪，返回实际端口
    public func start(port: UInt16, handler: @escaping Handler) async throws -> UInt16 {
        stop()
        self.handler = handler

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort = NWEndpoint.Port(rawValue: port) ?? 47821
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        final class ResumeBox {
            var resumed = false
        }
        let box = ResumeBox()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !box.resumed {
                        box.resumed = true
                        continuation.resume()
                    }
                case .failed(let error):
                    if !box.resumed {
                        box.resumed = true
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if !box.resumed {
                        box.resumed = true
                        continuation.resume(throwing: NWError.posix(.ECONNABORTED))
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }

        let actual = listener.port?.rawValue ?? port
        boundPort = actual
        return actual
    }

    public func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        handler = nil
        boundPort = nil
    }

    deinit {
        listener?.cancel()
    }

    // MARK: 连接处理

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }

            if let request = Self.parse(accumulated) {
                guard let handler = self.handler else {
                    connection.cancel()
                    return
                }
                Task {
                    let response = await handler(request)
                    self.send(response, on: connection)
                }
                return
            }

            if error != nil || isComplete || accumulated.count > 2_000_000 {
                connection.cancel()
                return
            }
            self.receive(connection, buffer: accumulated)
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) {
        var headers: [String: String] = [
            "Content-Type": response.contentType,
            "Content-Length": String(response.body.count),
            "Connection": "close",
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Allow-Headers": "Content-Type, X-API-Token, Authorization",
            "Access-Control-Allow-Methods": "GET, POST, PATCH, DELETE, OPTIONS"
        ]
        for (key, value) in response.extraHeaders {
            headers[key] = value
        }

        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        for (key, value) in headers {
            head += "\(key): \(value)\r\n"
        }
        head += "\r\n"

        var payload = Data(head.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: 请求解析

    private static func parse(_ data: Data) -> HTTPRequest? {
        let separator = Data([13, 10, 13, 10])
        guard let range = data.range(of: separator) else { return nil }
        let headData = data[data.startIndex..<range.lowerBound]
        guard let headText = String(data: headData, encoding: .utf8) else { return nil }

        var lines = headText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }

        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count >= 2 else { return nil }
        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let contentLength = max(0, Int(headers["content-length"] ?? "0") ?? 0)
        let bodyStart = range.upperBound
        guard data.count >= bodyStart + contentLength else { return nil }
        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))

        let split = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(split.first ?? "/")
        var query: [String: String] = [:]
        if split.count > 1 {
            let queryString = String(split[1])
            if let components = URLComponents(string: "http://localhost/?\(queryString)") {
                for item in components.queryItems ?? [] {
                    query[item.name] = item.value ?? ""
                }
            }
        }

        return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 500: return "Internal Server Error"
        default: return "OK"
        }
    }
}
