"""팀장이 받는 글에서 경로 안의 base64 값이 새지 않고, 평범한 경로는 그대로 남는지(나2의 남은 경로).

**모두 통과해도 경로 안의 무작위 값이 다 가려진다는 뜻이 아니다.** 이름(`token=`, `Bearer` 등) 없이 경로에 섞인 값은 글자 모양으로
짐작해 가리므로 드물게 통째로 남는다. 이 틈은 더 고치지 않고 알려진 한계로 두기로 했다(사용자 결정 2026-12-29, 계약 1.9.1절
**읽기의 가림**). 그래서 무작위 값을 쓰는 시험은 가려지지 않을 값을 `judged()`로 미리 빼고, 고른 값만 본다. 24·32바이트는 빼는 기준이
제품의 가림 결과 자신이라, 가림이 나빠지면 그 값도 조용히 빠질 수 있다. 빠지는 값이 실제로 남는 것과 그 수는
`test_the_values_left_out_do_stay_in_the_path`가 센다.

값은 고정한 씨앗으로 그때그때 만든다. 비밀 값 모양의 글자를 이 파일에 적지 않는다.
"""

from __future__ import annotations

import base64
import random
import re
import subprocess
from pathlib import Path

import pytest

from test_lead_material import (MASK, PLAN, commit, git, listed, number, read_all, record_item, repo,  # noqa: F401 (repo는 fixture)
                                sources, talk_row, write)

from hejo_app.studio.development import material as mod
from hejo_app.studio.development.material import Material

ROOT = Path(__file__).resolve().parents[3]
SEED = 20261229
SAMPLES = 2000


def made(size, count=SAMPLES, seed=SEED):
    """임의 바이트의 표준 base64 가운데 `/`가 든 것."""
    rnd = random.Random(seed)
    return [v for v in (base64.b64encode(rnd.randbytes(size)).decode() for _ in range(count)) if "/" in v]


def judged(value):
    """긴 무작위 값의 판정이 값으로 보는 글자인지. **거짓인 값은 시험 대상에서 빠진다.** 32자부터(24·32바이트)는 제품의 가림 `veil`에 단독으로
    적어 보아 가려진 것만 고르고, 그보다 짧으면(16바이트) 같은 판정의 글자 조건(대문자·소문자·숫자가 모두 있음)만 본다.

    빠지는 것은 셋 가운데 하나가 없는 값과, 셋이 다 있어도 낱말처럼 이어져 보이는 값이다. 이런 값은 이름 없이 적으면 경로 안에서도 통째로
    남는다(판정 자체의 한계). `token=`이나 `Bearer`처럼 아는 이름 뒤에서는 가려진다."""
    if len(value) >= 32:
        return mod.veil(f"값 {value} 끝") == (f"값 {MASK} 끝", 1)
    return all(re.search(kind, value) for kind in ("[a-z]", "[A-Z]", "[0-9]"))


def left(value, shown):
    """가린 글에 남은 값의 가장 긴 이어진 조각의 길이. 처음과 끝의 `/`은 경로의 것과 같으므로 세지 않는다."""
    longest = 0
    for at in range(len(value)):
        end = at + longest + 1
        while end <= len(value) and value[at:end] in shown:
            longest = max(longest, len(value[at:end].strip("/")))
            end += 1
    return longest


# ---- 경로 안의 값 ----

@pytest.mark.parametrize("size,least", [(16, 450), (24, 700), (32, 900)], ids=["16바이트", "24바이트", "32바이트"])
def test_no_random_base64_value_in_an_api_path_is_left(size, least):
    """`/`가 든 값은 칸으로 나누면 짧은 조각이 된다. `judged()`가 고른 값은 통째로 남는 것도, 값의 8자가 이어져 남는 것도 없다. 값의 처음이나
    끝 칸이 경로의 낱말과 똑같이 생겼을 때만 그 칸이 남는다. 빠진 값(16바이트 18개, 24바이트 5개, 32바이트 1개)은 여기서 보지 않는다."""
    values = [v for v in made(size) if judged(v)]
    assert len(values) >= least
    whole, part, words = 0, 0, []
    for value in values:
        shown, masked = mod.veil(f"받는 곳 `/api/download/{value}` 끝")
        assert shown.startswith("받는 곳 `/api/download/") and shown.endswith("` 끝") and masked == shown.count(MASK)
        rest = shown.removeprefix("받는 곳 `/api/download/").removesuffix("` 끝")
        whole += value in rest
        part += value not in rest and left(value, rest) >= 8
        words += [step for step in rest.replace(MASK, "/").split("/") if step]
    assert (whole, part) == (0, 0), f"표본 {len(values)}개"
    assert all(re.fullmatch(r"[a-z]{3,7}|v\d{1,2}", w) for w in words) and len(words) <= len(values) // 50


