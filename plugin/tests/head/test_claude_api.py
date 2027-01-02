"""헤드 미지정 상태부터 공개 API로 확인하는 클로드 기억 계약."""

import asyncio
import os

from fake_hermes import Complete
from harness import async_test, make_env, new_topic, send
from hejo_app.constants import HEAD_SUMMARY_WINDOW_SECONDS

API = "/head/claude-memory"


@async_test
async def test_discover_reject_and_concurrent_revision(tmp_path, hermes_home, monkeypatch):
    root = tmp_path / "config"
    folder = root / "projects" / "project" / "memory"
    folder.mkdir(parents=True)
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(root))
    link = tmp_path / "alias"
    link.symlink_to(hermes_home)
    file = folder / "a.md"
    file.write_text("가상")
    async with make_env(hermes_home) as env:
        candidate = {"path": str(folder), "label": "project", "count": 1}
        initial = {"revision": 0, "folders": [], "candidates": [candidate]}
        assert await env.ok(await env.get(API)) == initial
        for path in (root, root / "projects", folder):
            assert await env.ok(await env.post(API + "/discover", {"root": str(path)})) == {"candidates": [candidate]}
        for bad in (["relative"], ["/" + "a" * 1024], [str(file)], [str(link)], [str(hermes_home)],
                    [str(hermes_home / "hejo_app")], [str(folder), str(folder) + "/."], [str(folder)] * 9,
                    [str(tmp_path / "missing")], ["\x00"], [None], [[str(folder)]]):
            response = await env.put(API, {"revision": 0, "folders": [{"path": p, "enabled": True} for p in bad]})
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid"
        assert await env.ok(await env.get(API)) == initial
        data = {"revision": 0, "folders": [{"path": str(folder), "enabled": True}]}
        attempts = await asyncio.gather(env.put(API, data), env.put(API, data))
        assert sorted(r.status_code for r in attempts) == [200, 409]
        err = next(r.json()["error"] for r in attempts if r.status_code == 409)
        assert err["code"] == "revision_conflict" and err["details"] == {"revision": 1}
        saved = await env.ok(await env.get(API))
        assert saved["revision"] == 1 and saved["candidates"] == [] and saved["folders"][0]["state"] == "ok"


@async_test
async def test_saved_folders_stay_editable_after_they_disappear(tmp_path, hermes_home, monkeypatch):
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    one, two, kept = (tmp_path / name for name in ("one", "two", "kept"))
    for root in (one, two, kept):
        root.mkdir()

    def row(path, enabled=True):
        return {"path": str(path), "enabled": enabled}

    async with make_env(hermes_home) as env:
        await env.ok(await env.put(API, {"revision": 0, "folders": [row(one), row(two), row(kept)]}))
        one.rmdir()
        two.rmdir()
        off = await env.ok(await env.put(API, {"revision": 1, "folders": [row(one), row(two), row(kept, False)]}))
        assert [(f["path"], f["enabled"], f["state"]) for f in off["folders"]] == [
            (str(one), True, "missing"), (str(two), True, "missing"), (str(kept), False, "ok")]
        saved = await env.ok(await env.put(API, {"revision": 2, "folders": [row(two), row(kept, False)]}))
        assert [f["path"] for f in saved["folders"]] == [str(two), str(kept)]
        # 새로 넣는 없는 폴더(방금 뺀 것도 새것이다), 글자가 다른 저장된 폴더, 같은 폴더 두 번
        for bad in ([row(two), row(tmp_path / "new")], [row(two), row(one)], [row(f"{two}/.")],
                    [row(two), row(two)], [row(kept), row(f"{kept}/.")]):
            response = await env.put(API, {"revision": 3, "folders": bad})
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid"
        assert await env.ok(await env.get(API)) == saved


@async_test
async def test_saved_folder_replaced_by_a_link_is_never_read(tmp_path, hermes_home, monkeypatch):
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    root, private = tmp_path / "memory", hermes_home / "private"
    root.mkdir()
    private.mkdir()
    (private / "a.md").write_text("가상")
    async with make_env(hermes_home) as env:
        body = {"folders": [{"path": str(root), "enabled": True}]}
        await env.ok(await env.put(API, {"revision": 0, **body}))
        root.rmdir()
        root.symlink_to(private)
        saved = await env.ok(await env.put(API, {"revision": 1, **body}))
        assert [(f["path"], f["state"], f["count"]) for f in saved["folders"]] == [(str(root), "unreadable", 0)]
        assert (await env.ok(await env.get(API + "/items")))["items"] == []


