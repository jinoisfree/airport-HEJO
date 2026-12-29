"""팀장의 전문 읽기 material(docs/changes/lead-review/handoff.md 3절 B, 5절 AC-1~AC-4d, 5-2의 K-15 ④).

임시 git 저장소와 실제 `git`, 가짜 Paseo 서버만 쓴다. 비밀 값은 모두 가짜이고 조각을 이어 만든다.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import subprocess
import sys
from dataclasses import replace
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parent / "paseo"))

from paseo_fake_daemon import FakeDaemon  # noqa: E402

from hejo_app.studio.development import git as reader  # noqa: E402
from hejo_app.studio.development import material as mod  # noqa: E402
from hejo_app.studio.development.material import (CHUNK, KINDS, Denied, Material, OtherPlan, Sources, note,  # noqa: E402
                                                  plan_names, reached)
from hejo_app.studio.paseo import PaseoConnector  # noqa: E402

IDENTITY = ("-c", "user.name=Test", "-c", "user.email=user@example.com", "-c", "init.defaultBranch=main",
            "-c", "commit.gpgsign=false", "-c", "core.quotePath=false")
MASK = "[가림]"
PLAN = "docs/changes/now/handoff.md"
TOPIC = "topic_lead"

# 가짜 비밀 값과 개인 자리(개인정보 검사에 걸리지 않게 조립한다)
FAKE_GH = "gh" + "p_" + "EXAMPLE" + "c3" * 16
FAKE_SK = "sk" + "-" + "EXAMPLE" + "Q9" * 14
FAKE_BEARER = "EXAMPLE" + "x7" * 14
FAKE_CARD = "-".join(("4111", "1111", "1111", "1111"))
FAKE_HASH = "deadbeef" * 5
FAKE_PEM = "\n".join(("-----BEGIN " + "PRIVATE KEY-----", "MIIEXAMPLE" + "aB3" * 18, "c2hvcnQ=",
                      "-----END " + "PRIVATE KEY-----"))
HOME_PLACE = "/" + "Users/sample/work/a.txt"
REPO_PLACE = "https://git.example.com/team/tool.git"


def git(cwd, *args, raw=False):
    done = subprocess.run(["git", *IDENTITY, "-C", str(cwd), *args], check=True, capture_output=True,
                          env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"})
    return done.stdout if raw else done.stdout.decode().strip()


def write(repo, files):
    for name, content in files.items():
        path = Path(repo) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content if isinstance(content, bytes) else content.encode())


def commit(repo, files=None, message="change"):
    write(repo, files or {})
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "--allow-empty", "-m", message)
    return git(repo, "rev-parse", "HEAD")


def long_text(title, chars):
    """줄 길이가 고르지 않은 긴 글. 절 제목과 빈 줄이 섞여 있다."""
    rows, size, i = [f"# {title}"], 0, 0
    while size < chars:
        i += 1
        row = f"## {i}. 절" if i % 40 == 0 else "" if i % 7 == 0 else f"{title} {i}째 줄 " + "가나다라 " * (i % 23)
        rows.append(row)
        size += len(row) + 1
    return "\n".join(rows) + "\n끝줄(줄바꿈 없음)"


ARCH = long_text("구조 문서", 50000)
BASE_FILES = {
    "docs/ARCHITECTURE.md": ARCH,
    "docs/api-contract.md": "# 계약\n\n## 상태\n`GET /api/status`와 `/studio/approvals`\n",
    "docs/changes/old/handoff.md": "# 옛 계획\n\n## 교훈\n지난표식\n",
    "docs/changes/old/plan-review.md": "# 옛 검증\n지난표식\n",
    "docs/changes/old/notes.md": "정해 두지 않은 문서 숨은표식\n",
    "plugin/app.py": "import os\n\n\ndef first():\n    return 1\n\n\ndef second():\n    token = name\n    return '코드표식'\n",
    "apps/View.swift": "struct View {\n    func body() {}\n}\n",
    "web/a b 한글.js": "function 시작() {}\n",
}


@pytest.fixture
def repo(tmp_path):
    root = tmp_path / "work"
    root.mkdir()
    git(tmp_path, "init", "-q", str(root))
    commit(root, BASE_FILES, "base")
    return root


def talk_row(seq, text, author="user", topic=TOPIC):
    return {"topic": topic, "id": f"msg_{topic}_{seq}", "seq": seq, "author": author, "text": text,
            "at": "2026-12-29T00:00:00Z"}


def record_item(seq, text, kind="assistant_message", actor="parent"):
    return {"seq": seq, "kind": kind, "actor": actor, "text": text, "at": "2026-12-29T00:00:00Z", "origin": None}


def sources(repo, **changes):
    values = dict(public=True, checkout=str(repo), commit=git(repo, "rev-parse", "HEAD"), topic=TOPIC, talk=lambda: [])
    values.update(changes)
    return Sources(**values)


def rows(text):
    """목록·찾기의 줄 → 칸 목록(번호가 있는 줄만)."""
    return [r.split(" | ") for r in text.split("\n") if re.match(r"[dprxct][0-9a-f]{10} \| ", r)]


def listed(material, letters="dprct"):
    """목록 전체(이어서 끝까지)의 {이름: 번호}와 글. 바뀐 부분(x)은 코드와 이름이 같아 따로 고른다."""
    text, value = [], None
    while True:
        body = material.list(value).body
        text.append(body["text"])
        value = body.get("next")
        if value is None:
            break
    whole = "\n".join(text)
    return {r[1]: r[0] for r in rows(whole) if r[0][0] in letters}, whole


def number(material, name):
    names, _ = listed(material)
    return next(n for label, n in names.items() if name in label)


def read_all(material, document, start=None):
    """이어 읽은 조각들과 가린 곳의 수."""
    pieces, masked = [], 0
    while True:
        body = material.read(document, start).body
        assert len(body["text"]) <= CHUNK
        pieces.append(body["text"])
        masked += body["masked"]
        start = body.get("next")
        if start is None:
            return pieces, masked


def find_all(material, word, **narrow):
    """이어 찾은 줄들과 쪽마다의 수."""
    found, pages, value, total = [], [], None, None
    while True:
        body = material.find(word, next=value, **narrow).body
        page = rows(body["text"])
        found += page
        pages.append(len(page))
        assert total in (None, body["total"])
        total = body["total"]
        value = body.get("next")
        if value is None:
            assert len(found) == total
            return found, pages


def denied(call, *args, **kwargs):
    with pytest.raises(Denied) as caught:
        call(*args, **kwargs)
    return caught.value.code, caught.value.message


NOT_FOUND = ("not_found", "찾을 수 없습니다.")
RESTART = ("restart", "바뀌었으니 목록부터 다시 읽으세요.")


# ---- AC-1: 이어 읽으면 원래 글과 같다 ----

def test_ac1_architecture_reads_back_exactly(repo):
    material = Material(sources(repo))
    pieces, masked = read_all(material, number(material, "docs/ARCHITECTURE.md"))
    assert len(ARCH) > 2 * CHUNK and len(pieces) >= 3 and masked == 0
    assert "".join(pieces) == ARCH
    assert all(p.endswith("\n") for p in pieces[:-1])                    # 줄 끝까지


def test_ac1_plan_and_talk_over_40000_chars(repo):
    plan, said = long_text("계획", 42000), long_text("원문", 43000)
    write(repo, {PLAN: plan})
    material = Material(sources(repo, plans=(PLAN,), talk=lambda: [talk_row(1, said)]))
    for name, text in (("이 개발의 계획", plan), ("팀장 대화 #1", said)):
        pieces, masked = read_all(material, number(material, name))
        assert "".join(pieces) == text and masked == 0 and len(text) > 40000


def test_ac1_one_line_longer_than_a_chunk_loses_nothing(repo):
    """한 줄이 한 조각보다 길면 그 자리에서 나누고 이어 준다."""
    said = "앞줄\n" + "긴줄" * 24000 + "\n뒷줄"
    material = Material(sources(repo, talk=lambda: [talk_row(1, said)]))
    pieces, _ = read_all(material, number(material, "팀장 대화 #1"))
    assert "".join(pieces) == said and len(pieces) == 4


def test_ac1_basis_is_on_every_answer(repo):
    write(repo, {PLAN: "# 계획\n본문\n"})
    base = git(repo, "rev-parse", "HEAD")
    material = Material(sources(repo, plans=(PLAN,)))
    assert material.list().body["basis"] == base and material.find("본문").body["basis"] == base
    assert material.read(number(material, "docs/ARCHITECTURE.md")).body["basis"] == base
    basis = material.read(number(material, PLAN)).body["basis"]
    assert re.fullmatch(r"[0-9a-f]{16}", basis) and not base.startswith(basis)     # 커밋 전 문서는 내용 해시


def test_ac1_numbers_survive_a_new_instance(repo):
    assert listed(Material(sources(repo)))[0] == listed(Material(sources(repo)))[0]


# ---- AC-1c: 남길 것과 가릴 것 ----

KEEP = "기준은 `/api/status`와 /studio/approvals, `/api/plugins/hejo_app/v1/topics/{topic_id}`이고 칸은 work_commit이다."
SECRETS = f"토큰 {FAKE_GH}\n키 {FAKE_SK}\nAuthorization: Bearer {FAKE_BEARER}\n카드 {FAKE_CARD}\n{FAKE_PEM}\n해시 {FAKE_HASH}\n"
HIDDEN = (FAKE_GH, FAKE_SK, FAKE_BEARER, FAKE_CARD, FAKE_HASH, "aB3aB3", "c2hvcnQ=")


def open_text(real):
    return f"# 올리지 않은 글\n{KEEP}\n커밋 {real}\n{SECRETS}집 {HOME_PLACE} 와 ~/HEJO/b.txt\n저장소 {REPO_PLACE}\n끝\n"


def test_ac1c_unpublished_text_keeps_api_paths_and_masks_private(repo):
    """계획·원문·보고: API 경로와 실제 커밋은 남고 비밀 값·집 폴더·저장소 주소는 가려진다."""
    real = git(repo, "rev-parse", "HEAD")
    text = open_text(real)
    write(repo, {PLAN: text})
    material = Material(sources(repo, plans=(PLAN,), talk=lambda: [talk_row(1, text)], record=lambda: [record_item(1, text)],
                                checks=lambda: [{"name": "pytest", "log": f"{HOME_PLACE} {FAKE_GH}"}]))
    for name in ("이 개발의 계획", "팀장 대화 #1", "세션의 지시와 보고"):
        pieces, masked = read_all(material, number(material, name))
        got = "".join(pieces)
        assert KEEP in got and f"커밋 {real}" in got and got.rstrip().endswith("끝")
        for value in (*HIDDEN, "sample", "~/HEJO", "git.example.com"):
            assert value not in got, (name, value)
        assert masked == 9 == got.count(MASK)                          # 비밀 값 여섯, 집 둘, 저장소 하나
    got = "".join(read_all(material, number(material, "세션의 시험 기록"))[0])
    assert "pytest" in got and FAKE_GH not in got and "sample" not in got


def test_ac1c_whole_value_api_path_stays(repo):
    """값 전체가 API 경로여도, 값의 자리("키: …")에 있어도 남는다."""
    text = "/studio/approvals\n키: /api/status\n"
    material = Material(sources(repo, talk=lambda: [talk_row(1, text)]))
    assert "".join(read_all(material, number(material, "팀장 대화 #1"))[0]) == text


def test_ac1c_published_commit_is_masked_too(repo):
    """이미 커밋된 문서와 코드의 가짜 토큰도 가린다. 평범한 `token = 이름` 줄과 실제 커밋 해시는 남는다."""
    real = git(repo, "rev-parse", "HEAD")
    code = f"token = name\nsecret = load(key)\nPASSWORD = config.password\nVALUE = '{FAKE_GH}'\n" \
           f"HEAD = 'Bearer {FAKE_BEARER}'\nKEY = '''{FAKE_PEM}'''\nCARD = '{FAKE_CARD}'\nWHEN = 1735430400000\nAFTER = 1\n"
    commit(repo, {"docs/ARCHITECTURE.md": f"# 구조\n커밋 {real}\n{SECRETS}{KEEP}\n", "plugin/config.py": code})
    material = Material(sources(repo))
    got = "".join(read_all(material, number(material, "docs/ARCHITECTURE.md"))[0])
    assert real in got and KEEP in got and not any(v in got for v in HIDDEN)
    [hit], _ = find_all(material, "secret = load", kind="code")
    pieces, masked = read_all(material, hit[0])
    got = "".join(pieces)
    for line in ("token = name\n", "secret = load(key)\n", "PASSWORD = config.password\n", "WHEN = 1735430400000\n", "AFTER = 1\n"):
        assert line in got
    assert masked == 4 and not any(v in got for v in HIDDEN)
    assert got.count("\n") == code.count("\n")                         # 가려도 줄 번호가 어긋나지 않는다


def test_ac1c_mask_count_ignores_the_literal_marker(repo):
    text = f"원래 글에 있던 {MASK} 둘 {MASK}\n값 {FAKE_GH}\n"
    material = Material(sources(repo, talk=lambda: [talk_row(1, text)]))
    pieces, masked = read_all(material, number(material, "팀장 대화 #1"))
    assert masked == 1 and "".join(pieces) == text.replace(FAKE_GH, MASK)


@pytest.mark.parametrize("before", [CHUNK - 20, CHUNK - 5, CHUNK - 1])
def test_ac1c_secret_on_the_chunk_border_does_not_leak(repo, before):
    """조각의 경계에 걸친 비밀 값도 앞뒤 조각 어디에도 나오지 않는다."""
    text = "가" * before + " " + FAKE_GH + " " + "나" * 300
    material = Material(sources(repo, talk=lambda: [talk_row(1, text)]))
    pieces, masked = read_all(material, number(material, "팀장 대화 #1"))
    assert "".join(pieces) == text.replace(FAKE_GH, MASK) and masked == 1 and len(pieces) == 2
    assert not any("EXAMPLE" in p or "c3c3" in p for p in pieces)


def test_ac1c_find_is_not_an_oracle_for_masked_values(repo):
    """가린 값은 찾기로도 있는지 알 수 없다."""
    write(repo, {PLAN: SECRETS})
    commit(repo, {"plugin/config.py": f"VALUE = '{FAKE_GH}'\nKEY = '''{FAKE_PEM}'''\n",
                  "docs/api-contract.md": SECRETS})
    material = Material(sources(repo, plans=(PLAN,), talk=lambda: [talk_row(1, SECRETS)],
                                record=lambda: [record_item(1, SECRETS)]))
    for word in ("EXAMPLE", "c3c3", "aB3aB3", "c2hvcnQ=", FAKE_CARD):
        assert material.find(word).body["total"] == 0, word


# 경로와 이름 안에 든 비밀 값(나2). 낱말처럼 생긴 값도 있다: 낱말로 이어졌는지만 보면 남길 경로로 보인다.
INSIDE = {
    "낱말 같은 토큰": "gh" + "p_" + "examplevalue" * 3, "글자뿐인 16진수": FAKE_HASH, "숫자뿐인 16진수": "12345678" * 5,
    "카드": FAKE_CARD, "이어 쓴 카드": FAKE_CARD.replace("-", ""), "주민번호": "-".join(("900101", "1234567")),
    "계좌": "-".join(("110", "123", "456789")), "낱말 같은 무작위 값": "Ghijkl123" * 4, "무작위 값": "aB3xY9" * 4,
    "base64": "aB3+" * 7 + "cD4eF5==",
}


@pytest.mark.parametrize("value", INSIDE.values(), ids=INSIDE)
def test_ac1c_a_secret_inside_an_api_path_is_masked_and_the_path_stays(repo, value):
    """비밀 값의 판정이 경로를 남기는 것보다 먼저다. 값만 가려지고 경로의 나머지는 그대로다."""
    def text(shown):
        return f"부르는 곳 `/api/plugins/hejo_app/v1/topics/{shown}/messages`와 /studio/approvals/{shown}\n키: /api/status/{shown}\n끝\n"
    write(repo, {PLAN: text(value)})
    commit(repo, {"docs/api-contract.md": text(value)})
    write(repo, {PLAN: text(value) + "커밋 전\n"})
    material = Material(sources(repo, plans=(PLAN,), talk=lambda: [talk_row(1, text(value))],
                                record=lambda: [record_item(1, text(value))], checks=lambda: text(value)))
    for name in ("docs/api-contract.md", "이 개발의 계획", "팀장 대화 #1", "세션의 지시와 보고", "세션의 시험 기록"):
        pieces, masked = read_all(material, number(material, name))
        assert text(MASK) in "".join(pieces) and masked == 3, name
    assert material.find(value).body["total"] == 0
    assert mod.veil(text(value)) == (text(MASK), 3)                    # 헤드 기억(knowledge)도 같은 판정이다


@pytest.mark.parametrize("value", [v for k, v in INSIDE.items() if k not in ("무작위 값", "base64")],
                         ids=[k for k in INSIDE if k not in ("무작위 값", "base64")])
def test_ac1c_a_secret_inside_a_long_name_is_masked_and_the_name_stays(value):
    """낱말로 된 긴 이름과 파일 경로도 같다."""
    assert mod.veil(f"파일 docs/members/received/files/{value}/note.md 끝") == (f"파일 docs/members/received/files/{MASK}/note.md 끝", 1)


def test_ac1c_ordinary_paths_and_names_are_untouched(repo):
    """비밀 값이 없는 경로는 한 글자도 바뀌지 않는다: 번호·대문자·자리표시·실제 커밋·UUID가 든 경로."""
    real, uuid = git(repo, "rev-parse", "HEAD"), "069c3bdb-4da0-4124-bc17-bf2e65ea2390"
    text = "\n".join((
        "/api/plugins/hejo_app/v1/topics/{topicId}/messages?limit=200", "/api/v1/oauth2Cb/a/B/9", "/api/jobs/<job_id>/…/**/",
        "/api/sessions/20261229_101530_ab12cd", "/api/status=200", f"/api/commits/{real}/files", f"키: /api/topics/{uuid}/messages",
        f"docs/changes/{uuid}/handoff.md", f"docs/changes/2026-12-29/{uuid}/plan_review_notes.md", KEEP, "")) + "\n"
    material = Material(sources(repo, talk=lambda: [talk_row(1, text)]))
    pieces, masked = read_all(material, number(material, "팀장 대화 #1"))
    assert "".join(pieces) == text and masked == 0
    cardlike = "ab" + FAKE_CARD.replace("-", "") + "cd" * 11             # 카드번호처럼 숫자가 이어지는 실제 커밋
    for around in ("커밋 {} 끝", "/api/commits/{}/files", "키: /api/commits/{}", "docs/changes/received/{}/handoff.md"):
        assert mod._shield(around.format(cardlike), mod._OPEN, {cardlike}) == (around.format(cardlike), []), around


def test_ac1c_no_answer_of_any_kind_shows_a_secret(repo, second):
    """여섯 종류의 목록·찾기·읽기에 실리는 모든 글(이름, 절 제목, 덩이 머리, 다른 개발의 제목, 이름만 주는 파일)이 같은 가림을 지난다."""
    token = INSIDE["낱말 같은 토큰"]
    text = f"# 제목 /api/topics/{token}/messages\n공통낱말 /studio/approvals/{token}\n"
    code = f"def f(a='/api/topics/{token}'):\n" + "    x = 1\n" * 9 + "    return '공통낱말'\n"
    names = {f"docs/changes/{token}/handoff.md": text, "docs/ARCHITECTURE.md": text, "docs/api-contract.md": text,
             f"plugin/{token}.py": code, f"art/{token}.png": "x"}
    base = commit(repo, names)
    head = commit(repo, {n: t.replace("공통낱말", "공통낱말 둘") + "\n" for n, t in names.items()})
    other = f"docs/changes/{token}/design.md"
    write(repo, {PLAN: text})
    write(second, {other: text})
    material = Material(sources(repo, base=base, commit=head, plans=(PLAN,), checks=lambda: text, record=lambda: [record_item(1, text)],
                                others=(other_plan(second, other, title=f"제목 {token}"),), talk=lambda: [talk_row(1, text)]))
    answers = [material.list().body, *(material.find("공통낱말", kind=k).body for k in (None, *KINDS))]
    numbers = {r[0] for a in answers for r in rows(a["text"])}
    assert {n[0] for n in numbers} == set("dprxct") and all(a["total"] for a in answers[1:])
    answers += [material.read(n).body for n in numbers]
    for answer in answers:
        assert token not in json.dumps(answer, ensure_ascii=False) and answer["masked"] == answer["text"].count(MASK)
    assert [a["text"] for a in answers if not a["masked"]] == [] and material.find(token).body["total"] == 0


def test_ac1c_more_than_50_changed_files_are_all_visible(repo):
    base = git(repo, "rev-parse", "HEAD")
    names = [f"plugin/gen/part_{i:03d}.py" for i in range(120)]
    head = commit(repo, {n: f"VALUE = {i}\n" for i, n in enumerate(names)})
    material = Material(sources(repo, base=base, commit=head))
    _, text = listed(material)
    assert all(f"| {n} |" in text for n in names)
    shown = "".join(read_all(material, number(material, "바뀐 파일 이름 120개"))[0])
    assert shown.split("\n") == [f"A {n}" for n in names]


def test_ac1c_answer_names_survive_scrub(repo):
    """답의 칸 이름은 다른 동작의 scrub이 지우는 이름이 아니고, 배열로 주는 긴 목록이 없다."""
    from hejo_app.studio.devroom import scrub
    material = Material(sources(repo))
    for body in (material.list().body, material.find("줄").body, material.read(number(material, "ARCHITECTURE")).body):
        assert set(scrub(body)) == set(body)
        assert not any(isinstance(v, (list, tuple)) for v in body.values())
        assert {"basis", "text", "masked"} <= set(body)


# ---- AC-1d: 코드와 바뀐 부분 ----

def test_ac1d_code_found_then_read_equals_the_commit(repo):
    material = Material(sources(repo))
    [hit], _ = find_all(material, "코드표식", kind="code")
    document, name, line, title, start = hit
    assert (name, line, title) == ("plugin/app.py", "10줄", "def second():")
    text = BASE_FILES["plugin/app.py"]
    assert "".join(read_all(material, document)[0]) == text
    assert "".join(read_all(material, document, start.removeprefix("from "))[0]) == "    return '코드표식'\n"
    [hit], _ = find_all(material, "시작", kind="code")
    assert hit[1] == "web/a b 한글.js" and "".join(read_all(material, hit[0])[0]) == BASE_FILES["web/a b 한글.js"]


def test_ac1d_reads_the_given_commit_not_the_working_branch(repo):
    """작업 사본의 브랜치와 파일이 달라져도 올릴 커밋의 내용이다."""
    want = commit(repo, {"plugin/app.py": "VALUE = '올릴내용'\n"})
    git(repo, "checkout", "-q", "-b", "other")
    commit(repo, {"plugin/app.py": "VALUE = '다른브랜치'\n", "docs/ARCHITECTURE.md": "다른 구조\n"})
    write(repo, {"plugin/app.py": "VALUE = '커밋안함'\n"})
    material = Material(sources(repo, commit=want))
    [hit], _ = find_all(material, "올릴내용", kind="code")
    assert "".join(read_all(material, hit[0])[0]) == "VALUE = '올릴내용'\n"
    assert "".join(read_all(material, number(material, "ARCHITECTURE"))[0]) == ARCH
    assert material.find("다른브랜치").body["total"] == material.find("커밋안함").body["total"] == 0


def test_ac1d_diff_equals_git_diff(repo):
    """새 파일·지운 파일·이름 바뀜·그림이 있는 바뀐 부분이 `git diff`와 같다. 뺀 파일은 이름만 나온다."""
    write(repo, {"plugin/gone.py": "GONE = 1\n", "plugin/before.py": "".join(f"LINE = {i}\n" for i in range(30)),
                 "art/pic.png": b"\x89PNG\r\n\x1a\n\0\0" + b"\1" * 50, "docs/guide.md": "# 안내\n옛 줄\n"})
    base = commit(repo)
    (repo / "plugin/gone.py").unlink()
    (repo / "plugin/before.py").rename(repo / "plugin/after.py")
    text = (repo / "plugin/after.py").read_text() + "LAST = 1\n"
    head = commit(repo, {"plugin/after.py": text, "plugin/new.py": "NEW = 1\n", "art/pic.png": b"\x89PNG\r\n\x1a\n\0\0\2",
                         "docs/guide.md": "# 안내\n새 줄\n", ".env": "SETTING=1\n", "plugin/-dash.py": "DASH = 1\n"})
    git(repo, "checkout", "-q", "-b", "other")
    commit(repo, {"plugin/new.py": "NEW = 2\n"})
    material = Material(sources(repo, base=base, commit=head))
    shown, listing = listed(material, "x")
    assert set(shown) == {"plugin/gone.py", "plugin/before.py → plugin/after.py", "plugin/new.py", "docs/guide.md", "plugin/-dash.py"}
    for name, value in shown.items():
        files = name.split(" → ")
        want = git(repo, "diff", "-M", base, head, "--", *files, raw=True).decode()
        assert want and "".join(read_all(material, value)[0]) == want, name
    assert "- | art/pic.png | 내용 없음" in listing and "- | .env | 내용 없음" in listing and "SETTING" not in listing
    changed = "".join(read_all(material, number(material, "바뀐 파일 이름"))[0])
    assert "R plugin/before.py → plugin/after.py" in changed and "D plugin/gone.py" in changed
    assert "M art/pic.png (내용 없음)" in changed
    assert material.find("SETTING").body["total"] == 0


def pem(rows=24, **changed):
    """여러 줄 개인 키(가짜). changed는 바꿀 줄 {r번호: 글}이다. 줄마다 글이 달라 어느 줄이 새는지 알 수 있다."""
    body = [changed.get(f"r{i}", f"MIIEXAMPLErow{i:02d}" + "aB3" * 16) for i in range(rows)]
    return "\n".join(("-----BEGIN " + "PRIVATE KEY-----", *body, "-----END " + "PRIVATE KEY-----"))


def diff_of(repo, name, before, after):
    """그 파일 하나를 바꾼 개발의 (material, 번호, git diff의 글)."""
    base = commit(repo, {name: before})
    head = commit(repo, {name: after})
    material = Material(sources(repo, base=base, commit=head))
    return material, listed(material, "x")[0][name], git(repo, "diff", base, head, "--", name, raw=True).decode()


@pytest.mark.parametrize("name", ["plugin/config.py", "docs/guide.md"])
def test_ac1d_a_changed_line_inside_a_private_key_is_masked(repo, name):
    """키의 가운데 줄만 바뀐 바뀐 부분에는 시작·끝 표시가 없다. 옛 값도 새 값도 덩이 머리의 제목도 보이지 않는다(나3)."""
    old, new = "MIIEXAMPLEold" + "cD4" * 16, "MIIEXAMPLEnew" + "eF5" * 16
    around = "FIRST = 1\nKEY = '''{}'''\nLAST = 1\n"
    material, document, raw = diff_of(repo, name, around.format(pem(r12=old)), around.format(pem(r12=new)))
    assert old in raw and new in raw and "PRIVATE KEY" not in raw and re.search(r"^@@ .* @@ MIIEXAMPLErow", raw, re.M)
    pieces, masked = read_all(material, document)
    got = "".join(pieces).split("\n")
    assert "EXAMPLE" not in "".join(got) and "aB3" not in "".join(got)
    assert [r[:1] for r in got] == [r[:1] for r in raw.split("\n")]     # 줄 수와 앞 글자는 그대로다
    assert f"-{MASK}" in got and f"+{MASK}" in got and masked == 9      # 덩이 머리 하나, 앞뒤 세 줄씩, 옛 줄과 새 줄
    for word in ("EXAMPLE", "MIIE", "cD4cD4", "eF5eF5", "row11"):
        assert material.find(word, kind="diff").body["total"] == 0, word
        assert material.find(word, document=document).body["total"] == 0, word


def test_ac1d_a_line_hidden_on_either_side_is_masked(repo):
    """시작 표시만 더해지거나 빠진 때: 한쪽 전문에서 키의 줄이면 앞뒤 문맥으로도 나오지 않는다."""
    whole = pem()
    for before, after in ((whole.split("\n", 1)[1], whole), (whole, whole.split("\n", 1)[1])):
        material, document, raw = diff_of(repo, "plugin/config.py", f"A = 1\n{before}\nB = 1\n", f"A = 1\n{after}\nB = 1\n")
        assert "MIIEXAMPLErow00" in raw
        assert "EXAMPLE" not in "".join(read_all(material, document)[0])


def test_ac1d_a_value_far_from_its_name_is_masked_in_a_diff(repo):
    """문서의 "비밀번호:"와 값이 여러 줄 떨어져 있고 값만 바뀐 때도 전문의 판정을 따른다. 전문에서 남는 글은 바뀐 부분에서도 남는다."""
    text = "# 안내\n비밀번호:\n\n\n\n\n\n{}\n\n보통 줄 하나\n보통 줄 {}\n"
    material, document, raw = diff_of(repo, "docs/guide.md", text.format("hunter-old", 1), text.format("hunter-new", 2))
    assert "hunter-old" in raw and "비밀번호" not in raw.split("@@")[2]
    pieces, masked = read_all(material, document)
    assert "".join(pieces) == raw.replace("hunter-old", MASK).replace("hunter-new", MASK) and masked == 2


@pytest.mark.parametrize("before,after", [
    ("", "one\ntwo\n"), ("one\ntwo\n", ""), ("one\ntwo", "one\nthree"), ("one\ntwo", "one\ntwo\n"), ("one\r\ntwo\r\n", "one\r\n2\r\n"),
    ("a\n\n\nb\n", "a\n\nb\n\n"), ("-- x\n++ y\n@@ -1 +1 @@\n", "-- y\n++ x\n@@ -1 +1 @@\n\\ z\n"),
    ("def f():\n" + "x\n" * 30 + "def 한글이름" + "긴" * 40 + "():\n" + "y\n" * 9, "def f():\nz\n" + "x\n" * 30 + "def 한글이름" + "긴" * 40
     + "():\n" + "y\n" * 8 + "w\n"),
    (b"caf\xe9 1\nplain\n", b"caf\xe9 2\nplain\n"),
], ids=["빈 파일에서", "비움", "끝 줄바꿈 없음", "끝 줄바꿈 더함", "CRLF", "빈 줄", "diff처럼 생긴 줄", "긴 제목", "UTF-8 아님"])
def test_ac1d_a_diff_without_secrets_is_exactly_the_git_diff(repo, before, after):
    base = commit(repo, {"plugin/a.py": before})
    head = commit(repo, {"plugin/a.py": after})
    material = Material(sources(repo, base=base, commit=head))
    pieces, masked = read_all(material, listed(material, "x")[0]["plugin/a.py"])
    assert "".join(pieces) == git(repo, "diff", base, head, raw=True).decode("utf-8", "replace") and masked == 0


def test_ac1d_listed_code_is_only_changed_or_named_by_the_plan(repo):
    """전체 코드 목록은 주지 않는다. 계획이 적은 파일과 이번에 바뀐 파일만 번호가 나온다."""
    base = git(repo, "rev-parse", "HEAD")
    head = commit(repo, {"plugin/changed.py": "A = 1\n"})
    write(repo, {PLAN: "고칠 곳은 `apps/View.swift`와 app.py, 없는 none.py\n"})
    material = Material(sources(repo, base=base, commit=head, plans=(PLAN,)))
    names = {n for n, v in listed(material)[0].items() if v.startswith("c")}
    assert names == {"apps/View.swift", "plugin/app.py", "plugin/changed.py"}


# ---- AC-1e: 목록 밖의 파일 ----

BARRED = {
    ".env": "ENV 숨은표식\n", "conf/.env.py": "ENV2 숨은표식\n", "certs/server.pem": "PEM 숨은표식\n", "certs/a.p12": "P12 숨은표식\n",
    "certs/a.key": "KEY 숨은표식\n", "data/a.db": "DB 숨은표식\n", "data/a.sqlite": "SQL 숨은표식\n",
    "scripts/fixtures/private-samples.txt": "SAMPLE 숨은표식\n", "art/pic.svg": "<svg>숨은표식</svg>\n",
    "notes.txt": "TXT 숨은표식\n",
}


def test_ac1e_files_outside_the_list_never_open(repo):
    write(repo, BARRED)
    (repo / "plugin/link.py").symlink_to("../.env")
    (repo / "docs/changes/old/result.md").symlink_to("../../../.env")
    commit(repo)
    inner = git(repo, "rev-parse", "HEAD")
    git(repo, "update-index", "--add", "--cacheinfo", f"160000,{inner},vendor/lib.py")
    git(repo, "commit", "-q", "-m", "gitlink")
    write(repo, {"plugin/uncommitted.py": "NEW 숨은표식\n"})
    material = Material(sources(repo))
    _, listing = listed(material)
    assert "숨은표식" not in listing
    # 정해 두지 않은 문서(old/notes.md)와 링크가 가리키는 글까지 어디에서도 찾히지 않는다
    for kind in (None, *KINDS):
        assert material.find("숨은표식", kind=kind).body["total"] == 0, kind
    for name in (*BARRED, "plugin/link.py", "docs/changes/old/result.md", "docs/changes/old/notes.md", "vendor/lib.py",
                 "plugin/uncommitted.py"):
        for kind in KINDS:                                               # 번호를 만드는 법을 알아도 열리지 않는다
            assert denied(material.read, mod._number(kind, name)) == NOT_FOUND, (kind, name)
    assert denied(material.read, "c0123456789") == NOT_FOUND


def test_ac1e_changed_link_and_barred_rename_give_names_only(repo):
    base = commit(repo, {".env": "SETTING = 1\n" * 20})
    (repo / ".env").rename(repo / "settings.toml")
    (repo / "plugin/app.py").unlink()
    (repo / "plugin/app.py").symlink_to("../settings.toml")
    head = commit(repo)
    material = Material(sources(repo, base=base, commit=head))
    names, listing = listed(material, "x")
    assert names == {}
    assert "- | .env → settings.toml | 내용 없음" in listing and "- | plugin/app.py | 내용 없음" in listing
    assert material.find("SETTING", kind="diff").body["total"] == 0


def test_ac1e_secret_in_a_commit_not_pushed_is_masked(repo):
    base = git(repo, "rev-parse", "HEAD")
    head = commit(repo, {"plugin/new.py": f"VALUE = '{FAKE_SK}'\n", "docs/note.md": f"password: {FAKE_BEARER}\n"})
    material = Material(sources(repo, base=base, commit=head))
    for letter in "xc":
        got = "".join("".join(read_all(material, v)[0]) for v in listed(material, letter)[0].values())
        assert "VALUE = '[가림]'" in got and "EXAMPLE" not in got
        assert ("password: [가림]" in got) is (letter == "x")              # 코드가 아닌 파일의 바뀐 부분은 문서처럼 가린다


# ---- AC-1g ①: 실제 연결부를 거친 4만 5천 자 보고 ----

@pytest.fixture
def daemon(tmp_path):
    token = "cred-" + secrets.token_hex(16)
    home = tmp_path / "paseo-home"
    home.mkdir()
    (home / "local-credential").write_text(token + "\n")
    d = FakeDaemon(token)
    d.home = home
    yield d
    d.stop()


def daemon_entry(seq, text, kind="assistant_message"):
    return {"provider": "claude", "item": {"type": kind, "text": text}, "seqStart": seq, "seqEnd": seq,
            "timestamp": f"2026-12-29T{seq // 3600:02d}:{seq // 60 % 60:02d}:{seq % 60:02d}Z", "sourceSeqRanges": [],
            "collapsed": []}


def through_connector(daemon, aid):
    conn = PaseoConnector(daemon.home, daemon.endpoint, timeout=10.0)
    return lambda: conn.timeline(aid, limit=1000, full=True)


@pytest.mark.parametrize("one_line", [True, False])
def test_ac1g_long_report_through_the_real_connector(repo, daemon, one_line):
    """AC-1g ①: 가짜 Paseo 서버 → 실제 PaseoConnector → material. 이어 읽은 글이 원래 글과 같고 find가 표식을 찾는다."""
    mark = "보고끝표식"
    body = "보" * 45000 if one_line else ("시험 결과 줄\n" * 7000)[:45000]
    report = body[:45000 - 1000 - len(mark)] + mark + body[:1000]
    assert len(report) == 45000 and report.index(mark) == 45000 - 1000 - len(mark)
    aid = daemon.add_agent()
    daemon.timelines[aid] = [daemon_entry(1, "시작", "user_message"), daemon_entry(2, report), daemon_entry(3, "마지막 글")]
    material = Material(sources(repo, record=through_connector(daemon, aid)))
    document = number(material, "세션의 지시와 보고")
    pieces, masked = read_all(material, document)
    got = "".join(pieces)
    assert masked == 0 and len(pieces) >= 3
    head = "[#2 세션의 글 2026-12-29T00:00:02Z]\n"
    at = got.index(head) + len(head)
    assert got[at:at + 45000] == report and got[at + 45000:].startswith("\n\n[#3 ")
    [hit], _ = find_all(material, mark, kind="report")
    assert hit[0] == document and "#2 세션의 글" in hit[3]
    assert mark in material.read(document, hit[4].removeprefix("from ")).body["text"]


# ---- AC-2: 열리지 않는 것 ----

def test_ac2_paths_and_unknown_numbers_get_the_same_refusal(repo, tmp_path):
    write(tmp_path, {"outside.md": "바깥 숨은표식\n"})
    write(repo, {PLAN: "# 계획\n", "docs/changes/now/notes.md": "블록에 없음 숨은표식\n",
                 "docs/changes/now/design.md": "블록에 없는 설계 숨은표식\n"})
    material = Material(sources(repo, plans=(PLAN,)))
    for value in ("docs/ARCHITECTURE.md", str(repo / "docs/ARCHITECTURE.md"), "../outside.md", "docs/changes/old/notes.md",
                  "docs/changes/old/result.md", "docs/changes/now/design.md", mod._number("plan", "docs/changes/now/design.md"),
                  mod._number("docs", "docs/changes/old/notes.md"), mod._number("docs", "docs/changes/old/result.md"),
                  "d0000000000", "", None, 3, ["d0000000000"], {"a": 1}, "d00\n", "D0000000000"):
        assert denied(material.read, value) == NOT_FOUND, value
        if value is not None:
            assert denied(material.find, "계획", document=value) == NOT_FOUND, value
    assert material.find("숨은표식").body["total"] == 0


def test_ac2_plan_names_are_checked_on_disk(repo, tmp_path):
    """계획 블록이 적은 이름이라도 정해 둔 모양, 사본 안의 실제 경로, 링크 아닌 보통 파일일 때만 연다."""
    outside = tmp_path / "outside"
    write(outside, {"handoff.md": "바깥 숨은표식\n", "deep/handoff.md": "바깥 숨은표식\n"})
    write(repo, {"docs/changes/real/other.md": "다른 숨은표식\n"})
    changes = repo / "docs/changes"
    (changes / "leaf").mkdir()
    (changes / "leaf/handoff.md").symlink_to(outside / "handoff.md")            # 파일이 링크
    (changes / "folder").symlink_to(outside / "deep")                           # 폴더가 링크
    (changes / "inner").symlink_to(changes / "old")                             # 사본 안을 가리켜도 링크는 링크다
    (changes / "pipe").mkdir()
    os.mkfifo(changes / "pipe/handoff.md")                                      # 보통 파일이 아님
    (changes / "hard").mkdir()
    os.link(outside / "handoff.md", changes / "hard/handoff.md")                # 바깥 파일의 또 다른 이름
    (changes / "dir/handoff.md").mkdir(parents=True)
    names = ("docs/changes/leaf/handoff.md", "docs/changes/folder/handoff.md", "docs/changes/inner/handoff.md",
             "docs/changes/pipe/handoff.md", "docs/changes/hard/handoff.md", "docs/changes/dir/handoff.md",
             "docs/changes/../../../outside/handoff.md", "docs/changes/../handoff.md", str(outside / "handoff.md"),
             "docs/changes/real/other.md", "docs/changes/none/handoff.md", "docs/ARCHITECTURE.md", "docs/changes/old/handoff.md\n",
             "../outside/handoff.md")
    material = Material(sources(repo, plans=names))
    found, listing = listed(material)
    assert not [n for n, v in found.items() if v.startswith("p")]
    assert "숨은표식" not in listing and material.find("숨은표식").body["total"] == 0
    for name in names:
        assert denied(material.read, mod._number("plan", name)) == NOT_FOUND, name


def test_ac2_a_plan_of_another_branch_is_not_an_uncommitted_plan(repo):
    """읽을 커밋을 정한 뒤 작업 사본이 다른 브랜치로 바뀌면 그 브랜치의 계획을 커밋 전 계획으로 읽지 않는다(나4). 없는 것으로도
    답하지 않고 다시 읽으라고 한다. 사본이 읽을 커밋으로 돌아오면 커밋 전 계획을 전처럼 읽는다."""
    kept, name = "docs/changes/old/handoff.md", mod._number("plan", PLAN)
    want = git(repo, "rev-parse", "HEAD")
    material = Material(sources(repo, commit=want, plans=(PLAN, kept)))
    git(repo, "checkout", "-q", "-b", "other")
    commit(repo, {PLAN: "# 다른 브랜치의 계획 딴표식\n", kept: "# 다른 브랜치가 고친 딴표식\n"})
    names, text = listed(material)
    assert [n for n, v in names.items() if v.startswith("p")] == [f"이 개발의 계획 {kept}"] and "일부는 지금 읽지 못함" in text
    assert material.read(mod._number("plan", kept)).body["text"] == BASE_FILES[kept]          # 커밋된 계획은 읽을 커밋의 글이다
    assert denied(material.read, name) == ("unavailable", "지금은 읽지 못했습니다. 잠시 뒤 다시 하세요.")
    body = material.find("딴표식", kind="plan").body
    assert body["total"] == 0 and "읽지 못한 종류: plan" in body["text"]
    write(repo, {PLAN: "# 다른 브랜치에서 고치는 중 딴표식\n"})
    assert denied(material.read, name)[0] == "unavailable" and material.find("딴표식").body["total"] == 0
    git(repo, "checkout", "-q", "-f", "main")
    write(repo, {PLAN: "# 커밋 전 계획\n"})
    assert material.read(name).body["text"] == "# 커밋 전 계획\n"
    assert "일부는" not in material.list().body["text"]


@pytest.mark.parametrize("target,head", [(None, False), (None, True), ("HEAD", False), ("", False)],
                         ids=["둘 다 모름", "읽을 커밋을 모름", "HEAD를 모름", "빈 값"])
def test_ac2_a_plan_is_not_read_from_disk_unless_the_commit_is_confirmed(repo, tmp_path, monkeypatch, target, head):
    """읽을 커밋이나 작업 사본의 HEAD를 확인하지 못했으면 디스크의 계획을 열지 않는다. 확인하지 못한 둘을 같다고 보지 않는다(나4)."""
    folder = repo if head or target else tmp_path / "plain"               # 둘 다 모르는 때는 git 저장소가 없는 폴더다
    target = git(repo, "rev-parse", "HEAD") if target else target
    write(folder, {PLAN: "# 커밋 전 계획 숨은표식\n"})
    if not head:
        monkeypatch.setattr(reader, "head", lambda checkout, branch=None: None)
    other = OtherPlan("job_b", "다른 개발", str(folder), target, (PLAN,), True, True)
    for given, document in ((dict(plans=(PLAN,)), mod._number("plan", PLAN)), (dict(others=(other,)), mod._number("plan", "job_b", PLAN))):
        material = Material(Sources(public=True, checkout=str(folder), commit=target, **given))
        body = material.find("숨은표식", kind="plan").body
        assert body["total"] == 0 and "읽지 못한 종류: plan" in body["text"]
        assert denied(material.read, document) == ("unavailable", "지금은 읽지 못했습니다. 잠시 뒤 다시 하세요.")
        assert "일부는 지금 읽지 못함" in material.list().body["text"]
    monkeypatch.undo()
    material = Material(sources(repo, plans=(PLAN,)))                      # 둘을 확인했고 같으면 커밋 전 계획을 전처럼 읽는다
    write(repo, {PLAN: "# 커밋 전 계획 숨은표식\n"})
    assert material.read(mod._number("plan", PLAN)).body["text"] == "# 커밋 전 계획 숨은표식\n"


def test_ac2_other_jobs_material_does_not_open(repo):
    """다른 작업·다른 팀장 대화의 번호는 이 작업에서 통하지 않는다."""
    write(repo, {PLAN: "# 계획\n"})
    theirs = Material(sources(repo, topic="topic_other", talk=lambda: [talk_row(1, "남의 글", topic="topic_other")], plans=(PLAN,)))
    mine = Material(sources(repo, talk=lambda: [talk_row(1, "내 글")]))
    for value in (number(theirs, "팀장 대화 #1"), number(theirs, PLAN)):
        assert denied(mine.read, value) == NOT_FOUND


def test_ac2_refusals_and_logs_have_no_absolute_path(repo, tmp_path, caplog, capsys):
    def boom():
        raise RuntimeError(f"cannot read {repo}")
    material = Material(sources(repo, record=boom, talk=boom, plans=("docs/changes/none/handoff.md",)))
    texts = [json.dumps(material.list().body, ensure_ascii=False), json.dumps(material.find("없는낱말").body, ensure_ascii=False)]
    gone = Material(Sources(True, str(tmp_path / "gone"), "0" * 40))
    for call in (lambda: material.read(str(repo)), lambda: material.find("글", kind="talk"), lambda: material.find("글", kind="report"),
                 lambda: gone.find("글", kind="docs")):
        code, message = denied(call)
        texts += [code, message]
    out = capsys.readouterr()
    assert str(tmp_path) not in "".join((*texts, caplog.text, out.out, out.err))


def test_ac2_tool_and_skill_jobs_read_plan_and_report_only(repo):
    """대상이 HEJO가 아니면 구조 문서·코드·바뀐 부분·대화·다른 개발의 계획이 나오지 않는다."""
    base = git(repo, "rev-parse", "HEAD")
    head = commit(repo, {"plugin/new.py": "NEW 공통낱말\n"})
    write(repo, {PLAN: "# 계획 공통낱말\n"})
    other = OtherPlan("job_b", "다른 개발", str(repo), head, ("docs/changes/old/handoff.md",), public=True, live=True)
    material = Material(sources(repo, public=False, base=base, commit=head, plans=(PLAN,), others=(other,),
                                talk=lambda: [talk_row(1, "공통낱말")], record=lambda: [record_item(1, "보고 공통낱말")]))
    names, _ = listed(material)
    assert {v[0] for v in names.values()} == {"p", "r"} and not any("다른 개발" in n or "ARCHITECTURE" in n for n in names)
    assert {r[0][0] for r in find_all(material, "공통낱말")[0]} == {"p", "r"}
    for kind in ("docs", "code", "diff", "talk"):
        assert denied(material.find, "공통낱말", kind=kind) == NOT_FOUND
    for value in (mod._number("docs", "docs/ARCHITECTURE.md"), mod._number("code", "plugin/new.py")):
        assert denied(material.read, value) == NOT_FOUND


# ---- AC-3: 읽은 곳 ----

def read_state(material, document, state, times=99):
    start = None
    for _ in range(times):
        reply = material.read(document, start)
        state, start = note(state, reply.given), reply.body.get("next")
        if start is None:
            break
    return state


def status(repo, state, name, **changes):
    text = listed(Material(sources(repo, read=state, **changes)))[1]
    return next(r for r in text.split("\n") if f"| {name}" in r)


def test_ac3_reached_is_counted_from_what_was_given(repo):
    material = Material(sources(repo))
    document = number(material, "docs/ARCHITECTURE.md")
    assert "읽지 않음" in status(repo, {}, "docs/ARCHITECTURE.md")
    state = read_state(material, document, {}, times=1)
    chars, done = reached(state[document])
    assert 19000 < chars <= CHUNK and done is False
    line = status(repo, state, "docs/ARCHITECTURE.md")
    assert f"{chars:,}자" in line and "읽음" in line and "끝까지" not in line
    more = line.rsplit("from ", 1)[1]                                    # 목록에서 바로 이어 읽을 수 있다
    assert material.read(document, more).body["start"] == chars
    state = read_state(material, document, state)
    assert reached(state[document]) == (len(ARCH), True) and "| 끝까지" in status(repo, state, "docs/ARCHITECTURE.md")
    assert ARCH[:50] not in json.dumps(state, ensure_ascii=False)        # 글은 적지 않고, 그대로 저장할 수 있다
    assert json.loads(json.dumps(state)) == state


def test_ac3_jumping_to_the_end_is_not_reading_to_the_end(repo):
    material = Material(sources(repo))
    document = number(material, "docs/ARCHITECTURE.md")
    [hit], _ = find_all(material, "끝줄(줄바꿈 없음)", document=document)
    reply = material.read(document, hit[4].removeprefix("from "))
    assert "next" not in reply.body
    state = note({}, reply.given)
    assert reached(state[document])[1] is False and "| 끝까지" not in status(repo, state, "docs/ARCHITECTURE.md")
    assert note(state, reply.given) == state                             # 같은 곳을 다시 읽어도 늘지 않는다


def test_ac3_a_changed_document_goes_back_to_unread(repo):
    write(repo, {PLAN: long_text("계획", 30000)})
    material = Material(sources(repo, plans=(PLAN,)))
    plan, arch = number(material, PLAN), number(material, "docs/ARCHITECTURE.md")
    state = read_state(material, arch, read_state(material, plan, {}))
    assert "| 끝까지" in status(repo, state, "이 개발의 계획", plans=(PLAN,))
    commit(repo, {"plugin/app.py": "CHANGED = 1\n", PLAN: "# 고친 계획\n"})
    assert "읽지 않음" in status(repo, state, "이 개발의 계획", plans=(PLAN,))
    assert "| 끝까지" in status(repo, state, "docs/ARCHITECTURE.md")       # 커밋이 움직여도 글이 같으면 다시 읽지 않는다
    commit(repo, {"docs/ARCHITECTURE.md": ARCH + "\n한 줄 더"})
    assert "읽지 않음" in status(repo, state, "docs/ARCHITECTURE.md")
    again = note(state, Material(sources(repo)).read(arch).given)
    assert again[arch]["spans"][0][0] == 0 and len(again[arch]["spans"]) == 1 and reached(again[arch])[1] is False


# ---- AC-4: 찾기 ----

def test_ac4_120_places_without_gap_or_overlap(repo):
    lines = [("정답 " if i % 5 == 2 else "") + f"{i}째 줄" if i % 50 else f"## 절 {i}" for i in range(600)]
    assert sum("정답" in r for r in lines) == 120
    head = commit(repo, {"docs/api-contract.md": "\n".join(lines)})
    material = Material(sources(repo))
    found, pages = find_all(material, "정답")
    assert pages == [50, 50, 20] and len({r[2] for r in found}) == 120
    assert [int(r[2].removesuffix("줄")) for r in found] == [i + 1 for i, r in enumerate(lines) if "정답" in r]
    for row in (found[0], found[60], found[119]):
        n = int(row[2].removesuffix("줄"))
        assert row[3] == f"절 {(n - 1) // 50 * 50}"
        text = material.read(row[0], row[4].removeprefix("from ")).body["text"]
        assert text.split("\n")[0] == lines[n - 1]
    first = material.find("정답")
    assert first.body["total"] == 120 and first.body["basis"] == head and first.given is None
    value = first.body["next"]
    assert denied(material.find, "째", next=value) == RESTART                       # 다른 낱말
    assert denied(material.find, "정답", kind="docs", next=value) == RESTART        # 다른 종류
    for forged in ("60" + value[2:], value[:-1] + ("0" if value[-1] != "0" else "1"), "50", "50.0.0000000000", 50, "가"):
        assert denied(material.find, "정답", next=forged) == RESTART, forged
    commit(repo, {"plugin/app.py": "X = 1\n"})
    assert denied(Material(sources(repo)).find, "정답", next=value) == RESTART      # 다른 커밋


def test_ac4_narrow_by_kind_or_document(repo):
    commit(repo, {"plugin/app.py": "공통 = 1\n", "docs/api-contract.md": "공통\n공통\n", "docs/changes/old/result.md": "공통\n"})
    material = Material(sources(repo))
    assert [r[1] for r in find_all(material, "공통", kind="code")[0]] == ["plugin/app.py"]
    assert len(find_all(material, "공통", kind="docs")[0]) == 3
    document = number(material, "api-contract")
    assert {r[0] for r in find_all(material, "공통", document=document)[0]} == {document}
    code = find_all(material, "공통", kind="code")[0][0][0]
    assert len(find_all(material, "공통", document=code)[0]) == 1
    assert "찾은 곳이 없습니다." in material.find("전혀없음").body["text"]


@pytest.mark.parametrize("word", ["", "  ", "두\n줄", "널\0", "가" * 201, None, 3])
def test_ac4_bad_words_and_kinds_are_refused(repo, word):
    material = Material(sources(repo))
    assert denied(material.find, word)[0] == "invalid"
    assert denied(material.find, "낱말", kind="files")[0] == "invalid"


def test_ac4_words_are_literal_and_never_options(repo):
    commit(repo, {"plugin/app.py": "--all -e .* [a-z]+ $HOME\nplain\n"})
    material = Material(sources(repo))
    for word in ("--all", "-e", ".*", "[a-z]+", "$HOME"):
        assert [r[2] for r in find_all(material, word, kind="code")[0]] == ["1줄"], word


# ---- AC-4b: 다른 진행 개발의 계획 ----

@pytest.fixture
def second(tmp_path, repo):
    root = tmp_path / "second"
    git(tmp_path, "clone", "-q", str(repo), str(root))
    return root


def other_plan(root, *names, ref="job_b", **changes):
    values = dict(ref=ref, title="다른 개발", checkout=str(root), commit=git(root, "rev-parse", "HEAD"), names=names, public=True,
                  live=True)
    return OtherPlan(**{**values, **changes})


@pytest.mark.parametrize("committed", [False, True])
def test_ac4b_another_live_plan_reads_to_the_end(repo, second, committed):
    name, text = "docs/changes/other/handoff.md", long_text("남의 계획", 41000)
    write(second, {name: text})
    if committed:
        commit(second)
        git(second, "checkout", "-q", "-b", "moved")
        (second / name).unlink()                                         # 커밋된 것은 작업 사본이 달라져도 그 커밋에서 읽는다
        commit(second)
    at = git(second, "rev-parse", "main")
    material = Material(sources(repo, others=(other_plan(second, name, commit=at),)))
    document = number(material, "다른 개발의 계획 「다른 개발」")
    pieces, masked = read_all(material, document)
    assert "".join(pieces) == text and masked == 0 and len(pieces) >= 3
    basis = material.read(document).body["basis"]
    assert (basis == at) is committed


def test_ac4b_only_live_hejo_plans_named_by_a_block(repo, second, tmp_path):
    names = [f"docs/changes/{n}/handoff.md" for n in ("done", "tool", "unnamed", "link", "good")]
    write(second, {n: f"{n} 숨은표식\n" for n in names if "link" not in n})
    write(tmp_path, {"secret.md": "바깥 숨은표식\n"})
    (second / "docs/changes/link").mkdir()
    (second / "docs/changes/link/handoff.md").symlink_to(tmp_path / "secret.md")
    material = Material(sources(repo, others=(
        other_plan(second, names[0], ref="a", live=False), other_plan(second, names[1], ref="b", public=False),
        other_plan(second, ref="c"), other_plan(second, names[3], ref="d"),
        other_plan(second, "../second/docs/changes/good/handoff.md", str(second / names[4]), ref="e"),
        other_plan(second, names[4], ref="f"))))
    found = [n for n, v in listed(material)[0].items() if v.startswith("p")]
    assert found == [f"다른 개발의 계획 「다른 개발」 {names[4]}"]
    assert [r[1] for r in find_all(material, "숨은표식")[0]] == found
    for ref, name in (("a", names[0]), ("b", names[1]), ("c", names[2]), ("d", names[3])):
        assert denied(material.read, mod._number("plan", ref, name)) == NOT_FOUND


def test_ac4b_a_plan_edited_while_reading_does_not_continue(repo, second):
    name = "docs/changes/other/handoff.md"
    write(second, {name: long_text("남의 계획", 41000)})
    material = Material(sources(repo, others=(other_plan(second, name),)))
    document = number(material, "다른 개발의 계획")
    start = material.read(document).body["next"]
    write(second, {name: long_text("고친 계획", 41000)})
    assert denied(material.read, document, start) == RESTART


def test_ac4b_a_lost_checkout_does_not_hide_my_own_plan(repo, tmp_path):
    """다른 개발의 사본을 읽지 못해도 자기 계획은 읽고, 읽지 못한 것이 있음을 알린다."""
    write(repo, {PLAN: "# 내 계획\n"})
    gone = OtherPlan("job_b", "다른 개발", str(tmp_path / "gone"), "0" * 40, ("docs/changes/x/handoff.md",), True, True)
    material = Material(sources(repo, plans=(PLAN,), others=(gone,)))
    names, text = listed(material)
    assert any(PLAN in n for n in names) and "일부는 지금 읽지 못함" in text
    assert "읽지 못한 종류: plan" in material.find("없는낱말", kind="plan").body["text"]
    assert denied(material.read, mod._number("plan", "job_b", "docs/changes/x/handoff.md"))[0] == "unavailable"


# ---- AC-4c: 종류마다의 찾기와 잘린 기록 ----

def full_sources(repo, second, **changes):
    """여섯 종류가 모두 있는 개발."""
    base = git(repo, "rev-parse", "HEAD")
    head = commit(repo, {"plugin/new.py": "def fresh():\n    return '모두낱말'\n", "docs/api-contract.md": "# 계약\n모두낱말\n"})
    write(repo, {PLAN: "# 내 계획\n" + "모두낱말\n" * 60 + "내계획정답\n"})
    write(second, {"docs/changes/other/handoff.md": "# 남의 계획\n" + "모두낱말\n" * 60 + "남계획정답\n"})
    values = dict(base=base, commit=head, plans=(PLAN,), others=(other_plan(second, "docs/changes/other/handoff.md"),),
                  talk=lambda: [talk_row(1, "사용자 글 모두낱말"), talk_row(2, "답 모두낱말", author="agent")],
                  record=lambda: [record_item(1, "보고 모두낱말")])
    return sources(repo, **{**values, **changes})


def test_ac4c_every_kind_can_be_searched(repo, second):
    material = Material(full_sources(repo, second))
    letters = dict(docs="d", code="c", diff="x", plan="p", talk="t", report="r")
    for kind in KINDS:
        found, _ = find_all(material, "모두낱말", kind=kind)
        assert found and {r[0][0] for r in found} == {letters[kind]}, kind
        document, *_, start = found[0]
        assert "모두낱말" in material.read(document, start.removeprefix("from ")).body["text"].split("\n")[0], kind
    found, _ = find_all(material, "모두낱말")
    assert {r[0][0] for r in found} == set(letters.values()) and len({(r[0], r[2]) for r in found}) == len(found)


def test_ac4c_answer_after_the_50th_place_in_plans(repo, second):
    material = Material(full_sources(repo, second))
    found, pages = find_all(material, "낱말", kind="plan")
    assert pages == [50, 50, 20]
    # 정답이 51번째 뒤에만 있어도 이어 찾기로 닿는다
    found, _ = find_all(material, "정답", kind="plan")
    assert [r[2] for r in found] == ["62줄", "62줄"]
    word = "\n".join(["계획줄"] * 55 + ["계획줄 마지막정답"])
    write(repo, {PLAN: word})
    found, pages = find_all(material, "계획줄", kind="plan")
    assert pages == [50, 6]
    last = found[-1]
    assert material.read(last[0], last[4].removeprefix("from ")).body["text"] == "계획줄 마지막정답"


def test_ac4c_cut_record_is_never_complete_or_absent(repo, daemon):
    """기록이 1000개를 넘고 정답이 그 앞에만 있으면 cut과 가장 앞 순번을 적고 "없음"이라고 하지 않는다(실제 연결부)."""
    aid = daemon.add_agent()
    daemon.timelines[aid] = [daemon_entry(i, "앞정답" if i == 3 else f"글 {i}") for i in range(1, 1206)]
    source = sources(repo, record=through_connector(daemon, aid))
    material = Material(source)
    body = material.find("앞정답", kind="report").body
    assert body["total"] == 0 and body["cut"] == {"report": 206}
    assert "잘린 범위 밖은 보지 못함" in body["text"] and "#206" in body["text"] and "찾은 곳이 없습니다" not in body["text"]
    assert material.find("앞정답").body["cut"] == {"report": 206} == material.list().body["cut"]
    document = number(material, "세션의 지시와 보고")
    assert material.read(document).body["cut"] == {"report": 206}
    state = read_state(material, document, {})
    chars, done = reached(state[document])
    assert chars == state[document]["size"] and done is False
    line = next(r for r in Material(sources(repo, record=source.record, read=state)).list().body["text"].split("\n") if document in r)
    assert "| 받은 범위 끝까지 | 앞부분 없음(#206부터)" in line


def test_ac4c_short_record_is_complete(repo, daemon):
    aid = daemon.add_agent()
    daemon.timelines[aid] = [daemon_entry(i, f"글 {i}") for i in range(1, 10)]
    material = Material(sources(repo, record=through_connector(daemon, aid)))
    document = number(material, "세션의 지시와 보고")
    assert "cut" not in material.read(document).body and reached(read_state(material, document, {})[document])[1] is True
    assert "찾은 곳이 없습니다." in material.find("앞정답", kind="report").body["text"]


def test_ac4c_old_talk_beyond_the_callers_limit_is_marked(repo):
    """부른 쪽이 대화의 최근 글만 주면 앞을 보지 못했다고 적는다. 받은 글 하나하나는 끝까지 읽은 것이 된다."""
    material = Material(sources(repo, talk=lambda: [talk_row(8, "여덟째"), talk_row(9, "아홉째")]))
    body = material.find("없는말", kind="talk").body
    assert body["cut"] == {"talk": 8} and "잘린 범위 밖은 보지 못함" in body["text"]
    document = number(material, "팀장 대화 #8")
    assert reached(read_state(material, document, {})[document])[1] is True


def test_talk_picked_from_the_whole_is_not_cut(repo):
    """부른 쪽이 대화 전체에서 줄 수 있는 글만 골라 준 것이면 앞 번호가 비어도 잘렸다고 적지 않는다."""
    material = Material(sources(repo, talk=lambda: [talk_row(8, "여덟째")], talk_whole=True))
    body = material.find("없는말", kind="talk").body
    assert "cut" not in body and "찾은 곳이 없습니다." in body["text"]
    assert "보지 못함" not in material.list().body["text"]


def test_an_answer_of_other_staff_carries_their_name(repo):
    """팀장이 아닌 직원의 답은 받은 이름으로 적는다. 이름의 줄바꿈은 목록의 줄을 나누지 않는다."""
    material = Material(sources(repo, talk=lambda: [
        talk_row(1, "팀장의 답", author="agent"), dict(talk_row(2, "직원의 답", author="agent"), staff="둘째\n줄")]))
    text = material.list().body["text"]
    assert "팀장 대화 #1 팀장" in text and "팀장 대화 #2 직원 둘째 줄" in text and "팀장 대화 #2 팀장" not in text


def test_ac4c_unreadable_source_is_not_an_empty_answer(repo):
    def boom():
        raise OSError("down")
    material = Material(sources(repo, record=boom))
    assert denied(material.find, "낱말", kind="report")[0] == "unavailable"
    body = material.find("전혀없음").body
    assert body["total"] == 0 and "찾은 곳이 없습니다" not in body["text"] and "읽지 못한 종류: report" in body["text"]
    assert "세션의 보고: 지금 읽지 못함" in material.list().body["text"]
    missing = Material(sources(repo, commit="0" * 40))
    assert denied(missing.find, "낱말", kind="code")[0] == denied(missing.find, "낱말", kind="docs")[0] == "unavailable"


# ---- AC-4d: 읽는 도중 판이 바뀜 ----

def test_ac4d_plan_edited(repo):
    write(repo, {PLAN: long_text("옛판", 45000)})
    material = Material(sources(repo, plans=(PLAN,)))
    document = number(material, PLAN)
    start, more = material.read(document).body["next"], material.find("옛판", kind="plan").body["next"]
    write(repo, {PLAN: long_text("새판", 45000)})
    assert denied(material.read, document, start) == RESTART
    assert denied(material.find, "옛판", kind="plan", next=more) == RESTART
    assert "옛판" not in "".join(read_all(material, document)[0])


def test_ac4d_commit_moved(repo):
    """docs·code·diff: 올릴 커밋이 바뀌면 글이 같아도 옛 from·next를 받지 않는다."""
    base = git(repo, "rev-parse", "HEAD")
    code = "".join(f"LINE_{i} = '판낱말'\n" for i in range(3000))
    old = commit(repo, {"plugin/big.py": code, "docs/api-contract.md": "판낱말\n" * 9000})
    new = commit(repo, {"plugin/other.py": "B = 1\n"})
    before, after = (Material(sources(repo, base=base, commit=c)) for c in (old, new))
    names, _ = listed(before)
    for document in (names["docs/api-contract.md"], names["plugin/big.py"], listed(before, "x")[0]["plugin/big.py"]):
        start = before.read(document).body["next"]
        assert before.read(document, start).body["start"] > 0
        assert denied(after.read, document, start) == RESTART
    for kind in ("docs", "code", "diff"):
        more = before.find("판낱말", kind=kind).body["next"]
        assert before.find("판낱말", kind=kind, next=more).body["total"] >= 3000
        assert denied(after.find, "판낱말", kind=kind, next=more) == RESTART


def test_ac4d_new_report_arrived(repo):
    items = [record_item(i, long_text(f"보고{i}", 9000)) for i in range(1, 4)]
    material = Material(sources(repo, record=lambda: list(items)))
    document = number(material, "세션의 지시와 보고")
    start, more = material.read(document).body["next"], material.find("보고1", kind="report").body["next"]
    items.append(record_item(4, "새 보고"))
    assert denied(material.read, document, start) == RESTART
    assert denied(material.find, "보고1", kind="report", next=more) == RESTART
    assert "새 보고" in "".join(read_all(material, document)[0])


def test_ac4d_talk_continues_after_new_messages(repo):
    """팀장 대화의 글은 바뀌지 않으므로 새 글이 와도 그대로 이어진다."""
    first = "\n".join(f"{i} 이어낱말 " + "가" * 300 for i in range(120))
    said = [talk_row(1, first), talk_row(2, "둘째")]
    material = Material(sources(repo, talk=lambda: list(said)))
    document = number(material, "팀장 대화 #1")
    one, page = material.read(document).body, material.find("이어낱말", kind="talk").body
    whole = material.find("이어낱말").body["next"]
    said += [talk_row(3, "새 글 이어낱말"), talk_row(4, "답 이어낱말", author="agent")]
    rest, _ = read_all(material, document, one["next"])
    assert one["text"] + "".join(rest) == first
    found = rows(page["text"])
    for value in (page["next"], whole):
        got, narrow = list(found), {} if value is whole else {"kind": "talk"}
        while value:
            body = material.find("이어낱말", next=value, **narrow).body
            got += rows(body["text"])
            value = body.get("next")
        assert [r[2] for r in got] == [f"{i + 1}줄" for i in range(120)]


# ---- 가린 결과가 달라짐(나5) ----

HASHED = ("팀장 대화 #1", "세션의 지시와 보고", "세션의 시험 기록", "이 개발의 계획", "docs/api-contract.md")


def hashed_sources(repo, real, **changes):
    """실제 커밋 해시가 많이 든 긴 글이 종류마다 있는 개발."""
    text = "".join(f"{i}째 커밋 {real} 다음 글\n" for i in range(1500))
    head = commit(repo, {"docs/api-contract.md": text})
    write(repo, {PLAN: text})
    return sources(repo, **{**dict(commit=head, plans=(PLAN,), talk=lambda: [talk_row(1, text)],
                                   record=lambda: [record_item(1, text)], checks=lambda: text), **changes})


@pytest.mark.parametrize("known_first", [True, False])
@pytest.mark.parametrize("name", HASHED)
def test_a_read_does_not_continue_when_the_masking_changed(repo, monkeypatch, name, known_first):
    """커밋인지 확인한 결과가 조각 사이에 달라지면 같은 자료라도 가린 글의 길이가 다르다. 옛 `from`을 받지 않고 읽은 곳도 이어 세지 않는다."""
    given = hashed_sources(repo, git(repo, "rev-parse", "HEAD"))
    real, down = reader.commits, lambda checkout, hashes: None
    before, after = (real, down) if known_first else (down, real)
    monkeypatch.setattr(reader, "commits", before)
    document = number(Material(given), name)
    first = Material(given).read(document)
    state = note({}, first.given)
    [again] = [r for r in listed(Material(replace(given, read=state)))[1].split("\n") if r.startswith(document)]
    assert "읽음, 이어서 from " + first.body["next"] in again
    monkeypatch.setattr(reader, "commits", after)
    second = Material(given).read(document)
    assert second.body["size"] != first.body["size"] and second.body["basis"] == first.body["basis"]
    assert denied(Material(given).read, document, first.body["next"]) == RESTART
    [row] = [r for r in listed(Material(replace(given, read=state)))[1].split("\n") if r.startswith(document)]
    assert "읽지 않음" in row
    state = note(state, second.given)
    assert state[document]["size"] == second.body["size"] and state[document]["spans"] == [second.given["span"]]
    monkeypatch.setattr(reader, "commits", before)                      # 처음과 같은 글이 되면 옛 값도 다시 맞다
    assert Material(given).read(document, first.body["next"]).body["start"] == len(first.body["text"])


@pytest.mark.parametrize("kind", [None, "docs", "plan", "report", "talk"])
def test_a_search_does_not_continue_when_the_masking_changed(repo, monkeypatch, kind):
    """찾은 곳이 가림에 따라 늘거나 줄면 몇 번째인지가 밀린다. 옛 `next`를 받지 않는다."""
    real = git(repo, "rev-parse", "HEAD")
    text = "".join(f"{i} {real if i < 30 else real[:8]} 다음\n" for i in range(200))
    head = commit(repo, {"docs/api-contract.md": text})
    write(repo, {PLAN: text + "커밋 전\n"})
    material = Material(sources(repo, commit=head, plans=(PLAN,), talk=lambda: [talk_row(1, text)], record=lambda: [record_item(1, text)]))
    first = material.find(real[:8], kind=kind).body
    assert material.find(real[:8], kind=kind, next=first["next"]).body["total"] == first["total"]
    monkeypatch.setattr(reader, "commits", lambda checkout, hashes: None)
    assert 50 < material.find(real[:8], kind=kind).body["total"] < first["total"]
    assert denied(material.find, real[:8], kind=kind, next=first["next"]) == RESTART


def test_a_commit_that_arrives_later_restarts_the_read(repo, second):
    """확인이 실패하지 않아도 달라질 수 있다: 글에 적힌 커밋이 그 사이 저장소에 들어오면 가려졌던 해시가 보인다."""
    later = commit(second, {"plugin/app.py": "LATER = 1\n"})
    material = Material(sources(repo, talk=lambda: [talk_row(1, f"커밋 {later}\n" * 3000)]))
    document = number(material, "팀장 대화 #1")
    first = material.read(document).body
    assert later not in first["text"] and first["next"]
    git(repo, "fetch", "-q", str(second), "HEAD")
    assert later in material.read(document).body["text"] and denied(material.read, document, first["next"]) == RESTART


# ---- K-15 ④: 관제실 글 ----

def test_k15_control_room_text_never_appears(repo):
    """관제실(헤드 대화)의 글은 섞여 들어와도 목록에 없고 모든 종류의 find가 0건이며 번호를 지어내도 열리지 않는다."""
    control = "개인표식 병원 예약하고, 개발낱말 HEJO 검수도 고쳐 줘"
    stray = [talk_row(5, control, topic="topic_head"), {k: v for k, v in talk_row(6, control).items() if k != "topic"},
             dict(talk_row(7, control), topic=None)]
    material = Material(sources(repo, talk=lambda: [talk_row(1, "팀장 대화의 글"), *stray], record=lambda: [record_item(1, "보고")]))
    names, text = listed(material)
    assert [n for n, v in names.items() if v.startswith("t")] == ["팀장 대화 #1 사용자 2026-12-29T00:00:00Z"]
    assert "개인표식" not in text
    for word in ("개인표식", "개발낱말"):
        for kind in (None, *KINDS):
            assert material.find(word, kind=kind).body["total"] == 0, kind
    for topic in ("topic_head", TOPIC, "None"):
        for row in stray:
            for ref in (row["id"], str(row["seq"])):
                assert denied(material.read, mod._number("talk", topic, ref)) == NOT_FOUND


def test_k15_no_topic_means_no_talk(repo):
    material = Material(sources(repo, topic=None, talk=lambda: [talk_row(1, "글", topic=None)]))
    assert not [v for v in listed(material)[0].values() if v.startswith("t")]


# ---- 계획 블록이 적은 문서 이름 ----

def block(**values):
    return f"계획입니다.\n<paseo-workflow>{json.dumps(values, ensure_ascii=False)}</paseo-workflow>"


def test_plan_names_come_from_the_last_plan_block():
    old = record_item(1, block(status="plan", summary="docs/changes/old/handoff.md"))
    new = record_item(3, block(status="plan", summary="계획 docs/changes/now/handoff.md 와 `docs/changes/now/design.md`를 보세요."))
    done = record_item(4, block(status="completed", summary="docs/changes/done/handoff.md"))
    child = record_item(5, block(status="plan", summary="docs/changes/child/handoff.md"), actor="child")
    user = record_item(6, block(status="plan", summary="docs/changes/user/handoff.md"), kind="user_message", actor="user")
    assert plan_names([old, new, done, child, user]) == (PLAN, "docs/changes/now/design.md")
    assert plan_names([done]) == plan_names([]) == plan_names(None) == ()
    folder = record_item(1, block(status="plan", summary="docs/changes/now/ 폴더"))
    assert plan_names([folder]) == (PLAN, "docs/changes/now/design.md")
    bare = record_item(1, block(status="plan", summary="말로만"))
    assert plan_names([bare], "wf-1") == ("docs/changes/wf-1/handoff.md", "docs/changes/wf-1/design.md")
    assert plan_names([bare]) == plan_names([bare], "../wf") == ()


# ---- 새 git 읽기 함수 ----

def test_git_grep_tells_nothing_from_failure(repo):
    head = git(repo, "rev-parse", "HEAD")
    assert reader.grep(str(repo), head, "전혀없음", ["*.py"]) == []
    assert reader.grep(str(repo), "0" * 40, "낱말", ["*.py"]) is None
    assert reader.grep(str(repo / "none"), head, "낱말", ["*.py"]) is None
    assert reader.grep(str(repo), head, "코드표식", ["*.py"]) == [("plugin/app.py", 10, "    return '코드표식'")]


def test_git_commits_knows_only_real_commits(repo):
    head = git(repo, "rev-parse", "HEAD")
    tree, blob = git(repo, "rev-parse", "HEAD^{tree}"), git(repo, "rev-parse", "HEAD:plugin/app.py")
    assert reader.commits(str(repo), [head, tree, blob, FAKE_HASH, "--help", head + "\n"]) == {head}
    assert reader.commits(str(repo), []) == set() and reader.commits(str(repo / "none"), [head]) is None


def test_git_tree_and_blobs(repo):
    (repo / "link.py").symlink_to("plugin/app.py")
    head = commit(repo)
    tree = reader.tree(str(repo), head)
    assert tree["link.py"].mode == "120000" and tree["plugin/app.py"].mode == "100644"
    data = BASE_FILES["plugin/app.py"].encode()
    entry = tree["plugin/app.py"]
    assert entry.size == len(data) and reader.blobs(str(repo), [entry.obj, entry.obj]) == {entry.obj: data}
    assert reader.tree(str(repo), "HEAD") is None and reader.blobs(str(repo), [FAKE_HASH]) is None


def test_git_diff_keeps_a_changed_type_together(repo):
    base = git(repo, "rev-parse", "HEAD")
    (repo / "apps/View.swift").unlink()
    (repo / "apps/View.swift").symlink_to("../plugin/app.py")
    head = commit(repo, {"plugin/app.py": "X = 1\n"})
    found = reader.diff(str(repo), base, head)
    assert [(c.status, c.path, c.modes) for c in found] == [("T", "apps/View.swift", ("100644", "120000")),
                                                            ("M", "plugin/app.py", ("100644", "100644"))]
    assert "".join(c.text for c in found) == git(repo, "diff", "-M", base, head, raw=True).decode()
    assert reader.diff(str(repo), base, FAKE_HASH) is None
