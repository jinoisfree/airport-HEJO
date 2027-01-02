"""합성 개발과 실제 헤드 화면. 개발실 요청은 대역만 받는다."""
import asyncio
import json

import pytest

from webapp_server import _json

from harness import async_test
from test_webapp_drawer import API, browser, frames, opened  # noqa: F401

PATH = API + "/studio/jobs"


async def two_sessions(room, question=False):
    """긴 대화가 있는 개발 둘을 열 수 있게 대역을 건다. 돌려준 값을 바꾸면 다음 목록 응답이 달라진다."""
    ids = ["11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222"]
    hub = dict(items=[dict(server_id="demo", agent_id=agent_id, name=f"개발 {n}", state="running", permissions=0,
                           questions=0, updated_at="2027-01-02T01:00:00Z") for n, agent_id in enumerate(ids, 1)],
               skipped=0, sent=[])
    card = dict(id="one", kind="question", title="순서", blocked="", masked=False, detail="", fingerprint="a" * 64,
                actions=[], questions=[dict(question="어떤 순서?", header="순서", multi_select=False, options=[])])
    route = room.server._route

    async def fake(method, path, body, token, scope, receive, send):
        if path != PATH:
            return await route(method, path, body, token, scope, receive, send)
        request = json.loads(body)
        if request["command"] == "hub_list":
            return await _json(send, 200, dict(state="connected", items=hub["items"], skipped=hub["skipped"]))
        if request["command"] == "hub_message":
            hub["sent"].append((request["agent_id"], request["text"]))
            return await _json(send, 200, dict(state="accepted"))
        assert request["command"] == "hub_detail"
        name = ids.index(request["agent_id"]) + 1
        return await _json(send, 200, dict(state="connected", questions=[card] if hub.get("question", question) else [],
                           timeline=[dict(kind="assistant_message", text=f"{name}번 줄 {line}") for line in range(80)]))

    room.server._route = fake
    return hub


async def relisted(page, count):
    """목록을 다시 읽혀 개발이 그 수가 될 때까지 기다린다."""
    await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
    await page.until(lambda: page.evaluate(f"document.querySelectorAll('.hub-wall button').length === {count}"), "목록 갱신")


@pytest.mark.parametrize("target", [".hub-back textarea", ".hub-request input"])
@async_test
async def test_composing_ends_before_a_missing_session_clears_its_fields(browser, hermes_home, target):
    """일부 조회에서 고른 개발이 잠깐 빠져도 조합 중이던 초안은 남고, 돌아온 뒤 이어 쓰고 보낼 수 있다."""
    async with opened(browser, hermes_home, screen={"width": 1280, "height": 852}, still=True) as room:
        page = room.page
        hub = await two_sessions(room, question=True)
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-log", "1번 줄 79")
        await page.shows(".hub-request input")
        await page.type(target, "base ")
        for text in ("ㅎ", "하", "한"):
            await page.call("Input.imeSetComposition", {"text": text, "selectionStart": 1, "selectionEnd": 1})
        assert await page.value(target) == "base 한"

        full = hub["items"]
        hub.update(items=full[1:], skipped=1)
        await relisted(page, 1)
        assert await page.evaluate("document.querySelector('.hub-back textarea').value") == ""
        assert await page.evaluate("document.querySelector('.hub-back textarea').disabled")

        hub.update(items=full, skipped=0)
        await relisted(page, 2)
        await page.shows(".hub-request input")
        assert await page.value(target) == "base 한"
        # 시험 브라우저의 터치는 코드가 채운 칸의 커서를 앞에 두므로, 누른 뒤 커서를 끝으로 옮겨 이어 쓴다.
        await page.tap(".hub-back textarea")
        await page.evaluate("(t => t.setSelectionRange(t.value.length, t.value.length))(document.activeElement)")
        await page.call("Input.insertText", {"text": "X"})
        draft = "X" if target == ".hub-request input" else "base 한X"
        assert await page.value(".hub-back textarea") == draft
        await page.tap(".hub-back .composer-send")
        await page.shows(".hub-log", "접수됨")
        assert hub["sent"] == [(full[0]["agent_id"], draft)]


@async_test
async def test_a_removed_question_card_does_not_leave_sending_blocked(browser, hermes_home):
    """조합하던 질문 카드가 사라져도 추가 지시 칸의 글은 보내진다."""
    async with opened(browser, hermes_home, screen={"width": 1280, "height": 852}, still=True) as room:
        page = room.page
        hub = await two_sessions(room, question=True)
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-request input")
        await page.type(".hub-back textarea", "ready")
        await page.type(".hub-request input", "a")
        await page.call("Input.imeSetComposition", {"text": "한", "selectionStart": 1, "selectionEnd": 1})

        hub["question"] = False
        hub["items"][0]["updated_at"] = "2027-01-02T01:00:01Z"
        await relisted(page, 2)
        await page.until(lambda: page.evaluate("!document.querySelector('.hub-request input')"), "질문 카드 제거")
        await page.tap(".hub-back .composer-send")
        await page.shows(".hub-log", "접수됨")
        assert hub["sent"] == [(hub["items"][0]["agent_id"], "ready")]