@async_test
async def test_item_filter_page_mask_expiry_and_disable(tmp_path, hermes_home, monkeypatch):
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    roots = [tmp_path / "one", tmp_path / "two"]
    for root in roots:
        root.mkdir()
        for i in range(3):
            file = root / f"{i}.md"
            file.write_text(("차례" if i else "기타") + "\n비밀번호: example")
            os.utime(file, (100 + i, 100 + i))
    async with make_env(hermes_home) as env:
        folders = [{"path": str(root), "enabled": True} for root in roots]
        config = await env.ok(await env.put(API, {"revision": 0, "folders": folders}))
        url = API + "/items"
        first = await env.get(url)
        assert first.headers.get("cache-control") == "no-store"
        all_items = first.json()["items"]
        assert len(all_items) == 6 and all("body" not in row for row in all_items)
        assert all_items == sorted(sorted(all_items, key=lambda i: i["id"]), key=lambda i: i["modified_at"], reverse=True)
        options = dict(folder_id=config["folders"][0]["id"], q="차례", limit=1)
        page = await env.ok(await env.get(url, **options))
        assert page["next_cursor"] == "1" and page["items"][0]["name"] == "2"
        env.clock.advance(86400)
        last = await env.ok(await env.get(url, **options, cursor="001"))
        assert last["next_cursor"] is None and last["items"][0]["name"] == "1"
        for raw in ("", " ", "-1", "+1", "1.0", "１"):
            error = await env.get(url, cursor=raw)
            assert error.status_code == 400 and error.json()["error"]["code"] == "invalid_cursor"
        for raw in ("6", "9" * 5000):
            assert (await env.ok(await env.get(url, cursor=raw))) == {"items": [], "next_cursor": None}
        for raw in (0, 101):
            assert (await env.get(url, limit=raw)).status_code == 400
        detail = url + "/" + page["items"][0]["id"]
        assert (await env.ok(await env.get(detail)))["body"] == "차례\n비밀번호: [가림]"
        folders[0]["enabled"] = False
        await env.ok(await env.put(API, {"revision": 1, "folders": folders}))
        assert (await env.get(detail)).status_code == 404
        assert (await env.ok(await env.get(url, **options)))["items"] == []


def test_all_sessions_reset_only_relevant_marks(mem, seed, tmp_path):
    from dataclasses import replace

    topic = seed.topic(seed.project())
    ids = [seed.session(topic, profile) for profile in ("mira", "atlas")]
    for revision, enabled in enumerate((True, True, False)):
        for sid in ids:
            mem.save_session_flags(replace(mem.session_flags(sid), guide_sent_at=mem.now(), index_sent_at=mem.now(),
                                           recall={"mem_sample": 1}, turn_no=1))
        mem.save_claude_settings(revision, [{"path": str(tmp_path), "enabled": enabled}])
        for sid in ids:
            flags = mem.session_flags(sid)
            assert flags.index_sent_at is None and (flags.guide_sent_at is None) == (revision != 1)
            assert flags.recall == {"mem_sample": 1} and flags.turn_no == 1


@async_test
async def test_rebuild_and_consolidate_never_copy_claude(tmp_path, hermes_home, monkeypatch):
    root = tmp_path / "memory"
    root.mkdir()
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    file = root / "memory-item.md"
    file.write_text("외부고유본문")
    before = (file.read_bytes(), file.stat().st_mtime_ns)
    async with make_env(hermes_home) as env:
        env.fake.add_profile("scribe", "Scribe")
        await env.ok(await env.put("/head", {"profile": "default", "revision": 0, "memory_profile": "scribe"}))
        await env.ok(await env.put(API, {"revision": 0, "folders": [{"path": str(root), "enabled": True}]}))
        _, topic = await new_topic(env, members=("atlas",), lead="atlas")
        await send(env, topic, "일정 확인", ["atlas"])
        await env.idle()
        summary = Complete(text='{"ops":[{"op":"upsert_summary","line":"일정 요약","body":"","keywords":[]}]}')
        env.fake.script("scribe", summary)
        env.clock.advance(HEAD_SUMMARY_WINDOW_SECONDS)
        await env.runtime.head.worker.drain()
        await env.ok(await env.post("/head/memory/rebuild", {"scope": "all", "request_id": "rebuild"}), 202)
        env.fake.script("scribe", summary)
        await env.runtime.head.worker.drain()
        env.fake.script("scribe", Complete(text='{"ops":[]}'))
        await env.ok(await env.post("/head/memory/consolidations", {}))
        assert [i.line for i in env.runtime.head.mem.items()] == ["일정 요약"]
        assert all("외부고유본문" not in c["text"] for c in env.fake.calls_of("run_turn") if c["profile"] == "scribe")
        assert env.runtime.store.scalar("SELECT count(*) FROM head_memory WHERE id LIKE 'cm_%'") == 0
        assert [i.body for i in env.runtime.head.claude.items()] == ["외부고유본문"]
    assert list(root.iterdir()) == [file] and before == (file.read_bytes(), file.stat().st_mtime_ns)
