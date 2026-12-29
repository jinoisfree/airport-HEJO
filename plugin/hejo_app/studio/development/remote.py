"""원격의 대상 브랜치를 새로 읽는다. 작업 사본에서 바뀌는 것은 원격 추적 참조와 받아 온 객체뿐이다(읽는 동안만 쓰는 참조는 지운다).

원격 읽기는 푸시(`studio/service.py`의 `git_push`)처럼 사용자의 git 설정(자격 증명 도우미 등)으로 돌리되 입력을
기다리지 않는다. `basesync`도 여기의 git 실행 함수를 쓴다.
"""

from __future__ import annotations

import hashlib
import os
import re
import secrets
import signal
import subprocess
import tempfile
import time

REMOTE = "origin"         # 푸시 대상의 원격 이름. 하나만 쓴다
LOCAL_TIMEOUT = 15.0      # 원격을 읽지 않는 git 명령의 시간 한도(초)
_STOP_GRACE = 1.0         # 한도를 넘긴 git이 잠금 파일을 치우고 끝날 시간(초)
_READS = "refs/hejo/read/"  # 정한 주소에서 읽은 커밋을 잠깐 받는 곳. 읽기마다 따로 쓰고 끝나면 지운다(_drop)
_LEFT_AFTER = 3600.0      # 이보다 오래된 것은 읽는 중이 아니라 남은 것이다(초)
_OBJECT = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
_BRANCH = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._/-]{0,199}")
# 훅·fsmonitor·페이저가 끼어들지 못하게 하고, 자격 증명 도우미가 창을 띄우지 않게 한다.
_CONFIG = ("-c", "core.fsmonitor=false", "-c", "core.pager=cat", "-c", "core.hooksPath=/dev/null",
           "-c", "credential.interactive=false", "-c", "submodule.recurse=false")


class Failed(Exception):
    """git 결과를 믿을 수 없다. 문장·경로를 담지 않는다."""


def read(checkout: str, branch: str, *, timeout: float = 20.0) -> str | None:
    """원격 브랜치의 커밋. 원격은 읽었는데 그 브랜치가 없으면 빈 문자열, 못 읽으면 None.

    읽은 결과는 원격 추적 참조에도 남는다(없어진 브랜치면 지운다). timeout은 원격을 읽는 명령의 한도다.
    """
    try:
        return _tip(checkout, branch, timeout)
    except Exception:
        return None


def contains(checkout: str, branch: str, commit: str, *, address: str | None = None, timeout: float = 20.0) -> bool | None:
    """원격을 새로 읽어 그 커밋이 원격 브랜치에 들어 있는지 본다. 못 읽거나 판정하지 못하면 None.

    address(source의 값)를 주면 그 뒤에 바뀐 설정을 따르지 않고 그 주소에서 읽고, 그 읽기가 얻은 커밋으로만 판정한다. 그 사이 다른
    조회가 추적 참조를 바꿔도 답은 같다. timeout은 판정까지 모두 합친 한도다.
    """
    until = time.monotonic() + timeout
    try:
        if not _OBJECT.fullmatch(commit):
            return None
        tip = _tip(checkout, branch, timeout, until, address)
        if not tip:
            return False
        code = run(checkout, "cat-file", "-e", commit, until=until)[0]
        if code not in (0, 1):
            return None
        # 브랜치를 모두 받아 왔으므로 그래도 없는 커밋(1)은 원격에도 없다.
        if code == 0 and ancestor(checkout, commit, tip, until=until):
            return True
        # 얕은 사본은 과거가 잘려 있어 없다고 말할 수 없다.
        shallow = line(checkout, "rev-parse", "--is-shallow-repository", until=until)
        return False if shallow == "false" else None
    except Exception:
        return None


def source(checkout: str) -> str | None:
    """원격에서 읽는 곳의 지금 주소. 여럿이면 git이 읽는 첫 주소이고, 모르면 None. 원격은 읽지 않는다.

    git이 주소 바꾸기 규칙까지 적용한 글자 그대로다. 주소에는 인증 정보가 들어 있을 수 있으니 응답·DB·로그에 넣지 않는다.
    남기거나 견줄 때는 fingerprint를 쓴다.
    """
    try:
        return line(checkout, "remote", "get-url", REMOTE) or None
    except Exception:
        return None