@pytest.mark.parametrize("width,away", [(1280, "monitor"), (1280, "pair"), (1280, "topic"), (1280, "head"),
                                        (390, "monitor"), (390, "pair"), (390, "topic")])
@async_test
async def test_reading_position_survives_hiding_the_conversation(browser, hermes_home, width, away):
    """읽던 자리는 대화 기록을 숨기기 전에 남겨, 다른 화면을 다녀와도 그대로다."""
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, still=True) as room:
        page, phone = room.page, width <= 760
        topic = await room.env.ok(await room.env.get(f"/topics/{room.topic}"))
        topic["dev_link"] = dict(job_id="job_a", topic_id="topic_lead", title="짝인 개발", lead="mira",
                                 flight="HJ101", status="paging", attention="question", stage="build", hold=None)
        room.env.runtime.bus.emit("topic.updated", dict(topic=topic, previous_status=topic["status"],
                                                       reason="status", takeoff=False))
        await two_sessions(room)
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.shows(".hub-paired button", "짝인 개발")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-log", "1번 줄 79")
        scroll = "document.querySelector('.hub-log').scrollTop"
        await page.evaluate(scroll + " = 700")
        assert await page.evaluate(scroll) == 700

        if phone:
            await page.tap(".hub-nav button:nth-child(2)")
        if away == "monitor":
            await page.tap(".hub-wall button:nth-child(2)")
            await page.shows(".hub-log", "2번 줄 79")
        elif away == "pair":
            await page.tap(".hub-paired button")
            await page.shows(".hub-pair-info", "macOS")
        elif away == "head":
            await page.tap(".hub-nav button:last-child")
            await page.shows("#composer .composer-input")
        else:
            following = await room.add_topic(room.project, "이어진 주제", 1)
            after = await room.env.ok(await room.env.get(f"/topics/{following}"))
            after["continued_from"] = room.topic
            room.env.runtime.bus.emit("topic.updated", dict(topic=after, previous_status=None,
                                                           reason="created", takeoff=False))
            await page.until(lambda: page.evaluate(
                "document.querySelector('[data-testid=\"topic-title\"]').textContent.includes('이어진 주제')"
                " && !document.querySelector('#room').classList.contains('hub-dev')"), "주제 전환")
        if phone:
            await page.tap(".hub-nav button:nth-child(2)")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-log", "1번 줄 79")
        await frames(page)
        assert await page.evaluate(scroll) == 700


