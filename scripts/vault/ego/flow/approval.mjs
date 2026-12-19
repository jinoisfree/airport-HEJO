// Node fixture only. A fresh in-memory key belongs to this simulated device.
import {generateKeyPairSync, randomUUID, sign, verify} from "node:crypto";

function message(request, target, decision) {
  const identity = target.targetId === undefined
    ? [target.tabId, target.windowId, target.frameId, target.documentId]
    : ["ego-loopback", target.targetId, target.loaderId];
  return Buffer.from(JSON.stringify([
    "HEJO-FIXTURE-ONLY", request.id, request.employee, request.session, decision,
    ...identity, target.origin,
    target.url, target.nonce, target.issuedAt, target.expiresAt,
  ]));
}

export function fixtureDevice() {
  const {privateKey, publicKey} = generateKeyPairSync("ec", {namedCurve: "prime256v1"});

  function decide(request, target, decision) {
    const signature = sign("sha256", message(request, target, decision), privateKey);
    return {decision, signature};
  }

  return {decide, publicKey, pending: fixtureVerifier(publicKey),
    pendingSubmit: verifier(publicKey, "allow-submit")};
}

export function fixtureVerifier(publicKey) {
  return verifier(publicKey, "allow-fixture");
}

function verifier(publicKey, expectedDecision) {
  return function pending(employee, session, now) {
    const request = Object.freeze({id: randomUUID(), employee, session});
    let closed = false;
    // Close before verification so even a cancelled or invalid reply ends this request.
    function consume(target, reply) {
      if (closed) return false;
      closed = true;
      const time = now();
      return time >= target.issuedAt && time < target.expiresAt &&
        reply?.decision === expectedDecision && Buffer.isBuffer(reply.signature) &&
        verify("sha256", message(request, target, reply.decision), publicKey, reply.signature);
    }
    return {request, consume};
  };
}
