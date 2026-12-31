"""웹앱 정적 검사: 로그인 없이 누구나 읽는 파일에 금지 API·외부 주소·개인 값이 없고, 참조가 모두 이어진다."""

from __future__ import annotations

import json
import re
import struct
from html.parser import HTMLParser
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1] / "dashboard" / "webapp"
FILES = sorted(p for p in ROOT.rglob("*") if p.is_file())
SOURCES = [p for p in FILES if p.suffix not in {".png", ".webp"}]
SCRIPTS = [p for p in SOURCES if p.suffix == ".js"]
CSP = ("default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; "
       "manifest-src 'self'; base-uri 'none'; form-action 'none'")

# 주석도 같은 글자로 찾는다. 웹앱은 이 이름들을 설명으로도 쓰지 않는다.
FORBIDDEN = {
    "HTML로 해석하는 삽입": r"innerHTML|outerHTML|insertAdjacentHTML|setHTMLUnsafe|createContextualFragment|DOMParser|srcdoc|document\s*\.\s*write",
    "문자열 실행": r"\beval\b|\bnew\s+Function\b|\bFunction\s*\(|set(?:Timeout|Interval)\s*\(\s*['\"`]|javascript:\s*[\w(]",
    "브라우저 저장소": r"localStorage|sessionStorage|indexedDB|\bcaches\b|CacheStorage|navigator\s*\.\s*storage",
    "쿠키·로그": r"\bdocument\s*\.\s*cookie\b|cookieStore|\bconsole\s*\.",
    "style 속성": r"\.style\s*\.\s*(?!setProperty\b|removeProperty\b|getPropertyValue\b)\w+|setAttribute\(\s*['\"]style|cssText",
    "그 밖의 전송 길": r"sendBeacon|\bWebSocket\b|\bEventSource\b|\bimportScripts\b|@import",
    # 이 파일을 바꿀 수 있는 프로그램이 관리자 권한으로 돌 명령까지 바꾸지 못하게, 등록 명령은 맥 앱만 만든다(계약 1.13절 11번).
    "관리자 명령": r"\bsudo\b|/private/var|/var/db|hejo-studio/|\bch(?:own|mod|grp)\b|\binstall\s+-",
}
EXTERNAL = re.compile(r"\b(?:https?|wss?|ftp):/{2}|(?:['\"`(=]\s*)/{2}[\w\[]", re.IGNORECASE)
PRIVATE = re.compile(
    r"/(?:Users|home)/\w|\.ts\.net\b|(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])|[\w.+-]+@[\w-]+\.[A-Za-z]{2,}"
    r"|\b(?:tok|pw|proj|topic|msg|dlv|pnd|sess)_[0-9a-f]{12}\b")


def rel(path: Path) -> str:
    return str(path.relative_to(ROOT))


def hits(pattern: str | re.Pattern[str]) -> list[str]:
    return [f"{rel(path)}:{number}: {line.strip()[:120]}" for path in SOURCES
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1) if re.search(pattern, line)]