@async_test
async def test_selected_pair_is_a_read_only_summary_and_list_recovers(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}, still=True) as room:
        page, route = room.page, room.server._route
        topic = await room.env.ok(await room.env.get(f"/topics/{room.topic}"))
        topic["dev_link"] = dict(job_id="job_a", topic_id="topic_lead", title="짝인 개발", lead="mira",
                                 flight="HJ101", status="paging", attention="question", stage="build", hold=None)
        room.env.runtime.bus.emit("topic.updated", dict(topic=topic, previous_status=topic["status"],
                                                       reason="status", takeoff=False))
        session_ids = ["11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222"]
        items = [dict(server_id="demo", agent_id=agent_id, name="동명 개발", state="running",
                      permissions=0, questions=0, updated_at="2027-01-02T01:00:00Z") for agent_id in session_ids]
        items[0]["state"] = "waiting"
        calls = []
        sends = {agent_id: asyncio.Event() for agent_id in session_ids}
        allowed = True

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            request = json.loads(body)
            calls.append(request)
            if request["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=items)) if allowed else await _json(send, 403, {})
            if request["command"] == "hub_message":
                await sends[request["agent_id"]].wait()
                return await _json(send, 200, dict(state="unknown" if request["agent_id"] == session_ids[0] else "accepted"))
            assert request["command"] == "hub_detail" and request["agent_id"] in session_ids
            return await _json(send, 200, dict(state="connected", timeline=[], questions=[]))

        room.server._route = fake
        await page.type("#composer .composer-input", "헤드에게 남기는 초안")
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.shows(".hub-paired button", "짝인 개발")
        await page.shows(".hub-wall button", "대기 중")
        await page.shows(".hub-summary", "내 답 0")
        assert not await page.count(".hub-needs-answer")
        await page.tap(".hub-paired button")
        await page.shows(".hub-pair-info", "macOS 앱")
        assert not await page.count(".hub-back .composer:not([hidden])")
        assert not await page.evaluate("document.querySelector('.hub-back').getAnimations().length")
        await page.tap(".hub-nav button:last-child")
        await page.shows("#composer .composer-input")
        assert await page.value("#composer .composer-input") == "헤드에게 남기는 초안"
        await page.tap(".hub-nav button:nth-child(2)")
        allowed = False
        await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        await page.shows(".hub-summary", "권한 없음")
        assert not await page.count(".hub-wall button")
        assert "짝인 개발" not in await page.evaluate("document.querySelector('.hub-shell').textContent")
        allowed = True
        await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        await page.shows(".hub-paired button", "짝인 개발")
        assert await page.count(".hub-wall button") == 2
        assert all(call["command"] in {"hub_list", "hub_detail"} for call in calls)

        async def edit(index, text):
            await page.tap(f".hub-wall button:nth-child({index})")
            await page.type(".hub-back textarea", text)
            await page.tap(".hub-back .composer-send")
            await page.until(lambda: sent(index), "고른 세션으로 지시 전송")

        async def sent(index):
            return any(call["command"] == "hub_message" and call["agent_id"] == session_ids[index - 1] for call in calls)

        await edit(1, "첫째 세션 지시")
        await page.tap(".hub-nav button:nth-child(2)")
        await edit(2, "둘째 세션 지시")
        sends[session_ids[1]].set()
        await page.shows(".hub-log", "둘째 세션 지시\n접수됨")
        sends[session_ids[0]].set()
        await page.tap(".hub-nav button:nth-child(2)")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-log", "첫째 세션 지시\n접수 불명")
        assert await page.value(".hub-back textarea") == "첫째 세션 지시"
        assert "둘째 세션 지시" not in await page.evaluate("document.querySelector('.hub-log').textContent")
        sent_bodies = [call for call in calls if call["command"] == "hub_message"]
        assert [(body["agent_id"], body["text"]) for body in sent_bodies] == list(zip(session_ids, ["첫째 세션 지시", "둘째 세션 지시"]))
        assert len({body["request_id"] for body in sent_bodies}) == 2


@pytest.mark.parametrize("width,scheme,zoom", [(320, "dark", 150), (1280, "light", 100)])
@async_test
async def test_question_options_wrap_and_keep_selection_separate_from_focus(browser, hermes_home, width, scheme, zoom):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, scheme=scheme, still=True) as room:
        page, route = room.page, room.server._route
        item = dict(server_id="demo", agent_id="11111111-1111-4111-8111-111111111111", name="질문하는 개발",
                    state="waiting", permissions=0, questions=1, updated_at="2027-01-02T01:00:00Z")
        labels = ["끝 표시를 확인할 수 있어야 하는 아주 긴 한글 선택지 " * 3 + f"마지막 {n}" for n in range(1, 41)]
        card = dict(id="one", kind="question", title="검사 순서", blocked="", masked=False, detail="", fingerprint="a" * 64,
                    questions=[dict(question="어떤 순서로 진행할까요?", header="순서", multi_select=False,
                                    options=[dict(label=label, description="첫째 줄 설명\n둘째 줄 설명") for label in labels])], actions=[])

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            request = json.loads(body)
            if request["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            assert request["command"] == "hub_detail"
            return await _json(send, 200, dict(state="connected", timeline=[], questions=[card]))

        room.server._route = fake
        await page.evaluate(f"document.documentElement.style.fontSize = '{zoom}%'")
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button")
        last = ".hub-options button:nth-child(40)"
        chosen = ".hub-options button:nth-child(37)"
        await page.shows(".hub-options button", "마지막 1")
        await page.tap(chosen)
        assert await page.value(".hub-request input") == labels[36]
        assert await page.evaluate(f"""(() => {{
            const selected = document.querySelector('{chosen}');
            const focus = document.querySelector('{last}');
            focus.focus();
            const label = focus.querySelector('strong');
            return selected.getAttribute('aria-pressed') === 'true' && focus.getAttribute('aria-pressed') === 'false'
                && document.activeElement === focus && label.textContent.endsWith('마지막 40')
                && label.scrollWidth <= label.clientWidth && label.scrollHeight <= label.clientHeight
                && parseFloat(getComputedStyle(label).fontSize) >= {16 * zoom / 100}
                && document.querySelector('.hub-log').scrollWidth === document.querySelector('.hub-log').clientWidth;
        }})()""")


@async_test
async def test_hub_on_phone(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}) as room:
        page = room.page
        names = ["사진 보관함", "노선 즐겨찾기", "표 내려받기", "도서 검색", "주간 요약", "문서 정리"]
        items = [dict(server_id="demo", agent_id=f"11111111-1111-4111-8111-{i:012}",
                      name=names[i] if i < len(names) else f"개발 {i+1}",
                      state="waiting" if i < 3 else "running" if i < 9 else "disconnected" if i == 9 else "finished",
                      permissions=int(i == 0), questions=int(0 < i < 3), updated_at="2026-12-30T11:30:00Z")
                 for i in range(14)]
        route = room.server._route

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            request = json.loads(body)
            if request["command"] == "hub_list":
                return await _json(send, 200, {"state": "connected", "items": items})
            if request["command"] == "hub_message":
                return await _json(send, 200, {"state": "accepted"})
            assert request["command"] == "hub_detail"
            i = int(request["agent_id"][-2:])
            card = dict(id="one", kind="tool", title="사진 목록 확인", blocked="", masked=False,
                        detail="명령: ls -l samples\n파일: samples/gallery.json\n설명: 사진 이름을 확인합니다.",
                        fingerprint=str(i)*64, questions=[], actions=[
                            dict(id="reject", label="거절", behavior="deny"), dict(id="accept", label="허용", behavior="allow")])
            if i in (1, 2):
                card.update(kind="question", title="표시 순서", actions=[], questions=[
                    dict(question="어떤 순서로 보여 드릴까요?", header="순서", multi_select=False,
                         options=[dict(label="최신순"), dict(label="이름순")])])
            lines = [dict(kind="user_message", text="목록을 정리해 줘.", masked=False, truncated=False),
                     dict(kind="assistant_message", text="작업을 확인하고 있어요." if i < 3 else "검색 결과를 정리하고 있어요.",
                          masked=False, truncated=False)]
            return await _json(send, 200, dict(state="connected", questions=[card] if i < 3 else [], timeline=lines))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.shows(".hub-entry", "개발실")
        await page.tap(".hub-entry")
        await page.shows(".hub-wall", "도서 검색")
        await page.until(lambda: page.evaluate("document.querySelector('.hub-tower canvas').getContext('2d').getImageData(120,160,1,1).data[3] > 0"), "관제탑 그림")
        await page.shows(".hub-wall", "검색 결과를 정리하고 있어요.")
        await page.shot("devhub-390")
        assert await page.evaluate("document.querySelector('.hub-nav button:nth-child(2)').ariaCurrent === 'page'")
        for index, name in [(1, "permission"), (2, "question")]:
            await page.tap(f".hub-wall button:nth-child({index})")
            await page.shows(".hub-request")
            if index == 1:
                await page.shows(".hub-request pre", "samples/gallery.json")
            await page.evaluate("Promise.all(document.querySelector('.hub-back').getAnimations().map(a => a.finished)).then(() => true)")
            await page.shot(name + "-390")
            if index == 2:
                await page.type(".hub-request input", "가나다")
                await page.evaluate("""(() => {
                  window.edit = document.querySelector('.hub-request input');
                  edit.focus();
                  edit.setSelectionRange(1, 2);
                  edit.dispatchEvent(new CompositionEvent('compositionstart'));
                  document.querySelector('.hub-log').scrollTop = 0;
                })()""")
                items[10]["updated_at"] = "2026-12-30T11:31:00Z"
                await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
                await page.until(lambda: page.evaluate("""
                    document.querySelector('.hub-wall button:nth-child(11) small').textContent.includes(':31')
                """), "다른 개발 시각 갱신")
                assert await page.evaluate("""document.activeElement === window.edit && edit.selectionStart === 1 &&
                    edit.selectionEnd === 2 && edit.value === '가나다' && document.querySelector('.hub-log').scrollTop === 0""")
            await page.tap(".hub-nav button:nth-child(2)")
            assert await page.evaluate("document.querySelector('.hub-nav button:nth-child(2)').ariaCurrent === 'page'")
        await page.tap(".hub-wall button:nth-child(4)")
        await page.shows(".hub-back strong", "도서 검색")
        await page.shows(".hub-log", "검색 결과를 정리하고 있어요.")
        await page.evaluate("Promise.all(document.querySelector('.hub-back').getAnimations().map(a => a.finished)).then(() => true)")
        await page.shot("chat-390")
        await page.type(".hub-back textarea", "검사 결과를 알려 줘")
        await page.tap(".hub-nav button:last-child")
        await page.shows("#composer")
        await page.tap(".hub-nav button:last-child")
        assert await page.evaluate("document.querySelector('.hub-back textarea').value") == "검사 결과를 알려 줘"
        await page.tap(".hub-back button")
        await page.shows(".hub-log", "접수됨")
        await page.tap(".hub-nav button:first-child")
        before = len(room.server.requests)
        await asyncio.sleep(8.2)  # 닫은 뒤 목록 갱신 주기 하나를 넘긴다
        calls = [r.body for r in room.server.requests if r.path == PATH]
        assert not any(r.path == PATH for r in room.server.requests[before:])
        reads = [body["agent_id"] for body in calls if body["command"] == "hub_detail"]
        assert len(set(reads)) == len(reads) == 4
        assert [b["agent_id"] for b in calls if b["command"] == "hub_message"] == [items[3]["agent_id"]]


