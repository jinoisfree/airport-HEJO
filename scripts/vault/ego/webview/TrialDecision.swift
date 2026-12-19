import Foundation
import CryptoKit

// Only the offline checkout fixture. The ephemeral key never leaves this process.
@main
enum TrialDecision {
    static func send(_ tag: String, _ fields: [String: String]) throws {
        let body = try JSONEncoder().encode(fields)
        FileHandle.standardOutput.write(Data((tag + " ").utf8) + body + Data([10]))
    }

    static func main() throws {
        let key = P256.Signing.PrivateKey()
        let point = key.publicKey.x963Representation
        let device = SHA256.hash(data: point).map { String(format: "%02x", $0) }.joined()
        try send("device", ["public": point.base64EncodedString(), "device": device])
        let decoder = JSONDecoder()
        var seen = Set<String>()
        while let line = readLine() {
            let pending = try decoder.decode(VaultPendingV2.self, from: Data(line.utf8))
            guard pending.registered, pending.items.count == 1, pending.results.isEmpty,
                  let item = pending.items.first, item.device == device, item.profile == "staff",
                  item.head == "head", item["origin"] == "https://example.com",
                  item["instrumentRef"] == "card", item["last4"] == "1234",
                  item.paymentSummary == "수취인 merchant\n상품 item\n금액 49,000 KRW",
                  seen.insert(item.id).inserted else { throw VaultClientError.invalidRequest }
            try send("review", ["id": item.id, "summary": item.paymentSummary!])
            guard let choice = readLine() else { throw VaultClientError.invalidRequest }
            let bytes = try item.signingData(decision: choice)
            let signature = try key.signature(for: bytes).derRepresentation
            try send("decision", ["device": device, "id": item.id, "decision": choice,
                                  "signature": signature.base64EncodedString()])
            guard let reply = readLine() else { throw VaultClientError.invalidRequest }
            let result = try decoder.decode(VaultApprovalResult.self, from: Data(reply.utf8))
            guard result.id == item.id, result.profile == item.profile, result.action == item.action,
                  result.decision == (choice == "approve" ? "approved" : "denied")
            else { throw VaultClientError.invalidRequest }
            try send("received", ["decision": result.decision, "state": result.state])
        }
    }
}