def destination(checkout: str) -> str | None:
    """원격에서 읽는 곳과 보내는 곳이 같은 저장소 하나면 그 주소(source). 다르거나 여럿이거나 판정하지 못하면 None."""
    address = source(checkout)
    try:
        return address if address and line(checkout, "remote", "get-url", "--push", "--all", REMOTE) == address else None
    except Exception:
        return None


def fingerprint(address) -> str | None:
    """주소의 지문. 글자 그대로의 SHA-256이라 같은 저장소라도 표기가 다르면 다르다. 주소가 없거나 글이 아니면 None."""
    if not isinstance(address, str) or not address:
        return None
    return hashlib.sha256(address.encode("utf-8", "surrogatepass")).hexdigest()


def _only(checkout: str, address: str, until: float | None) -> tuple[str, dict[str, str]]:
    """그 주소만 읽는, 명령 하나만의 원격 (이름, 더할 환경). origin의 주소만 바꾸고 나머지 설정(프록시, 부분 복제 등)은 따른다.

    주소 자리에는 임의로 지은 이름을 적고 그 이름을 주소로 바꾸는 규칙을 둔다. git은 바꾸기 규칙을 한 번만 적용하므로 사용자의
    규칙이 확인한 주소에 다시 걸리지 않는다. 주소는 명령의 인자(다른 프로그램이 볼 수 있다)에 넣지 않는다.
    """
    name = f"hejo-read-{secrets.token_hex(16)}"
    code, found, _ = run(checkout, "config", "-z", "--get-regexp", rf"^remote\.{REMOTE}\.[^.]+$", until=until)
    if code not in (0, 1):                             # 1은 맞는 설정이 없음
        raise Failed
    settings = [(f"url.{address}.insteadOf", name), (f"remote.{name}.url", name)]
    for entry in os.fsdecode(found).split("\0")[:-1]:
        key, given, value = entry.partition("\n")
        option = key.rpartition(".")[2]
        if option not in ("url", "pushurl"):
            settings.append((f"remote.{name}.{option}", value if given else "true"))      # 값이 없는 설정은 참이다
    env = {"GIT_CONFIG_COUNT": str(len(settings))}
    for i, (key, value) in enumerate(settings):
        env.update({f"GIT_CONFIG_KEY_{i}": key, f"GIT_CONFIG_VALUE_{i}": value})
    return name, env


def _tip(checkout: str, branch: str, timeout: float, until: float | None = None, address: str | None = None) -> str:
    """원격 브랜치를 읽어 추적 참조를 맞추고 그 커밋을 준다. 원격에 브랜치가 없으면 빈 문자열이다. address를 주면 그 주소만 읽고, 주는
    커밋도 그 읽기가 얻은 것이다."""
    if not os.path.isabs(checkout) or not _BRANCH.fullmatch(branch) or ".." in branch:
        raise Failed
    # 사본이 저장소가 아니면 git은 상위 폴더의 저장소를 찾는다. 그 저장소를 건드리지 않게 최상위인지 본다.
    if not os.path.samefile(line(checkout, "rev-parse", "--show-toplevel", until=until), checkout):
        raise Failed
    source, tracking = f"refs/heads/{branch}", f"refs/remotes/{REMOTE}/{branch}"
    name, env, refs = REMOTE, {}, [tracking]
    if address is not None:
        # 추적 참조는 가져온 뒤에도 다른 조회(다른 작업의 푸시 검사, 사용자의 fetch)가 다른 저장소의 커밋으로 바꿀 수 있다. 그래서 이
        # 읽기만 쓰는 참조에도 받아 그것을 본다. 추적 참조도 맞추는 것은 감시가 이 읽기 하나로 푸시 검사까지 하기 때문이다.
        name, env = _only(checkout, address, until)
        refs.append(f"{_READS}{int(time.time())}-{secrets.token_hex(16)}")
    try:
        # 앞의 +는 원격 추적 참조와 이 읽기의 참조에만 걸린다(원격 기록이 다시 쓰였으면 갈라짐으로 판정하려고). 빈 refmap은
        # 사본의 fetch 설정이 다른 참조(로컬 브랜치 포함)를 함께 고치지 못하게 한다.
        code, _, err = run(checkout, "fetch", "--quiet", "--no-tags", "--no-prune", "--no-recurse-submodules",
                           "--no-write-fetch-head", "--no-auto-maintenance", "--refmap=", name,
                           *(f"+{source}:{ref}" for ref in refs), timeout=timeout, until=until, env=env)
        if code == 0:
            return commit_of(checkout, refs[-1], until=until)
    finally:
        if address is not None:
            _drop(checkout, refs[-1])
    if f"fatal: couldn't find remote ref {source}".encode() not in err.splitlines():
        raise Failed
    # 낡은 추적 참조를 남기면 푸시 검사가 없어진 브랜치를 지금의 원격으로 읽는다.
    out(checkout, "update-ref", "-d", tracking, until=until)
    return ""


