#!/usr/bin/env python3
"""맥 앱의 음성 통화 코드를 웹앱으로 옮긴다. 원본은 맥 쪽 하나이고 웹앱의 사본은 손으로 고치지 않는다.

    python3 -I scripts/webapp/sync_voice.py           사본을 원본에 맞춘다
    python3 -I scripts/webapp/sync_voice.py --check   아무것도 쓰지 않고 어긋난 곳을 알린다

웹앱의 정적 검사는 주석에서도 외부 주소와 금지 낱말을 찾으므로 줄 전체가 주석인 곳의 글자만 바꾼다.
같은 글자가 코드에 있으면 고치지 않고 멈춘다. 표준 라이브러리만 쓴다.
종료 코드: 0 같음 또는 옮김, 1 어긋남, 2 옮길 수 없음.
"""

from __future__ import annotations

import html
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "apps/macos/HejoApp/Sources/HejoApp/Resources/Voice"
TARGET = ROOT / "plugin/dashboard/webapp/js/voice"

# 맥의 숨은 웹 보기에만 맞는 파일. 웹앱에서는 engine.js가 그 일을 한다.
NOT_COPIED = {"bridge.js", "call.html"}
# 이 폴더는 통째로 사본이다. TARGET 바로 아래에는 웹앱이 직접 쓴 모듈도 있다.
COPIED_FOLDERS = ("hermes", "shim")
NOTICE = "hermes/NOTICE.txt"

SCHEME = re.compile(r"\b(?:https?|wss?|ftp)://", re.IGNORECASE)
WORDS = {"WebSocket": "web socket", "NOTICE.txt": "NOTICE.html"}
WORD = re.compile("|".join(rf"\b{re.escape(word)}\b" for word in WORDS))


class CannotCopy(Exception):
    pass


def reworded(line: str) -> str:
    return WORD.sub(lambda found: WORDS[found[0]], SCHEME.sub("", line))


def script(name: str, text: str) -> str:
    lines, in_block = [], False
    for number, line in enumerate(text.split("\n"), 1):
        bare = line.strip()
        in_block = in_block or bare.startswith("/*")
        end = bare.find("*/") if in_block else -1
        is_comment = bare.startswith("//") or (in_block and end in (-1, len(bare) - 2))
        in_block = in_block and end == -1
        changed = reworded(line)
        if changed != line and not is_comment:
            raise CannotCopy(f"{name}:{number}: 웹앱에 둘 수 없는 글자가 코드에 있다")
        lines.append(changed)
    return "\n".join(lines)


def notice(text: str) -> str:
    """Hermes는 .txt를 내주지 않는다. 저작권 표시와 사용 조건은 글자 그대로 둔다."""
    body = html.escape(reworded(text), quote=False)
    return ('<!doctype html>\n<html lang="ko">\n<meta charset="utf-8">\n<title>Hermes Agent 고지</title>\n'
            f"<pre>\n{body}</pre>\n</html>\n")


def copies(source: Path) -> dict[str, str]:
    """사본의 이름과 내용. 모르는 원본이 생기면 조용히 빠뜨리지 않고 멈춘다."""
    made = {}
    for path in sorted(p for p in source.rglob("*") if p.is_file() and not p.name.startswith(".")):
        name = path.relative_to(source).as_posix()
        if name in NOT_COPIED:
            continue
        text = path.read_bytes().decode("utf-8")
        if name == NOTICE:
            made["hermes/NOTICE.html"] = notice(text)
        elif path.suffix == ".js":
            made[name] = script(name, text)
        else:
            raise CannotCopy(f"{name}: 옮기는 법을 모르는 파일이다")
    if not {"controller.js", "korean.js", "hermes/NOTICE.html"} <= made.keys():
        raise CannotCopy(f"{source}: 음성 원본이 없다")
    return made


def leftovers(made: dict[str, str], target: Path) -> list[str]:
    found = (p.relative_to(target).as_posix() for folder in COPIED_FOLDERS for p in (target / folder).rglob("*") if p.is_file())
    return sorted(name for name in found if name not in made and not Path(name).name.startswith("."))


def problems(source: Path, target: Path) -> list[str]:
    made, found = copies(source), []
    for name, text in made.items():
        path = target / name
        if not path.is_file():
            found.append(f"{name}: 사본이 없다")
            continue
        current = path.read_bytes().decode("utf-8", "replace")
        if current != text:
            pairs = enumerate(zip(current.split("\n") + [None], text.split("\n") + [None]), 1)
            found.append(f"{name}:{next(number for number, (a, b) in pairs if a != b)}: 원본과 다르다")
    return found + [f"{name}: 원본에 없는 파일이다" for name in leftovers(made, target)]


def sync(source: Path, target: Path) -> int:
    made = copies(source)
    for name, text in made.items():
        path = target / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode("utf-8"))
    for name in leftovers(made, target):
        (target / name).unlink()
    return len(made)


def main(arguments: list[str]) -> int:
    if arguments not in ([], ["--check"]):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        if not arguments:
            print(f"음성 사본 {sync(SOURCE, TARGET)}개를 맞췄다")
            return 0
        found = problems(SOURCE, TARGET)
    except CannotCopy as reason:
        print(reason, file=sys.stderr)
        return 2
    print("\n".join(found) if found else "음성 사본이 원본과 같다")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