class Tags(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.tags: list[tuple[str, dict[str, str | None]]] = []
        self.inline: list[str] = []

    def handle_starttag(self, tag, attrs):
        self.tags.append((tag, dict(attrs)))

    def handle_data(self, data):
        if self.tags and self.tags[-1][0] in ("script", "style") and data.strip():
            self.inline.append(data)


@pytest.fixture(scope="module")
def index() -> Tags:
    parser = Tags()
    parser.feed((ROOT / "index.html").read_text(encoding="utf-8"))
    return parser


@pytest.mark.parametrize("kind", FORBIDDEN)
def test_forbidden_names_are_absent(kind):
    assert SCRIPTS, "검사할 스크립트가 없다"
    if kind == "브라우저 저장소":
        # 계약 1.13절 4항의 정확한 세 호출만 제외하고 같은 줄의 다른 접근도 검사한다.
        allowed = (
            "window.localStorage.getItem('hejo.headTopic')",
            "window.localStorage.setItem('hejo.headTopic', digest)",
            "window.localStorage.removeItem('hejo.headTopic')",
        )
        for path in SOURCES:
            source = path.read_text(encoding="utf-8")
            if rel(path) == "js/session.js":
                for call in allowed:
                    assert source.count(call) == 1
                    source = source.replace(call, "")
            assert not re.search(FORBIDDEN[kind], source), rel(path)
    else:
        assert hits(FORBIDDEN[kind]) == []


def test_xhr_is_used_only_by_the_event_stream():
    """사파리 엔진의 fetch 스트림 지연을 피하는 파일 하나만 예외다(이유는 js/xhr.js)."""
    assert {line.partition(":")[0] for line in hits(r"XMLHttpRequest")} == {"js/xhr.js"}


def test_the_service_worker_only_shows_notifications():
    """알림 등록은 js/push.js 하나, 워커는 표시와 누름만 한다(계약 1.13절). 저장소·외부 주소는 위의 공통 검사가 본다."""
    assert {line.partition(":")[0] for line in hits(r"serviceWorker")} <= {"js/push.js"}
    worker = (ROOT / "sw.js").read_text(encoding="utf-8")
    events = set(re.findall(r"addEventListener\(\s*['\"](\w+)", worker))
    assert {"push", "notificationclick"} <= events <= {"push", "notificationclick", "install", "activate", "message"}
    assert not re.search(r"\bfetch\b|\bonfetch\b|respondWith|XMLHttpRequest|\bimport\b", worker)


def test_no_external_address():
    assert hits(EXTERNAL) == []


def test_no_private_value():
    assert hits(PRIVATE) == []


def test_every_file_type_is_served_by_hermes():
    """Hermes가 문서로 약속한 확장자 중 이 앱이 쓰는 것. `.webmanifest` 등은 404가 된다."""
    assert [rel(p) for p in FILES if p.suffix not in {".html", ".js", ".css", ".json", ".png", ".svg", ".webp"}] == []
    assert [rel(p) for p in FILES if p.suffix == ".webp" and not rel(p).startswith("office/")] == []


def test_index_has_the_fixed_policy_and_nothing_inline(index):
    policies = [a["content"] for tag, a in index.tags if tag == "meta" and (a.get("http-equiv") or "").lower() == "content-security-policy"]
    assert policies == [CSP]
    assert index.inline == []
    assert [a for tag, a in index.tags if tag == "script" and not a.get("src")] == []
    assert [tag for tag, a in index.tags if tag == "style" or "style" in a or any(name.startswith("on") for name in a)] == []


def test_the_home_screen_name_ends_with_a_period(index):
    """홈 화면 이름은 마침표까지 'HEJO.'다. 아이폰은 index.html을, 다른 기기는 manifest를 읽는다."""
    manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["name"] == manifest["short_name"] == "HEJO."
    assert '<meta name="apple-mobile-web-app-title" content="HEJO.">' in (ROOT / "index.html").read_text(encoding="utf-8")


def test_index_and_manifest_references_exist(index):
    linked = [a.get("src") or a.get("href") for _, a in index.tags if a.get("src") or a.get("href")]
    manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
    linked += [icon["src"] for icon in manifest["icons"]]
    assert "./manifest.json" in linked and "./js/main.js" in linked
    for name in linked:
        target = (ROOT / name).resolve()
        assert target.is_relative_to(ROOT) and target.is_file(), name
    # 시작 주소와 범위는 하위 경로 프록시에서도 맞도록 manifest 기준 상대 경로다.
    assert (ROOT / manifest["start_url"].partition("?")[0]).resolve() in (ROOT, ROOT / "index.html")
    assert not manifest["start_url"].startswith("/") and not manifest.get("scope", ".").startswith("/")


def test_manifest_icon_sizes_match_the_images():
    manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["icons"]
    for icon in manifest["icons"]:
        data = (ROOT / icon["src"]).read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n" and icon["type"] == "image/png", icon["src"]
        width, height = struct.unpack(">II", data[16:24])
        assert f"{width}x{height}" in icon["sizes"].split(), icon["src"]


def test_every_import_points_to_a_file_in_the_app():
    pattern = re.compile(r"(?:(?<!['\"\w-])from\s*|\bimport\s*\(?\s*)(['\"])([^'\"]+)\1")
    seen = 0
    for path in SCRIPTS:
        for _, name in pattern.findall(path.read_text(encoding="utf-8")):
            seen += 1
            target = (path.parent / name).resolve()
            assert name.startswith("."), f"{rel(path)}: {name}"
            assert target.is_relative_to(ROOT) and target.is_file(), f"{rel(path)}: {name}"
    assert seen > 0


def imports(path: Path, *, dynamic: bool) -> set[Path]:
    pattern = r"(?:(?<!['\"\w-])from\s*|\bimport\s*\(?\s*)(['\"])([^'\"]+)\1" if dynamic else r"(?:(?<!['\"\w-])from\s*|\bimport\s+)(['\"])([^'\"]+)\1"
    return {(path.parent / name).resolve() for _, name in re.findall(pattern, path.read_text(encoding="utf-8"))}


def test_the_first_screen_modules_are_preloaded(index):
    """목록이 빠지면 모듈을 한 단계씩 차례로 받아 첫 화면이 늦고, 남으면 쓰지 않는 파일을 받는다."""
    needed, queue = set(), [ROOT / "js" / "main.js"]
    while queue:
        for target in imports(queue.pop(), dynamic=False) - needed:
            needed.add(target)
            queue.append(target)
    listed = [a["href"] for tag, a in index.tags if tag == "link" and a.get("rel") == "modulepreload"]
    assert sorted(listed) == sorted(f"./{rel(path)}" for path in needed)


def test_icons_are_plain_drawings_with_unique_names(index):
    start = index.tags.index(("template", {"id": "icons"}))
    drawings = [(tag, a) for tag, a in index.tags[start + 1:] if tag != "noscript"]
    names = [a["data-icon"] for tag, a in drawings if tag == "svg"]
    assert names and len(names) == len(set(names))
    assert {tag for tag, _ in drawings} <= {"svg", "path"}
    used = {name for path in SCRIPTS for name in re.findall(r"\bicon\(\s*'([\w-]+)'\s*\)", path.read_text(encoding="utf-8"))}
    assert used <= set(names)


def expression(text: str, start: int) -> str:
    """`testid:` 뒤의 값 식. 같은 깊이의 쉼표나 닫는 괄호에서 끝난다."""
    depth, quote = 0, None
    for at in range(start, len(text)):
        char = text[at]
        if quote:
            quote = None if char == quote else quote
        elif char in "'\"`":
            quote = char
        elif char in "([{":
            depth += 1
        elif char in ")]}" or char == ",":
            if depth == 0:
                return text[start:at]
            depth -= char != ","
    return text[start:]


def test_every_test_id_is_in_the_shared_list():
    """시험용 이름의 원본은 tests/webapp/testids.json이다. 화면에서 사라지거나 새로 생긴 이름을 시험이 모르고 지나치지 않게 한다."""
    known = set(json.loads((Path(__file__).parent / "webapp" / "testids.json").read_text(encoding="utf-8")))
    used = set()
    for path in SCRIPTS:
        text = path.read_text(encoding="utf-8")
        for found in re.finditer(r"\btestid:\s*", text):
            value = re.sub(r"[!=]==?\s*'[^']*'", "", expression(text, found.end()))  # 고르는 조건에 든 글자는 이름이 아니다
            names = re.findall(r"['\"`]([^'\"`]+)['\"`]", value)
            assert names, f"{rel(path)}: testid에는 이름을 글자 그대로 적는다"
            used |= {re.sub(r"\$\{[^}]*\}", "*", name) for name in names}
    assert used == known, f"목록에 없음 {sorted(used - known)}, 화면에 없음 {sorted(known - used)}"


@pytest.mark.parametrize("line", [
    "node.innerHTML = text", "eval(text)", "localStorage.setItem('a', 'b')", "document.cookie", "console.log(1)",
    "node.style.color = 'red'", "new EventSource(url)", "`sudo tee ${path}`", "'/private/var/db/hejo-studio/' + uid",
])
def test_the_forbidden_patterns_catch_real_uses(line):
    assert any(re.search(pattern, line) for pattern in FORBIDDEN.values())


@pytest.mark.parametrize("line", ['fetch("https:' + '//example.com")', "url(/" + "/example.com/a.png)", "'/" + "/example.com'"])
def test_the_external_pattern_catches_real_uses(line):
    assert EXTERNAL.search(line)
