"""예약의 기동과 한 번의 점검을 서비스와 함께 확인한다."""

import pytest

from harness import async_test, make_env, new_topic
from hejo_app.runtime import reset


@async_test
async def test_startup_does_not_touch_a_daily_job_that_has_not_moved(tmp_path, caplog):
    caplog.set_level("INFO", logger="hejo_app")
    home = tmp_path / "home"
    async with make_env(home) as env:
        _, topic = await new_topic(env)
        env.runtime.store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES ('d1', ?, 'mira', '정리', ?)",
                              (topic, "2026-01-03T00:00:00Z"))
    for _ in range(2):
        reset()
        async with make_env(home) as env:
            store = env.runtime.store
            [old] = store.all("SELECT topic_id, prompt, due FROM daily_jobs")
            assert tuple(old) == (topic, "정리", "2026-01-03T00:00:00Z")
            assert store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0 and env.cron.calls == []
            assert await env.ok(await env.get("/schedules")) == {"schedules": [], "moving": 1, "choice_supported": True}
    assert "정리" not in caplog.text and "mira" not in caplog.text


@pytest.mark.parametrize("broken", ["make", "transfer", "signals", "results"])
@async_test
async def test_poll_keeps_working_after_an_independent_failure(tmp_path, monkeypatch, caplog, broken):
    async with make_env(tmp_path / "home") as env:
        schedules = env.runtime.service.schedules
        called = []

        def step(name):
            called.append(name)
            if name == broken:
                raise RuntimeError("예약의 비공개 내용")
            return []

        async def signals():
            step("signals")

        async def results():
            step("results")

        monkeypatch.setattr(schedules.maker, "step", lambda: step("make"))
        monkeypatch.setattr(schedules.transfer, "recover", lambda: step("transfer"))
        monkeypatch.setattr(schedules.signals, "tick", signals)
        monkeypatch.setattr(schedules.results, "tick", results)
        await schedules.tick()
        assert called == ["make", "transfer", "signals", "results"]
        assert "예약의 비공개 내용" not in caplog.text