@pytest.mark.parametrize("width,gap", [(390, .12), (320, .3), (1280, .6), (1687, .9)])
@async_test
async def test_board_guard(browser, hermes_home, width, gap):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page, route = room.page, room.server._route
        answers = []
        cards = [dict(id=f"req{i}", kind="tool", title="Bash", blocked="", masked=False,
                      detail=json.dumps({"name": "Bash", "input": {"command": f"ls samples/{i}\ndate"}},
                                        indent=2), fingerprint=f"{i:064x}", questions=[],
                      actions=[dict(id="accept", label="허용", behavior="allow")]) for i in range(1, 4)]
        items = [dict(server_id="demo", agent_id=f"11111111-1111-4111-8111-{i:012}",
                      name=f"사진 정리 {i}", state="running" if i else "waiting",
                      permissions=0 if i else 3, questions=0, updated_at="2026-12-30T11:30:00Z")
                 for i in range(6)]

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            request = json.loads(body)
            if request["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=items))
            if request["command"] == "hub_answer":
                answers.append(request["question_id"])
                if len(answers) > 1:
                    return await _json(send, 422, {})
                cards.pop(0)
                return await _json(send, 200, dict(state="accepted"))
            assert request["command"] == "hub_detail"
            lines = [dict(kind="user_message", text="사진을 정리해 줘", masked=False, truncated=False),
                     dict(kind="assistant_message", text="사진 목록 확인 중", masked=False, truncated=False)]
            return await _json(send, 200, dict(state="connected", timeline=lines,
                               questions=cards if request["agent_id"] == items[0]["agent_id"] else []))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.shows(".hub-wall", "사진 정리 0")
        await asyncio.sleep(.4)
        await page.shot(f"wall-{width}")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-request")
        await asyncio.sleep(1.15)
        assert await page.evaluate(r"""document.querySelector('.hub-request pre').textContent.includes('ls samples/1\ndate')""")
        await page.shot(f"back-{width}")
        await page.evaluate("document.querySelector('.hub-log').scrollTop = 0")
        await page.shot(f"messages-{width}")
        await page.evaluate("document.querySelector('.hub-log').scrollTop = document.querySelector('.hub-request').offsetTop")
        box = await page.evaluate("""(() => {
          const r = document.querySelector('.hub-request button').getBoundingClientRect();
          return [r.x+r.width/2,r.y+r.height/2];
        })()""")
        async def touch():
            await page._touch("touchStart", *box)
            await page._touch("touchEnd")

        async def repeat():
            await asyncio.sleep(gap)
            await touch()

        async def check_receipt():
            await page.shows(".hub-request:first-of-type", "답변을 전달했어요")
            assert await page.evaluate("document.querySelectorAll('.hub-request').length === 3")

        await touch()
        await asyncio.gather(repeat(), check_receipt())
        assert answers == ["req1"]
        await page.until(lambda: page.evaluate("document.querySelectorAll('.hub-request').length === 2"), "결과 갱신")
        await page.shows(".hub-request button:enabled")
        await page.evaluate("document.querySelector('.hub-request button').focus()")
        assert await page.evaluate("document.activeElement.matches('.hub-request button')")
        key = dict(key="Enter", code="Enter", windowsVirtualKeyCode=13)
        if width == 320:
            target = await page.evaluate("""(() => {
              const r = document.activeElement.getBoundingClientRect();
              return [r.x+r.width/2,r.y+r.height/2];
            })()""")
            await page._touch("touchStart", *target)
            await asyncio.sleep(1.15)
            await page._touch("touchEnd")
            await page.evaluate("document.querySelector('.hub-request button').focus()")
        else:
            await page.call("Input.dispatchKeyEvent", dict(type="keyDown", text="\r", **key))
            await asyncio.sleep(1.15)
            await page.call("Input.dispatchKeyEvent", dict(type="keyDown", text="\r", autoRepeat=True, **key))
            await page.call("Input.dispatchKeyEvent", dict(type="keyUp", **key))
        assert answers == ["req1"]
        await page.call("Input.dispatchKeyEvent", dict(type="keyDown", text="\r", **key))
        await page.call("Input.dispatchKeyEvent", dict(type="keyUp", **key))
        await asyncio.sleep(gap)
        await page.evaluate("document.querySelector('.hub-request:last-of-type button').focus()")
        assert await page.evaluate("document.activeElement.matches('.hub-request:last-of-type button')")
        await page.call("Input.dispatchKeyEvent", dict(type="keyDown", text="\r", **key))
        await page.call("Input.dispatchKeyEvent", dict(type="keyUp", **key))
        await page.shows(".hub-log", "거절")
        await asyncio.sleep(.15)
        assert not await page.evaluate("document.querySelector('.hub-log').textContent.includes('전달 결과 모름')")
        assert answers == ["req1", "req2"]
        assert await page.evaluate("document.querySelector('.hub-screen b').textContent.startsWith('ls samples/2')")
        if width <= 760:
            assert await page.evaluate("document.querySelector('.hub-nav button:nth-child(3)').ariaCurrent === 'page'")
        assert await page.evaluate("!!document.querySelector('.hub-log .chatrow-mine .chatrow-bubble')")


@async_test
async def test_detail_recovery_and_hidden_poll(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}) as room:
        page, route = room.page, room.server._route
        calls = []
        item = dict(server_id="demo", agent_id="11111111-1111-4111-8111-111111111111", name="복구",
                    state="waiting", permissions=1, questions=0, updated_at="2026-12-30T11:30:00Z")
        card = dict(id="one", kind="tool", title="확인", blocked="", masked=False,
                    detail="경로\u202e확인\n" + "가" * 700, fingerprint="a"*64, questions=[],
                    actions=[dict(id="accept", label="허용", behavior="allow")])

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            command = json.loads(body)["command"]
            calls.append(command)
            if command == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            assert command == "hub_detail"
            if calls.count(command) == 1:
                return await _json(send, 200, dict(state="disconnected", questions=[], timeline=[]))
            return await _json(send, 200, dict(state="connected", questions=[card], timeline=[]))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button")
        await page.shows(".hub-log", "개발 대화 연결 끊김")
        assert calls.count("hub_detail") == 1
        await page.shows(".hub-log button", "다시 읽기")
        await asyncio.sleep(1.6)
        await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        await page.shows(".hub-request")
        assert calls.count("hub_detail") == 2
        assert not await page.evaluate("document.querySelector('.hub-log').textContent.includes('연결 끊김')")
        await page.tap(".hub-request summary")
        await page.shows(".hub-request pre", "경로[U+202E]확인")
        await page.evaluate("document.querySelector('.hub-log').scrollTop = 45")
        item["updated_at"] = "2026-12-30T11:31:00Z"
        await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        await page.until(lambda: page.evaluate("document.querySelector('.hub-wall small').textContent.includes(':31')"),
                         "선택한 개발 갱신")
        await asyncio.sleep(.3)
        assert calls.count("hub_detail") == 3
        assert await page.evaluate("""document.querySelector('.hub-request details').open &&
            document.querySelector('.hub-log').scrollTop === 45""")
        before = len(calls)
        await page.evaluate("""(() => {
          Object.defineProperty(document, 'hidden', {value:true, configurable:true});
          document.dispatchEvent(new Event('visibilitychange'));
        })()""")
        await asyncio.sleep(8.2)
        assert len(calls) == before


