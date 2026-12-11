import Foundation

/// Where relay's server is and how to sign in to it. The board's endpoints answer only this
/// computer, and only with the token relay's server keeps in its config directory (mode 600):
/// this app can read that file, a web page can't.
struct RelayServer: Sendable {
    var port: Int
    var tokenFile: URL

    /// `relay board` passes RELAY_PORT and XDG_CONFIG_HOME along when they're set; otherwise relay's defaults.
    static func fromEnvironment() -> RelayServer {
        let environment = ProcessInfo.processInfo.environment
        let port = environment["RELAY_PORT"].flatMap { Int($0) } ?? 7878
        let configHome = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.homeDirectory.appending(path: ".config", directoryHint: .isDirectory)
        return RelayServer(port: port, tokenFile: configHome.appending(path: "relay/token"))
    }

    /// The token file's path as a person would type it.
    var tokenPath: String {
        let home = URL.homeDirectory.path(percentEncoded: false)
        let path = tokenFile.path(percentEncoded: false)
        return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count).drop { $0 == "/" } : path
    }
}

enum BoardError: Error, Equatable {
    /// Nothing answers on relay's port.
    case serverNotRunning
    case noToken(path: String)
    /// The server didn't take the token.
    case unauthorized
    /// The server has no board endpoints yet.
    case serverTooOld
    case server(status: Int, message: String)
}

struct ActionResult: Sendable {
    var ok: Bool
    var status: Int
    var message: String
    var openedSession = false
}

struct BoardClient: Sendable {
    var server: RelayServer