@pytest.mark.parametrize("size,slashed,whole", [(16, 5637, 194), (24, 7831, 49), (32, 9733, 9)], ids=["16바이트", "24바이트", "32바이트"])
def test_the_values_left_out_do_stay_in_the_path(size, slashed, whole):
    """바라는 동작이 아니라 **알려진 한계**를 센다. 길이별 2만 개 가운데 `/`가 든 표본이 slashed개, 경로에 통째로 남는 것이 whole개이고
    (`57b0b2ac`의 가림에서 잰 수), 이 표본에서는 그것이 `judged()`가 빼는 값과 똑같다. 6만 개로 늘리면 `judged()`가 고르고도 남는 16바이트
    값이 하나 있다. 수가 바뀌면 가림이 바뀐 것이다: 늘었으면 가림을 다시 보고, 줄었으면 이 수와 계약 **읽기의 가림**의 수를 함께 고친다."""
    values = made(size, 20000)
    stays = [v in mod.veil(f"받는 곳 `/api/download/{v}` 끝")[0] for v in values]
    assert (len(values), sum(stays)) == (slashed, whole)
    assert stays == [not judged(v) for v in values]


AROUND = {
    "경로의 끝": ("받는 곳 /api/download/{} 끝", True), "문장의 끝": ("받는 곳은 /api/download/{}.", True),
    "가운데 칸": ("`/api/files/{}/messages`", True), "번호 뒤": ("/api/v1/files/{}/content", True),
    "물음표 앞": ("/studio/files/{}?limit=5", True), "값의 자리": ("키: /api/download/{}\n다음 줄", True),
    "파일 이름": ("/api/download/{}.pdf", True), "이름 뒤": ("/api/plugins/hejo_app/files/{}", True),
    "긴 파일 경로": ("파일 docs/members/received/messages/attachments/documents/downloads/collections/{}/note.md 끝", False),
    "이 컴퓨터의 주소": ("http://127.0.0.1:8080/api/download/{} 끝", False),
    "token": ("/api/download?token={}", True), "다른 이름": ("/api/download?limit=5&sign={}", True),
    "이름=값": ("/api/download/sign={}", False), "Bearer": ("Authorization: Bearer {}", True),
}


@pytest.mark.parametrize("around,stays", AROUND.values(), ids=AROUND)
def test_the_place_of_the_value_does_not_matter(around, stays):
    """`judged()`가 고른 값은 경로의 어디에 있어도, 물음이나 이름 뒤에 있어도 남지 않는다. stays면 값의 앞뒤도 그대로다."""
    values = [v for v in made(32, 400) if judged(v)]
    # `/`로 시작하는 값과 `//`가 든 값도 넣는다. 빈 칸에서 경로가 끊기면 나머지는 짧아서 남는다
    values += [f"/{v[1:]}" for v in values[:60]] + [f"{v[:20]}//{v[22:]}" for v in values[:60]]
    before, after = around.split("{}")
    found = []
    for value in values:
        shown, masked = mod.veil(around.format(value))
        assert masked == shown.count(MASK) >= 1
        if stays:
            assert shown.startswith(before) and shown.endswith(after)
            shown = shown[len(before):len(shown) - len(after)]
        found += [left(value, shown)] * (left(value, shown) >= 8)
    assert found == []


@pytest.mark.parametrize("form", ["{}=hunter2", '{}="hunter2"', "{}='hunter2'", "{}: hunter2", '{} = "hunter2"'])
@pytest.mark.parametrize("name", ["AUTH_PASSWORD", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD", "HERMES_DASHBOARD_BASIC_AUTH_SECRET",
                                  "docs/changes/received/files/and/more/token"], ids=["짧은 이름", "긴 이름", "긴 이름 둘", "긴 경로"])
def test_a_value_after_a_long_name_is_masked(name, form):
    """남길 긴 이름을 먼저 떼어 두면 "비밀번호: 값"의 이름이 보이지 않아 값이 남는다. 이름의 길이와 관계없이 값만 가린다."""
    text = form.format(name)
    before = text[:text.index("hunter2")].rstrip("\"'")
    assert mod.veil(f"설정 {text}\n끝") == (f"설정 {before}{MASK}\n끝", 1)


