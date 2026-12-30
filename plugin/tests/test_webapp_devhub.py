"""합성 개발 14편과 실제 헤드 화면. 허락 API는 호출하지 않는다."""
import asyncio
import json

from webapp_server import _json

from harness import async_test
from test_webapp_drawer import API, browser, opened  # noqa: F401

PATH = API + "/studio/jobs"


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
        for index, name in [(1, "permission"), (2, "question")]:
            await page.tap(f".hub-wall button:nth-child({index})")
            await page.shows(".hub-request")
            if index == 1:
                await page.shows(".hub-request pre", "samples/gallery.json")
            await page.evaluate("Promise.all(document.querySelector('.hub-back').getAnimations().map(a => a.finished)).then(() => true)")
            await page.shot(name + "-390")
            await page.tap(".hub-nav button:nth-child(2)")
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