@pytest.mark.parametrize("composing", [True, False])
@async_test
async def test_draft_holds_head_request_until_manual_turn(browser, hermes_home, composing):
    from fake_hermes import Approval
    from test_webapp_drawer import HEAD

    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}, still=True) as room:
        page, route = room.page, room.server._route
        item = dict(server_id="demo", agent_id="a", name="사진 정리", state="running",
                    permissions=0, questions=0, updated_at="2026-12-30T11:30:00Z")

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            if json.loads(body)["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            assert json.loads(body)["command"] == "hub_detail"
            return await _json(send, 200, dict(state="connected", timeline=[], questions=[]))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-back strong", "사진 정리")
        field = ".hub-back textarea"
        if composing:
            await page.evaluate("""(() => {
              const t = document.querySelector('.hub-back textarea');
              t.focus();
              t.dispatchEvent(new CompositionEvent('compositionstart', {bubbles:true, data:'ㅎ'}));
            })()""")
        else:
            await page.type(field, "한글 초안")
        await room.waits(room.topic, HEAD, Approval(request_id="req_here"))
        await page.shows(".hub-nav button:last-child", "내 답 1")
        assert await page.evaluate("document.querySelector('#room').classList.contains('hub-dev')")
        if composing:
            await page.evaluate("""(() => {
              const t = document.querySelector('.hub-back textarea');
              t.value = '한글 초안';
              t.dispatchEvent(new CompositionEvent('compositionend', {bubbles:true, data:t.value}));
              t.dispatchEvent(new Event('input', {bubbles:true}));
            })()""")
        await page.tap(".hub-nav button:last-child")
        await page.shows('[data-testid="approval-card"]')
        await page.tap(".hub-nav button:last-child")
        await page.shows(".hub-back strong", "사진 정리")
        assert await page.evaluate("document.querySelector('.hub-back textarea').value") == "한글 초안"


@pytest.mark.parametrize("login", ["close", "same", "other"])
@async_test
async def test_reopen_keeps_instruction_and_only_same_question(browser, hermes_home, login):
    from test_webapp_browser import LOGIN, css, sign_in
    from webapp_server import OWNER, OTHER

    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}, still=True) as room:
        page, route = room.page, room.server._route
        item = dict(server_id="demo", agent_id="a", name="사진 정리", state="waiting",
                    permissions=0, questions=1, updated_at="2026-12-30T11:30:00Z")
        card = dict(id="one", fingerprint="a"*64, kind="question", title="순서", detail="",
                    blocked="", masked=False, actions=[], questions=[
                        dict(question="어떤 순서?", header="순서", multi_select=False, options=[])])

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            if json.loads(body)["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            assert json.loads(body)["command"] == "hub_detail"
            return await _json(send, 200, dict(state="connected", timeline=[], questions=[card]))

        room.server._route = fake
        same = login != "other"
        for index, expected in enumerate(["", "최근 순" if same else "", "", ""]):
            if index == 2:
                card["id"] = "two"
            if index == 3:
                card["id"] = "one"
            await page.tap('[data-testid="chathead-menu"]')
            await page.tap(".hub-entry")
            await page.tap(".hub-wall button:first-child")
            await page.shows(".hub-request")
            if not index:
                await page.type(".hub-request input", "최근 순")
                await page.type(".hub-back textarea", "그대로 남겨")
            else:
                assert await page.value(".hub-back textarea") == ("그대로 남겨" if same else "")
                assert await page.evaluate("document.querySelector('.hub-request input').value") == expected
            if not index and login != "close":
                room.server.expire_sessions()
                room.server.cut_streams()
                await page.shows(LOGIN)
                await sign_in(page, OWNER if same else OTHER)
                await page.shows(css("stream-state", state="live"))
            else:
                await page.tap(".hub-nav button:first-child")


@pytest.mark.parametrize("width", [390, 1280])
@pytest.mark.parametrize("via_button", [True, False])
@async_test
async def test_head_draft_does_not_undo_manual_selection(browser, hermes_home, width, via_button):
    from fake_hermes import Approval
    from test_webapp_drawer import HEAD

    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, still=True) as room:
        page, route = room.page, room.server._route
        item = dict(server_id="demo", agent_id="a", name="사진 정리", state="running",
                    permissions=0, questions=0, updated_at="2026-12-30T11:30:00Z")
        reads = []

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            if json.loads(body)["command"] == "hub_list":
                reads.append(True)
                return await _json(send, 200, dict(state="connected", items=[item]))
            assert json.loads(body)["command"] == "hub_detail"
            return await _json(send, 200, dict(state="connected", timeline=[], questions=[]))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.shows(".hub-wall button")
        if via_button:
            await page.tap(".hub-wall button:first-child")
            await page.tap(".hub-nav button:last-child")
        elif width == 390:
            await page.tap(".hub-nav button:nth-child(3)")
        await page.type("#composer .composer-input", "헤드에게 쓰던 글")
        await room.waits(room.topic, HEAD, Approval(request_id="req_here"))
        await page.shows('[data-testid="approval-card"]')
        if via_button:
            await page.tap(".hub-nav button:last-child")
        else:
            if width == 390:
                await page.tap(".hub-nav button:nth-child(2)")
            await page.tap(".hub-wall button:first-child")
        assert await page.evaluate("document.querySelector('#room').classList.contains('hub-dev')")
        item["updated_at"] = "2026-12-30T11:31:00Z"
        await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        await page.until(lambda: page.evaluate("document.querySelector('.hub-wall small').textContent.includes(':31')"),
                         "목록 갱신")
        assert len(reads) >= 2
        assert await page.evaluate("document.querySelector('#room').classList.contains('hub-dev')")
        assert await page.evaluate("document.querySelector('#composer .composer-input').value") == "헤드에게 쓰던 글"


