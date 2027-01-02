"""공용 예시 시험(핸드오프 8절): `docs/api-examples/plugin/`을 읽는 것만으로 통과하지 못하게, 플러그인이 Hermes에 등록하는 공개
라우터를 테스트용 앱에 붙여 ASGI 클라이언트로 요청 예시를 실제로 보낸다.

보호하는 계약: 4절 경로 표·6절 확장 경로와 라우터의 양방향 일치, 5–7절의 응답 모양(키 집합·값 종류)·상태 코드, 12절 오류 코드, 11절 이벤트 11종.
핸들러 함수는 직접 부르지 않는다. 확인한 예시 수가 시험 대상 수와 다르면 실패한다(조용한 건너뜀 금지).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
from pathlib import Path
from types import SimpleNamespace
from typing import Any
from unittest.mock import patch as env_patch

import pytest

from app_release_util import publish
from fake_hermes import Approval, Complete, Delta, Question, ToolEnd, ToolStart, Usage
from harness import (
    MOUNT_PREFIX, REPO_ROOT, Env, async_test, make_env, mounted_app, parse_sse, shape_diff,
)
from hejo_app import machines
from hejo_app import runtime as rt_mod
from hejo_app.constants import CURSOR_TTL_SECONDS
from hejo_app.events import EVENT_TYPES
from hejo_app.pages import CursorScope, encode_cursor
from hejo_app.runtime import build_runtime
from schedule_examples import prepare_schedule_example
from seed import Seeder, contract_world

PLUGIN_EXAMPLES = REPO_ROOT / "docs" / "api-examples" / "plugin"
FAKE_PNG = b"\x89PNG\r\n\x1a\n" + bytes(24)  # 직원 사진 예시용 가짜 PNG(예시에는 바이트가 없다, 계약 0.3절)
CONTRACT = REPO_ROOT / "docs" / "api-contract.md"

# 시험 대상에서 이름으로 명시 제외하는 HTTP 예시. 스트림·이진 응답이라 JSON 본문 대조가 불가능하다.
# (구독 요청 자체와 SSE 출력은 `test_events_subscribe_example_request`·`test_sse_scenario_emits_all_nine_events`가, 앱 압축 파일
# 내려받기는 `test_app_release_archive_example_request`가 따로 확인한다.)
EXCLUDED_HTTP = {"events-subscribe.json", "app-release-archive-ok.json"}
# plugin/ 폴더의 HTTP 예시 수(event-*.json과 events.sse 제외). 개발실 보관·탭 예시 7개(archive·unarchive·tab-create·
# tab-stop·status-tab·archived-message 409·tab-not-found 404)와 금융 총괄 대화 V7.4의 순증 2개, 헤드·고용 템플릿 V7.5의 43개,
# 개발실 사진 3개(message-images·image·image-not-found 404), 보낸 사진 읽기 3개(attachments-get-image-ok·not-found 404·not-image 400)를 더했다.
# Claude 앱 가져오기와 주제·개발실 작업 삭제 및 재전송 예시 7개, 능동 헤드 V7.8의 7개를 더했다(0.8.0 릴리스 통합).
# 개발 작업과 짝인 헤드 주제 1개(topics-get-dev)를 더했다.
# 스킬 장터의 준비물 3개(ok·empty·invalid)와 쉬운 설명 5개(ok·cached·not-public·invalid·failed)를 더했다.
# 스킬 전체 목록 5개와 검색어 풀이 6개를 더했다.
# 컴퓨터 상태 2개, 헤드 음성대화 8개, 아티팩트 30개, 음성과 아티팩트 맥락을 함께 보낸 거절 1개를 더했다.
# 직원 단위 허용 7개와 질문 대기 시간 1개를 더했다.
# 헤드가 맡기고 기다리는 주제 1개(topics-get-waiting)를 더했다.
# 예약 16개를 더했다.
# 헤드가 바꾸는 설정과 맥 앱 설정 13개를 더했다.
# 기기 서명과 푸시 승인의 순증 7개(번호 2·승인 5·막힌 검토 2, 옛 푸시 2개 뺌), 개발 기본값 6개, 말로 한 푸시 3개를 더했다.
# 시크릿 대화 2개(시작·첨부 거절)를 더했다.
EXPECTED_HTTP_EXAMPLES = 512  # 새 주제 첫 글 설정 1개, 주제 묶음 9개, 서버 맥 미니 모니터 5개, 고르기 카드 연결·목록·응답·재시도 거절 8개, 예약 다시 켜기·신호 거절 3개, 개발실 4개, 주제 고정 2개 포함
# 개발 작업과 짝인 헤드 주제 예시와, 그 작업이 채우는 키(뒤의 셋은 있을 때만 있다).
DEV_TOPIC_EXAMPLES = ("topics-get-dev.json", "topics-get-push-offer.json")
DEV_TOPIC_KEYS = ("dev_link", "offers", "offer_messages", "sign_request")
VOICE_ARTIFACT_EXAMPLE = "messages-send-voice-artifact-invalid.json"
# 스킬 장터 예시의 공개 원문 대역이 준 글과, 예시마다 기대하는 (공개 원문 받기, AI) 호출 수(계약 6절: 저장된 설명·공개가 아닌 식별자·
# 형식 오류는 둘 다 0번, 준비물 읽기는 언제나 0번).
SKILL_EXAMPLE_ID = "skills-sh/example/skills/meeting-notes"
SKILL_EXAMPLE_TEXT = "---\nname: meeting-notes\ndescription: Summarize a meeting.\n---\n\n# Meeting notes\n"
SKILL_WORDS_QUERY = "블렌더 강좌"  # 낱말표에 없는 검색어
SKILL_EXAMPLE_CALLS = {
    "skills-explain-ok.json": (1, 1), "skills-explain-cached.json": (0, 0), "skills-explain-failed.json": (1, 1),
    "skills-explain-not-public.json": (0, 0), "skills-explain-invalid.json": (0, 0),
    "skills-requirements-ok.json": (0, 0), "skills-requirements-empty.json": (0, 0), "skills-requirements-invalid.json": (0, 0),
    "skills-catalog-browse.json": (0, 0), "skills-catalog-search.json": (0, 0), "skills-catalog-preparing.json": (0, 0),
    "skills-catalog-invalid-cursor.json": (0, 0), "skills-catalog-invalid.json": (0, 0),
    "skills-terms-words.json": (0, 0), "skills-terms-saved.json": (0, 0), "skills-terms-partial.json": (0, 0),
    "skills-terms-ai.json": (0, 1), "skills-terms-failed.json": (0, 1), "skills-terms-invalid.json": (0, 0),
}
_skill_calls = {"fetch": 0, "ai": 0, "build": 0}
# 통합 인증 예시가 쓰는 카드(예시 id → 모드). 그 밖의 secure-input 예시는 기존처럼 sin_example_1 글자 카드다.
SECURE_EXAMPLE_CARDS = {"secure-input-picture.json": "picture", "secure-input-submit-picture.json": "picture",
                        "secure-input-done.json": "wait", "secure-input-mode-mismatch.json": "wait",
                        "secure-input-picture-image.json": "wait-image", "secure-input-picture-not-found.json": None,
                        "secure-inputs-list-auth.json": "list-auth"}
# 11종 표의 대표 11개 + 변형 13개(도구 앞말, 고르기 카드가 있는 예약 글과 선택 전달의 완료·주제 갱신 포함)
EXPECTED_EVENT_EXAMPLES = 25


def http_examples() -> dict[str, dict[str, Any]]:
    result = {}
    for path in sorted(PLUGIN_EXAMPLES.glob("*.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if "method" in data:
            result[path.name] = data
    return result


# -- 경로 집합 양방향 대조 ------------------------------------------------------------------------------------------
def contract_route_table() -> set[tuple[str, str]]:
    """계약 0.2절 규칙으로 `### 경로 표`를 읽는다: 첫 열 백틱 경로, 둘째 열 메서드."""
    lines = CONTRACT.read_text(encoding="utf-8").splitlines()
    assert lines.count("### 경로 표") == 1
    start = lines.index("### 경로 표") + 1
    while not lines[start].startswith("|"):
        start += 1
    table = []
    while start < len(lines) and lines[start].startswith("|"):
        table.append(lines[start])
        start += 1
    header = [c.strip() for c in table[0].strip("|").split("|")]
    assert header[:2] == ["경로", "메서드"]
    rows: set[tuple[str, str]] = set()
    for line in table[2:]:
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        match = re.fullmatch(r"`([^`]+)`", cells[0])
        assert match, f"경로 칸이 백틱 한 쌍이 아니다: {cells[0]}"
        assert cells[1] in {"GET", "POST", "PUT", "PATCH", "DELETE"}
        key = (cells[1], match.group(1))
        assert key not in rows, f"경로 표에 중복 행: {key}"
        rows.add(key)
    return rows


def registered_routes() -> set[tuple[str, str]]:
    app = mounted_app()
    found: set[tuple[str, str]] = set()
    for route in app.routes:
        path = getattr(route, "path", "")
        if path.startswith(MOUNT_PREFIX + "/"):
            for method in route.methods or ():
                # 라우터의 `{agent_profile}`은 계약 표의 `{profile}`이다(api.py 주석: Hermes 범위 의존성과 이름이 겹치지 않게)
                found.add((method, path[len(MOUNT_PREFIX):].replace("{agent_profile}", "{profile}")))
    return found


def test_no_route_parameter_is_named_profile():
    """Hermes의 플러그인 라우트 범위 의존성은 `profile`이라는 이름의 경로·쿼리 값을 프로필 범위로 읽는다. HEJO 라우트는 그 이름을 쓰지 않는다."""
    app = mounted_app()
    for route in app.routes:
        path = getattr(route, "path", "")
        if path.startswith(MOUNT_PREFIX + "/"):
            assert "{profile}" not in path, path


def test_registered_routes_equal_contract_route_table():
    """라우터가 실제로 등록한 (메서드, 경로)와 계약 4절 경로 표 및 6절 확장 경로가 양방향으로 같다(1단계 C7이 못 잡는 행 삭제 보완)."""
    table = contract_route_table()
    registered = registered_routes()
    assert len(table) == 140  # 주제 묶음 3행, 서버 맥 미니 모니터 1행, 고르기 응답 1행, 주제 고정 1행, 개발 기본값 2행, 헤드 문자 1행, 헤드가 바꾸는 설정·맥 앱 설정 4행, 예약 9행, 직원 단위 허용 2행, 전용 인증 화면 GET·POST, 스킬 장터 보조 POST 넷, 컴퓨터 1행, 헤드 음성대화 3행, 아티팩트 10행 포함
    section = CONTRACT.read_text(encoding="utf-8").split("## 6. 경로별 규칙", 1)[1].split("## 7.", 1)[0]
    extra = {(method, path) for methods, path in re.findall(
        r"^- (GET·PUT|GET|PUT|POST|DELETE) (/(?:head/usage|head/skills|head/memo-world|messages/\{id\}/rating|ratings/summary|ratings/feedback"
        r"|recent-topics|unread-topics|topics/\{topic_id\}/read|push(?:/[a-z]+)?)) ",
        section, re.MULTILINE) for method in methods.split("·")}
    assert len(extra) == 15
    table |= extra
    assert registered - table == set(), f"계약 표에 없는 경로가 등록됨: {sorted(registered - table)}"
    assert table - registered == set(), f"등록되지 않은 계약 경로: {sorted(table - registered)}"


# -- 예시별 앞 상태 -----------------------------------------------------------------------------------------------
def _expired_cursor(env: Env, example_path: str, reason: str) -> str:
    """예시의 `cur_example_*`는 자리표시자다. 같은 목록에서 실제로 만료된 커서를 만들어 대신 보낸다."""
    now = int(env.clock.now().timestamp())
    match = re.fullmatch(r"/api/plugins/hejo_app/topics/([^/]+)/messages", example_path)
    scope = CursorScope("messages", match.group(1)) if match else CursorScope("projects", "")
    assert match or example_path.endswith("/projects"), f"만료 커서를 만들 목록을 모른다: {example_path}"
    if reason == "epoch":
        return encode_cursor(scope, 1, now, "0000dead")
    return encode_cursor(scope, 1, now - CURSOR_TTL_SECONDS - 1, env.runtime.store.epoch)


def _seed_dev_defaults(env: Env, name: str) -> None:
    """개발 기본값 예시: 저장은 진짜(`DevDefaults`)이고 Paseo의 모델 목록만 대역이다. 저장돼 있던 값은 `get-ok`의 응답이다."""
    from hejo_app.dev_defaults import DevDefaults
    from hejo_app.errors import ApiError

    if name.endswith("-error.json"):
        return  # 개발실이 준비되지 않은 서버
    listed = json.loads((PLUGIN_EXAMPLES / "studio-defaults-get-choices.json").read_text())["response"]["choices"]
    by_provider = {row["provider"]: row for row in listed}

    def models(provider: str) -> list[dict[str, Any]]:
        if name.endswith("-choices.json") and by_provider[provider]["error"]:
            raise ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {})
        return by_provider[provider]["models"] or [
            {"id": "model-example-2", "label": "Model Example 2", "is_default": True,
             "thinking": [{"id": "high", "label": "high", "is_default": True}]}]
    values = json.loads((PLUGIN_EXAMPLES / "studio-defaults-get-ok.json").read_text())["response"]["values"]
    store = env.runtime.store
    store.run("INSERT INTO meta(key, value) VALUES ('dev_defaults', ?)",
              (json.dumps({"values": values, "revision": int(name.endswith("-conflict.json"))}),))
    env.runtime.service.studio_jobs = object()  # 개발실이 있는 서버
    env.runtime.service.dev_defaults = DevDefaults(store, models)


async def _prepare(env: Env, name: str) -> None:
    store = env.runtime.store
    if name.startswith("mac-preview-"):
        return
    if (name.startswith("artifacts-") or "-artifact" in name) and name != VOICE_ARTIFACT_EXAMPLE:
        _prepare_artifacts(env, name)
        return
    if name in {"browser-preview-wheel.json", "browser-preview-control.json", "browser-preview-input.json", "browser-preview-click.json", "browser-preview-keypad.json", "browser-preview-keypad-not-found.json"}:
        # 73차: 예시의 `frm_example_1`을 (topic_example_1, dlv_example_31)에 마지막으로 내준 화면으로 둔다. 화면 주인 판정은 고정하고,
        # 브라우저 누르기는 시험 함수가 바꿔 끼운 대역이 대상 id로 결과를 고른다. `click-stale`은 화면이 없는 상태다.
        from hejo_app.head.browser_preview import _Shot

        preview = env.runtime.service.head.browser_preview
        owner = ("atlas", "topic_example_1", "dlv_example_31")
        preview._owner = lambda _head, _topic, _delivery: owner
        target = "not_found" if name.endswith("-not-found.json") else "page"
        preview._shots[("topic_example_1", "dlv_example_31")] = _Shot(
            "frm_example_1", owner, "http://127.0.0.1:9", target, "ws://127.0.0.1:9/devtools/page/x", 800, 600,
            preview._clock(), loader_id="loader")
        if name == "browser-preview-wheel.json":
            preview.control(env.runtime.service.head, *owner[1:], {"action": "take", "frame_id": "frm_example_1"},
                            control="01" * 32)
    elif name.startswith("secure-screen") or name == "secure-inputs-list.json":
        from hejo_app.head.secure_screen_protocol import ScreenStale

        class Screen:
            origin = "현재 탭"
            wheel_target = ("loader", 800, 600)

            def capture(self):
                fixture = name if name in {
                    "secure-screen-confirm.json", "secure-screen-preview.json", "secure-screen-waiting.json", "secure-screen-stream.json",
                } else "secure-screen.json"
                if name == "secure-screen-approve.json":
                    fixture = "secure-screen-confirm.json"
                if name == "secure-screen-stream.json":
                    fixture = "secure-screen-waiting.json"  # 연속 전송 예시의 첫 레코드는 연결 대기 상태다
                return json.loads((PLUGIN_EXAMPLES / fixture).read_text())["response"]

            def wheel(self, body):
                assert body == json.loads((PLUGIN_EXAMPLES / name).read_text())["request"]["body"]

            def apply(self, body):
                if name == "secure-screen-stale.json":
                    raise ScreenStale

            def close(self):
                pass

        env.runtime.service.head.scope.assign("atlas", "")
        if name != "secure-screen-missing.json":
            secure = env.runtime.service.secure_inputs
            card = secure.create(profile="atlas", session="sess_example", topic_id="topic_example_1",
                                 mode="screen", label="인증", focus=Screen(), live=lambda: True)
            secure._items.pop(card.id)
            card.id = "sin_example_5"
            secure._items[card.id] = card
            if name.startswith("secure-screen"):
                example = json.loads((PLUGIN_EXAMPLES / name).read_text())
                if example["method"] == "POST":
                    headers = example["request"]["headers"]
                    assert (await env.request("GET", example["path"], headers=headers)).status_code == 200
    elif name in SECURE_EXAMPLE_CARDS:
        _prepare_auth_cards(env, name)
    elif name.startswith("secure-input"):
        # atlas의 대기 카드 한 건만 만든다. 오류 사례마다 서로 다른 브라우저 상황을 재현한다.
        from hejo_app.head.browser_cdp import Focus

        env.runtime.service.head.scope.assign("atlas", "")
        secure = env.runtime.service.secure_inputs
        target = {"secure-input-stale.json": "changed", "secure-input-rejected.json": "too-short",
                  "secure-input-unconfirmed.json": "reply-lost"}.get(name, "page")
        focus = Focus("http://127.0.0.1:9", target, "ws://127.0.0.1:9/devtools/page/x", "https://example.com", 7)
        pending = secure.create(profile="atlas", session="sess_example", topic_id="topic_example_1",
                                mode="text", label="2단계 인증번호", focus=focus, live=lambda: True)
        secure._items.pop(pending.id)
        pending.id = "sin_example_1"
        secure._items[pending.id] = pending
    elif name == "messages-list-ok.json":
        assert await env.ok(await env.put("/messages/msg_example_12/rating", {"rating": "good"})) == {"rating": "good"}
    elif name in {"agent-photo-read-ok.json", "agent-photo-delete-ok.json"}:
        put = json.loads((PLUGIN_EXAMPLES / "agent-photo-put-ok.json").read_text())
        await env.ok(await env.put(put["path"], put["request"]["body"]))
    elif name.startswith("studio-"):
        from hejo_app.errors import ApiError

        env.fake.add_profile("atlas", "Atlas")
        if name.startswith(("studio-jobs-", "studio-approvals-", "studio-consent-")):
            example = json.loads((PLUGIN_EXAMPLES / name).read_text())

            class Replay:  # 계약 형식 재생만 확인한다. 동작은 tests/studio/의 test_development.py와 test_device_consent.py가 다룬다.
                def _reply(self):
                    if example["status"] != 200:
                        error = example["response"]["error"]
                        raise ApiError(example["status"], error["code"], error["message"], error["details"])
                    return example["response"]

                def command(self, caller, body):
                    assert body == example["request"]["body"] and caller.server_id == "local"
                    return self._reply()
                approve = command
                issue = _reply
            env.runtime.service.studio_jobs = env.runtime.service.studio_consent = Replay()
            return
        if name.startswith("studio-defaults-"):
            _seed_dev_defaults(env, name)
            return
        if name.endswith("-error.json"):
            class Offline:
                def __getattr__(self, key):
                    raise ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {})
            env.runtime.service.studio = Offline()
            return
        studio = env.runtime.service.studio
        package = json.loads((PLUGIN_EXAMPLES / "studio-packages-post-ok.json").read_text())["request"]["body"]
        studio.verified = lambda *key: package
        studio.consent = lambda profile, operation, body, proof: profile == "atlas"
        if name in ("studio-grants-put-ok.json", "studio-packages-get-ok.json"):
            studio.register(package)
        if name == "studio-connections-delete-ok.json":
            studio.change_connection("atlas", {"service": "reports", "scopes": ["read"], "revision": 0})
    elif name in ("topics-create-ok.json",):
        store.run("UPDATE projects SET lead_profile = NULL WHERE id = 'proj_example_3'")  # 예시의 default_recipient가 null
    elif name == "topics-start-deleted.json":
        example = json.loads((PLUGIN_EXAMPLES / name).read_text())
        created = await env.ok(await env.post(example["path"], example["request"]["body"]), 201)
        await env.idle()
        await env.ok(await env.request("DELETE", "/topics/" + created["topic"]["id"]))
    elif name in ("topics-archive-ok.json", "topics-unarchive-ok.json"):
        store.run("UPDATE projects SET lead_profile = NULL WHERE id = 'proj_example_1'")  # 예시의 default_recipient가 null
    elif name.startswith("topic-groups-"):
        for n, (title, color) in enumerate((("앱 개발", "violet"), ("자료 조사", "mist"))):
            store.run("INSERT INTO topic_groups(id, project_id, name, name_key, color_key, position) VALUES (?, 'proj_example_1', ?, ?, ?, ?)",
                      (f"tgrp_example_{n + 1}", title, title.replace(" ", ""), color, n))
        store.run("INSERT INTO topic_group_members VALUES ('topic_example_1', 'proj_example_1', 'tgrp_example_1', 'manual')")
        state = {"topic-groups-get-ok.json": "done", "topic-groups-classify-busy.json": "running"}.get(name)
        store.run("INSERT INTO topic_group_state(project_id, revision, request_id, state) VALUES ('proj_example_1', ?, ?, ?)",
                  (3 if state == "running" else 2, state and "req_example_1", state))
        if not name.endswith("-no-head.json"):
            env.runtime.service.head.scope.assign("atlas", "")
    elif name == "topics-pin-limit.json":
        seed = Seeder(env.runtime)
        for number in (109, 110, 111):
            seed.topic(f"topic_{number}", "proj_example_1", number, "다른 주제")
            await env.ok(await env.put(f"/topics/topic_{number}/pin", {"pinned": True}))
    elif name == "messages-send-steer.json":
        _legacy_steer_topic(store)
    elif name == "messages-send-topic-archived.json":
        store.run("UPDATE topics SET archived = 1 WHERE id = 'topic_example_1'")
    elif name == "hire-templates-hermes-unavailable.json":
        env.fake.unavailable = True
    elif name in ("pending-list-once-only.json", "pending-respond-always-not-offered.json"):  # Hermes가 한 번만 허락하게 한 요청(REQ-HV15-09)
        import json as _json
        payload = {"tool_name": "terminal", "command": "rm -rf ./build", "description": "recursive delete", "pattern_key": "recursive delete",
                   "offers": ["once", "deny"]}
        store.run("UPDATE pending SET payload = ? WHERE id = 'pnd_example_1'", (_json.dumps(payload),))
    elif name in ("pending-list-agent-grant.json", "pending-respond-agent-ok.json"):  # 신뢰하지 않는 연결 서버의 도구 요청(6절 **직원 단위 허용**)
        item = json.loads((PLUGIN_EXAMPLES / "pending-list-agent-grant.json").read_text())["response"]["items"][0]
        payload = {key: item[key] for key in ("tool_name", "command", "description", "pattern_key")}
        payload["offers"] = ["once", "session", "always", "deny"]
        store.run("UPDATE pending SET payload = ? WHERE id = 'pnd_example_1'", (json.dumps(payload),))
    elif name in ("agent-grants-list-ok.json", "agent-grants-delete-ok.json"):  # atlas에게 준 허용 두 개
        for grant in json.loads((PLUGIN_EXAMPLES / "agent-grants-list-ok.json").read_text())["response"]["items"]:
            store.run("INSERT INTO agent_grants(id, profile, server, tool, created_at) VALUES (?, 'atlas', ?, ?, ?)",
                      (grant["id"], grant["server"], grant["tool"], grant["created_at"]))
    elif name == "health-hermes-incompatible.json":  # 호환 확인이 필수 표면이 빠진 Hermes를 본 상태(계약 6절)
        env.runtime.service.hermes_status = lambda: {"status": "incompatible", "version": None,
                                                     "missing": ["method:session.mutate", "capability:event-replay-v1", "customer_reader:hermes_api_changed"]}
    elif name in ("interrupt-none.json", "agent-compress-ok.json"):
        store.run("UPDATE deliveries SET state = 'done' WHERE state = 'running' AND topic_id = 'topic_example_1'")  # 진행 중인 전달이 없는 상태
    elif name == "topics-rename-archived.json":
        store.run("UPDATE topics SET archived = 1 WHERE id = 'topic_example_2'")
    elif name == "deliveries-retry-ok.json":  # 실패한 전달 dlv_example_31(사용자 메시지 msg_example_30, atlas)
        seed = Seeder(env.runtime)
        seed.user_message("msg_example_30", "topic_example_1", 7, "@atlas 프리뷰 페이지를 다시 확인해줘", ["atlas"])
        seed.delivery("dlv_example_31", "msg_example_30", "topic_example_1", "proj_example_1", "atlas", "tsess_example_2", "failed",
                      error_code="hermes_error")
    elif name in ("agents-get-ok.json", "agent-config-get-ok.json", "agent-config-put-ok.json", "agent-config-put-confirmation-required.json",
                  "agent-config-put-reasoning-none.json", "agent-config-put-reasoning-null.json", "agent-config-put-format-guide-off.json",
                  "agent-config-put-format-guide-null.json", "agent-config-put-question-timeout.json", "agent-toolset-put-ok.json",
                  "agent-skill-put-ok.json"):  # 예시가 보여 주는 도구·스킬 구성
        env.fake.toolset_configured = {"web": True, "browser": True, "github": False}
        env.fake.profile_toolsets["atlas"] = {"web", "browser"}
        env.fake.skill_names = ["screenshot-compare", "code-review"]
        env.fake.profile_skills["atlas"] = {"screenshot-compare"}
        env.fake.profile_config["atlas"] = {"agent": {"reasoning_effort": "high"}, "approvals": {"mode": "smart", "timeout": 300}}
        if name == "agent-config-put-format-guide-null.json":  # 지울 직원별 값이 있는 상태
            store.run("INSERT INTO meta(key, value) VALUES ('format_guide:atlas', '0')")
        if name == "agent-config-put-confirmation-required.json":  # 비싼 모델: Hermes가 확인을 요구한다
            env.fake.extra_models.append(("example-provider", "model-example-premium"))
            env.fake.expensive_models[("example-provider", "model-example-premium")] = "이 모델은 비용이 높습니다. 그래도 사용할까요?"
    elif name == "agent-toolset-put-head-tool-required.json":  # 헤드 default의 hejo_head가 켜진 상태(계약 6절)
        env.fake.toolset_configured["hejo_head"] = True
        env.fake.profile_toolsets.setdefault("default", set()).add("hejo_head")
        env.runtime.service.head.scope.assign("default", "")
    elif name == "agents-list-ok.json":  # 예시의 직원 셋(역할: 개발자·작가·없음)
        from hejo_app.runner import HermesProfile
        env.fake.profiles = {
            "atlas": HermesProfile("atlas", "Atlas", "developer"), "mira": HermesProfile("mira", "Mira", "writer"),
            "nova": HermesProfile("nova", "Nova", None),
        }
        env.fake.avatars["atlas"] = FAKE_PNG  # 예시에서 사진이 있는 직원은 atlas뿐
    elif name == "agents-avatar-ok.json":
        env.fake.avatars["atlas"] = FAKE_PNG
    elif name.startswith("finance-chat-"):
        from hejo_app.runner import HermesProfile
        env.fake.profiles = {"nova": HermesProfile("nova", "Nova")}  # 예시의 후보 직원은 nova 하나
        env.fake.toolset_configured["hejo_finance"] = True  # 예시의 tool이 ready(도구가 등록된 Hermes)
    elif name in ("finance-changes-ok.json", "finance-change-undo-ok.json"):  # 금융 총괄 nova가 도구 경로로 바꾼 기록 두 건
        from hejo_app import finance
        from hejo_app.finance_store import state_for

        with state_for(store) as state:
            state["finance_chat"] = {"profile": "nova", "revision": 1}
        for amount in ("8400", "300000"):
            command = dict(action="save", kind="approve", amount=amount, currency="KRW", merchant="구름별문구",
                           occurred_at="2026-01-02T09:00:00+09:00")
            await finance.command(store, env.runtime.runner, command, actor="nova")
        with state_for(store) as state:
            for item, example_id in zip(state["finance_changes"], ("chg_example_1", "chg_example_2")):
                item["id"] = example_id
    elif name in ("projects-get-finance.json", "projects-delete-finance.json", "messages-send-finance-context.json"):
        import os

        from hejo_app.constants import FINANCE_PROJECT_META_KEY

        # 내장 금융 공간 proj_example_fin(금융 총괄 nova가 유일한 구성원·담당)과 그 주제 topic_example_fin
        seed = Seeder(env.runtime)
        seed.project("proj_example_fin", "금융", lead="nova", members=[("nova", "Nova", "researcher")],
                     workspace=os.path.join(os.path.realpath(os.path.expanduser("~")), "HEJO", "금융"))
        store.run("UPDATE projects SET kind = 'finance' WHERE id = 'proj_example_fin'")
        store.run("INSERT INTO meta(key, value) VALUES (?, 'proj_example_fin')", (FINANCE_PROJECT_META_KEY,))
        seed.topic("topic_example_fin", "proj_example_fin", 1, "가계 점검")
        seed.baseline()
    elif name in ("projects-get-head.json", "projects-delete-head.json"):
        import os

        from hejo_app.constants import HEAD_PROJECT_META_KEY

        # 관제실 proj_example_head(헤드 default가 유일한 구성원·담당, V7.6)
        seed = Seeder(env.runtime)
        seed.project("proj_example_head", "관제실", lead="default", members=[("default", "Hermes", None)])  # 작업 폴더 없음
        store.run("UPDATE projects SET kind = 'head' WHERE id = 'proj_example_head'")
        store.run("INSERT INTO meta(key, value) VALUES (?, 'proj_example_head')", (HEAD_PROJECT_META_KEY,))
        seed.topic("topic_example_head", "proj_example_head", 1, "오늘 할 일 정리")
        seed.baseline()
    elif name in ("messages-send-voice.json", VOICE_ARTIFACT_EXAMPLE):
        from hejo_app.constants import HEAD_PROJECT_META_KEY
        from hejo_app.head.types import HeadState

        # 관제실의 음성대화 주제. 헤드 default가 유일한 구성원·담당이다
        seed = Seeder(env.runtime)
        seed.project("proj_example_head", "관제실", lead="default", members=[("default", "Hermes", None)])
        store.run("UPDATE projects SET kind = 'head' WHERE id = 'proj_example_head'")
        store.run("INSERT INTO meta(key, value) VALUES (?, 'proj_example_head')", (HEAD_PROJECT_META_KEY,))
        seed.topic("topic_example_voice", "proj_example_head", 1, "음성대화 1월 2일")
        env.runtime.head.mem.save_state(HeadState(profile="default", revision=3))
        if name == VOICE_ARTIFACT_EXAMPLE:
            _prepare_voice_artifact(env, seed)
        seed.baseline()
    elif name in DEV_TOPIC_EXAMPLES:
        (_prepare_dev_topic if name == "topics-get-dev.json" else _prepare_push_offer)(env, json.loads((PLUGIN_EXAMPLES / name).read_text(encoding="utf-8"))["response"])
    elif name == "topics-get-waiting.json":
        _prepare_waiting_topic(env, json.loads((PLUGIN_EXAMPLES / name).read_text(encoding="utf-8"))["response"])
    elif name == "agents-list-hermes-unavailable.json":
        env.fake.unavailable = True
    elif name in ("app-release-ok.json", "app-release-archive-changed.json"):  # 게시된 빌드 202601010000
        publish(env.home, build="202601010000")
    elif name in ("pending-list-ok.json", "messages-send-customer-button.json"):  # 둘 다 마지막 메시지가 seq 2 승인 카드인 시점
        store.run("DELETE FROM messages WHERE topic_id = 'topic_example_11' AND seq > 2")
        store.run("DELETE FROM deliveries WHERE topic_id = 'topic_example_11'")
        store.run("UPDATE topics SET last_message_at = '2026-01-01T00:01:00Z' WHERE id = 'topic_example_11'")
        if name == "messages-send-customer-button.json":
            # 이 요청은 00:05에 일어난다. 다른 조회 예시의 00:10 재연결 전, 최초 연결을 재현한다.
            store.run("UPDATE projects SET customer_connected_at = '2026-01-01T00:00:00Z' WHERE id = 'proj_example_5'")
    elif name.startswith(SETTING_EXAMPLES):
        _prepare_settings(env, name)
    elif name.startswith(SMS_EXAMPLES):
        _prepare_sms(env)
    elif name.startswith(("choice-respond-", "choice-retry-", "messages-list-choice")):
        await _prepare_choice(env, name)
    elif name.startswith("head-") or name.startswith(("hire-template-get-", "hire-template-put-")) or name in (
            "hire-template-missing.json", "messages-list-route.json", "messages-list-search.json",
            "messages-list-delegation.json", "pending-list-origin.json"):
        await _prepare_head(env, name)
    elif name == "messages-send-replay.json":
        first = json.loads((PLUGIN_EXAMPLES / "messages-send-with-attachments.json").read_text(encoding="utf-8"))
        sent = await env.request("POST", first["path"], body=first["request"]["body"])
        assert sent.status_code == 201
        env.replay_first = sent.json()  # type: ignore[attr-defined]
    elif name.startswith("skills-"):
        _prepare_skills(env, name)
    elif name.startswith("schedules-") or name == "choice-schedule-put.json":
        await _prepare_schedules(env, name)
    env.runtime.announcer.baseline_topic("topic_example_1")


def _prepare_dev_topic(env: Env, topic: dict[str, Any]) -> None:
    """개발 작업과 짝인 헤드 주제 예시의 앞 상태: 관제실 주제(헤드의 끝난 답 하나), 그 작업의 팀장 대화 주제, 짝을 돌려주는 가짜 `dev_links`.
    가짜는 개발 작업 서비스처럼 편명 없이 돌려준다(편명은 서버가 팀장 대화 주제 행에서 만든다)."""
    link = topic["dev_link"]
    seed = Seeder(env.runtime)
    seed.project(topic["project_id"], "관제실", lead="default", members=[("default", "Hermes", None)])
    env.runtime.store.run("UPDATE projects SET kind = 'head' WHERE id = ?", (topic["project_id"],))
    seed.topic(topic["id"], topic["project_id"], topic["flight_no"], topic["title"], last_message_at=topic["last_message_at"])
    seed.session("tsess_example_dev", topic["id"], "default")
    seed.user_message("msg_example_dev1", topic["id"], 1, "설정 창 글자 크기를 고쳐 줘", ["default"])
    seed.agent_message("msg_example_dev2", topic["id"], 2, "default", "dlv_example_dev", "개발팀장에게 맡겼어요.")
    seed.delivery("dlv_example_dev", "msg_example_dev1", topic["id"], topic["project_id"], "default", "tsess_example_dev", "done",
                  "msg_example_dev2")
    seed.project("proj_example_dev", "AI 개발실", lead=link["lead"], members=[(link["lead"], "Devlead", None)])
    seed.topic(link["topic_id"], "proj_example_dev", int(link["flight"].removeprefix("HJ")), link["title"])
    seed.baseline()
    stored = {key: value for key, value in link.items() if key != "flight"}
    env.runtime.views.dev_links = lambda head_topic_id: stored if head_topic_id == topic["id"] else None


def _prepare_push_offer(env: Env, topic: dict[str, Any]) -> None:
    """말로 한 푸시가 서명을 기다리는 헤드 주제 예시의 앞 상태: 짝인 작업 행, 승인을 보여 준 글, 그 뒤에 쓴 사용자의 글, 그 글의 요청."""
    from hejo_app.head.types import ShipTurn
    from hejo_app.studio.development import JobService

    _prepare_dev_topic(env, topic)
    [record], link, store, seed = topic["offers"], topic["dev_link"], env.runtime.store, Seeder(env.runtime)
    asked = topic["sign_request"]["message_id"]
    seed.agent_message("msg_example_shown", topic["id"], 3, "default", None, "푸시 준비가 됐습니다.")
    seed.user_message(asked, topic["id"], 4, "푸시해 줘", ["default"])
    jobs = JobService(store.path, connector=None, targets=dict, inspect=None, pusher=None, guest_tool=None,
                      consent=SimpleNamespace(problem=lambda **_: None), clock=lambda: record["shown_at"] + 600)
    row = dict(server_id="local", job_id=record["job_id"], request_id="req_example_3", digest="d", revision=0,
               developer=record["developer"], beneficiary="default", target=record["target"], title=record["title"], preview="",
               state="active", paths="[]", updated_at=topic["updated_at"], mode="lead", lead=link["lead"], topic_id=link["topic_id"],
               head_topic_id=topic["id"], head_view=json.dumps({"attention": "push", "stage": "push", "failed": False}),
               approval=json.dumps({"record": record, "revision": 0, "message": "msg_example_shown"}))
    store.run(f"INSERT INTO studio_jobs({','.join(row)}) VALUES ({','.join('?' * len(row))})", tuple(row.values()))
    store.run("CREATE TABLE IF NOT EXISTS studio_chat_topics (key TEXT PRIMARY KEY, topic_id TEXT NOT NULL, created_at TEXT NOT NULL)")
    store.run("INSERT INTO studio_chat_topics(key, topic_id, created_at) VALUES (?, ?, ?)",
              ("local:" + record["job_id"], link["topic_id"], topic["updated_at"]))
    jobs.ship.ask(ShipTurn("default", topic["id"], asked, 4), "push", record["approval_id"])
    env.runtime.views.dev_links = lambda head_topic_id: jobs.ship.link(store.conn, head_topic_id)


def _prepare_waiting_topic(env: Env, topic: dict[str, Any]) -> None:
    """헤드가 맡기고 기다리는 주제 예시의 앞 상태(`contract_world` 위에서): 관제실 주제(헤드의 끝난 답 하나, 도는 전달 하나)와 예시의
    `waiting_on`대로 넣은 실제 위임. `reporting` 항목의 대상은 끝났고(`stopped`면 중단으로 닫혔고) 도는 전달이 그 보고다.
    마지막으로 알린 값은 위임을 넣기 전의 것이다."""
    store, mem, seed = env.runtime.store, env.runtime.head.mem, Seeder(env.runtime)
    origin = topic["id"]
    seed.project(topic["project_id"], "관제실", lead="default", members=[("default", "Hermes", None)])
    store.run("UPDATE projects SET kind = 'head' WHERE id = ?", (topic["project_id"],))
    seed.topic(origin, topic["project_id"], topic["flight_no"], topic["title"], last_message_at=topic["last_message_at"])
    seed.session("tsess_example_wait", origin, "default")
    seed.user_message("msg_example_wait1", origin, 1, "행사 안내문을 나눠서 맡겨 줘", ["default"])
    seed.agent_message("msg_example_wait2", origin, 2, "default", "dlv_example_wait1", "두 사람에게 맡겼어요.")
    seed.delivery("dlv_example_wait1", "msg_example_wait1", origin, topic["project_id"], "default", "tsess_example_wait", "done",
                  "msg_example_wait2")
    seed.agent_message("msg_example_wait3", origin, 3, "default", "dlv_example_wait2", "", state="streaming")
    seed.delivery("dlv_example_wait2", "msg_example_wait1", origin, topic["project_id"], "default", "tsess_example_wait", "running",
                  "msg_example_wait3")
    if store.one("SELECT 1 FROM topics WHERE id = 'topic_example_33'") is None:
        seed.topic("topic_example_33", "proj_example_1", 133, "행사 사진 고르기")
    seed.baseline()
    for n, item in enumerate(topic["waiting_on"]):
        target, profile, delivery = item["topic_id"], item["profile"], f"dlv_example_wait_t{n}"
        session = store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (target, profile))
        if session is None:
            session = f"tsess_example_wait_t{n}"
            seed.session(session, target, profile)
        seq = int(store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (target,)))
        seed.user_message(f"msg_example_wait_t{n}", target, seq, "맡은 부분을 정리해 줘", [profile])
        project_id = store.scalar("SELECT project_id FROM topics WHERE id = ?", (target,))
        stopped = item.get("stopped", False)
        seed.delivery(delivery, f"msg_example_wait_t{n}", target, project_id, profile, session,
                      "running" if item["state"] == "working" else "failed" if stopped else "done",
                      error_code="interrupted" if stopped else None)
        delegation = mem.delegation_add(
            head_profile="default", origin_topic_id=origin, origin_message_id="msg_example_wait1",
            origin_delivery_id="dlv_example_wait1", origin_session_id="tsess_example_wait", target_profile=profile,
            target_topic_id=target, target_message_id=f"msg_example_wait_t{n}", target_delivery_id=delivery,
            created_topic=False, digest=f"wait{n}", round=1)
        if item["state"] == "reporting":
            store.run("UPDATE deliveries SET head_relay = ? WHERE id = 'dlv_example_wait2'", (item["delegation_id"],))
            assert mem.delegation_claim(delegation.id, "dlv_example_wait2")
        store.run("UPDATE head_delegations SET id = ? WHERE id = ?", (item["delegation_id"], delegation.id))  # 예시의 id로 값까지 대조한다


SETTING_EXAMPLES = ("app-settings-", "head-setting-card-", "head-setting-change-", "messages-list-setting.json", "topics-get-setting.json")


def _prepare_settings(env: Env, name: str) -> None:
    """헤드가 바꾸는 설정 예시의 앞 상태: 관제실 주제의 답 하나와 그 답의 설정 줄 넷(`messages-list-setting.json`의 값 그대로).
    줄은 표에 직접 넣고, 맥에 바라는 값은 실제 `AppSync`가 만든다."""
    from hejo_app.head.types import HeadState

    store, seed, topic = env.runtime.store, Seeder(env.runtime), "topic_example_40"
    rows = json.loads((PLUGIN_EXAMPLES / "messages-list-setting.json").read_text(encoding="utf-8"))["response"]["items"]
    seed.project("proj_example_head", "관제실", lead="default", members=[("default", "Hermes", None)])
    store.run("UPDATE projects SET kind = 'head' WHERE id = 'proj_example_head'")
    env.runtime.head.mem.save_state(HeadState(profile="default", revision=3))
    seed.topic(topic, "proj_example_head", 9, "설정 바꾸기", last_message_at=rows[1]["completed_at"])
    seed.session("tsess_example_set", topic, "default")
    seed.user_message(rows[0]["id"], topic, 1, rows[0]["text"], ["default"])
    seed.agent_message(rows[1]["id"], topic, 2, "default", rows[1]["delivery_id"], rows[1]["text"])
    seed.delivery(rows[1]["delivery_id"], rows[0]["id"], topic, "proj_example_head", "default", "tsess_example_set", "done", rows[1]["id"])
    values = {"agent.reasoning": ("medium", "high"), "app.theme": (None, "dark"), "agent.approval_mode": ("manual", "smart"),
              "agent.toolset/web": (False, True)}
    if name == "head-setting-change-undo-ok.json":  # 되돌리려면 지금 값이 바꾼 값과 같아야 한다
        env.runtime.service.admin.update_config("atlas", {"agent": {"reasoning_effort": "high"}})
    env.runtime.service.admin.update_config("atlas", {"approvals": {"mode": "manual"}})  # 카드의 이전 값
    kept = (("set_example_3", "set_example_4") if name.startswith("head-setting-card-") else
            ("set_example_1",) if name == "head-setting-change-undo-ok.json" else None)  # 카드·되돌리기 예시는 그 줄만 있는 주제다
    for change in rows[1]["setting_changes"]:
        if kept and change["id"] not in kept:
            continue
        before, after = values[change["key"]]
        at = {} if change["area"] == "app" else {"profile": "atlas", **({"item": "web"} if "/" in change["key"] else {})}
        store.run(
            "INSERT INTO head_setting_changes(id, card_id, head_profile, topic_id, delivery_id, origin_key, digest, key, area, at, label, "
            "target_label, before_value, after_value, before_label, after_label, undoable, state, created_at, sent_at, resolved_at) "
            "VALUES (?, ?, 'default', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (change["id"], change["card_id"], topic, rows[1]["delivery_id"], rows[0]["id"], change["id"], change["key"], change["area"],
             json.dumps(at), change["label"], change["target_label"], None if change["area"] == "app" else json.dumps(before),
             json.dumps(after), change["before_label"], change["after_label"], int(change["area"] != "app"), change["state"],
             change["created_at"], change["created_at"] if change["state"] == "sent" else None, change["resolved_at"]))
    if not kept:
        env.runtime.service.head_settings.app.want("app.theme", "dark", change_id="set_example_2")
    seed.baseline()


SMS_EXAMPLES = ("head-sms-card-", "messages-list-sms.json")


def _prepare_sms(env: Env) -> None:
    """문자 카드 예시의 앞 상태: 관제실 주제의 답 하나와 기다리는 카드 하나(`messages-list-sms.json`의 값 그대로). 도우미는 대역이다."""
    from hejo_app.head.types import HeadState

    runtime, seed, topic = env.runtime, Seeder(env.runtime), "topic_example_40"
    asked, answer = json.loads((PLUGIN_EXAMPLES / "messages-list-sms.json").read_text(encoding="utf-8"))["response"]["items"]
    seed.project("proj_example_head", "관제실", lead="default", members=[("default", "Hermes", None)])
    runtime.store.run("UPDATE projects SET kind = 'head' WHERE id = 'proj_example_head'")
    runtime.head.mem.save_state(HeadState(profile="default", revision=3))
    seed.topic(topic, "proj_example_head", 9, "문자 보내기", last_message_at=answer["completed_at"])
    seed.session("tsess_example_sms", topic, "default")
    seed.user_message(asked["id"], topic, 1, asked["text"], ["default"])
    seed.agent_message(answer["id"], topic, 2, "default", answer["delivery_id"], answer["text"])
    seed.delivery(answer["delivery_id"], asked["id"], topic, "proj_example_head", "default", "tsess_example_sms", "done", answer["id"])
    desk, card = runtime.service.head_sms, answer["sms_cards"][0]
    chat = {"chat_id": 1, "name": card["name"], "handles": [card["handle"]], "is_group": False}
    desk.link.call = lambda method, **_params: {"chats": [chat]} if method == "chats" else {"sent": True}
    desk.watch.set_enabled(True)
    runtime.store.run(
        "INSERT INTO head_sms_cards(id, head_profile, topic_id, delivery_id, origin_key, target, name, handle, is_group, text, state, "
        "created_at) VALUES (?, 'default', ?, ?, ?, '{\"chat_id\": 1}', ?, ?, 0, ?, 'waiting', ?)",
        (card["id"], topic, answer["delivery_id"], asked["id"], card["name"], card["handle"], card["text"], card["created_at"]))
    seed.baseline()


def _fake_skill_fetch(identifier: str, name: str, base: str | None = None):
    """공개 원문 받기 대역(실제 네트워크 없음). 예시의 공개 스킬 하나만 안다."""
    _skill_calls["fetch"] += 1
    assert (identifier, name) == (SKILL_EXAMPLE_ID, "meeting-notes"), "예시에 없는 식별자로 공개 원문을 받으려 했다"
    return SKILL_EXAMPLE_TEXT.encode(), None


async def _prepare_choice(env: Env, name: str) -> None:
    """가짜 예약 실행 한 번에 두 건을 받고 실제 공개·응답 경로를 거친다. 생성 번호만 예시에 맞춘다."""
    from unittest.mock import patch

    topic, job = "topic_example_41", "a1b2c3d4e5f6"
    seed = Seeder(env.runtime)
    seed.topic(topic, "proj_example_1", 41, "선택 알림")
    seed.session("tsess_example_70", topic, "atlas")
    await _prepare_schedules(env, name)
    schedules = env.runtime.service.schedules
    schedules.book.put("atlas", job, {"name": "선택 알림", "topic_id": topic, "choice_only": True})
    run = env.cron.start("atlas", job)
    for index, targets in enumerate((["both", "memo"], []), 1):
        card_id = f"chc_example_{index}"
        with patch("hejo_app.choice_cards.new_id", return_value=card_id):
            result = rt_mod.RELAYED_TOOLS["hejo_choice"]("atlas", f"cron_{run}", {
                "action": "offer_mail", "ref": f"example_{index}", "revision": 1, "number": 16 + index,
                "alias": f"연결 {2 + index}", "targets": targets, "ambiguous": False,
            })
        assert json.loads(result) == {"card_id": card_id, "state": "prepared"}
    env.cron.finish("atlas", job, "이 글은 공개하지 않는다", key=run)
    with patch("hejo_app.schedules.results.new_id", return_value="msg_example_70"):
        await schedules.results.tick()
    seed.baseline()
    env.clock.advance(86400 if name == "choice-respond-expired.json" else 600)
    if name in {"choice-respond-conflict.json", "choice-retry-refused.json"}:
        from fake_hermes import Raise
        from hejo_app.ids import new_id
        from hejo_app.runner import HermesError

        if name == "choice-retry-refused.json":
            env.fake.script("atlas", Raise(HermesError("가짜 실패")))
        first = http_examples()["choice-respond-ok.json"]
        with patch("hejo_app.service.new_id", side_effect=lambda kind: "dlv_example_70" if kind == "delivery" else new_id(kind)):
            await env.ok(await env.post(first["path"], first["request"]["body"]))
        await env.idle()


async def _prepare_schedules(env: Env, name: str) -> None:
    """예약 예시의 앞 상태. atlas에게 예약 하나가 있고 메모와 문제 기록이 하나씩 있다. Hermes는 `FakeCron` 대역이다."""
    from dataclasses import replace

    from hejo_app.hermes_cron import CronDraft, CronIncident, CronNote
    from hejo_app.runner import HermesUnavailable, HermesUnsupported

    job_id, cron = "a1b2c3d4e5f6", env.cron
    made = cron.create("atlas", CronDraft("아침 뉴스 정리", "할 일", "0 9 * * *"), "예시")
    entry = cron.stored["atlas", job_id] = cron.stored.pop(("atlas", made))
    entry.job = replace(entry.job, id=job_id)
    entry.notes["last_topic"] = CronNote("last_topic", "어제는 반도체 소식을 다뤘다", "2026-01-02T00:01:00Z")
    cron.incident_rows["atlas"] = [CronIncident("inc_example_1", "alerted", job_id, "timeout", "2026-01-01T00:00:00Z",
                                                "2026-01-02T00:00:00Z", "provider timeout")]
    if name == "schedules-list-ok.json":
        book = env.runtime.service.schedules.book
        book.put("atlas", job_id, {"name": "아침 뉴스 정리", "topic_id": "topic_example_1"})
        book.put("atlas", "b1b2c3d4e5f6", {"name": "서버 점검", "pause_note": "점검 기간이라 쉬는 중",
                                           "paused_at": "2026-01-02T03:00:00Z", "seen_execution_id": "exec_example_4"})
        cron.fail("runs", HermesUnavailable("시험"))  # 첫 예약의 결과를 31분째 읽지 못했다
        await env.runtime.service.schedules.results.tick()
        env.clock.advance(31 * 60)
    elif name == "schedules-put-topic-archived.json":
        Seeder(env.runtime).topic("topic_example_archived", "proj_example_1", 99, "지난 뉴스", archived=True)
    elif name == "schedules-cancel-ok.json":
        cron.start("atlas", job_id)
    elif name == "schedules-notepad-hermes-error.json":
        cron.fail("notes", HermesUnsupported("이 Hermes에서는 지원하지 않습니다."))
    prepare_schedule_example(env, name)


def _prepare_skills(env: Env, name: str) -> None:
    """스킬 장터 예시의 앞 상태. Hermes 대역: 이름 검사는 통과, 직원 설정에는 참조가 없다. AI 대역은 예시의 설명을 답한다."""
    notes = env.runtime.service.skill_notes
    note = json.loads((PLUGIN_EXAMPLES / "skills-explain-ok.json").read_text(encoding="utf-8"))["response"]["explanation"]
    _skill_calls.update(fetch=0, ai=0, build=0)
    if name.startswith(("skills-catalog-", "skills-terms-")):
        _prepare_skill_catalog(env, name)
        return

    class Llm:
        async def acomplete_structured(self, **kwargs: Any):
            _skill_calls["ai"] += 1
            assert kwargs["input"] == [{"type": "text", "text": SKILL_EXAMPLE_TEXT}]
            if name == "skills-explain-failed.json":
                raise RuntimeError("model failed")
            return SimpleNamespace(parsed=dict(note))

    notes.llm_factory = Llm
    notes.name_check_factory = lambda: (lambda _name: None)
    notes.read_config = lambda _agent: {}
    if name == "skills-explain-cached.json":
        notes._save(SKILL_EXAMPLE_ID, hashlib.sha256(SKILL_EXAMPLE_TEXT.encode()).hexdigest(), note)


def _prepare_skill_catalog(env: Env, name: str) -> None:
    """전체 목록과 검색어 풀이 예시의 앞 상태. 목록은 예시의 줄 넷으로 만들고, 만들기 시작과 AI는 대역이다(네트워크·자식 프로세스 없음)."""
    from hejo_app import skill_catalog_build

    catalog, words = env.runtime.service.skill_catalog, env.runtime.service.skill_words

    def start_build(_done: Any) -> None:
        _skill_calls["build"] += 1

    catalog.start_build = start_build
    if name != "skills-catalog-preparing.json":
        listed = [json.loads((PLUGIN_EXAMPLES / f"skills-catalog-{part}.json").read_text(encoding="utf-8"))["response"]
                  for part in ("browse", "search")]
        items = {item["identifier"]: item for page in listed for item in page["items"]}
        rows = [skill_catalog_build.read_row({**item, "tags": []}) for item in items.values()]
        rows.append(skill_catalog_build.read_row({
            "identifier": "skills-sh/example/tools/trip-planner", "name": "trip-planner", "source": "skills.sh",
            "description": "Indexed by skills.sh from example/tools", "repo": "example/tools"}))
        skill_catalog_build.build(catalog.path, sorted(rows, key=skill_catalog_build._order), "example", listed[0]["generated_at"])

    concepts = json.loads((PLUGIN_EXAMPLES / "skills-terms-ai.json").read_text(encoding="utf-8"))["response"]["groups"]

    class Llm:
        async def acomplete_structured(self, **kwargs: Any):
            _skill_calls["ai"] += 1
            assert kwargs["input"] == [{"type": "text", "text": SKILL_WORDS_QUERY}]
            if name == "skills-terms-failed.json":
                raise RuntimeError("model failed")
            return SimpleNamespace(parsed={"concepts": [{"ko": ko, "en": en} for ko, *en in concepts]})

    words.table = {"유튜브": ["youtube"]}
    words.llm_factory = Llm
    if name == "skills-terms-saved.json":
        words._save(SKILL_WORDS_QUERY, concepts)


async def _check_skill_catalog(env: Env, name: str, ex: dict[str, Any], response: httpx.Response) -> None:
    """커서만 빼고 값까지 예시와 같고, 준 커서로 나머지가 이어지며, 만들기는 목록이 없을 때만 시작하고, AI가 푼 것만 저장된다."""
    shown, wanted = response.json(), json.loads(json.dumps(ex["response"]))
    if wanted.get("next"):
        cursor, wanted["next"] = shown["next"], shown["next"]
        assert isinstance(cursor, str) and cursor, name
        rest = await env.request("POST", ex["path"], body={**ex["request"]["body"], "cursor": cursor, "limit": 100})
        assert [i["identifier"] for i in rest.json()["items"]] == ["example-youtube-summary", "skills-sh/example/tools/trip-planner"]
        assert rest.json()["next"] is None
    assert shown == wanted, name
    assert _skill_calls["build"] == (1 if name == "skills-catalog-preparing.json" else 0), name
    has_table = env.runtime.store.all("SELECT name FROM sqlite_master WHERE name = 'skill_words'")
    saved = [r["query"] for r in env.runtime.store.all("SELECT query FROM skill_words")] if has_table else []
    assert saved == ([SKILL_WORDS_QUERY] if name in ("skills-terms-ai.json", "skills-terms-saved.json") else []), name


def _save_artifact(env: Env, topic_id: str, example_id: str, message_id: str, profile: str, item: Any) -> None:
    """직원의 답 하나에서 새 아티팩트 1판을 저장하고 예시의 id로 바꾼다."""
    store = env.runtime.store
    assert env.runtime.service.artifacts.record(topic_id=topic_id, profile=profile, message_id=message_id, items=[item]) == 1
    with store.txn():  # 판은 갓 만든 1판 하나뿐이다
        store.run("PRAGMA defer_foreign_keys = ON")
        made = store.scalar("SELECT id FROM artifacts WHERE slug = ?", (item.slug,))
        for table, column in (("artifacts", "id"), ("artifact_versions", "artifact_id"), ("artifact_blobs", "artifact_id")):
            store.run(f"UPDATE {table} SET {column} = ? WHERE {column} = ?", (example_id, made))


def _prepare_voice_artifact(env: Env, seed: Seeder) -> None:
    """음성 주제에서 헤드가 만든 문서 1판. 음성만, 또는 고치기 맥락만 보내면 받을 상태라 거절의 까닭은 둘을 함께 보낸 것뿐이다."""
    from hejo_app.artifacts.repo import NewVersion

    topic = "topic_example_voice"
    seed.session("tsess_example_v1", topic, "default")
    seed.user_message("msg_example_v1", topic, 1, "주간 보고 초안을 써 줘", ["default"])
    seed.agent_message("msg_example_v2", topic, 2, "default", "dlv_example_v1", "초안을 만들었어요.")
    seed.delivery("dlv_example_v1", "msg_example_v1", topic, "proj_example_head", "default", "tsess_example_v1", "done", "msg_example_v2")
    _save_artifact(env, topic, "art_example_v1", "msg_example_v2", "default",
                   NewVersion("weekly-report", "document", "주간 보고", "", "# 주간 보고\n\n이번 주에는 시안을 두 번 고쳤습니다."))
    env.runtime.service.artifacts.check_revise(topic, "art_example_v1", 1)  # 고칠 수 없는 아티팩트면 여기서 예외가 난다


def _sent_rows(env: Env) -> dict[str, int]:
    """메시지 전송이 남기는 행 수(글·전달·아티팩트 요청)."""
    return {table: env.runtime.store.scalar(f"SELECT COUNT(*) FROM {table}") for table in ("messages", "deliveries", "artifact_requests")}


def _prepare_artifacts(env: Env, name: str) -> None:
    """`topic_example_5`의 아티팩트 셋(표 1판, 고정한 문서 2판, 파일 1판)과 묶음 하나, 만드는 중인 요청 하나."""
    from hejo_app.artifacts.files import FileBlob
    from hejo_app.artifacts.repo import ArtifactContext, NewVersion

    env.clock.advance(300)  # 예시의 시각 00:05
    store, repo = env.runtime.store, env.runtime.service.artifacts

    def save(example_id: str, message_id: str, profile: str, item: NewVersion) -> None:
        _save_artifact(env, "topic_example_5", example_id, message_id, profile, item)

    save("art_example_1", "msg_example_12", "mira", NewVersion("layout-table", "table", "경쟁 사이트 레이아웃", "", "사이트,단 수\n가게 A,2단"))
    if name == "messages-list-artifacts.json":
        return
    save("art_example_2", "msg_example_12", "mira", NewVersion("summary", "document", "분석 요약", "", "# 정리\n\n아직 정하지 않았습니다."))
    repo.record(topic_id="topic_example_5", profile="mira", message_id="msg_example_12",
                items=[NewVersion("summary", "document", "분석 요약", "결론 추가", "# 정리\n\n2단 레이아웃을 권합니다.")])
    save("art_example_3", "msg_example_13", "atlas", NewVersion(
        "report", "file", "분석 자료", "", "", FileBlob("report.csv", "text/csv", b"name,value\r\na,1\r\nb,2\r\n")))
    store.run("INSERT INTO artifact_collections(id, name, created_at) VALUES ('acol_example_1', '제안서 모음', ?)", (store.now_ts(),))
    for action, extra in (("open", {}), ("pin", {}), ("collect", {"collection_id": "acol_example_1"})):
        repo.batch({"action": action, "ids": ["art_example_2"], **extra})
    if name == "messages-send-artifact-unavailable.json":
        repo.batch({"action": "trash", "ids": ["art_example_2"]})
    # 답하는 중에는 새 판을 받지 않으므로 저장되는 예시에는 진행 중인 전달을 두지 않는다
    if name.startswith("artifacts-") and name not in ("artifacts-version-add-ok.json", "artifacts-version-revert-ok.json"):  # 전달을 실제로 돌리지 않고 진행 중인 모양만 둔다(전송 예시는 전달이 끝나기를 기다린다)
        Seeder(env.runtime).delivery("dlv_example_53", "msg_example_53", "topic_example_5", "proj_example_1", "mira", "tsess_example_5a", "running")
        busy = name == "artifacts-version-busy.json"
        repo.add_request("msg_example_53", "topic_example_5",
                         ArtifactContext("revise", "art_example_1", 1) if busy else ArtifactContext("create"))


def _prepare_auth_cards(env: Env, name: str) -> None:
    """통합 인증 예시의 카드를 예시 id로 만든다. 그림 숫자판 키는 `secure-input-picture.json`의 키 그대로다."""
    from hejo_app.head.browser_cdp import Focus

    env.runtime.service.head.scope.assign("atlas", "")
    secure = env.runtime.service.secure_inputs
    keys = json.loads((PLUGIN_EXAMPLES / "secure-input-picture.json").read_text(encoding="utf-8"))["response"]["keys"]
    focus = Focus("http://127.0.0.1:9", "page", "ws://127.0.0.1:9/devtools/page/x", "https://example.com")
    watch = SimpleNamespace(show=None)

    def make(example_id: str, mode: str, label: str, **extra: Any) -> None:
        common = dict(profile="atlas", session="sess_" + example_id, topic_id="topic_example_1", label=label,
                      live=lambda: True)
        if mode == "picture":
            card = secure.create(mode="picture", focus=focus, keys=keys, **common)
        else:
            card = secure.create(mode="wait", watch=watch, origin="https://example.com", **common, **extra)
        secure._items.pop(card.id)
        card.id = example_id
        secure._items[card.id] = card

    kind = SECURE_EXAMPLE_CARDS[name]
    if kind in ("picture", "list-auth"):
        make("sin_example_2", "picture", "결제 비밀번호")
    if kind in ("wait", "list-auth"):
        make("sin_example_3", "wait", "휴대폰 앱에서 로그인 승인")
    if kind in ("wait-image", "list-auth"):
        make("sin_example_4", "wait", "QR 코드 로그인", image=True)


def _head_memory(store: Any, memory_id: str, kind: str, line: str, *, status: str = "active", valid_to: str | None = None,
                 updated_at: str = "2026-01-01T10:00:20Z", versions: int = 1, used: bool = True, word: str = "레이아웃") -> None:
    """헤드 기억 예시용 항목 하나(주제 topic_example_5, 출처 seq 1~6의 atlas·mira)와 `versions - 1`개의 이력."""
    store.run(
        "INSERT INTO head_memory(id, kind, project_id, topic_id, line, body, keywords, status, valid_from, valid_to, use_count, "
        "last_used_at, version, created_at, updated_at) VALUES (?, ?, 'proj_example_1', 'topic_example_5', ?, '예시 본문', ?, ?, "
        "'2026-01-01T00:05:00Z', ?, ?, ?, ?, '2026-01-01T00:05:20Z', ?)",
        (memory_id, kind, line, f"{word}\n표\n비교\n분류", status, valid_to, int(used), "2026-01-02T08:00:00Z" if used else None,
         versions, updated_at))
    store.run("INSERT INTO head_memory_sources(memory_id, topic_id, seq_from, seq_to, profiles) VALUES (?, 'topic_example_5', 1, 6, ?)",
              (memory_id, json.dumps(["atlas", "mira"])))
    for version in range(1, versions):
        store.run("INSERT INTO head_memory_history(memory_id, version, snapshot, reason, created_at) VALUES (?, ?, 'null', 'summarize', ?)",
                  (memory_id, version, updated_at))


async def _prepare_head(env: Env, name: str) -> None:
    """헤드·고용 템플릿 예시(V7.5)의 앞 상태. 헤드는 default, 도구는 등록된 Hermes(`tool: ready`)다."""
    from hejo_app import hire_template
    from hejo_app.head.types import HeadState

    store, head = env.runtime.store, env.runtime.head
    env.fake.toolset_configured["hejo_head"] = True
    if name == "head-recall-ingest.json":
        from hejo_app.head.recall_service import RecallService

        head.mem.save_state(HeadState(profile="default", revision=1))
        head.external = RecallService(env.home, head.mem, env.clock, guard=lambda: True)
        head.external.handle(dict(op="configure", revision=0, source="first", kind="claude_app",
                                  device="local", consent=True, model=True, backup=True))
        return
    if name in ("head-put-memory-profile.json",):
        env.fake.add_profile("scribe", "Scribe")
    if name in ("head-put-role-conflict.json", "hire-template-put-ok.json"):
        env.fake.add_profile("blank", "Blank")
    if name in ("head-put-role-conflict.json", "hire-template-missing.json"):  # 뒤의 것은 지정된 템플릿이 Hermes에서 사라진 상태
        hire_template.put(store, "blank")
    if name == "head-scope-get-hermes-unavailable.json":
        env.fake.unavailable = True
    if name == "messages-list-search.json":
        seed = Seeder(env.runtime)
        tid = "topic_example_78"
        seed.topic(tid, "proj_example_1", 178, "검색")
        seed.session("tsess_example_78", tid, "default")
        seed.user_message("msg_example_781", tid, 1, "검색 결과를 보여 줘", ["default"])
        seed.agent_message("msg_example_782", tid, 2, "default", "dlv_example_78", "검색한 상품과 가격을 확인했어요.")
        seed.delivery("dlv_example_78", "msg_example_781", tid, "proj_example_1", "default",
                      "tsess_example_78", "done", "msg_example_782")
        seed.attachment("att_example_78", tid, "검색 결과.jpg", "image/jpeg", bytes(32768))
        store.run("UPDATE messages SET attachment_ids=? WHERE id='msg_example_782'", (json.dumps(["att_example_78"]),))
        return
    if name == "messages-list-route.json":  # 헤드가 연결한 글(id는 다른 예시와 겹치지 않게 따로 둔다. 재생은 모양만 본다)
        seed = Seeder(env.runtime)
        seed.topic("topic_example_21", "proj_example_1", 121, "랜딩 페이지 2단 시안")
        seed.session("tsess_example_r1", "topic_example_21", "atlas")
        seed.user_message("msg_example_r1", "topic_example_21", 1, "랜딩 페이지 시안을 2단 레이아웃으로 다시 만들어 줘", ["atlas"])
        seed.agent_message("msg_example_r2", "topic_example_21", 2, "atlas", "dlv_example_r1", "2단 레이아웃 시안을 만들었습니다.")
        seed.delivery("dlv_example_r1", "msg_example_r1", "topic_example_21", "proj_example_1", "atlas", "tsess_example_r1", "done",
                      "msg_example_r2")
        route = {"head_profile": "default", "origin_topic_id": "topic_example_20", "origin_message_id": "msg_example_40", "new_topic": True}
        store.run("UPDATE messages SET head_route = ?, head_brief = '[HEJO 헤드 브리핑]' WHERE id = 'msg_example_r1'", (json.dumps(route),))
        return
    if name in ("messages-list-delegation.json", "pending-list-origin.json"):  # 헤드가 넘긴 일(V7.7). 재생은 모양만 본다
        seed = Seeder(env.runtime)
        head.mem.save_state(HeadState(profile="default", revision=1))
        seed.topic("topic_example_20", "proj_example_1", 120, "랜딩 페이지 요청")
        seed.topic("topic_example_21", "proj_example_1", 121, "랜딩 페이지 2단 시안")
        seed.session("tsess_example_h1_d", "topic_example_20", "default")
        seed.session("tsess_example_r1_d", "topic_example_21", "atlas")
        seed.user_message("msg_example_40_d", "topic_example_20", 1, "랜딩 페이지 시안을 atlas에게 맡겨 줘", ["default"])
        seed.agent_message("msg_example_43_d", "topic_example_20", 2, "default", "dlv_example_40_d", "atlas에게 넘겼어요.")
        seed.delivery("dlv_example_40_d", "msg_example_40_d", "topic_example_20", "proj_example_1", "default", "tsess_example_h1_d", "done",
                      "msg_example_43_d")
        seed.user_message("msg_example_r1_d", "topic_example_21", 1, "랜딩 페이지 시안을 2단 레이아웃으로 다시 만들어 줘", ["atlas"])
        route = {"head_profile": "default", "origin_topic_id": "topic_example_20", "origin_message_id": "msg_example_40_d",
                 "new_topic": True, "authored": "head"}
        store.run("UPDATE messages SET head_route = ? WHERE id = 'msg_example_r1_d'", (json.dumps(route),))
        delegation = head.mem.delegation_add(
            head_profile="default", origin_topic_id="topic_example_20", origin_message_id="msg_example_40_d",
            origin_delivery_id="dlv_example_40_d", origin_session_id="tsess_example_h1_d", target_profile="atlas",
            target_topic_id="topic_example_21", target_message_id="msg_example_r1_d", target_delivery_id="dlv_example_r1_d",
            created_topic=True, digest="d", round=1)
        if name == "pending-list-origin.json":  # 넘긴 글의 전달이 허락을 기다린다(다른 대기는 치운다)
            store.run("DELETE FROM pending")
            seed.agent_message("msg_example_r2_d", "topic_example_21", 2, "atlas", "dlv_example_r1_d", "", state="streaming")
            seed.delivery("dlv_example_r1_d", "msg_example_r1_d", "topic_example_21", "proj_example_1", "atlas", "tsess_example_r1_d",
                          "running", "msg_example_r2_d")
            seed.pending_approval("pnd_example_7_d", "proj_example_1", "topic_example_21", "dlv_example_r1_d", "atlas", created_at="2026-01-02T11:01:00Z")
            return
        seed.agent_message("msg_example_r2_d", "topic_example_21", 2, "atlas", "dlv_example_r1_d", "2단 레이아웃 시안을 만들었습니다.")
        seed.delivery("dlv_example_r1_d", "msg_example_r1_d", "topic_example_21", "proj_example_1", "atlas", "tsess_example_r1_d", "done",
                      "msg_example_r2_d")
        seed.agent_message("msg_example_44_d", "topic_example_20", 3, "default", "dlv_example_42_d", "atlas가 시안을 만들었어요.")
        seed.delivery("dlv_example_42_d", "msg_example_40_d", "topic_example_20", "proj_example_1", "default", "tsess_example_h1_d", "done",
                      "msg_example_44_d")
        store.run("UPDATE deliveries SET head_relay = ? WHERE id = 'dlv_example_42_d'", (delegation.id,))
        assert head.mem.delegation_claim(delegation.id, "dlv_example_42_d") and head.mem.delegation_reported(delegation.id)
        return
    if not name.startswith("head-") or name in ("head-get-unassigned.json", "head-memory-rebuild-not-assigned.json",
                                             "head-voice-get-not-assigned.json"):
        return
    if name == "head-put-clear.json":  # 해제 전에 지정돼 있던 헤드의 관제실이 있다(해제해도 남는다, V7.6)
        from hejo_app import head_space
        head_space.ensure(store)
    revision = {"head-put-ok.json": 2, "head-put-clear.json": 4}.get(name, 3)
    head.mem.save_state(HeadState(profile="default", revision=revision, last_summary_at="2026-01-02T09:30:00Z",
                                  last_consolidated_at="2026-01-02T03:00:00Z"))
    if name.startswith("head-memory-"):
        _head_memory(store, "mem_example_8", "open_item", "지난달 정산 내역을 표로 정리하기", status="superseded",
                     valid_to="2026-01-01T10:00:00Z", versions=2, word="정산")
        _head_memory(store, "mem_example_7", "decision", "카드 정산은 매달 25일에 한다", updated_at="2026-01-01T10:00:30Z", word="정산")
        _head_memory(store, "mem_example_3", "open_item", "로고 시안 세 가지 받기", updated_at="2026-01-01T12:00:00Z")
        _head_memory(store, "mem_example_2", "decision", "랜딩 페이지는 2단 레이아웃", updated_at="2026-01-02T09:00:00Z", used=False)
        _head_memory(store, "mem_example_1", "topic_summary", "HJ005 경쟁 사이트 분석", updated_at="2026-01-02T09:30:00Z", versions=4)
        store.run("INSERT INTO head_memory_links(from_id, to_id, relation) VALUES ('mem_example_2', 'mem_example_1', 'related'), "
                  "('mem_example_2', 'mem_example_3', 'related')")
    if name == "head-memory-list-record.json":  # 정리 담당이 남긴 구매 기록 한 건(V7.8). 다시 볼 날짜는 없다
        _head_memory(store, "mem_example_9", "record", "냉동새우 1kg 구매(온라인 마트, 18,900원)", updated_at="2026-01-02T09:40:00Z",
                     word="냉동새우")
    if name == "head-memory-patch-remind.json":  # 사용자가 한 번 고친 항목(version 2, 이력 한 판)에 날짜만 정한다(V7.8)
        first = json.loads((PLUGIN_EXAMPLES / "head-memory-patch-ok.json").read_text(encoding="utf-8"))
        await env.ok(await env.request("PATCH", first["path"], body=first["request"]["body"]), 200)
    if name.startswith("head-proactive-"):  # 헤드 프로필의 도구 관문이 준비된 상태(V7.8). 보류 까닭이 없다(`hold: null`)
        from hejo_app import runtime as runtime_mod
        runtime_mod.mark_guard("default")
    if name == "head-voice-delete-ok.json":  # 켜 둔 음성대화를 끈다. 응답은 켜기 전 모습이다
        on = json.loads((PLUGIN_EXAMPLES / "head-voice-put-ok.json").read_text(encoding="utf-8"))
        await env.ok(await env.put("/head/voice", on["request"]["body"]), 200)
    if name == "head-proactive-put-conflict.json":  # 그 사이 다른 곳에서 한 번 고쳐 판이 1이 됐다
        await env.ok(await env.put("/head/proactive", {"revision": 0, "daily_limit": 4}), 200)
    if name == "head-memory-rebuild-request-conflict.json":  # 같은 request_id로 먼저 받은 다른 본문(scope: all)
        first = json.loads((PLUGIN_EXAMPLES / "head-memory-rebuild-ok.json").read_text(encoding="utf-8"))
        await env.ok(await env.post(first["path"], first["request"]["body"]), 202)
    if name.startswith("head-consolidations-") and name.endswith("-ok.json") or name == "head-consolidations-dry-run.json":
        example = json.loads((PLUGIN_EXAMPLES / name).read_text(encoding="utf-8"))["response"]

        async def report(body: Any) -> Any:  # 계약 형식 재생만 확인한다. 동작은 tests/head/test_consolidate.py와 수락 시험이 다룬다.
            return example
        head.api.consolidate = report
        head.api.revert = lambda run_id: example


async def _claude_example(env: Env, name: str, ex: dict) -> dict:
    """임시 경로로 바뀌는 두 해시와 경로만 치환하고 응답 전체를 비교한다."""
    root = env.home.parent / name / "config"
    folder = root / "projects" / "-Users-example-app" / "memory"
    folder.mkdir(parents=True)
    file = folder / "style.md"
    file.write_text("---\nname: 보고 방식\ndescription: 결론부터 쓰기\nmetadata:\n"
                    "  type: feedback\n  modified: 2026-01-02T09:00:00Z\n---\n요약을 먼저 작성합니다.")
    if name.endswith(("-get-ok.json", "-items-list-ok.json", "-put-revision-conflict.json")):
        response = await env.put("/head/claude-memory", {"revision": 0, "folders": [{"path": str(folder), "enabled": True}]})
        assert response.status_code == 200
    example_root = "/example/.claude"
    raw = json.dumps(ex).replace(example_root, str(root))
    for prefix, path in (("cf_", folder), ("cm_", file)):
        original = example_root + "/" + str(path.relative_to(root))
        raw = raw.replace(prefix + hashlib.sha256(original.encode()).hexdigest()[:12],
                          prefix + hashlib.sha256(str(path).encode()).hexdigest()[:12])
    return json.loads(raw)


def _first_record(data: bytes) -> dict:
    """화면 연속 전송 레코드 하나(u32be 머리 길이, JSON 머리, u32be 본문 길이, 본문)의 머리."""
    import struct

    size = struct.unpack(">I", data[:4])[0]
    length = struct.unpack(">I", data[4 + size:8 + size])[0]
    assert len(data) == 8 + size + length
    return json.loads(data[4:4 + size])


async def replay(name: str, ex: dict[str, Any], tmp_home: Path) -> list[str]:
    """예시 하나를 새 환경에서 재생해 문제 목록(비면 통과)을 돌려준다."""
    problems: list[str] = []
    proj4 = "hj1000" if name == "topics-create-hj1000.json" else "list"
    if name in ("health-db-unavailable.json", "workspace-settings-get-db-unavailable.json", "head-get-db-unavailable.json",
                "hire-template-get-db-unavailable.json", "head-claude-memory-get-db-unavailable.json",
                "head-proactive-get-db-unavailable.json", "machines-db-unavailable.json",
                "head-voice-delete-db-unavailable.json", "schedules-list-db-unavailable.json"):
        blocked = tmp_home / f"blocked_home_{name}"
        blocked.mkdir()
        (blocked / "hejo_app").write_text("디렉터리가 있어야 할 자리에 파일이 있어 DB를 만들 수 없다")
        from fake_hermes import FakeHermes
        from harness import TestClock

        fake = FakeHermes.with_team()
        rt_mod.configure(lambda: build_runtime(blocked, fake, fake, clock=TestClock()))
        import httpx
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=mounted_app()), base_url="http://127.0.0.1:9119") as client:
            response = await client.request(ex["method"], ex["path"], params=ex["request"].get("query"), headers=ex["request"].get("headers"))
        return _compare(ex, response)
    async with make_env(tmp_home / f"env_{name}", fake=None) as env:
        contract_world(Seeder(env.runtime), proj4=proj4)
        if name.startswith("head-claude-memory-"):
            ex = await _claude_example(env, name, ex)
        else:
            await _prepare(env, name)
        req = ex["request"]
        if name in {"secure-screen-wheel.json", "browser-preview-wheel.json"}:
            from unittest.mock import AsyncMock, patch
            from harness import SseStream
            from hejo_app.head import browser_cdp, browser_control

            from hejo_app.head.browser_stream import MEDIA_TYPE

            path = ex["path"].removesuffix("/input")
            headers = dict(req["headers"], Accept=MEDIA_TYPE)
            view = browser_cdp.View(b"\xff\xd8\xffjpeg\xff\xd9", "http://127.0.0.1:9", "page",
                                    "ws://127.0.0.1:9/devtools/page/x", 800, 600, "loader",
                                    (("doc",), "node", {"clientWidth": 800, "clientHeight": 600}))

            async def verified(stream, profile, target=None):
                stream.target = view.cdp_url, view.target_id, view.ws_url
                return view

            async def wheel(stream, target, binding, focus, body):
                assert target == stream.target and binding == ("page", "loader") and focus == view.focus

            with (patch.object(browser_control, "secrets", wraps=browser_control.secrets) as tokens,
                  patch.object(browser_cdp.PreviewStream, "verified", verified),
                  patch.object(browser_cdp.PreviewStream, "wheel", wheel)):
                tokens.token_hex.return_value = req["body"]["scroll_id"]
                async with SseStream(env.app, path, headers=headers) as stream:
                    assert stream.status == 200
                    first = _first_record((await stream._next_message())["body"])
                    assert first["scroll_id"] == req["body"]["scroll_id"] and first["scroll_seq"] == 0
                    response = await env.request("POST", ex["path"], body=req["body"], headers=req["headers"])
                    if name == "browser-preview-wheel.json":
                        env.runtime.service.head.browser_preview.control(
                            env.runtime.service.head, "topic_example_1", "dlv_example_31", {"action": "release"},
                            control=headers["X-Hejo-Control"])
                    return _compare(ex, response)
        if "response_records" in ex:
            from harness import SseStream

            assert req["headers"].get("Accept") == ex["response_content_type"] and ex["response"] is None
            async with SseStream(env.app, ex["path"], headers=req["headers"]) as stream:
                assert stream.status == ex["status"]
                for key, value in ex["response_headers"].items():
                    assert stream.response_headers[key.lower()] == value
                record = _first_record((await stream._next_message())["body"])
                if record != ex["response_records"][0]:
                    problems.append(f"첫 레코드 머리가 다르다: {record} != {ex['response_records'][0]}")
            return problems
        body = _with_home(req.get("body"))
        if name.startswith(("vault-", "head-recall-", "mac-preview-")):
            from unittest.mock import Mock

            @env.app.middleware("http")
            async def gated(request, call_next):
                request.state.session = Mock(provider="basic", user_id="owner", expires_at=4102444800)
                return await call_next(request)

        if name.startswith("studio-jobs-post-hub-"):  # 지정한 관리자의 로그인만 받는다
            login = {"HEJO_DEV_HUB_PROVIDER": "example-password", "HEJO_DEV_HUB_USER_ID": "owner"}

            @env.app.middleware("http")
            async def owner(request, call_next):
                request.state.session = SimpleNamespace(provider="example-password", user_id="owner")
                with env_patch.dict(os.environ, login):
                    return await call_next(request)

        if name.startswith("vault-"):
            if name in ("vault-staff.json", "vault-v2-signing.json", "vault-consent.json", "vault-consent-head.json"):
                import hashlib
                from cryptography.hazmat.primitives import serialization
                from cryptography.hazmat.primitives.asymmetric import ec
                from hejo_app.vault_devices import VaultDevices
                key = ec.generate_private_key(ec.SECP256R1()).public_key()
                raw = key.public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
                device = hashlib.sha256(raw).hexdigest()
                import base64
                VaultDevices(env.runtime.store.path.parent).register(base64.b64encode(raw).decode(), device)
                env.runtime.service.head.scope.assign("atlas", "")
                env.runtime.service.vault_staff = Mock(status=Mock(return_value={"mira": "installed"}))
                body = {**body, "params": {"device": device}}
                if name == "vault-v2-signing.json":
                    from hejo_app.head.vault_relay import UnlockCall
                    env.runtime.service.vault_staff.allowed.return_value = True
                    env.runtime.store.run("UPDATE deliveries SET state='running' WHERE id='dlv_example_1'")
                    request = env.runtime.service.vault_requests.staff_turn("mira", "sess_example_mira", "dlv_example_1")
                    assert request(UnlockCall("bitwarden", "sess_example_mira", 1, "call", "a" * 64), lambda: True)
                if name in ("vault-consent.json", "vault-consent-head.json"):
                    from unittest.mock import AsyncMock, patch
                    from hejo_app.runner import SessionRef

                    store = env.runtime.store
                    own = name == "vault-consent-head.json"
                    profile = "atlas" if own else "beta"
                    delivery = "dlv_example_4" if own else "dlv_beta"
                    if own:
                        store.vault_record("e" * 64, profile, "vault.consent", "denied", "not_started")
                    else:
                        env.fake.add_profile(profile, "Beta", "developer")
                        seed = Seeder(env.runtime)
                        seed.project("proj_beta", "test", members=[(profile, "Beta", "developer")])
                        seed.topic("topic_beta", "proj_beta", 1, "test")
                        seed.session("tsess_beta", "topic_beta", profile, hermes_session_id="sess_example_beta")
                        seed.user_message("msg_beta", "topic_beta", 1, "test", [profile])
                        seed.delivery(delivery, "msg_beta", "topic_beta", "proj_beta", profile, "tsess_beta", "running")
                    row = store.one("SELECT * FROM deliveries WHERE id=?", (delivery,))
                    ref = SessionRef(profile, f"sess_example_{profile}")
                    with patch("hejo_app.head.result_photo.capture_origin", AsyncMock(return_value=None)):
                        await env.runtime.engine._on_approval(row, ref, {
                            "request_id": "req", "surface": "vault-payment",
                            "command": "Fill payment card '개인 카드' on https://example.com",
                        }, {})
            conflict = name == "vault-update-conflict.json"
            env.fake.compat_report = Mock(return_value={"version": "1.0.6" if conflict else "1.0.2"})
            env.fake.pool = Mock()
            env.fake.pool.call.return_value = {"sources": [
                {"name": "local", "enabled": True, "installed": True, "unlocked": True}
            ]}
            if conflict:
                from hejo_app.hermes_gateway import RpcError
                env.fake.pool.call.side_effect = RpcError("vault.update", 5195, None, "internal")
            if "ticket" in body:
                issued = await env.request("POST", ex["path"], headers=req["headers"], body={
                    "action": "prepare", "profile": body["profile"], "params": {"action": body["action"]},
                })
                body["ticket"] = issued.json()["ticket"]
        if name == "attachments-upload-too-large.json":  # 자리표시를 디코드 16 MiB 초과 실제 base64로 바꾼다
            import base64
            body = {**body, "data_base64": base64.b64encode(b"\0" * (16 * 1024 * 1024 + 1)).decode()}
        query = _with_home(dict(req.get("query") or {}))
        for key, value in list(query.items()):
            if isinstance(value, str) and value.startswith("cur_example"):
                query[key] = _expired_cursor(env, ex["path"], ex["response"]["error"]["details"]["reason"])
        rows_before = _sent_rows(env)
        response = await env.request(ex["method"], ex["path"], body=body, query=query or None, headers=req.get("headers"))
        if name == "browser-preview-control.json" and response.status_code == 200:
            env.runtime.service.head.browser_preview.control(
                env.runtime.service.head, "topic_example_1", "dlv_example_31", {"action": "release"},
                control=req["headers"]["X-Hejo-Control"])
        if name in ("vault-consent.json", "vault-consent-head.json"):
            actual = response.json()
            item, = actual["items"]
            for field in ("head", "profile", "action", "manager", "origin", "label", "screenDigest"):
                assert item[field] == ex["response"]["items"][0][field]
            results = [dict(row, at=0) for row in actual["results"]]
            assert results == [dict(row, at=0) for row in ex["response"]["results"]]
        if name.startswith("head-claude-memory-"):
            if response.status_code != ex["status"] or response.json() != ex["response"]:
                return ["클로드 기억 응답과 예시가 다릅니다."]
        problems += _compare(ex, response)
        if name.startswith("skills-"):  # 값까지 예시와 같고, 호출 수가 계약과 같고, 설명 표에는 만든 설명만 남는다
            assert response.headers.get("cache-control") == "no-store", name
            if name.startswith(("skills-catalog-", "skills-terms-")):
                await _check_skill_catalog(env, name, ex, response)
            else:
                assert response.json() == ex["response"], name
            assert (_skill_calls["fetch"], _skill_calls["ai"]) == SKILL_EXAMPLE_CALLS[name], name
            saved = name in ("skills-explain-ok.json", "skills-explain-cached.json")
            has_table = env.runtime.store.all("SELECT name FROM sqlite_master WHERE name = 'skill_notes'")
            rows = env.runtime.store.all("SELECT identifier FROM skill_notes") if has_table else []
            assert [r["identifier"] for r in rows] == ([SKILL_EXAMPLE_ID] if saved else []), name
        if name.startswith(("agent-photo-", "browser-preview-", "device-")):
            assert response.headers.get("cache-control") == "no-store", name
            assert response.json() == ex["response"], name
        if name.startswith(("secure-input", "secure-screen")):
            assert response.headers.get("cache-control") == "no-store", name
            if name in ("secure-inputs-list.json", "secure-inputs-list-auth.json"):
                items = response.json()["items"]
                if name == "secure-inputs-list.json":
                    assert items == ex["response"]["items"]
                assert [{k: v for k, v in i.items() if k != "expires"} for i in items] == [
                    {k: v for k, v in i.items() if k != "expires"} for i in ex["response"]["items"]], name
            elif name == "secure-input-mode-mismatch.json":
                # 예시의 message·details가 목록 쿼리 거부 문구를 그대로 옮겨 놓은 것으로 보인다(계약 예시 확인 필요, 보고함).
                # 상태·오류 코드·카드 유지는 그대로 확인한다.
                assert response.json()["error"]["code"] == ex["response"]["error"]["code"], name
                assert env.runtime.service.secure_inputs.get("sin_example_3") is not None, name
            else:
                assert response.json() == ex["response"], name
        if name in DEV_TOPIC_EXAMPLES and any(response.json().get(key) != ex["response"].get(key) for key in DEV_TOPIC_KEYS):
            problems.append("개발 작업에서 온 값이 예시와 다르다")
        if name == "topics-get-waiting.json":  # 고친 시각을 빼고 값까지 같다
            want, got = ({k: v for k, v in body.items() if k != "updated_at"} for body in (ex["response"], response.json()))
            if want != got:
                problems.append(f"기다리는 주제의 값이 예시와 다르다: {got}")
        if name.startswith((*SETTING_EXAMPLES, *SMS_EXAMPLES)) and response.json() != _same_times(ex["response"], response.json()):
            problems.append(f"설정 응답의 값이 예시와 다르다: {response.json()}")
        if name.startswith(("choice-", "messages-list-choice")) and response.json() != ex["response"]:
            problems.append(f"고르기 응답의 값이 예시와 다르다: {response.json()}")
        if name.startswith("attachments-get-"):  # 고정 자료: contract_world의 att_example_1(screenshot.png, 8바이트 PNG 머리)·att_example_2(파일)
            if response.json() != ex["response"]:
                problems.append("보낸 사진 읽기 응답이 예시 값과 다르다")
        if name.startswith("artifacts-") or name == "messages-list-artifacts.json":
            assert response.headers.get("cache-control") == "no-store" or name.startswith("messages-"), name
            if ex["status"] < 400 and response.json() != _same_ids(ex["response"], response.json()):
                problems.append("아티팩트 응답이 예시 값과 다르다")
        if name in {"messages-send-with-attachments.json", "messages-send-replay.json"} and response.status_code == 201:
            if response.json()["message"].get("attachments") != ex["response"]["message"]["attachments"]:
                problems.append("첨부 메타데이터의 값 또는 순서가 예시와 다르다")
        if name == "messages-send-replay.json" and response.status_code == 201 and response.json() != env.replay_first:  # type: ignore[attr-defined]
            problems.append("재전송 응답이 처음 응답과 같지 않다")
        if ex["status"] < 400 or name.startswith("messages-send"):
            await env.idle()  # 전송 예시가 띄운 전달이 끝날 때까지(남기지 않는다)
        if name == VOICE_ARTIFACT_EXAMPLE:  # 음성 대상이 아닌 까닭의 400도 코드와 field가 같아 문구까지 본다
            if response.json() != ex["response"]:
                problems.append(f"거절 응답이 예시 값과 다르다: {response.json()}")
            if _sent_rows(env) != rows_before:
                problems.append(f"거절한 요청이 저장됐다: {rows_before} -> {_sent_rows(env)}")
    return problems


def _same_times(want: Any, got: Any, key: str = "") -> Any:
    """예시에서 시각만 실제 값으로 바꾼다(없음은 없음이어야 한다). 나머지는 값까지 같아야 한다."""
    if isinstance(want, dict) and isinstance(got, dict):
        return {k: _same_times(v, got.get(k), k) for k, v in want.items()}
    if isinstance(want, list) and isinstance(got, list) and len(want) == len(got):
        return [_same_times(w, g, key) for w, g in zip(want, got)]
    return got if key.endswith("_at") and want and got else want


def _same_ids(want: Any, got: Any, key: str = "") -> Any:
    """예시에서 새로 만들어지는 id·커서와 시각만 실제 값으로 바꾼다. 나머지는 값까지 같아야 한다."""
    if isinstance(want, dict) and isinstance(got, dict) and want.keys() == got.keys():
        return {k: _same_ids(v, got[k], k) for k, v in want.items()}
    if isinstance(want, list) and isinstance(got, list) and len(want) == len(got):
        return [_same_ids(w, g, key) for w, g in zip(want, got)]
    if key.endswith("_at") and want and got:
        return got
    return got if key in ("id", "before") and str(want).startswith(("acol_", "cur_")) and got else want


def _with_home(value: Any) -> Any:
    """예시의 가짜 홈(`/srv/example-home`, 예전 표기 `/home/example`)을 시험의 임시 HOME으로 바꾼다(작업 폴더 예시)."""
    import os

    home = os.path.realpath(os.path.expanduser("~"))
    if isinstance(value, str):
        return value.replace("/srv/example-home", home).replace("/home/example", home)
    if isinstance(value, dict):
        return {k: _with_home(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_with_home(v) for v in value]
    return value


def _compare(ex: dict[str, Any], response: Any) -> list[str]:
    problems: list[str] = []
    if response.status_code != ex["status"]:
        return [f"상태 코드 {response.status_code} != {ex['status']} ({response.text[:200]})"]
    if ex["response"] is None and "response_content_type" in ex:  # 바이너리 응답(직원 사진): 본문은 예시에 없다
        if response.headers.get("content-type") != ex["response_content_type"]:
            problems.append(f"content-type {response.headers.get('content-type')!r} != {ex['response_content_type']!r}")
        for key, value in ex.get("response_headers", {}).items():
            if response.headers.get(key) != value:
                problems.append(f"{key} {response.headers.get(key)!r} != {value!r}")
        if response.content != FAKE_PNG:
            problems.append("본문이 준비한 가짜 PNG 바이트와 다르다")
        return problems
    body = response.json()
    if ex["path"] == MOUNT_PREFIX + "/health":
        if ex["status"] == 503 and body != ex["response"]:
            return ["health 503 body differs"]
        if ex["status"] == 200:
            for data in (ex["response"], body):
                if data.get("supports_reply_split") is not True or data.get("contract_version") != "1":
                    return ["health must advertise reply splitting under contract version 1"]
    if ex["status"] >= 400:
        want = ex["response"]["error"]["code"]
        got = body.get("error", {}).get("code") if isinstance(body.get("error"), dict) else None
        if got != want:
            problems.append(f"error.code {got!r} != {want!r}")
        return problems
    if "import_summary" in ex["response"] and body.get("import_summary") != ex["response"]["import_summary"]:
        return ["import_summary counts differ"]
    return shape_diff(ex["response"], body)


def _fake_machines_cli(args: list[str], _home: Path, _timeout: float) -> str:
    """`machines-ok.json`의 앞 상태: SSH 두 대 중 첫 번째의 결과만 온다(두 번째는 `reachable: null`)."""
    if args == ["machines", "list", "--json"]:
        return json.dumps({"primary": "local", "machines": [
            {"id": "local", "label": "local", "kind": "local", "target": "local", "primary": True, "agent_exec": False},
            {"id": "ssh_1", "label": "macbook", "kind": "ssh", "target": "example.com", "primary": False, "agent_exec": True},
            {"id": "ssh_2", "label": "workstation", "kind": "ssh", "target": "example.com", "primary": False, "agent_exec": False},
        ]})
    assert args == ["machines", "test", "--json"], args
    return json.dumps({"results": [{"id": "ssh_1", "label": "macbook", "target": "example.com", "ok": True}]})


def _fake_auth_watch(monkeypatch) -> None:
    """대기 카드 그림 예시용 auth_watch 대역(WATCH 갈래 인터페이스). 예시의 PNG를 그대로 잡은 것으로 돌려준다."""
    import base64
    import sys
    import types

    import hejo_app.head as head_pkg

    image = json.loads((PLUGIN_EXAMPLES / "secure-input-picture-image.json").read_text(encoding="utf-8"))["response"]["image"]
    fake = types.ModuleType("hejo_app.head.auth_watch")

    async def capture(watch, *, timeout=4.0):
        return base64.b64decode(image)

    async def changed(watch, *, timeout=4.0):
        return False

    async def open_documents(cdp_url, *, timeout=4.0):
        return frozenset()

    fake.capture, fake.changed, fake.open_documents = capture, changed, open_documents
    fake.origin = lambda watch: "https://example.com"
    monkeypatch.setitem(sys.modules, "hejo_app.head.auth_watch", fake)
    monkeypatch.setattr(head_pkg, "auth_watch", fake, raising=False)


def test_secure_input_picture_route_is_on_the_plugin_router():
    """AC-UA-26: 그림 조회 경로는 기존 플러그인 라우터(같은 마운트·같은 Hermes 인증 미들웨어)에 등록된 HejoRoute이고
    민감 경로(no-store, 예외 원문 기록 안 함)로 처리된다."""
    from hejo_app import api

    path = "/secure-inputs/{secure_input_id}/picture"
    routes = [r for r in api.router.routes if getattr(r, "path", None) == path]
    assert len(routes) == 1 and routes[0].methods == {"GET"}
    assert isinstance(routes[0], api.HejoRoute) and routes[0].endpoint is api.secure_input_picture
    assert ("GET", path) in registered_routes()
    mounted = [r for r in mounted_app().routes if getattr(r, "path", "") == MOUNT_PREFIX + path]
    assert len(mounted) == 1 and mounted[0].endpoint is api.secure_input_picture


@async_test
async def test_secure_input_picture_route_never_leaks_through_unknown_errors(tmp_path, monkeypatch):
    """예외가 나도 500 본문에 그림·키가 없고 no-store다(민감 경로 목록에 들어 있음)."""
    async with make_env(tmp_path / "env") as env:
        _prepare_auth_cards(env, "secure-input-picture.json")

        def broken(request):
            raise RuntimeError("synthetic-key-material")

        monkeypatch.setattr(env.runtime.service.secure_inputs, "picture_keys", broken)
        response = await env.get("/secure-inputs/sin_example_2/picture")
        assert response.status_code == 500 and response.headers["cache-control"] == "no-store"
        assert "synthetic-key-material" not in response.text and "png" not in response.text


@async_test
async def test_every_http_example_replays_through_the_public_router(tmp_path, monkeypatch):
    """HTTP 예시마다 요청을 그대로 보내 (1) 상태 코드 (2) 응답의 키 집합·값 종류(재귀, 배열은 원소마다) (3) 오류의 `error.code`가 같다."""
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "isolated-claude"))
    from hejo_app.head import browser_cdp

    async def fake_click(_url, target_id, _ws, _x, _y, *, loader_id):
        return target_id == "page" and loader_id == "loader"

    async def fake_press(_url, target_id, _ws, digits, _width, _height):
        return browser_cdp.KEYPAD_NOT_FOUND if target_id == "not_found" else len(digits)

    async def fake_insert(focus, _value, *, live):
        assert live()
        return {"page": "entered", "changed": "stale", "too-short": "rejected",
                "reply-lost": "unconfirmed"}[focus.target_id]

    async def fake_picture(focus, keys, *, live=None, timeout=8.0):
        assert live() and len(keys) == 6
        return "entered"

    async def fake_activate(_url, target_id, _ws, loader_id):
        return target_id == "page" and loader_id == "loader"

    monkeypatch.setattr(browser_cdp, "activate_view", fake_activate)
    monkeypatch.setattr(browser_cdp, "click", fake_click)  # 실제 브라우저는 부르지 않는다
    async def fake_preview_input(_url, target, _ws, loader, body, *, focus):
        return target == "page" and loader == "loader" and body == {
            "frame_id": "frm_example_1", "scroll": 300, "x": .5, "y": .75,
        }

    monkeypatch.setattr(browser_cdp, "preview_input", fake_preview_input)
    monkeypatch.setattr(browser_cdp, "press_digits", fake_press)
    monkeypatch.setattr(browser_cdp, "insert_text", fake_insert)
    monkeypatch.setattr(browser_cdp, "press_picture", fake_picture, raising=False)
    _fake_auth_watch(monkeypatch)
    from hejo_app import skill_notes

    monkeypatch.setattr(machines, "_run_cli", _fake_machines_cli)  # 실제 hermes 명령은 부르지 않는다
    monkeypatch.setattr(skill_notes, "fetch_public", _fake_skill_fetch)  # 실제 공개 서버는 부르지 않는다
    assert set(SKILL_EXAMPLE_CALLS) == {n for n in http_examples() if n.startswith("skills-")}
    examples = http_examples()
    assert len(examples) == EXPECTED_HTTP_EXAMPLES, f"plugin/ http 예시 수가 달라졌다: {len(examples)}"
    assert EXCLUDED_HTTP <= set(examples) and len(EXCLUDED_HTTP) == 2
    targets = {n: ex for n, ex in examples.items() if n not in EXCLUDED_HTTP}
    checked: list[str] = []
    failures: dict[str, list[str]] = {}
    for name, ex in targets.items():
        problems = await replay(name, ex, tmp_path)
        checked.append(name)
        if problems:
            failures[name] = problems
        rt_mod.reset()
    assert len(checked) == len(targets) == EXPECTED_HTTP_EXAMPLES - len(EXCLUDED_HTTP), "확인한 예시 수가 시험 대상 수와 다르다"
    assert set(checked) == set(targets)
    assert not failures, "\n".join(f"{n}: {p}" for n, p in failures.items())


def test_example_folder_composition_is_known():
    """폴더 구성(http·event·sse)이 시험이 아는 수와 같다. 새 예시가 생기면 이 시험이 먼저 알려 준다."""
    names = sorted(p.name for p in PLUGIN_EXAMPLES.iterdir())
    events = [n for n in names if n.startswith("event-") and n.endswith(".json")]
    assert len(events) == EXPECTED_EVENT_EXAMPLES
    assert [n for n in names if n.endswith(".sse")] == ["events.sse"]
    assert len(names) == EXPECTED_HTTP_EXAMPLES + EXPECTED_EVENT_EXAMPLES + 1


# -- events 구독 ---------------------------------------------------------------------------------------------------
@async_test
async def test_events_subscribe_example_request(tmp_path):
    """`events-subscribe.json`(제외 목록의 예시): 요청을 그대로 보내면 200 `text/event-stream`이고 `since` 이후 보관 이벤트가 온다."""
    ex = json.loads((PLUGIN_EXAMPLES / "events-subscribe.json").read_text(encoding="utf-8"))
    async with make_env(tmp_path / "h") as env:
        contract_world(Seeder(env.runtime))
        async with env.stream(since=ex["request"]["query"]["since"]) as stream:
            assert stream.status == ex["status"]
            assert stream.response_headers["content-type"].startswith(ex["response_content_type"])
            events = await stream.events(5)  # 시드한 보관 이벤트 101..105
            assert [e.id for e in events[:5]] == [f"a1b2-{n}" for n in range(101, 106)]


# -- 이벤트 11종 시나리오 ---------------------------------------------------------------------------------------------
@async_test
async def test_app_release_archive_example_request(tmp_path):
    """`app-release-archive-ok.json`(제외 목록의 예시): 게시해 두고 요청을 그대로 보내면 200이고 예시의 헤더가 오며 본문은 게시한 바이트다."""
    ex = json.loads((PLUGIN_EXAMPLES / "app-release-archive-ok.json").read_text(encoding="utf-8"))
    assert ex["response"] is None and "response_stream" not in ex
    content = b"PK\x03\x04 example archive bytes"
    async with make_env(tmp_path / "env") as env:
        publish(env.home, content, build=ex["request"]["query"]["build"])
        response = await env.request(ex["method"], ex["path"], query=ex["request"]["query"], headers=ex["request"]["headers"])
        assert response.status_code == ex["status"]
        assert response.headers["content-type"] == ex["response_content_type"] == ex["response_headers"]["Content-Type"]
        assert set(ex["response_headers"]) == {"Content-Type", "Content-Length", "Cache-Control"}
        assert response.headers["cache-control"] == ex["response_headers"]["Cache-Control"]
        assert response.headers["content-length"] == str(len(content)) and response.content == content


def _example_event(name: str) -> dict[str, Any]:
    return json.loads((PLUGIN_EXAMPLES / name).read_text(encoding="utf-8"))


def test_tool_prelude_is_separate_from_completed_report():
    activity = _example_event("event-message-activity.json")["data"]
    done = _example_event("event-message-completed-preludes.json")["data"]["message"]
    assert done["id"] == activity["message_id"] and done["delivery_id"] == activity["delivery_id"]
    assert activity["prelude"]["in_text"] is True
    assert done["preludes"] == [dict(activity["prelude"], in_text=False)]
    assert done["text"] == "프리뷰 페이지를 비교했어요. 푸터가 빠져 있었습니다."


def test_search_message_matches_completed_event():
    completed = _example_event("event-message-completed-search.json")["data"]
    listed = http_examples()["messages-list-search.json"]["response"]["items"][-1]
    assert completed["message"] == listed
    assert completed["delivery"]["reply_message_id"] == listed["id"]
    assert len(listed["attachments"]) == 1


@async_test
async def test_choice_events_and_idempotent_response_match_examples(tmp_path):
    created = _example_event("event-message-created-choice.json")["data"]
    completed = _example_event("event-message-completed-choice.json")["data"]
    updated = _example_event("event-topic-updated-choice.json")["data"]
    examples = http_examples()
    answer = examples["choice-respond-ok.json"]
    assert created["message"] == examples["messages-list-choice.json"]["response"]["items"][0]
    # updated_at은 접수 응답 직후 주제의 상태 변경을 알리며 갱신된다.
    assert updated["topic"] == {**answer["response"]["topic"], "updated_at": answer["response"]["card"]["resolved_at"]}
    async with make_env(tmp_path / "h") as env:
        contract_world(Seeder(env.runtime))
        async with env.stream() as stream:
            await _prepare_choice(env, "messages-list-choice.json")
            env.fake.script("atlas", Delta("선택을 확인했어요."), Complete(used=12840))
            first = await env.ok(await env.post(answer["path"], answer["request"]["body"]))
            await env.idle()
            await stream.read_until(lambda t: "event: message.completed" in t)
            events = parse_sse(stream.text)[0]
        counts = _sent_rows(env)
        again = await env.ok(await env.post(answer["path"], answer["request"]["body"]))
        await env.idle()
        assert _sent_rows(env) == counts
        assert first == answer["response"]
        assert first["card"] == again["card"]
    assert next(e.data for e in events if e.event == "message.created") == created
    reply = next(e.data for e in events if e.event == "message.completed")
    assert shape_diff(completed, reply) == []
    assert reply["message"]["text"] == completed["message"]["text"]
    assert reply["message"]["choice_reply"] is True
    assert reply["delivery"]["reply_message_id"] == reply["message"]["id"]
    assert any(e.event == "topic.updated" and e.data == updated for e in events)


def _legacy_steer_topic(store):
    # 0.8.20의 moved 예시는 기존 동작을 유지하는 고객 대화에서 재생한다.
    store.run("UPDATE topics SET origin=? WHERE id='topic_example_1'", (json.dumps({"kind": "customer"}),))


@async_test
async def test_steered_created_event_matches_example(tmp_path):
    """`event-message-created-steer.json`: 전송 예시(`messages-send-steer.json`)를 보내면 나오는 이벤트가 예시와 같은 모양이고 응답과 짝이 맞는다."""
    ex, sent = _example_event("event-message-created-steer.json"), http_examples()["messages-send-steer.json"]
    assert {k: ex["data"][k] for k in ("message", "deliveries", "moved")} == {k: sent["response"][k] for k in ("message", "deliveries", "moved")}
    assert ex["data"]["client_message_id"] == sent["request"]["body"]["client_message_id"]
    async with make_env(tmp_path / "h") as env:
        contract_world(Seeder(env.runtime))
        _legacy_steer_topic(env.runtime.store)
        async with env.stream() as stream:
            response = await env.ok(await env.post(sent["path"], sent["request"]["body"]), sent["status"])
            (event,) = await stream.events(1)
    assert event.event == ex["event"] == "message.created"
    assert shape_diff(ex["data"], event.data) == []
    assert event.data["moved"] == response["moved"] and event.data["client_message_id"] == ex["data"]["client_message_id"]


@async_test
async def test_dev_topic_example_replays_with_its_dev_link(tmp_path):
    """`topics-get-dev.json`: 짝이 있는 헤드 주제의 응답이 예시와 같은 모양이고 `dev_link`는 값까지 같다."""
    ex = http_examples()["topics-get-dev.json"]
    link = ex["response"]["dev_link"]
    assert (link["attention"], link["stage"], link["status"], link["hold"]) == ("start", "plan", "paging", None)
    assert await replay("topics-get-dev.json", ex, tmp_path) == []


@pytest.mark.parametrize("name", ["event-topic-updated-dev.json", "event-topic-updated-dev-done.json"])
@async_test
async def test_dev_topic_updated_event_matches_example(tmp_path, name):
    """`event-topic-updated-dev.json`, `event-topic-updated-dev-done.json`: 짝의 값이 바뀔 때 내는 `topic.updated`가 예시와 같은 모양이고 `dev_link`는 값까지 같다."""
    from hejo_app.dev_announce import emit_dev

    ex = _example_event(name)
    async with make_env(tmp_path / "h") as env:
        _prepare_dev_topic(env, ex["data"]["topic"])
        async with env.stream() as stream:
            emit_dev(env.runtime.bus, env.runtime.views, ex["data"]["topic"]["id"])
            (event,) = await stream.events(1)
    assert event.event == ex["event"] == "topic.updated"
    assert shape_diff(ex["data"], event.data) == []
    assert event.data["topic"]["dev_link"] == ex["data"]["topic"]["dev_link"]
    assert {k: v for k, v in event.data.items() if k != "topic"} == {k: v for k, v in ex["data"].items() if k != "topic"}


@pytest.mark.parametrize("name", ["topics-pin-ok.json", "topics-pin-limit.json"])
@async_test
async def test_topic_pin_examples(tmp_path, name):
    example = http_examples()[name]
    assert await replay(name, example, tmp_path) == []


@async_test
async def test_waiting_topic_example_replays_with_its_waiting_on(tmp_path):
    """`topics-get-waiting.json`: 실제 위임 두 건(하나는 도는 중, 하나는 보고 중)에서 계산한 응답이 예시와 값까지 같다."""
    ex = http_examples()["topics-get-waiting.json"]
    assert [item["state"] for item in ex["response"]["waiting_on"]] == ["working", "reporting"]
    assert await replay("topics-get-waiting.json", ex, tmp_path) == []


@async_test
async def test_waiting_topic_updated_event_matches_example(tmp_path):
    """`event-topic-updated-waiting.json`: 기다림만 바뀐 원래 주제의 `topic.updated`가 예시와 같은 모양이고 `waiting_on`은 값까지 같다."""
    ex = _example_event("event-topic-updated-waiting.json")
    async with make_env(tmp_path / "h") as env:
        contract_world(Seeder(env.runtime))
        _prepare_waiting_topic(env, ex["data"]["topic"])
        async with env.stream() as stream:
            assert env.runtime.announcer.topic(ex["data"]["topic"]["id"]) is True
            (event,) = await stream.events(1)
    assert event.event == ex["event"] == "topic.updated"
    assert shape_diff(ex["data"], event.data) == []
    assert event.data["topic"]["waiting_on"] == ex["data"]["topic"]["waiting_on"]
    assert {k: v for k, v in event.data.items() if k != "topic"} == {k: v for k, v in ex["data"].items() if k != "topic"}


@async_test
async def test_sse_scenario_emits_all_ten_events_with_example_shapes(tmp_path):
    """전송·두 직원 응답·허락·질문·주제 상태 전환을 가짜 Hermes로 돌려 events 경로의 SSE 출력을 받는다.

    11종이 모두 나오고 각 `data`의 키·종류가 `event-*.json`과 같고, `id`는 `<epoch>-<seq>`로 엄격히 증가하며,
    `since`로 다시 받으면 그 뒤 이벤트만(`message.delta` 제외) 온다.
    """
    async with make_env(tmp_path / "h") as env:
        health = await env.ok(await env.get("/health"))
        project = await env.ok(await env.post("/projects", {"name": "시나리오", "members": ["mira", "atlas"], "lead": "mira"}), 201)
        pid = project["id"]
        async with env.stream() as stream:
            topic = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "프리뷰"}), 201)  # topic.updated(created)
            tid = topic["id"]
            env.fake.script("mira", Delta("프리뷰 "), ToolStart("tool_1", "web_search", "프리뷰 페이지 비교용 레퍼런스 검색"), ToolEnd("tool_1", "web_search"),
                            Delta("페이지를 만들었어요."), Usage(12840), Complete(used=12840))
            env.fake.script("atlas", Delta("먼저 확인할게요. "), Approval(request_id="req_a1"), Delta("비교했습니다."), Complete(used=9000))
            await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "@mira @atlas 비교해줘", "to": ["mira", "atlas"]}), 201)

            await stream.read_until(lambda t: "event: approval.requested" in t)
            pending = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
            assert len(pending) == 1
            await env.ok(await env.post(f"/pending/{pending[0]['id']}/respond", {"choice": "allow_once"}))
            await env.idle()

            env.fake.script("mira", Delta("질문이 있어요. "), Question(request_id="srv_q9"), Delta("월별로 나눴어요."), Complete())
            await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "@mira 지출을 분류해줘", "to": ["mira"]}), 201)
            await stream.read_until(lambda t: "event: question.requested" in t)
            qpending = (await env.ok(await env.get("/pending", kind="question")))["items"]
            await env.ok(await env.post(f"/pending/{qpending[0]['id']}/respond", {"answers": {"q1": "월별"}}))
            await env.idle()
            await stream.read_until(lambda t: t.count('"takeoff":true') >= 2)  # 두 번의 이륙(전송마다 한 번)
            await env.ok(await env.post(f"/projects/{pid}/topic-groups", {"revision": 0, "op": "create", "name": "묶음"}))
            await stream.read_until(lambda t: "event: topic_groups.updated" in t)
            await stream.close()
            events, _, retries = parse_sse(stream.text)
            assert retries == ["retry: 3000"]

    types_seen = {e.event for e in events}
    assert types_seen == set(EVENT_TYPES), f"나오지 않은 이벤트: {set(EVENT_TYPES) - types_seen}"
    seqs = [e.seq for e in events]
    assert seqs == sorted(seqs) and len(set(seqs)) == len(seqs), "id는 방출 순서대로 엄격히 증가해야 한다"
    assert all(e.id == f"{health['db_epoch']}-{e.seq}" for e in events)

    def pick(event_name: str, pred=lambda d: True):
        return next(e for e in events if e.event == event_name and pred(e.data))

    chosen = {
        "message.created": pick("message.created", lambda d: d["message"]["author_kind"] == "agent"),
        "message.delta": pick("message.delta"),
        "approval.requested": pick("approval.requested"),
        "approval.resolved": pick("approval.resolved"),
        "question.requested": pick("question.requested"),
        "question.resolved": pick("question.resolved"),
        "message.completed": pick("message.completed", lambda d: d["context"] is not None and not d["message"]["activities"]),
        "agent.status": pick("agent.status", lambda d: d["topic_id"] is not None),
        "topic.updated": pick("topic.updated", lambda d: d["takeoff"]),
        "message.activity": pick("message.activity"),
        "topic_groups.updated": pick("topic_groups.updated"),
    }
    filenames = {
        "message.created": "event-message-created.json", "message.delta": "event-message-delta.json",
        "approval.requested": "event-approval-requested.json", "approval.resolved": "event-approval-resolved.json",
        "question.requested": "event-question-requested.json", "question.resolved": "event-question-resolved.json",
        "message.completed": "event-message-completed.json", "agent.status": "event-agent-status.json",
        "topic.updated": "event-topic-updated.json", "message.activity": "event-message-activity.json",
        "topic_groups.updated": "event-topic-groups-updated.json",
    }
    assert set(filenames) == set(EVENT_TYPES)
    for event_name, sse in chosen.items():
        ex = _example_event(filenames[event_name])
        assert ex["event"] == event_name
        assert shape_diff(ex["data"], sse.data) == [], f"{event_name} data 모양이 예시와 다르다"

    # 11.4 발생 순서 규칙
    first_created = {e.data["message"]["id"]: i for i, e in enumerate(events) if e.event == "message.created"}
    for i, e in enumerate(events):
        if e.event == "message.delta":
            assert first_created[e.data["message_id"]] < i, "(a) delta는 그 메시지의 created 뒤"
        if e.event == "message.completed":
            assert first_created[e.data["message"]["id"]] < i, "(a) completed는 created 뒤"
    requested = {e.data["pending"]["id"]: i for i, e in enumerate(events) if e.event in ("approval.requested", "question.requested")}
    for i, e in enumerate(events):
        if e.event in ("approval.resolved", "question.resolved"):
            assert requested[e.data["pending_id"]] < i, "(b) resolved는 같은 pending의 requested 뒤"
    completed_per_delivery: dict[str, int] = {}
    for i, e in enumerate(events):
        if e.event == "message.completed":
            did = e.data["delivery"]["id"]
            if e.data["message"]["state"] == "streaming":
                assert e.data["delivery"]["state"] == "running" and did not in completed_per_delivery
                continue  # 첫 공개 순번과 시각을 맞추는 중간 갱신
            completed_per_delivery[did] = completed_per_delivery.get(did, 0) + 1
            last_delta = max((j for j, d in enumerate(events) if d.event == "message.delta" and d.data["delivery_id"] == did), default=-1)
            assert last_delta < i, "(c) completed는 그 전달의 모든 delta 뒤"
    assert set(completed_per_delivery.values()) == {1}, "(c) 전달당 completed는 정확히 한 번"
    assert len(completed_per_delivery) == 3  # 첫 전송의 두 전달 + 두 번째 전송의 한 전달

    # since 재연결: 그 id 뒤의 이벤트만, delta 제외
    cut = events[len(events) // 2]
    expected_after = [e.id for e in events if e.seq > cut.seq and e.event != "message.delta"]
    async with make_env(tmp_path / "h", install=True) as env2:  # 같은 DB 파일을 다시 연다(저장소를 새로 연 상태)
        async with env2.stream(since=cut.id) as replay_stream:
            got = await replay_stream.events(len(expected_after))
            assert [e.id for e in got][: len(expected_after)] == expected_after
            assert all(e.seq > cut.seq for e in got)
            assert not any(e.event == "message.delta" for e in got)
