import Foundation

/// The JSON-RPC 2.0 framing `vibe-acp` speaks, for Mistral Vibe alone.
///
/// These started as copies of Grok's, which speaks the same ACP, and are Mistral's own so that
/// neither backend's wire can move the other's. JSON-RPC itself will not change; the agents'
/// frames on top of it already differ (see `MistralEvent.swift`), and keeping the two backends
/// apart down to the framing is what lets one be changed without re-testing the other.
///
/// Frame classification is the JSON-RPC one, never by id: `method` plus `id` is a request,
/// `method` alone a notification, `result` or `error` a response. Vibe numbers its own
/// permission requests from zero, on the same wire as Bloom's numbered requests.
public enum MistralRequestID: Sendable, Hashable, Codable {
    case number(Int)
    case text(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .number(value)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }

    var jsonLiteral: String {
        switch self {
        case .number(let value): String(value)
        case .text(let value): JSONValue.string(value).compactJSON
        }
    }

    /// The turn handle's id for this request. Distinct from the ACP session id, which is stable
    /// across turns and must not be reused as a turn id.
    var turnID: String {
        switch self {
        case .number(let value): String(value)
        case .text(let value): value
        }
    }

    init?(_ json: JSONValue?) {
        switch json {
        case .integer(let value): self = .number(value)
        case .string(let value): self = .text(value)
        default: return nil
        }
    }
}

public struct MistralRPCError: Sendable, Hashable, Error {
    public let code: Int
    public let message: String
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

public enum MistralClientError: Sendable, Error, Equatable {
    case connectionClosed(String)
    case unexpectedResult(method: String)
    case notInitialized
    case timedOut(method: String, seconds: Int)
}

public struct MistralServerRequest: Sendable, Hashable {
    public let id: MistralRequestID
    public let method: String
    public let params: JSONValue
    public let raw: Data

    public init(id: MistralRequestID, method: String, params: JSONValue, raw: Data = Data()) {
        self.id = id
        self.method = method
        self.params = params
        self.raw = raw
    }
}

public struct MistralServerNotification: Sendable, Hashable {
    public let method: String
    public let params: JSONValue
    public let raw: Data

    public init(method: String, params: JSONValue, raw: Data = Data()) {
        self.method = method
        self.params = params
        self.raw = raw
    }
}

/// One decoded line off the agent.
///
/// Nothing here throws. A line that is not JSON comes back as `.malformed` with its bytes intact,
/// because the agent writes tracing to stderr and a future release could write something new to
/// stdout, and neither may end a session.
public enum MistralFrame: Sendable, Hashable {
    case response(id: MistralRequestID, result: JSONValue, raw: Data)
    case failure(id: MistralRequestID, error: MistralRPCError, raw: Data)
    case request(MistralServerRequest)
    case notification(MistralServerNotification)
    case malformed(Data)

    public static func decode(line: String) -> MistralFrame? {
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let raw = Data(line.utf8)
        guard let json = JSONValue.parse(raw), case .object = json else { return .malformed(raw) }

        let id = MistralRequestID(json["id"])
        let params = json["params"] ?? .object([:])

        if let method = json["method"]?.stringValue {
            if let id {
                return .request(MistralServerRequest(id: id, method: method, params: params, raw: raw))
            }
            return .notification(MistralServerNotification(method: method, params: params, raw: raw))
        }

        guard let id else { return .malformed(raw) }

        if let error = json["error"] {
            return .failure(
                id: id,
                error: MistralRPCError(
                    code: error["code"]?.intValue ?? 0,
                    message: error["message"]?.stringValue ?? "",
                    data: error["data"]
                ),
                raw: raw
            )
        }

        guard case .object(let object) = json, object.keys.contains("result") else {
            return .malformed(raw)
        }
        return .response(id: id, result: object["result"] ?? .null, raw: raw)
    }
}

public enum MistralOutgoing {
    static let version = "2.0"

    public static func request(id: MistralRequestID, method: String, params: JSONValue?) -> String {
        var members = ["\"jsonrpc\":\"\(version)\"", "\"id\":\(id.jsonLiteral)"]
        members.append("\"method\":\(JSONValue.string(method).compactJSON)")
        if let params { members.append("\"params\":\(params.compactJSON)") }
        return "{" + members.joined(separator: ",") + "}"
    }

    public static func notification(method: String, params: JSONValue?) -> String {
        var members = ["\"jsonrpc\":\"\(version)\""]
        members.append("\"method\":\(JSONValue.string(method).compactJSON)")
        if let params { members.append("\"params\":\(params.compactJSON)") }
        return "{" + members.joined(separator: ",") + "}"
    }

    public static func response(id: MistralRequestID, result: JSONValue) -> String {
        "{\"jsonrpc\":\"\(version)\",\"id\":\(id.jsonLiteral),\"result\":\(result.compactJSON)}"
    }

    public static func failure(id: MistralRequestID, code: Int, message: String) -> String {
        let error = JSONValue.object([
            "code": .integer(code),
            "message": .string(message),
        ])
        return "{\"jsonrpc\":\"\(version)\",\"id\":\(id.jsonLiteral),\"error\":\(error.compactJSON)}"
    }
}