@async_test
async def test_external_card_replacement_locks_only_new_position(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}, still=True) as room:
        page, route = room.page, room.server._route
        answers = []
        item = dict(server_id="demo", agent_id="a", name="사진", state="waiting",
                    permissions=2, questions=1, updated_at="2026-12-30T11:30:00Z")
        cards = [dict(id=f"req{i}", kind="tool", title=f"요청 {i}", blocked="", masked=False,
                      detail="date", fingerprint=f"{i:064x}", questions=[],
                      actions=[dict(id="accept", label="허용", behavior="allow")]) for i in (1, 2)]
        cards.append(dict(id="question", kind="question", title="순서", blocked="", masked=False,
                          detail="", fingerprint="c"*64, actions=[], questions=[
                              dict(question="어떤 순서?", header="순서", multi_select=False, options=[])]))

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            request = json.loads(body)
            if request["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            if request["command"] == "hub_answer":
                answers.append(request["question_id"])
                return await _json(send, 200, dict(state="accepted"))
            return await _json(send, 200, dict(state="connected", timeline=[
                dict(kind="assistant_message", text=item["updated_at"], masked=False, truncated=False)],
                questions=cards))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button:first-child")
        await page.shows(".hub-request", "요청 1")
        await page.type(".hub-request input", "최근 순")
        await asyncio.sleep(1.1)
        cards.pop(0)
        item["permissions"] = 1
        for minute in (31, 32):
            item["updated_at"] = f"2026-12-30T11:{minute}:00Z"
            await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
            await page.shows(".hub-log", item["updated_at"])
            await asyncio.sleep(.15)
            assert await page.value(".hub-request input") == "최근 순"
            await page.tap(".hub-request:first-of-type .hub-answer")
            await asyncio.sleep(.1)
            if minute == 31:
                assert answers == []
                await asyncio.sleep(1.05)
        assert answers == ["req2"]


@pytest.mark.parametrize("width", [390, 1280])
@pytest.mark.parametrize("before,after,empty", [
    ("123", "13", False), ("12", "13", False), ("12", "13", True),
    ("12", "12", True), ("12", "12", False), ("12", "123", False),
    ("123", "132", False), ("12", "132", False),
])
@async_test
async def test_guard_tracks_all_displayed_cards(browser, hermes_home, width, before, after, empty):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, still=True) as room:
        page, route = room.page, room.server._route
        answers = []
        item = dict(server_id="demo", agent_id="a", name="사진", state="waiting",
                    permissions=len(before), questions=0, updated_at="2026-12-30T11:30:00Z")
        order = before

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            request = json.loads(body)
            if request["command"] == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            if request["command"] == "hub_answer":
                answers.append(request["question_id"])
                return await _json(send, 200, dict(state="accepted"))
            cards = [dict(id="req"+i, kind="tool", title="요청 "+i, blocked="", masked=False,
                          detail="date", fingerprint=i*64, questions=[],
                          actions=[dict(id="accept", label="허용", behavior="allow")]) for i in order]
            return await _json(send, 200, dict(state="connected", timeline=[
                dict(kind="assistant_message", text=item["updated_at"], masked=False, truncated=False)],
                questions=cards))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button:first-child")
        target = ".hub-request:nth-of-type(2) .hub-answer"
        await page.shows(target)
        await asyncio.sleep(1.05)
        for minute, order in enumerate(([""] if empty else []) + [after]*3, 31):
            item.update(permissions=len(order), updated_at=f"2026-12-30T11:{minute}:00Z")
            await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
            await page.shows(".hub-log", item["updated_at"])
            if not order:
                assert await page.count(".hub-request") == 0
                continue
            if minute == (32 if empty else 31) and before != after:
                await asyncio.sleep(.15)
                await page.tap(target)
                await asyncio.sleep(.1)
                assert answers == []
                await asyncio.sleep(.85)
        await page.tap(target)
        await page.shows(".hub-request:nth-of-type(2)", "답변을 전달했어요")
        assert answers == ["req"+after[1]]


