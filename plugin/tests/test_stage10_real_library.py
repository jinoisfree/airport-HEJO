"""10단계 실제 라이브러리 시험: 실제 `hermes_state.SessionDB`와 team-kit `conduit_chat.ensure_session`·`append_card`·`append`로 **임시 홈**에
가짜 고객 세션을 만들고, 실제 읽기 구현(`adapter.HermesCustomerSessions`)과 발견·가져오기로 읽는다.

그 라이브러리를 import할 수 있을 때만 돈다. 라이브러리 위치는 저장소에 적지 않고 환경 변수로 받는다(없으면 건너뛴다. 기본 C4는 건너뛴다).
- `HEJO_HERMES_AGENT_DIR`: Hermes 소스 루트(`hermes_state.py`가 있는 폴더)
- `HEJO_TEAMKIT_LIB`: team-kit `lib` 폴더(`hermes_team_services/`가 있는 폴더)
Hermes가 의존하는 패키지(예: `ruamel.yaml`)가 현재 파이썬에 없으면 import가 안 돼 건너뛴다(`uv run --with ruamel.yaml`로 줄 수 있다).
읽기 허용된 소스 폴더만 읽고(`home_guard.allow_read_only`) `.pyc`는 쓰지 않으며, DB·프로필은 모두 시험의 임시 `HERMES_HOME` 아래다.
"""

from __future__ import annotations

import os
import sqlite3
import sys
from pathlib import Path
from typing import Any

import pytest

import home_guard
from fake_hermes import FakeHermes
from harness import async_test, make_env, shape_diff
from hejo_app.adapter import HermesCustomerSessions
from seed import EXAMPLES
from test_stage10_sync import connect, messages_of, topics_of

import json


@pytest.fixture
def libs(monkeypatch):
    agent, teamkit = os.environ.get("HEJO_HERMES_AGENT_DIR", ""), os.environ.get("HEJO_TEAMKIT_LIB", "")
    if not agent or not teamkit:
        pytest.skip("HEJO_HERMES_AGENT_DIR·HEJO_TEAMKIT_LIB가 없어 실제 라이브러리 시험을 건너뜁니다")
    for folder in (agent, teamkit):
        home_guard.allow_read_only(folder)  # 읽기만 허용(쓰기는 그대로 막힌다). 존재 확인(stat)도 읽기라 먼저 등록한다
        if not Path(folder).is_dir():
            pytest.skip("라이브러리 폴더가 없어 실제 라이브러리 시험을 건너뜁니다")
        monkeypatch.syspath_prepend(folder)
    monkeypatch.setattr(sys, "dont_write_bytecode", True)  # 라이브러리 폴더에 .pyc를 쓰지 않는다
    hermes_state = pytest.importorskip("hermes_state")
    conduit_chat = pytest.importorskip("hermes_team_services.conduit_chat")
    return hermes_state, conduit_chat


def _sample_card(conduit_chat, kind: str = "waiting") -> dict[str, Any]:
    return conduit_chat.customer_card(
        kind, "인스타그램 DM · 고객 A", customer="배송은 언제 시작되나요?",
        reply="안녕하세요, 고객 A님. 주문 확인 후 영업일 기준 2일 안에 발송해 드립니다.", basis="배송 안내 문서 3항")


def _set_timestamp(profile_home: Path, message_uid: str, epoch: float) -> None:
    """임시 홈의 `state.db`에서 행 시각을 시험이 정한다(연결 시각 앞·뒤를 가르는 시험용. 실제 홈은 건드리지 않는다)."""
    with sqlite3.connect(profile_home / "state.db") as raw:
        assert raw.execute("UPDATE messages SET timestamp = ? WHERE message_uid = ?", (epoch, message_uid)).rowcount == 1


def _publish(conduit_chat, home: Path, session_id: str, board: dict[str, Any], client_id: str) -> str:
    return conduit_chat.append_card(home, session_id, board["cards"], next=board["next"], markdown=board["markdown"], client_id=client_id)


