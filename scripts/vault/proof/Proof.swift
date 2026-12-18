import CryptoKit
import Foundation

enum Failure: Error { case invalidInput, tamperingAccepted }

func readBytes() throws -> Data {
    guard let line = readLine(), let data = Data(base64Encoded: line) else {
        throw Failure.invalidInput
    }
    return data
}

func fields(_ point: Data, _ decision: String) -> [String] {
    let fingerprint = SHA256.hash(data: point).map { String(format: "%02x", $0) }.joined()
    return ["HEJO-Vault-v1", "server-a", fingerprint, "session-a", "head", "직원",
            "requester-a", "lock", "bitwarden", "id-a", decision, "nonce-a", "1900000000"]
}

func encode(_ values: [String]) -> Data {
    var message = Data()
    for value in values {
        withUnsafeBytes(of: UInt32(value.utf8.count).bigEndian) { message.append(contentsOf: $0) }
        message.append(contentsOf: value.utf8)
    }
    return message
}

let peer = try readBytes()
guard peer.count == 65, peer.first == 4 else { throw Failure.invalidInput }
let key = try P256.Signing.PublicKey(x963Representation: peer)
let signer = P256.Signing.PrivateKey()
let point = signer.publicKey.x963Representation
var outgoing = [point]
for decision in ["approve", "deny"] {
    let der = try readBytes()
    let signature = try P256.Signing.ECDSASignature(derRepresentation: der)
    let values = fields(peer, decision)
    let message = encode(values)
    guard key.isValidSignature(signature, for: message) else { throw Failure.invalidInput }
    var badLength = message
    badLength[0] ^= 1
    let opposite = fields(peer, decision == "approve" ? "deny" : "approve")
    guard !signer.publicKey.isValidSignature(signature, for: message),
          (try? P256.Signing.ECDSASignature(derRepresentation: der.dropLast())) == nil,
          !key.isValidSignature(signature, for: badLength),
          !key.isValidSignature(signature, for: encode(values.reversed())),
          !key.isValidSignature(signature, for: encode(opposite)) else {
        throw Failure.tamperingAccepted
    }
    for i in values.indices {
        var altered = values
        altered[i] += "x"
        if key.isValidSignature(signature, for: encode(altered)) { throw Failure.tamperingAccepted }
    }
    let signed = try signer.signature(for: encode(fields(point, decision)))
    outgoing.append(signed.derRepresentation)
}
for data in outgoing { print(data.base64EncodedString()) }
