"""0.8.19가 가져온 고객 카드와 아직 가져오지 않은 옛 채널 행을 함께 확인한다."""

import io
import json
import os
import subprocess
import sys
import tarfile
from dataclasses import replace

import pytest

from fake_customers import card_board
from fake_hermes import Complete, Delta
from harness import REPO_ROOT, async_test, make_env
from hejo_app.constants import CUSTOMER_TOOL_NAMES
from hejo_app.customer_channel import row_to_message
from hejo_app.runner import CustomerRow
from test_stage10_sync import example, messages_of, sid, topics_of

RELEASE = "b7b84b2f7b732c3b6f6a1895c7e4f740e3ec76f0"  # v0.8.19

# 옛 판의 가짜 채널과 실제 가져오기 코드로 임시 DB를 만든다. 새 판의 상수는 쓰지 않는다.
BUILD = """
import asyncio, json, os, sys
from dataclasses import asdict, replace
from pathlib import Path
sys.path[:0] = ["tests", "."]
from harness import make_env
from hejo_app.customer_channel import row_to_message
from test_hv14_card_holding import holding_topic, sid
from test_stage10_sync import messages_of

async def build():
    async with make_env(Path(os.environ["HERMES_HOME"])) as env:
        pid, tid, ws = await holding_topic(env)
        rows = env.customers.read_history("mira", sid(1))
        card = next(row for row in rows if row.message_uid == "u-card")
        # 새 이름의 카드를 0.8.19는 가져오지 못한다. 읽는 쪽부터 갱신해야 한다.
        call, = card.tool_calls
        renamed = dict(call, function=dict(call["function"], name="customer_card_show"))
        assert row_to_message(card)[1] is not None
        assert row_to_message(replace(card, tool_calls=(renamed,))) is None
        print(json.dumps([pid, tid, ws, (await messages_of(env, tid))[-1], asdict(card)]))

asyncio.run(build())
"""


def test_new_card_call_and_unrelated_tools():
    board = card_board()
    for name in ("customer_card_show", "customer_card_show_other", None, []):
        call = {"function": {"name": name, "arguments": json.dumps(board)}}
        row = CustomerRow(id=1, role="assistant", tool_calls=(call,))
        expected = (board["markdown"], board, None) if name == "customer_card_show" else None
        assert row_to_message(row) == expected


@pytest.mark.parametrize("name", CUSTOMER_TOOL_NAMES)
def test_waiting_and_sent_cards_match_the_api_example(name):
    items = example("messages-list-card.json")["response"]["items"]
    for item in (items[1], items[4]):
        call = {"function": {"name": name, "arguments": json.dumps(item["card"])}}
        row = CustomerRow(id=item["seq"], role="assistant", tool_calls=(call,))
        assert row_to_message(row) == (item["text"], item["card"], None)


@async_test
async def test_saved_and_late_customer_cards_survive_upgrade(tmp_path, hermes_home):
    if subprocess.run(["git", "cat-file", "-e", RELEASE + "^{commit}"], cwd=REPO_ROOT, capture_output=True).returncode:
        pytest.skip("0.8.19 커밋이 이 사본의 Git 기록에 없다")
    packed = subprocess.check_output(["git", "archive", RELEASE, "plugin", "docs/api-examples"], cwd=REPO_ROOT)
    with tarfile.open(fileobj=io.BytesIO(packed)) as archive:
        archive.extractall(tmp_path / "release", filter="data")
    env_vars = {key: os.environ[key] for key in ("PATH", "HOME", "HERMES_HOME")}
    result = subprocess.run([sys.executable, "-I", "-B", "-c", BUILD], check=True, timeout=60,
                            cwd=tmp_path / "release/plugin", env=env_vars, capture_output=True, text=True)
    pid, tid, ws, saved, raw = json.loads(result.stdout.splitlines()[-1])
    card = CustomerRow(**raw)
    async with make_env(hermes_home) as env:
        for source, uid in (("instagram", "u-card"), ("naver_talk", "late")):
            root = sid(1, source)
            env.customers.add_session("mira", root, source=source, cwd=ws)
            env.customers.rows["mira", root] = [replace(card, message_uid=uid)]
        await env.runtime.customers.run_once()
        await env.runtime.customers.run_once()
        topics = await topics_of(env, pid)
        assert len(topics) == 2 and all(t["status"] == "HOLDING" for t in topics)
        original = await messages_of(env, tid)
        assert len(original) == 2 and original[-1] == saved
        other, = [t for t in topics if t["id"] != tid]
        late, = await messages_of(env, other["id"])
        assert late["card"] == saved["card"]
        assert saved["card"]["next"] == ["승인", "거절", "의견", "종결"]
        for topic, source, text in ((tid, "instagram", "거절"), (other["id"], "naver_talk", "종결")):
            env.fake.bind_session(sid(1, source), "mira")
            env.fake.script("mira", Delta("확인했어요."), Complete())
            await env.ok(await env.post(f"/topics/{topic}/messages", {"text": text}), 201)
            await env.idle()
        assert [(c["session"], c["text"], c["context_block"]) for c in env.fake.calls_of("run_turn")] == [
            (sid(1), "거절", None), (sid(1, "naver_talk"), "종결", None)]
        assert not env.fake.calls_of("open_session")
        # 옛 카드의 다시 읽기와 새 도구로 게시한 결과가 한 기록에 공존한다.
        result_board = card_board("거절함", next_buttons=())
        result_call = {"function": {"name": "customer_card_show", "arguments": json.dumps(result_board)}}
        env.customers.rows["mira", sid(1)].append(replace(
            card, id=100, message_uid="result", display_metadata={"customer_delivery_id": "result"},
            timestamp=card.timestamp + 1, tool_calls=(result_call,)))
        await env.runtime.customers.run_once()
        await env.runtime.customers.run_once()
        cards = [m["card"] for m in await messages_of(env, tid) if m.get("card")]
        assert cards == [saved["card"], result_board]