@async_test
async def test_real_session_db_and_conduit_cards_are_discovered_imported_and_deduped(tmp_path, hermes_home, libs):
    hermes_state, conduit_chat = libs
    profile = "black-cow"
    profile_home = hermes_home / "profiles" / profile  # `hermes_cli.profiles.get_profile_dir(profile)`이 가리키는 곳(임시 HERMES_HOME 아래)
    profile_home.mkdir(parents=True)
    fake = FakeHermes.with_team()
    fake.add_profile(profile, "Black Cow", "assistant")
    async with make_env(tmp_path / "plugin", fake=fake, customers=HermesCustomerSessions()) as env:
        body = {"name": "고객 문의", "members": [profile], "lead": profile}
        project = await env.ok(await env.post("/projects", body), 201)
        workspace = Path(project["workspace_path"])
        elsewhere = Path(os.path.expanduser("~")) / "elsewhere"
        elsewhere.mkdir()
        connected = await env.ok(await env.put(f"/projects/{project['id']}/customer-channel", {"profile": profile, "sources": ["instagram", "naver_talk"]}))
        assert connected["customer_channel"]["connected_at"] == "2026-01-01T00:00:00Z"  # 시험 시계. 아래 실제 행의 시각(지금)은 모두 그 뒤다

        # 고객 세션: 실제 conduit_chat이 만든다(id = <source>_<sha256 앞 32자>, cwd = 고객 채널 폴더, 제목 = 고객 표지)
        a = conduit_chat.ensure_session(profile_home, key="customer-a", title="  고객 A ", cwd=workspace, source="instagram")
        b = conduit_chat.ensure_session(profile_home, key="customer-b", title="톡톡 · 고객 B", cwd=workspace, source="naver_talk")
        c = conduit_chat.ensure_session(profile_home, key="customer-c", title="다른 폴더 고객", cwd=elsewhere, source="instagram")
        assert a.startswith("instagram_") and len(a) == len("instagram_") + 32

        reader = HermesCustomerSessions()
        roots = reader.list_root_sessions(profile, ("instagram", "naver_talk"))
        assert {s.id for s in roots} == {a, b, c}
        assert next(s for s in roots if s.id == a).cwd == str(workspace.resolve()) or next(s for s in roots if s.id == a).cwd == str(workspace)
        assert [s.id for s in reader.list_root_sessions(profile, ("naver_talk",))] == [b]
        assert reader.list_root_sessions("no-such-profile", ("instagram",)) == []  # state.db가 없으면 빈 결과

        notice = conduit_chat.append(profile_home, a, "고객 A님이 배송 일정을 문의했어요.", client_id="notice-1")
        waiting = _sample_card(conduit_chat)
        uid_card = _publish(conduit_chat, profile_home, a, waiting, "card-1")
        assert _publish(conduit_chat, profile_home, a, waiting, "card-1") == uid_card  # 고객 채널 쪽 중복 방지(같은 client_id)
        _publish(conduit_chat, profile_home, b, _sample_card(conduit_chat, "decision"), "card-b1")
        _publish(conduit_chat, profile_home, c, _sample_card(conduit_chat), "card-c1")
        with hermes_state.SessionDB(profile_home / "state.db") as db:  # HEJO 턴이 남기는 평범한 직원 행(customer_delivery_id 없음)
            db.append_message(a, "assistant", "승인해서 답장을 보냈어요.")  # (user 행은 Hermes가 에이전트 모듈을 끌어와 쓰지 않는다)

        stats = await env.runtime.customers.run_once()
        assert stats.topics == 2 and stats.messages == 3 and stats.skipped == 0  # c는 폴더가 달라 제외
        topics = await topics_of(env, project["id"])
        assert [t["title"] for t in topics] == ["톡톡 · 고객 B", "고객 A"]
        by_title = {t["title"]: t for t in topics}
        assert by_title["고객 A"]["origin"] == {"kind": "customer", "source": "instagram", "hermes_session_id": a}
        assert by_title["톡톡 · 고객 B"]["origin"]["source"] == "naver_talk"
        msgs = await messages_of(env, by_title["고객 A"]["id"])
        assert [m["text"] for m in msgs] == ["고객 A님이 배송 일정을 문의했어요.", waiting["markdown"]]  # HEJO 턴 행은 가져오지 않았다
        assert msgs[1]["card"] == waiting and msgs[0]["card"] is None
        store = env.runtime.store
        assert {r["hermes_message_uid"] for r in store.all("SELECT hermes_message_uid FROM messages")} >= {notice, uid_card}

        # 실제 team-kit 카드가 계약 예시(messages-list-card)의 카드와 같은 모양이다
        sample = json.loads((EXAMPLES / "plugin" / "messages-list-card.json").read_text(encoding="utf-8"))["response"]["items"][1]
        assert shape_diff(sample["card"], msgs[1]["card"]) == []
        assert msgs[1]["card"] == sample["card"] and msgs[1]["text"] == sample["text"]  # 같은 입력이면 값까지 같다(계약 예시가 실제 team-kit 출력과 같다)

        # 다시 돌려도 중복이 없고, 새 카드·새 고객만 더해진다
        assert (await env.runtime.customers.run_once()).messages == 0
        _publish(conduit_chat, profile_home, a, conduit_chat.customer_card("sent", "인스타그램 DM · 고객 A", reply="보냈습니다."), "card-2")
        stats = await env.runtime.customers.run_once()
        assert stats.messages == 1 and stats.topics == 0
        assert len(await messages_of(env, by_title["고객 A"]["id"])) == 3

        # 압축 계보: 뿌리를 끝내고 이어진 세션(tip)에 카드가 붙는다 → 주제는 뿌리 하나, tip의 카드는 그 주제로 들어오고 tip은 새 주제가 되지 않는다
        tip = a + "_tip"
        with hermes_state.SessionDB(profile_home / "state.db") as db:
            db.end_session(a, "compression")
            db.create_session(tip, "instagram", cwd=str(workspace), parent_session_id=a)
            assert db.get_compression_tip(a) == tip
        _publish(conduit_chat, profile_home, a, conduit_chat.customer_card("rejected", "인스타그램 DM · 고객 A"), "card-3")  # tip 끝에 붙는다
        assert tip not in {s.id for s in reader.list_root_sessions(profile, ("instagram", "naver_talk"))}
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and stats.messages == 1
        assert len(await topics_of(env, project["id"])) == 2
        assert len(await messages_of(env, by_title["고객 A"]["id"])) == 4
        history = reader.read_history(profile, a)
        assert len(history) == 8 and len({r.id for r in history}) == 8  # 뿌리부터 tip까지 계보 전체를 한 번씩(알림 1 + 카드 3×2행 + HEJO 턴 행 1)
        assert history[-2].tool_calls and history[-2].tool_calls[0]["function"]["name"] == "conduit_show"  # tip에 붙은 카드 행(+ 그 도구 결과 행)
        assert env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (by_title["고객 A"]["id"],)) == a  # tip으로 덮어쓰지 않는다


        # 연결 시점(10단계 보완 1): 연결 전 행만 있는 세션은 주제가 아니고, 연결 시각과 같은 초의 새 행이 오면 그때 주제가 된다(옛 카드는 가져오지 않는다)
        d = conduit_chat.ensure_session(profile_home, key="customer-d", title="옛 고객 D", cwd=workspace, source="instagram")
        old_uid = _publish(conduit_chat, profile_home, d, _sample_card(conduit_chat), "card-d-old")
        _set_timestamp(profile_home, old_uid, 1767139200.0)  # 2025-12-31T00:00:00Z: connected_at(2026-01-01T00:00:00Z) 전
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and stats.messages == 0
        assert len(await topics_of(env, project["id"])) == 2
        new_uid = _publish(conduit_chat, profile_home, d, _sample_card(conduit_chat, "decision"), "card-d-new")
        _set_timestamp(profile_home, new_uid, 1767225600.0)  # connected_at과 같은 초: 들어온다
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.messages == 1
        topic_d = next(t for t in await topics_of(env, project["id"]) if t["title"] == "옛 고객 D")
        assert [m["card"] is not None for m in await messages_of(env, topic_d["id"])] == [True]
        assert {r["hermes_message_uid"] for r in store.all("SELECT hermes_message_uid FROM messages WHERE topic_id = ?", (topic_d["id"],))} == {new_uid}
