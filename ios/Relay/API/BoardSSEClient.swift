import Foundation

/// Server-Sent Events reader for `GET /api/board/events`.
struct BoardSSEClient: Sendable {
    let api: APIClient

    func boards() -> AsyncThrowingStream<Board, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try api.boardEventsRequest()
                    let (bytes, response) = try await api.streamSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError(message: "No response from the server.", statusCode: nil)
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 4096 { break }
                        }
                        try APIClient.validate(data: body, response: response)
                        throw APIError(message: "Server error (\(http.statusCode)).", statusCode: http.statusCode)
                    }

                    let decoder = BoardDecoder.make()
                    var eventName = ""
                    var dataLines: [String] = []

                    for try await line in Self.lines(of: bytes) {
                        if line.isEmpty {
                            if eventName == "board", !dataLines.isEmpty {
                                let payload = dataLines.joined(separator: "\n")
                                if let data = payload.data(using: .utf8),
                                   let board = try? decoder.decode(Board.self, from: data) {
                                    continuation.yield(board)
                                }
                            }
                            eventName = ""
                            dataLines.removeAll(keepingCapacity: true)
                            continue
                        }
                        if line.hasPrefix(":") {
                            continue
                        }
                        if line.hasPrefix("event:") {
                            eventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            var value = String(line.dropFirst(5))
                            if value.hasPrefix(" ") { value.removeFirst() }
                            dataLines.append(value)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Splits a byte stream on "\n" (dropping trailing "\r"), keeping empty lines that delimit SSE frames.
    private static func lines(of bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var buffer = Data()
                do {
                    for try await byte in bytes {
                        if byte == 0x0A {
                            if buffer.last == 0x0D { buffer.removeLast() }
                            continuation.yield(String(decoding: buffer, as: UTF8.self))
                            buffer.removeAll(keepingCapacity: true)
                        } else {
                            buffer.append(byte)
                        }
                    }
                    if !buffer.isEmpty {
                        if buffer.last == 0x0D { buffer.removeLast() }
                        continuation.yield(String(decoding: buffer, as: UTF8.self))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