@async_test
async def test_detail_retry_keeps_only_previous_lines(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}) as room:
        page, route = room.page, room.server._route
        item = dict(server_id="demo", agent_id="11111111-1111-4111-8111-111111111111", name="복구",
                    state="running", permissions=0, questions=0, updated_at="2026-12-30T11:30:00Z")
        calls = []

        async def fake(method, path, body, token, scope, receive, send):
            if path != PATH:
                return await route(method, path, body, token, scope, receive, send)
            command = json.loads(body)["command"]
            if command == "hub_list":
                return await _json(send, 200, dict(state="connected", items=[item]))
            assert command == "hub_detail"
            calls.append(command)
            lines = [dict(kind="user_message", text="이전 지시")] if len(calls) == 1 else []
            state = "disconnected" if len(calls) == 2 else "connected"
            return await _json(send, 200, dict(state=state, questions=[], timeline=lines))

        room.server._route = fake
        await page.tap('[data-testid="chathead-menu"]')
        await page.tap(".hub-entry")
        await page.tap(".hub-wall button")
        await page.shows(".hub-log", "이전 지시")
        item["updated_at"] = "2026-12-30T11:31:00Z"
        await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        await page.shows(".hub-log button", "다시 읽기")
        await page.shows(".hub-log", "이전 지시")
        await page.tap(".hub-log button")
        await page.shows(".hub-log", "아직 대화가 없어요.")
        assert not await page.evaluate("document.querySelector('.hub-log').textContent.includes('연결 끊김')")