def test_no_kind_shows_or_finds_a_value_in_a_path(repo):  # noqa: F811
    """`judged()`가 고른 값은 문서·커밋 전 계획·원문·보고·시험 기록·바뀐 부분의 어디에도 없고, 값 전체나 조각으로 찾아도 없다."""
    values = [v for v in made(32, 80) if judged(v)]
    text = "# 받는 곳\n" + "".join(f"- `/api/download/{v}`\n" for v in values)
    base = commit(repo, {"docs/api-contract.md": "# 받는 곳\n"})
    head = commit(repo, {"docs/api-contract.md": text})
    write(repo, {PLAN: text})
    material = Material(sources(repo, base=base, commit=head, plans=(PLAN,), talk=lambda: [talk_row(1, text)],
                                record=lambda: [record_item(1, text)], checks=lambda: text))
    names = listed(material)[0]
    documents = [names["docs/api-contract.md"], listed(material, "x")[0]["docs/api-contract.md"],
                 *(number(material, n) for n in (PLAN, "팀장 대화 #1", "세션의 지시와 보고", "세션의 시험 기록"))]
    for document in documents:
        pieces, masked = read_all(material, document)
        shown = "".join(pieces)
        assert masked == len(values) == shown.count(MASK) and shown.count("/api/download/") == len(values)
        assert not [v for v in values if left(v, shown) >= 8]
    for value in values[:12]:
        assert material.find(value).body["total"] == 0 and material.find(value[:10]).body["total"] == 0


# ---- 남길 것 ----

def tracked():
    """이 저장소의 추적 파일 경로. 저장소 밖에서 돌면(시험용 컴퓨터의 사본) 건너뛴다."""
    def ask(*args):
        try:
            done = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, check=False)
        except OSError:
            return ""
        return done.stdout.decode("utf-8", "replace") if done.returncode == 0 else ""
    top = ask("rev-parse", "--show-toplevel").strip()
    names = [n for n in ask("ls-files", "-z").split("\0") if n] if top and Path(top).resolve() == ROOT else []
    if not names:
        pytest.skip("저장소의 파일 목록을 읽을 수 없다")
    return names


@pytest.mark.parametrize("around", ["{}", "보는 곳 `{}` 끝", "/api/files/{}", "GET /api/files/{}?limit=5"])
def test_every_file_path_of_this_repository_stays(around):
    """추적 파일의 경로는 그대로 적어도, API 경로 뒤에 붙여도 남는다."""
    # 낱말이 짧게 끊기는 이름이라 이 판정 전부터 가려지던 하나
    known = {"apps/macos/HejoCore/Tests/HejoCoreTests/GateE2ETests.swift"}
    names = tracked()
    hidden = {n for n in names if mod.veil(around.format(n)) != (around.format(n), 0)}
    assert hidden <= known, f"경로 {len(names)}개"


def test_every_api_path_of_the_contract_stays():
    """계약에 적힌 API 경로는 어느 자리에서도 남는다."""
    text = (ROOT / "docs/api-contract.md").read_text(encoding="utf-8")
    paths = set(re.findall(r"/(?:api|studio)/[^\s`\"'),;|]*", text)) | set(re.findall(r"`(?:GET|POST|PUT|PATCH|DELETE) (/[^\s`]*)", text))
    assert len(paths) > 100
    for around in ("{}", "보는 곳 `{}` 끝", "GET {}?limit=5", "/api/files{}"):
        assert not [p for p in paths if mod.veil(around.format(p)) != (around.format(p), 0)], around


def test_short_steps_and_commits_do_not_add_up_to_a_value(repo):  # noqa: F811
    """짧은 칸이 여럿이거나 낱말·판 번호·실제 커밋·UUID가 끼어 있는 경로는 이어 붙여도 값으로 보지 않는다."""
    real, uuid = git(repo, "rev-parse", "HEAD"), "069c3bdb-4da0-4124-bc17-bf2e65ea2390"
    text = "\n".join((
        "/api/v2/users/A1/files/B2/items/9", "/api/A1/files/B2/items/C3/details/D4/reports/E5", "/api/Members/GetById/2/Details/ViewAll/3",
        f"/api/commits/{real}/files/A1/B2", f"/api/A1/B2/{real}/C3", f"키: /api/A1/commits/{real}/topics/{uuid}/B2", "/api//status//A1",
        "apps/macos/HejoCore/Sources/HejoCore/Http2Client/V1/Frame", "/api/status//", "/api/topics/{topicId}/A1/B2/<jobId>/C3", "")) + "\n"
    material = Material(sources(repo, talk=lambda: [talk_row(1, text)]))
    pieces, masked = read_all(material, number(material, "팀장 대화 #1"))
    assert "".join(pieces) == text and masked == 0