def _drop(checkout: str, own: str) -> None:
    """정한 주소에서 읽으려고 만든 참조를 지운다. 서버가 읽는 도중에 죽어 남은 것(이름에 적은 때로 안다)도 함께 지운다. 읽기의 한도와
    따로 돌고, 지우지 못해도 읽은 결과는 그대로다. 남은 것은 한참 뒤의 읽기가 지운다."""
    try:
        for ref in line(checkout, "for-each-ref", "--format=%(refname)", _READS).splitlines():
            made = ref.removeprefix(_READS).partition("-")[0]
            if ref == own or made.isdecimal() and time.time() - int(made) > _LEFT_AFTER:
                run(checkout, "update-ref", "-d", ref)
    except Exception:
        pass


def ancestor(checkout: str, older: str, newer: str, **limits) -> bool:
    code = run(checkout, "merge-base", "--is-ancestor", older, newer, **limits)[0]
    if code not in (0, 1):
        raise Failed
    return code == 0


def commit_of(checkout: str, ref: str, **limits) -> str:
    value = line(checkout, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}", **limits)
    if not _OBJECT.fullmatch(value):
        raise Failed
    return value


def line(checkout: str, *args: str, **limits) -> str:
    return os.fsdecode(out(checkout, *args, **limits).removesuffix(b"\n"))


def out(checkout: str, *args: str, **limits) -> bytes:
    code, output, _ = run(checkout, *args, **limits)
    if code != 0:
        raise Failed
    return output


def _env() -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_") and k != "SSH_ASKPASS"}
    env.update(GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0", GIT_NO_REPLACE_OBJECTS="1", GIT_ASKPASS="",
               SSH_ASKPASS_REQUIRE="never", LC_ALL="C")
    return env


def run(checkout: str, *args: str, timeout: float = LOCAL_TIMEOUT, until: float | None = None,
        stop: bool = True, env: dict[str, str] | None = None) -> tuple[int, bytes, bytes]:
    """git 하나를 돌려 (종료 코드, 출력, 오류 출력)을 준다. 한도(timeout, 또는 시각 until)를 넘으면 TimeoutExpired.
    env는 이 명령의 환경에만 더할 값이다.

    새 세션에서 돌려 ssh가 터미널에 암호를 묻지 못하게 하고, 한도를 넘기면 전송 도우미까지 함께 멈춘다.
    `stop=False`(fast-forward)는 한도를 넘겨도 죽이지 않는다. 파일을 쓰는 도중에 죽이면 사본이 반쯤 바뀐 채
    남기 때문이다. 출력을 파이프가 아니라 파일로 받아 기다리기를 그만둬도 git이 끝까지 간다.
    """
    if until is not None:
        timeout = min(timeout, max(0.0, until - time.monotonic()))
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as err:
        process = subprocess.Popen(["git", *_CONFIG, "-C", checkout, *args], env={**_env(), **(env or {})},
                                   stdin=subprocess.DEVNULL, stdout=output, stderr=err, start_new_session=True)
        try:
            code = process.wait(timeout)
        except BaseException:
            if stop:
                _stop(process)
            raise
        output.seek(0)
        err.seek(0)
        return code, output.read(), err.read()


def _stop(process: subprocess.Popen) -> None:
    for number in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, number)
        except OSError:
            pass
        try:
            process.wait(_STOP_GRACE)
            return
        except subprocess.TimeoutExpired:
            continue
