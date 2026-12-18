import Foundation

public struct DeviceRequest: Codable, Sendable, Identifiable, Equatable {
    public let id, profile, topicID, deliveryID, op: String
    public let payload: [String: String]
    public let expiresAt: Double
    public let location: String

    enum CodingKeys: String, CodingKey {
        case id, profile, op, payload, location
        case topicID = "topic_id", deliveryID = "delivery_id", expiresAt = "expires_at"
    }

    public init(id: String, profile: String, topicID: String, deliveryID: String, op: String,
                payload: [String: String], expiresAt: Double, location: String) {
        self.id = id
        self.profile = profile
        self.topicID = topicID
        self.deliveryID = deliveryID
        self.op = op
        self.payload = payload
        self.expiresAt = expiresAt
        self.location = location
    }
}
