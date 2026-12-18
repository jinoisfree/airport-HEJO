"""Exchange only public points and DER signatures with CryptoKit over pipes."""

from base64 import b64decode, b64encode
from hashlib import sha256
import subprocess
import sys

import cryptography
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec


def fields(device, decision):
    return ["HEJO-Vault-v1", "server-a", device, "session-a", "head", "직원",
            "requester-a", "lock", "bitwarden", "id-a", decision, "nonce-a", "1900000000"]


def encode(values):
    return b"".join(len(b).to_bytes(4, "big") + b for b in map(str.encode, values))


def reject(key, signature, message):
    try:
        key.verify(signature, message, algorithm)
    except InvalidSignature:
        return
    raise RuntimeError("tampering accepted")


fixed = encode(fields("0" * 64, "approve"))
if sha256(fixed).hexdigest() != "d2774a7a2bb72b2ce411cf52dfec8d829b1098b2468fc6aad0ef856fb6fe4477":
    raise RuntimeError("unexpected serialization")

algorithm = ec.ECDSA(hashes.SHA256())
private = ec.generate_private_key(ec.SECP256R1())
point = private.public_key().public_bytes(
    serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint
)
decisions = ("approve", "deny")
outgoing = [point]
for decision in decisions:
    message = encode(fields(sha256(point).hexdigest(), decision))
    outgoing.append(private.sign(message, algorithm))

result = subprocess.run(
    [sys.argv[1]], input=b"".join(b64encode(b) + b"\n" for b in outgoing),
    stdout=subprocess.PIPE, check=True,
)
peer, approve, deny = [b64decode(line, validate=True) for line in result.stdout.splitlines()]
if len(peer) != 65 or peer[0] != 4:
    raise RuntimeError("expected uncompressed point")
key = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), peer)
for decision, signature in zip(decisions, (approve, deny)):
    values = fields(sha256(peer).hexdigest(), decision)
    message = encode(values)
    key.verify(signature, message, algorithm)
    reject(private.public_key(), signature, message)
    reject(key, signature[:-1], message)
    reject(key, signature, b"\x01" + message[1:])
    reject(key, signature, encode(values[::-1]))
    for i in range(len(values)):
        altered = values.copy()
        altered[i] += "x"
        reject(key, signature, encode(altered))
    opposite = "deny" if decision == "approve" else "approve"
    reject(key, signature, encode(fields(sha256(peer).hexdigest(), opposite)))
print(f"CryptoKit ↔ cryptography {cryptography.__version__} OK (approve, deny, tampering rejected)")