    static let session = URLSession(configuration: .ephemeral)
    /// Long-lived session for the server's SSE stream: pings arrive every 15s, so 60s of silence means the stream stalled.
    static let streamSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = .infinity
        return URLSession(configuration: config)
    }()

    func board(localOnly: Bool = false) async throws -> Board {
        let (data, response) = try await send(localOnly ? "api/board?local=1" : "api/board")
        switch response.statusCode {
        case 200:
            do {
                return try Self.decoder().decode(Board.self, from: data)
            } catch {
                throw BoardError.server(status: 200, message: "relay's server sent a board this app can't read")
            }
        case 401: throw BoardError.unauthorized
        case 404: throw BoardError.serverTooOld
        default: throw BoardError.server(status: response.statusCode, message: Self.message(in: data) ?? "HTTP \(response.statusCode)")
        }
    }

    /// Streams live board updates (`GET /api/board/events`) until cancelled, the stream ends, or an error occurs.
    func streamBoards(onBoard: @escaping @Sendable (Board) async -> Void) async throws {
        var req = try request("api/board/events")
        req.timeoutInterval = 60
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await Self.streamSession.bytes(for: req)
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost].contains(error.code) {
            throw BoardError.serverNotRunning
        }
        guard let http = response as? HTTPURLResponse else {
            throw BoardError.server(status: 0, message: "relay's server sent no HTTP response")
        }
        switch http.statusCode {
        case 200: break
        case 401: throw BoardError.unauthorized
        case 404: throw BoardError.serverTooOld
        default: throw BoardError.server(status: http.statusCode, message: "HTTP \(http.statusCode)")
        }

        let decoder = Self.decoder()
        var eventName = ""
        do {
            for try await line in bytes.lines {
                if line.hasPrefix(":") { continue }
                if line.hasPrefix("event:") {
                    eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:"), eventName == "board" {
                    eventName = ""
                    let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    guard let data = raw.data(using: .utf8) else { continue }
                    do {
                        let board = try decoder.decode(Board.self, from: data)
                        await onBoard(board)
                    } catch {
                        throw BoardError.server(status: 200, message: "relay's server sent a board this app can't read")
                    }
                }
            }
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost].contains(error.code) {
            throw BoardError.serverNotRunning
        } catch let error as URLError where error.code == .timedOut {
            // Stalled stream (e.g. after sleep): return cleanly so the caller reconnects right away.
            return
        }
    }

    /// Runs one of a card's controls. The server answers every outcome with a sentence to show,
    /// so only failing to reach it throws. `plan` names the plan an Approve Plan is for.
    func perform(_ action: String, on target: ActionTarget, plan: String? = nil, prerequisite: Int? = nil, title: String? = nil, focusTerminal: Bool? = nil) async throws -> ActionResult {
        let path: String
        let body: Data
        switch target {
        case .pr(let ref):
            path = "api/board/actions/\(action)"
            var fields: [String: Any] = ["pr": ref]
            if let focusTerminal { fields["focusTerminal"] = focusTerminal }
            body = try JSONSerialization.data(withJSONObject: fields)
        case .task(let id):
            path = "api/board/tasks/actions/\(action)"
            var fields: [String: Any] = ["task": id]
            if let plan { fields["plan"] = plan }
            if let prerequisite { fields["prerequisite"] = prerequisite }
            if let title { fields["title"] = title }
            if let focusTerminal { fields["focusTerminal"] = focusTerminal }
            body = try JSONSerialization.data(withJSONObject: fields)
        case .session(let file):
            path = "api/board/tasks/actions/\(action)"
            var fields: [String: Any] = ["session": file]
            if let focusTerminal { fields["focusTerminal"] = focusTerminal }
            body = try JSONSerialization.data(withJSONObject: fields)
        }
        return try await post(path, body: body)
    }

    /// Creates a task, starting a session on it when the sheet asked to.
    func create(_ task: NewTask) async throws -> ActionResult {
        try await post("api/board/tasks", body: try JSONEncoder().encode(task))
    }

    /// Updates an existing task's title, context, settings, or launch model, optionally starting it.
    func editTask(_ edit: TaskEdit) async throws -> ActionResult {
        try await post("api/board/tasks/actions/edit", body: try JSONEncoder().encode(edit))
    }

    func taskModel(_ id: Int) async throws -> TaskModelState {
        let (data, response) = try await send("api/board/tasks/\(id)/model")
        guard response.statusCode == 200 else {
            throw BoardError.server(status: response.statusCode, message: Self.message(in: data) ?? "Couldn't load the session model.")
        }
        return try JSONDecoder().decode(TaskModelState.self, from: data)
    }

    func switchModel(_ id: Int, change: TaskModelChange) async throws -> ActionResult {
        try await post("api/board/tasks/\(id)/model", body: try JSONEncoder().encode(change))
    }

    /// The models omp can start a task's sessions on, and its default.
    func models() async throws -> ModelChoices {
        let (data, response) = try await send("api/models")
        guard response.statusCode == 200 else {
            throw BoardError.server(status: response.statusCode, message: Self.message(in: data) ?? "HTTP \(response.statusCode)")
        }
        return try JSONDecoder().decode(ModelChoices.self, from: data)
    }

    func post(_ path: String, body: Data) async throws -> ActionResult {
        let (data, response) = try await send(path, method: "POST", body: body)
        let ok = (200..<300).contains(response.statusCode)
        let fallback = ok ? "Done" : "Something went wrong (HTTP \(response.statusCode))"
        let reply = Self.reply(in: data)
        return ActionResult(
            ok: ok,
            status: response.statusCode,
            message: reply?.message ?? reply?.error ?? fallback,
            openedSession: reply?.openedSession ?? false
        )
    }

    func send(_ path: String, method: String = "GET", body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        let request = try request(path, method: method, body: body)
        do {
            let (data, response) = try await Self.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw BoardError.server(status: 0, message: "relay's server sent no HTTP response") }
            return (data, http)
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost].contains(error.code) {
            throw BoardError.serverNotRunning
        }
    }

    /// A signed-in request to relay's server; `path` may carry a query.
    func request(_ path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        let token: String
        do {
            token = try String(contentsOf: server.tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw BoardError.noToken(path: server.tokenPath)
        }
        guard !token.isEmpty else { throw BoardError.noToken(path: server.tokenPath) }

        // A step can wait for a closed session to reopen, and the board for GitHub: be patient.
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/\(path)")!, timeoutInterval: 120)
        // A handoff can take several minutes before omp confirms the model change.
        if method == "POST" && path.hasSuffix("/model") { request.timeoutInterval = 420 }
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    struct Reply: Decodable { let message: String?; let error: String?; let openedSession: Bool? }

    static func reply(in data: Data) -> Reply? {
        try? JSONDecoder().decode(Reply.self, from: data)
    }

    /// The `message` or `error` sentence of a server reply, whatever else it carries.
    static func message(in data: Data) -> String? {
        let reply = reply(in: data)
        return reply?.message ?? reply?.error
    }

    /// Dates arrive as ISO 8601, with fractional seconds from relay and without from GitHub.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text)) {
                return date
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an ISO 8601 date: \(text)"))
        }
        return decoder
    }
}
