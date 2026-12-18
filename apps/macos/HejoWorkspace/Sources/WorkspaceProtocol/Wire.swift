import Foundation

public enum Wire {
    public static let maximum = 1_500_000
}

// A single private pipe per delivery. The first request is open with app and url.
public struct WindowRequest: Codable, Sendable {
    public let sequence: Int
    public let op: String
    public let payload: [String: String]
    public let deadline: Double

    public init(sequence: Int, op: String, payload: [String: String], deadline: Double) {
        self.sequence = sequence
        self.op = op
        self.payload = payload
        self.deadline = deadline
    }
}

public struct WindowReply: Codable, Sendable {
    public let sequence: Int
    public let ok: Bool
    public let output: String
    public let error: String
    public let jpeg: String?

    public init(sequence: Int, ok: Bool, output: String = "", error: String = "", jpeg: String? = nil) {
        self.sequence = sequence
        self.ok = ok
        self.output = output
        self.error = error
        self.jpeg = jpeg
    }
}
