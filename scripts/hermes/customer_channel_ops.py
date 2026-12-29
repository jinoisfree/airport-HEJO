#!/usr/bin/env python3
"""customer-channel.sh 의 실제 작업(표준 라이브러리만). 직접 부르지 않고 `customer-channel.sh`로 부른다.

고객 세션 전환에 관여하는 두 파일(소스로 확인한 사실, README 참고):
  $HERMES_HOME/owner/policy.yaml   최상위 `customer_chat:` 아래 `delivery`
  $HERMES_HOME/owner/vault.yaml    최상위 `customer_chat:` 아래 `project`, `folder`
둘 다 프로필이 아니라 **루트 홈**(`$HERMES_HOME`, 프로필 홈이면 `profiles/<이름>`의 두 단계 위) 아래에 있다.

- `status`: 읽기 전용. 값·이름·경로·세션 id는 출력하지 않고 예/아니오/있음/없음과 숫자만 낸다.
- `enable`·`disable`: **`--home`으로 명시한 임시 홈에서만** 쓴다. 실제 호스트 홈(`$HOME/.hermes`와 그 안팎)은 무조건 거부한다(우회 옵션 없음).
종료 코드: 0 성공, 1 단정 실패(쓰기 뒤 복구를 시도함), 2 사용법·입력 오류, 4 가드 거부.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pwd
import re
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path

SECTION = "customer_chat"
CHAT_DELIVERY = "customer_chat"
LEGACY_CHAT_DELIVERY = "conduit"  # 기존 정책은 읽기만 한다. disable은 백업 원문을 복원한다.
POLICY_REL = Path("owner") / "policy.yaml"
VAULT_REL = Path("owner") / "vault.yaml"
BACKUP_DIRNAME = ".customer-channel-backup"
SOURCES = ("instagram", "naver_talk")
KEY_DELIVERY, KEY_PROJECT, KEY_FOLDER = "delivery", "project", "folder"
PROFILE_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")

EXIT_OK, EXIT_FAIL, EXIT_USAGE, EXIT_GUARD = 0, 1, 2, 4


class Refused(Exception):
    """가드·입력 거부(종료 코드 4 또는 2)."""

    def __init__(self, message: str, code: int = EXIT_GUARD):
        super().__init__(message)
        self.code = code


class Unsupported(Exception):
    """이 도구가 안전하게 고칠 수 없는 파일 모양."""


# -- 최소 YAML(최상위 섹션의 한 단계 키만) ------------------------------------------------------------------------
_TOP_KEY = re.compile(r"^(?P<q>[\"']?)(?P<name>[A-Za-z0-9_]+)(?P=q)[ \t]*:(?P<rest>.*)$")
_CHILD = re.compile(r"^(?P<indent>[ \t]+)(?P<name>[A-Za-z0-9_]+)[ \t]*:(?P<rest>.*)$")


def _strip_comment(rest: str) -> str:
    """값 뒤의 ` # 주석`을 없앤다(따옴표 안의 `#`은 보존)."""
    rest = rest.strip()
    if rest[:1] in ("'", '"'):
        quote = rest[0]
        i = 1
        while i < len(rest):
            if rest[i] == "\\" and quote == '"':
                i += 2
                continue
            if rest[i] == quote:
                if quote == "'" and rest[i + 1:i + 2] == "'":
                    i += 2
                    continue
                return rest[: i + 1]
            i += 1
        return rest
    cut = re.search(r"[ \t]#", rest)
    return (rest[: cut.start()] if cut else rest).strip()


def _scalar(raw: str) -> object:
    raw = _strip_comment(raw)
    if raw == "" or raw in ("~", "null", "Null", "NULL"):
        return None
    if raw[0] == '"' and raw[-1] == '"' and len(raw) >= 2:
        try:
            return json.loads(raw)
        except ValueError as exc:
            raise Unsupported("quoted scalar") from exc
    if raw[0] == "'" and raw[-1] == "'" and len(raw) >= 2:
        return raw[1:-1].replace("''", "'")
    if raw[0] in "[{|>&*!%@`":
        raise Unsupported("non-scalar value")
    return raw


def _locate(lines: list[str]) -> tuple[int, int, str] | None:
    """최상위 `customer_chat:` 섹션 → (머리 줄 번호, 끝 줄 번호(배타), 모양: block|empty). 없으면 None."""
    found: list[int] = []
    for i, line in enumerate(lines):
        m = _TOP_KEY.match(line)
        if m and m.group("name") == SECTION and not line[:1].isspace():
            found.append(i)
    if not found:
        return None
    if len(found) > 1:
        raise Unsupported("duplicate section")
    head = found[0]
    rest = _strip_comment(_TOP_KEY.match(lines[head]).group("rest"))  # type: ignore[union-attr]
    end = head + 1
    while end < len(lines):
        line = lines[end]
        if line.strip() and not line[:1].isspace() and not line.lstrip().startswith("#"):
            break
        end += 1
    if rest in ("{}", "~", "null", "Null", "NULL"):
        return head, head + 1, "empty"
    if rest == "":
        return head, end, "block"
    raise Unsupported("section shape")


def _children(lines: list[str], head: int, end: int) -> tuple[str, dict[str, int]]:
    """섹션의 직접 자식 키 → 줄 번호, 그리고 자식 들여쓰기."""
    indent = ""
    keys: dict[str, int] = {}
    for i in range(head + 1, end):
        line = lines[i]
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        m = _CHILD.match(line)
        if not m:
            raise Unsupported("child shape")
        if not indent:
            indent = m.group("indent")
        if m.group("indent") == indent:
            if m.group("name") in keys:
                raise Unsupported("duplicate key")
            keys[m.group("name")] = i
    return indent or "  ", keys


def _try_json(text: str) -> tuple[bool, object]:
    """(JSON 으로 읽혔는가, 값). 빈 본문은 JSON 이 아니라 YAML 로 본다."""
    if not text.strip():
        return False, None
    try:
        return True, json.loads(text)
    except ValueError:
        return False, None


def read_section(text: str) -> dict[str, object] | None:
    """`customer_chat` 섹션의 직접 자식 값(문자열 또는 None). 섹션이 없으면 None. JSON 파일도 읽는다(team-kit 읽기와 같은 순서: JSON 먼저)."""
    parsed, data = _try_json(text)
    if parsed:
        if data is None:
            return None
        if not isinstance(data, dict):
            raise Unsupported("json root")
        section = data.get(SECTION)
        if section is None:
            return None
        if not isinstance(section, dict):
            raise Unsupported("json section")
        return dict(section)
    lines = text.splitlines()
    loc = _locate(lines)
    if loc is None:
        return None
    head, end, mode = loc
    if mode == "empty":
        return {}
    _, keys = _children(lines, head, end)
    return {name: _scalar(_CHILD.match(lines[i]).group("rest")) for name, i in keys.items()}  # type: ignore[union-attr]


def _render(key: str, value: str) -> str:
    return value if key == KEY_DELIVERY else json.dumps(value, ensure_ascii=False)


def set_keys(text: str, updates: dict[str, str]) -> str:
    """`customer_chat` 섹션의 키를 쓴 새 본문. 다른 줄은 그대로 둔다. 모르는 모양이면 `Unsupported`."""
    parsed, data = _try_json(text)
    if parsed:
        if data is None:
            data = {}
        if not isinstance(data, dict):
            raise Unsupported("json root")
        section = data.get(SECTION)
        if section is None:
            section = {}
        if not isinstance(section, dict):
            raise Unsupported("json section")
        section.update(updates)
        data[SECTION] = section
        return json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    lines = text.splitlines()
    loc = _locate(lines)
    if loc is None:
        if lines and lines[-1].strip():
            lines.append("")
        lines.append(f"{SECTION}:")
        lines.extend(f"  {k}: {_render(k, v)}" for k, v in updates.items())
        return "\n".join(lines) + "\n"
    head, end, mode = loc
    if mode == "empty":
        lines[head] = f"{SECTION}:"
        indent, keys = "  ", {}
    else:
        indent, keys = _children(lines, head, end)
    insert_at = end
    while insert_at > head + 1 and not lines[insert_at - 1].strip():
        insert_at -= 1  # 섹션 끝의 빈 줄 앞에 넣는다
    fresh: list[str] = []
    for key, value in updates.items():
        row = f"{indent}{key}: {_render(key, value)}"
        if key in keys:
            lines[keys[key]] = row  # 같은 줄 자리에서 바꾼다(줄 번호가 밀리지 않는다)
        else:
            fresh.append(row)
    lines[insert_at:insert_at] = fresh
    return "\n".join(lines) + "\n"


# -- 파일 도우미 ------------------------------------------------------------------------------------------------
def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def atomic_write(path: Path, data: bytes, mode: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=".tmp-cc-")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


# -- 가드 -------------------------------------------------------------------------------------------------------
def _real_host_homes() -> list[tuple[str, str | None]]:
    """실제 호스트의 Hermes 홈 후보 (문자열 경로, realpath 또는 None). realpath는 `$HOME` 기반 후보에만 쓴다(그 경로의 메타데이터만 본다)."""
    out: list[tuple[str, str | None]] = []
    env_home = os.environ.get("HOME", "")
    if env_home:
        cand = os.path.join(os.path.abspath(env_home), ".hermes")
        out.append((cand, os.path.realpath(cand)))
    try:
        cand = os.path.join(os.path.abspath(pwd.getpwuid(os.getuid()).pw_dir), ".hermes")
        out.append((cand, None))  # 시험이 HOME을 바꿔도 passwd 홈은 실제 호스트다. 경로 문자열만 비교한다(열지 않는다)
    except KeyError:
        pass
    return out


def _related(path: str, other: str) -> bool:
    """같거나, 한쪽이 다른 쪽 안에 있다."""
    a, b = path.rstrip(os.sep) or os.sep, other.rstrip(os.sep) or os.sep
    return a == b or a.startswith(b + os.sep) or b.startswith(a + os.sep)


def guard_home(raw_home: str) -> Path:
    """쓰기 명령이 받을 수 있는 홈만 통과시킨다: 명시한 존재하는 폴더이고 실제 호스트 홈과 같거나 그 안팎이 아니다."""
    if not raw_home:
        raise Refused("거부: --home <임시 HERMES_HOME> 을 명시해야 한다(쓰기 명령은 환경 변수의 HERMES_HOME 을 쓰지 않는다)")
    given_abs = os.path.abspath(raw_home)
    given_real = os.path.realpath(given_abs)
    for cand, cand_real in _real_host_homes():
        for g in (given_abs, given_real):
            if _related(g, cand) or (cand_real is not None and _related(g, cand_real)):
                raise Refused("거부: 실제 호스트 홈이거나 그 안팎이다. 이 도구는 실제 호스트에 쓰지 않는다(실제 전환은 별도 절차)")
    if not os.path.isdir(given_real):
        raise Refused("거부: --home 폴더가 없다", EXIT_USAGE)
    return Path(given_real)


def _profile_name(value: str) -> str:
    if not PROFILE_RE.match(value):
        raise Refused("프로필 이름 형식이 맞지 않는다", EXIT_USAGE)
    return value


def profile_dir(home: Path, profile: str) -> Path:
    return home if profile == "default" else home / "profiles" / profile


# -- status -----------------------------------------------------------------------------------------------------
def _read_text(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None


def _sqlite_header_is_wal(path: Path) -> bool:
    try:
        with open(path, "rb") as handle:
            head = handle.read(20)
    except OSError:
        return False
    return len(head) >= 19 and head[:16] == b"SQLite format 3\x00" and head[18] == 2 and head[19] == 2


def _ro_uri(path: Path, immutable: bool) -> str:
    from urllib.parse import quote

    return "file:" + quote(str(path.resolve()), safe="/") + ("?mode=ro&immutable=1" if immutable else "?mode=ro")


def read_only_query(path: Path, sql: str) -> list[tuple]:
    """읽기만. WAL 모드인데 -wal·-shm 이 없으면 처음부터 immutable(읽기 전용 연결도 -shm 을 만들 수 있으므로). 아니면 mode=ro,
    실패하면 immutable 로 한 번 더. 둘 다 파일을 쓰지 않는다."""
    sidecars = all(Path(str(path) + s).exists() for s in ("-wal", "-shm"))
    order = [True, False] if _sqlite_header_is_wal(path) and not sidecars else [False, True]
    last: Exception | None = None
    for immutable in order:
        try:
            conn = sqlite3.connect(_ro_uri(path, immutable), uri=True, timeout=2)
            try:
                return conn.execute(sql).fetchall()
            finally:
                conn.close()
        except sqlite3.Error as exc:
            last = exc
    assert last is not None
    raise last


def cmd_status(args: argparse.Namespace) -> int:
    home = Path(os.path.abspath(args.home))
    profile = _profile_name(args.profile)
    print("고객 채널 상태(읽기 전용, 값·이름·경로는 출력하지 않음)")

    def section_of(rel: Path) -> tuple[str, dict[str, object] | None]:
        text = _read_text(home / rel)
        if text is None:
            return "ok", None
        try:
            return "ok", read_section(text)
        except Unsupported:
            return "unreadable", None
        except OSError:
            return "unreadable", None

    state, policy = section_of(POLICY_REL)
    if state == "unreadable":
        delivery = "읽기 실패"
    elif policy is None or KEY_DELIVERY not in policy or policy[KEY_DELIVERY] is None:
        delivery = "키 없음"
    else:
        delivery = "예" if policy[KEY_DELIVERY] in (CHAT_DELIVERY, LEGACY_CHAT_DELIVERY) else "아니오"
    print(f"전환(customer_chat.delivery 고객 세션 사용): {delivery}")

    state, vault = section_of(VAULT_REL)

    def present(key: str) -> str:
        if state == "unreadable":
            return "읽기 실패"
        value = (vault or {}).get(key)
        return "있음" if isinstance(value, str) and value.strip() else "없음"

    print(f"소유자 설정의 고객 채널 프로젝트 키(customer_chat.project): {present(KEY_PROJECT)}")
    print(f"소유자 설정의 고객 채널 폴더 키(customer_chat.folder): {present(KEY_FOLDER)}")

    db = profile_dir(home, profile) / "state.db"
    if not db.is_file():
        print("고객 세션 수(instagram·naver_talk): 0 (state.db 없음)")
        return EXIT_OK
    marks = ",".join("'" + s + "'" for s in SOURCES)
    try:
        rows = read_only_query(
            db, f"SELECT source, COUNT(*), SUM(CASE WHEN parent_session_id IS NULL THEN 1 ELSE 0 END) FROM sessions "
                f"WHERE source IN ({marks}) GROUP BY source")
    except sqlite3.Error:
        print("고객 세션 수(instagram·naver_talk): 읽기 실패")
        return EXIT_OK
    per = {r[0]: (int(r[1]), int(r[2] or 0)) for r in rows}
    total = sum(v[0] for v in per.values())
    roots = sum(v[1] for v in per.values())
    print(f"고객 세션 수(instagram·naver_talk): {total}")
    print(f"  그중 뿌리 세션(압축 이어짐 제외): {roots}")
    for source in SOURCES:
        print(f"  {source}: {per.get(source, (0, 0))[0]}")
    return EXIT_OK


# -- enable / disable ---------------------------------------------------------------------------------------------
def _targets(home: Path) -> dict[str, Path]:
    return {"policy": home / POLICY_REL, "vault": home / VAULT_REL}


def _validate_inputs(home: Path, project: str, folder: str) -> None:
    if not project.strip() or any(ord(c) < 32 or ord(c) == 127 for c in project):
        raise Refused("--project 값이 비었거나 제어 문자가 있다", EXIT_USAGE)
    if not folder.strip() or any(ord(c) < 32 or ord(c) == 127 for c in folder) or not os.path.isabs(folder):
        raise Refused("--folder 는 절대 경로여야 한다", EXIT_USAGE)
    if _related(os.path.realpath(folder), str(home)):
        raise Refused("--folder 는 Hermes 홈 밖이어야 한다(team-kit 규칙)", EXIT_USAGE)


def _snapshot(home: Path, backup: Path) -> dict[str, dict]:
    backup.mkdir(mode=0o700)
    os.chmod(backup, 0o700)
    manifest: dict[str, dict] = {}
    for name, path in _targets(home).items():
        if path.is_file():
            copy = backup / f"{name}.bak"
            data = path.read_bytes()
            atomic_write(copy, data, 0o600)
            manifest[name] = {"existed": True, "sha256": hashlib.sha256(data).hexdigest(), "mode": path.stat().st_mode & 0o777}
        elif path.exists():
            raise Refused("설정 경로가 파일이 아니다", EXIT_USAGE)
        else:
            manifest[name] = {"existed": False}
    manifest["owner_dir_existed"] = {"existed": (home / "owner").is_dir()}
    atomic_write(backup / "manifest.json", json.dumps(manifest, indent=2).encode(), 0o600)
    return manifest


def _restore(home: Path, backup: Path, manifest: dict[str, dict]) -> list[tuple[str, str]]:
    results: list[tuple[str, str]] = []
    for name, path in _targets(home).items():
        entry = manifest[name]
        if entry["existed"]:
            atomic_write(path, (backup / f"{name}.bak").read_bytes(), int(entry.get("mode", 0o600)))
            if sha256_file(path) != entry["sha256"]:
                raise AssertionError(f"{name}: 복원 해시 불일치")
            results.append((name, entry["sha256"][:12]))
        else:
            if path.exists():
                path.unlink()
            if path.exists():
                raise AssertionError(f"{name}: 원래 없던 파일이 남았다")
            results.append((name, "원래 없음"))
    if not manifest.get("owner_dir_existed", {}).get("existed", True):
        try:
            (home / "owner").rmdir()
        except OSError:
            pass
    return results


def cmd_enable(args: argparse.Namespace) -> int:
    home = guard_home(args.home)
    profile = _profile_name(args.profile)
    if profile != "default" and not profile_dir(home, profile).is_dir():
        raise Refused("거부: 그 프로필 폴더가 홈 안에 없다", EXIT_USAGE)
    if args.project is None or args.folder is None:
        raise Refused("enable 에는 --project <이름> --folder <절대 경로> 가 필요하다", EXIT_USAGE)
    _validate_inputs(home, args.project, args.folder)
    backup = home / BACKUP_DIRNAME
    if backup.exists():
        raise Refused("거부: 이미 백업이 있다(켜 둔 상태이거나 되돌리지 않았다). 먼저 disable", EXIT_USAGE)
    targets = _targets(home)
    new_text: dict[str, str] = {}
    try:  # 아무것도 쓰기 전에 두 파일을 모두 고칠 수 있는지 확인한다
        new_text["policy"] = set_keys(_read_text(targets["policy"]) or "", {KEY_DELIVERY: CHAT_DELIVERY})
        new_text["vault"] = set_keys(_read_text(targets["vault"]) or "", {KEY_PROJECT: args.project, KEY_FOLDER: args.folder})
    except Unsupported:
        raise Refused("거부: 설정 파일 모양을 안전하게 고칠 수 없다(쓰지 않음)", EXIT_USAGE)
    manifest = _snapshot(home, backup)
    print("백업 2곳(권한 600, 임시 홈 안 별도 폴더)")
    try:
        for name, path in targets.items():
            mode = int(manifest[name].get("mode", 0o600)) if manifest[name]["existed"] else 0o600
            atomic_write(path, new_text[name].encode("utf-8"), mode)
        policy = read_section(targets["policy"].read_text(encoding="utf-8")) or {}
        vault = read_section(targets["vault"].read_text(encoding="utf-8")) or {}
        assert policy.get(KEY_DELIVERY) == CHAT_DELIVERY, "customer_chat.delivery"
        assert vault.get(KEY_PROJECT) == args.project, "customer_chat.project"
        assert vault.get(KEY_FOLDER) == args.folder, "customer_chat.folder"
    except BaseException as exc:
        try:
            _restore(home, backup, manifest)
            shutil.rmtree(backup)
            print("실패: 쓴 뒤 다시 읽기 단정이 맞지 않아 백업으로 되돌렸다", file=sys.stderr)
        except Exception:  # noqa: BLE001
            print("실패: 되돌리기도 실패했다. 백업 폴더가 임시 홈에 남아 있다", file=sys.stderr)
        if isinstance(exc, (AssertionError, OSError, Unsupported)):
            return EXIT_FAIL
        raise
    print("설정 쓰기 2곳 완료(policy: customer_chat.delivery, vault: customer_chat.project·folder)")
    print("다시 읽기 단정 통과: 전환 값·프로젝트 키·폴더 키가 쓴 값과 같다(값은 출력하지 않음)")
    return EXIT_OK


def cmd_disable(args: argparse.Namespace) -> int:
    home = guard_home(args.home)
    _profile_name(args.profile)
    backup = home / BACKUP_DIRNAME
    manifest_path = backup / "manifest.json"
    if not manifest_path.is_file():
        raise Refused("거부: 백업이 없다(enable 한 적이 없거나 이미 되돌렸다)", EXIT_USAGE)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    try:
        results = _restore(home, backup, manifest)
    except AssertionError as exc:
        print(f"실패: {exc} (백업 폴더는 그대로 둔다)", file=sys.stderr)
        return EXIT_FAIL
    shutil.rmtree(backup)
    print("복원 2곳 완료, 원래 해시와 같음을 단정")
    for name, digest in results:
        print(f"  {name}: sha256 앞 12자리 {digest}")
    return EXIT_OK


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="customer_channel_ops.py", add_help=False)
    parser.add_argument("command", choices=["status", "enable", "disable"])
    parser.add_argument("--home", default="")
    parser.add_argument("--profile", default="black-cow")
    parser.add_argument("--project")
    parser.add_argument("--folder")
    try:
        args = parser.parse_args(argv)
    except SystemExit:
        return EXIT_USAGE
    try:
        if args.command == "status":
            if not args.home:
                raise Refused("status 에는 --home 이 필요하다", EXIT_USAGE)
            return cmd_status(args)
        if args.command == "enable":
            return cmd_enable(args)
        return cmd_disable(args)
    except Refused as exc:
        print(str(exc), file=sys.stderr)
        return exc.code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
