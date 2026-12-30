"""합성 개발 14편과 실제 헤드 화면. 허락 API는 호출하지 않는다."""
import asyncio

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
        room.server.fail("POST", PATH, 200, {"state": "connected", "items": items})
        await page.tap(".hub-entry")
        await page.shows(".hub-wall", "도서 검색")
        await page.until(lambda: page.evaluate("document.querySelector('.hub-tower canvas').getContext('2d').getImageData(120,160,1,1).data[3] > 0"), "관제탑 그림")
        await page.shot("devhub-390")
        await page.tap(".hub-wall button:nth-child(4)")
        await page.shows(".hub-back strong", "도서 검색")
        await page.type(".hub-back textarea", "검사 결과를 알려 줘")
        await page.tap(".hub-nav button:last-child")
        await page.shows("#composer")
        await page.tap(".hub-nav button:last-child")
        assert await page.evaluate("document.querySelector('.hub-back textarea').value") == "검사 결과를 알려 줘"
        room.server.fail("POST", PATH, 200, {"state": "accepted"})
        await page.tap(".hub-back button")
        await page.shows(".hub-log", "접수됨")
        await page.tap(".hub-nav button:first-child")
        await asyncio.sleep(8.2)  # 닫은 뒤 목록 갱신 주기 하나를 넘긴다
        calls = [r.body for r in room.server.requests if r.path == PATH]
        assert [body["command"] for body in calls] == ["hub_list", "hub_message"]
        assert calls[1]["agent_id"] == items[3]["agent_id"]
