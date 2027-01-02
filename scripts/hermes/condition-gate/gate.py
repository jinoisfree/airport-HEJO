"""조건부 감시의 파일 입출력과 명령줄 진입점."""

import argparse
import fcntl
import hashlib
import json
import os
import stat
import sys
import tempfile
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from decision import parse_policy, timestamp
from delivery import ReceiptSource, evaluate_snapshot, new_state, output_line, parse_receipts, status_view, validate_state
from paseo_usage import normalize, policy_bindings


def arguments(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--policy", type=Path)
    parser.add_argument("--input", default="-", help="수집 JSON 경로. -는 표준 입력")
    parser.add_argument("--input-format", choices=("common", "paseo-usage"), default="common")
    parser.add_argument("--receipts", type=Path, help="읽기 전용 I4·I6 정규화 기록")
    parser.add_argument("--now", help="재현 시험의 기준 시각(오프셋 포함 ISO 8601)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--init", action="store_true", help="새 상태 파일 초기화")
    mode.add_argument("--status", action="store_true", help="저장된 판정과 전달 상태 조회")
    args = parser.parse_args(argv)
    if not args.status and args.policy is None:
        parser.error("--policy가 필요합니다")
    return args


@contextmanager
def lock_state(path):
    lock = path.with_name(path.name + ".lock")
    descriptor = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600:
            raise ValueError("잠금 파일은 권한 0600인 일반 파일이어야 합니다")
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def _strict_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("JSON에 같은 키가 두 번 있습니다")
    return result


def _reject_constant(_value):
    raise ValueError("유한하지 않은 JSON 숫자")


def read_json(stream):
    return json.load(stream, object_pairs_hook=_strict_object, parse_constant=_reject_constant)


def json_file(path):
    with open(path, encoding="utf-8") as stream:
        return read_json(stream)


def state_fingerprint(state):
    canonical = json.dumps(state, ensure_ascii=False, allow_nan=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def load_state(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, encoding="utf-8") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("상태 파일은 일반 파일이어야 합니다")
        if stat.S_IMODE(info.st_mode) != 0o600:
            raise ValueError("상태 파일 권한은 0600이어야 합니다")
        state = read_json(stream)
    fingerprint = state.pop("sha256", None) if isinstance(state, dict) else None
    if not isinstance(fingerprint, str) or fingerprint != state_fingerprint(state):
        raise ValueError("상태 파일의 SHA-256 지문이 없거나 다릅니다")
    return validate_state(state)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def save_state(path, state):
    document = dict(state, sha256=state_fingerprint(state))
    descriptor, temporary = tempfile.mkstemp(prefix=path.name + ".pending.", dir=path.parent)
    with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
        json.dump(document, stream, ensure_ascii=False, allow_nan=False)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, path)
    sync_directory(path.parent)


def read_input(path):
    try:
        return (read_json(sys.stdin) if path == "-" else json_file(path)), None
    except FileNotFoundError:
        return None, "missing"
    except TimeoutError:
        return None, "timeout"
    except OSError:
        return None, "unreadable"
    except (ValueError, RecursionError):
        return None, "malformed"


def read_receipts(path, now):
    if path is not None:
        try:
            return parse_receipts(json_file(path), now)
        except (OSError, ValueError, KeyError, TypeError, OverflowError, RecursionError):
            pass
    return ReceiptSource(handoffs_available=False, deliveries_available=False)


def run(args):
    path = args.state
    if args.status:
        print(json.dumps(status_view(load_state(path)), ensure_ascii=False, allow_nan=False), flush=True)
        return
    protected_paths = {path.resolve(), path.with_name(path.name + ".lock").resolve()}
    sources = (args.policy, args.receipts, Path(args.input) if args.input != "-" else None)
    if any(source is not None and source.resolve() in protected_paths for source in sources):
        raise ValueError("입력 경로와 상태·잠금 경로가 겹칩니다")
    fixed_now = timestamp(args.now) if args.now is not None else None
    policy = parse_policy(json_file(args.policy))
    document, input_issue = read_input(args.input)
    bindings = policy_bindings(policy) if args.input_format == "paseo-usage" else None
    # 관문은 상태보다 잠금 파일을 먼저 만든다. 짝이 없으면 관문의 상태가 아니므로 옮기지도 덮어쓰지도 않는다.
    # 동시에 도는 첫 실행을 잘못 거절하지 않도록 상태를 먼저 보고 잠금을 본다.
    if os.path.lexists(path) and not os.path.lexists(path.with_name(path.name + ".lock")):
        raise ValueError("상태 파일의 짝 잠금 파일이 없습니다. --state 경로를 확인하세요")
    with lock_state(path):
        now = fixed_now or datetime.now(timezone.utc)
        if bindings and input_issue is None:
            document = normalize(document, bindings, policy, now)
        source = read_receipts(args.receipts, now)
        try:
            info = path.lstat()
        except FileNotFoundError:
            info = None
        if info is not None and args.init:
            raise ValueError("상태 파일이 이미 있어 --init을 할 수 없습니다")
        if info is not None and not stat.S_ISREG(info.st_mode):
            raise ValueError("상태 파일은 일반 파일이어야 합니다")
        first = info is None and args.init and not source.deliveries and (args.receipts is None or source.deliveries_available)
        if first:
            first = not any(entry.name.startswith(path.name + ".damaged.") for entry in path.parent.iterdir())

        state = None
        if info is not None:
            try:
                state = load_state(path)
            except (OSError, ValueError, KeyError, TypeError, OverflowError, RecursionError):
                os.replace(path, path.with_name(path.name + ".damaged." + uuid4().hex))
                sync_directory(path.parent)
        fresh_state = state or new_state(uuid4().hex)
        state, events = evaluate_snapshot(
            fresh_state, document, policy, source, now, state_lost=state is None and not first, input_issue=input_issue,
        )
        output = output_line(events)
        save_state(path, state)
        print(output, flush=True)


def main(argv=None):
    try:
        run(arguments(argv))
    except (OSError, ValueError, KeyError, TypeError, OverflowError, RecursionError) as exc:
        # 입력이나 개인 경로를 표준 오류에 복사하지 않는다.
        detail = str(exc) if type(exc) is ValueError and type(exc).__module__ == "builtins" else type(exc).__name__
        if isinstance(exc, (json.JSONDecodeError, UnicodeError)) or detail.startswith("Invalid isoformat"):
            detail = "JSON 또는 시각 형식 오류"
        print(f"관문 오류: {detail}", file=sys.stderr, flush=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
