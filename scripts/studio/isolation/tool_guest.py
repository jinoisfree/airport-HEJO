"""Single-job tool guest protocol. Only the trusted controller supplies an observer."""
import base64
import hashlib
import json
import re


PORT = 4051
LIMIT = 2 << 20
REPLY_LIMIT = 512 << 10
PATH = re.compile(
    r"manifest\.json|README\.md|SKILL\.md|(?:src|tests/fake|docs)/(?:[\w-]+/)*[\w-]+\.(py|js|ts|swift|md)",
    re.ASCII,
)


def require(condition):
    if not condition:
        raise ValueError("tool isolation unavailable")


def canonical(obj):
    return json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def parse_object(data):
    def unique(pairs):
        obj = dict(pairs)
        require(len(obj) == len(pairs))
        return obj

    try:
        obj = json.loads(data.decode("utf-8"), object_pairs_hook=unique)
    except RecursionError:
        raise ValueError("invalid nesting") from None
    require(isinstance(obj, dict))
    return obj


def read_frame(stream):
    header = stream.read(4)
    length = int.from_bytes(header, "big")
    require(len(header) == 4 and 0 < length <= LIMIT)
    body = stream.read(length)
    require(len(body) == length)
    obj = parse_object(body)
    require(canonical(obj) == body)
    return obj


def send_frame(stream, obj):
    body = canonical(obj)
    require(len(body) <= REPLY_LIMIT)
    packet = len(body).to_bytes(4, "big") + body
    require(stream.write(packet) == len(packet))
    stream.flush()


def matches(value, pattern):
    return isinstance(value, str) and re.fullmatch(pattern, value)


def validate_manifest(manifest):
    require(manifest.keys() == {"kind", "name", "version", "description", "features",
                                "dependencies", "service", "scopes"})
    require(manifest["kind"] == "tool" and manifest["service"] == ""
            and manifest["scopes"] == [] and manifest["dependencies"] == [])
    require(matches(manifest["name"], r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}")
            and matches(manifest["version"], r"[0-9]{1,12}(?:\.[0-9]{1,12}){2}")
            and matches(manifest["description"], r"[^\x00\ud800-\udfff]{0,4096}"))
    features = manifest["features"]
    require(isinstance(features, list) and len(features) <= 256
            and all(matches(value, r"[^\x00\ud800-\udfff]{1,256}") for value in features)
            and len(set(features)) == len(features))


def decode_files(encoded, digest):
    # The guest has no plugin or host filesystem. Recheck the bundle at the VM boundary.
    require(isinstance(encoded, dict) and "manifest.json" in encoded and len(encoded) <= 128)
    require(len({path.casefold() for path in encoded}) == len(encoded))
    bundle = canonical(encoded)
    require(len(bundle) <= 1 << 20 and hashlib.sha256(bundle).hexdigest() == digest)
    files = {}
    has_source = False
    for path, payload in encoded.items():
        require(len(path) <= 240 and PATH.fullmatch(path) and isinstance(payload, str))
        content = base64.b64decode(payload, validate=True)
        require(len(content) <= 512 << 10 and base64.b64encode(content).decode() == payload)
        text = content.decode("utf-8")
        require("\x00" not in text)
        if path.startswith("src/") and not path.endswith(".md") and text.strip():
            has_source = True
        files[path] = content
    require(has_source)
    validate_manifest(parse_object(files["manifest.json"]))
    return files


def serve(stream, observer=None):
    """One buffered host VSOCK stream. No observer means no ready frame."""
    probe = read_frame(stream)
    require(probe.keys() == {"kind", "id", "commit", "sha256"} and probe.pop("kind") == "tool-probe")
    require(matches(probe["id"], r"[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}")
            and matches(probe["commit"], r"[a-f0-9]{40}") and matches(probe["sha256"], r"[a-f0-9]{64}"))
    require(observer is not None and observer.prepare(probe.copy()) is True)
    send_frame(stream, dict(probe, kind="tool-ready"))

    job = read_frame(stream)
    require(job.keys() == probe.keys() | {"kind", "input", "files"} and job["kind"] == "tool-v1")
    require(all(job[k] == v for k, v in probe.items()))
    require(isinstance(job["input"], str) and len(job["input"]) <= 8192)
    files = decode_files(job["files"], probe["sha256"])

    event = observer.observe(probe.copy(), files, job["input"])
    require(isinstance(event, dict) and event.keys() == probe.keys() | {
        "state", "exitCode", "writersStopped", "output"})
    require(all(event[k] == v for k, v in probe.items()) and event["state"] == "exited"
            and type(event["exitCode"]) is int and event["exitCode"] == 0 and event["writersStopped"] is True)
    output = event["output"]
    require(isinstance(output, str) and len(output) <= 65536)
    data = output.encode("utf-8")
    require(len(data) <= 65536)
    send_frame(stream, dict(probe, exitCode=0, writersStopped=True, output=output,
                            outputSHA256=hashlib.sha256(data).hexdigest()))
