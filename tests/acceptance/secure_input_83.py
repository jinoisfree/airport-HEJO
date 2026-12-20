"""83차. 그림 키를 선택한 순서대로 한 번만 누르고 그림 교체를 감지한다."""
import sys
from pathlib import Path
from unittest.mock import patch


async def exercise(conn, endpoint, port, browser, work):
    from hejo_app.head import browser_cdp as cdp

    origin = f"http://127.0.0.1:{port}"
    target, tab = await harness.open_tab(conn, origin + "/child", browser)

    async def js(code):
        return await browser._evaluate(conn, tab, code)

    top = (await conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
    binding = target, top["loaderId"]
    assert await js("""
        document.body.innerHTML = '<div id="pad" style="display:grid;grid-template-columns:repeat(3,72px)"></div>';
        window.paint = (key, label) => {
            const c = document.createElement('canvas');
            c.width = 72; c.height = 48;
            const ctx = c.getContext('2d');
            ctx.font = '24px sans-serif';
            ctx.fillText(label, 27, 32);
            key.style.backgroundImage = 'url(' + c.toDataURL() + ')';
        };
        window.hits = [];
        for(let i=0;i<10;i++) {
            const key = document.createElement('a');
            key.className = 'pad-key';
            key.style.cssText = 'width:72px;height:48px;cursor:pointer';
            if(i===9) key.style.gridColumn = '2';
            paint(key, String(i));
            key.onclick = () => {
                hits.push(i);
                if (window.change && hits.length===1) paint(pad.children[8], 'X');
            };
            pad.append(key);
        }
        true
    """)
    assert await cdp.focus_snapshot(endpoint, binding=binding, element=False) is None
    with patch.object(cdp, "_picture_origin_allowed", lambda t, r: t == r == origin, create=True):
        for case in ("normal", "before", "during"):
            assert await js("hits = []; paint(pad.children[8], '8'); window.change = "
                            + ("true" if case == "during" else "false") + "; true")
            card = await cdp.focus_snapshot(endpoint, binding=binding, element=False)
            assert card is not None and card.picture is not None, "그림 숫자판 카드 발급 실패"
            keys = card.picture.public_keys()
            grid = {(k["row"], k["column"]): k["id"] for k in keys}
            assert len(keys) == len(grid) == len(set(grid.values())) == 10
            assert all(k["png"].startswith("iVBOR") for k in keys)
            if case == "before":
                assert await js("paint(pad.children[8], 'X'); true")
            order = [grid[3, 1], grid[0, 0], grid[0, 0], grid[2, 1], grid[1, 2], grid[1, 0]]
            result = await cdp.press_picture(card, order)
            expected = {"normal": ("entered", [9, 0, 0, 7, 5, 3]),
                        "before": ("stale", []), "during": ("unconfirmed", [9])}
            assert (result, await js("hits.slice()")) == expected[case], case
            print(case, "PASS")


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import secure_input_79 as harness

    with patch.object(harness, "exercise", exercise):
        harness.main()
