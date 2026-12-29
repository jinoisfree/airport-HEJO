"""임시 SQLite에서 예약 갱신, 즉시 요청, 철회와 백업의 경계를 확인한다."""
import asyncio
from datetime import datetime, timedelta
from unittest.mock import Mock, patch

import pytest

from hejo_app.clock import format_ts
from hejo_app.errors import ApiError
from hejo_app.head.recall_service import RecallService
from hejo_app.head.recall_sync import RecallSync


SUNDAY = datetime(2026, 5, 17, 3).astimezone()
BEFORE = SUNDAY - timedelta(seconds=1)
ROW = dict(id="item", conversation="chat", branch="one", role="user", text="기록",
           at=format_ts(BEFORE), modified=format_ts(BEFORE))


@pytest.fixture
def service(tmp_path, mem):
    clock = Mock()
    clock.now.return_value = BEFORE
    service = RecallService(tmp_path, mem, clock, guard=Mock(return_value=True))
    service.store.configure(0, "first", "paseo", "local", False, False)
    service.store.ingest(1, "first", "local", [ROW], format_ts(BEFORE))
    yield service
    service.store.close()


def test_sunday_pending_and_restart(service):
    store = service.store
    asyncio.run(service.sync.tick())
    assert store.status()["sources"][0]["state"] == "ready"
    assert not service.backups.names()
    service.clock.now.return_value = SUNDAY
    with patch.object(store, "refresh", wraps=store.refresh) as refresh:
        asyncio.run(service.sync.tick())
        asyncio.run(RecallSync(service).tick())
        refresh.assert_called_once_with(1, "first")
    service.handle(dict(op="refresh", revision=1))
    pending = store.status()
    row, = pending["sources"]
    assert (row["state"], row["last_success"]) == ("pending", format_ts(BEFORE))
    with pytest.raises(ValueError):
        store.ingest(1, "first", "local", [dict(ROW, id="other"), dict(ROW, role="")], format_ts(SUNDAY))
    assert store.status() == pending
    store.ingest(1, "first", "local", [ROW], format_ts(SUNDAY))
    asyncio.run(RecallSync(service).tick())
    assert store.status()["sources"][0]["state"] == "ready"


def test_offline_catchup_and_revocation(service):
    service.clock.now.return_value = SUNDAY + timedelta(days=2)
    service.guard.return_value = False
    asyncio.run(service.sync.tick())
    service.guard.return_value = True
    assert service.store.status()["sources"][0]["state"] == "ready"
    asyncio.run(service.sync.tick())
    assert service.store.status()["sources"][0]["state"] == "pending"
    service.handle(dict(op="disconnect", source="first", revision=1, confirm=True))
    with pytest.raises(ApiError):
        service.store.ingest(1, "first", "local", [ROW], format_ts(SUNDAY))
    asyncio.run(service.sync.tick())
    assert not service.store.status()["sources"]
    assert not service.store.search("기록")


def test_immediate_refresh_merges_with_schedule(service):
    service.handle(dict(op="refresh", revision=1, source="first"))
    service.clock.now.return_value = SUNDAY
    with patch.object(service.store, "refresh", wraps=service.store.refresh) as refresh:
        asyncio.run(service.sync.tick())
        refresh.assert_not_called()


def test_daily_backup_and_restart(service):
    service.store.configure(1, "first", "paseo", "local", False, True)
    with patch.object(service.backups, "create", wraps=service.backups.create) as create:
        asyncio.run(service.sync.tick())
        asyncio.run(service.sync.tick())
        create.assert_called_once_with(2)
        service.clock.now.return_value = SUNDAY + timedelta(days=1)
        asyncio.run(service.sync.tick())
        assert create.call_count == 2
        asyncio.run(RecallSync(service).tick())
        assert create.call_count == 3
        assert len(service.backups.names()) == 1


@pytest.mark.parametrize("broken", ["data", "conversations"])
def test_one_failing_job_neither_stops_nor_reaches_the_other(service, broken):
    sync = service.sync

    async def run():
        ran = {name: asyncio.Event() for name in ("data", "conversations")}

        def work(name):
            async def tick():
                ran[name].set()
                if name == broken:
                    raise RuntimeError
            return tick

        with patch.object(service.data, "tick", work("data")), patch.object(sync, "tick", work("conversations")):
            sync.start()
            try:
                await asyncio.wait_for(asyncio.gather(*(event.wait() for event in ran.values())), timeout=3)
            finally:
                await sync.stop()

        tries = []

        async def failing():
            tries.append(1)
            if len(tries) == 3:
                sync._stop.set()
            raise RuntimeError

        sync._stop = asyncio.Event()
        await asyncio.wait_for(sync._run(failing, 0), timeout=3)
        assert len(tries) == 3

    asyncio.run(run())


def test_data_backup_runs_while_conversations_are_off(tmp_path, mem, clock, monkeypatch):
    monkeypatch.delenv("HEJO_RECALL_VOLUME_UUID", raising=False)
    service = RecallService(tmp_path, mem, clock)
    assert not service.enabled

    async def run():
        ran = asyncio.Event()

        async def tick():
            ran.set()

        with patch.object(service.data, "tick", tick):
            service.sync.start()
            try:
                await asyncio.wait_for(ran.wait(), timeout=3)
            finally:
                await service.sync.stop()

    asyncio.run(run())


def test_background_shutdown_waits_for_storage(service):
    async def run():
        service.clock.now.return_value = SUNDAY
        loop = asyncio.get_running_loop()
        started = asyncio.Event()
        refresh = service.store.refresh

        def notify(*args):
            loop.call_soon_threadsafe(started.set)
            refresh(*args)

        with patch.object(service.store, "refresh", side_effect=notify):
            service.sync.start()
            service.sync.start()
            try:
                await asyncio.wait_for(started.wait(), timeout=3)
            finally:
                await service.sync.stop()
        assert service.store.status()["sources"][0]["state"] == "pending"

    asyncio.run(run())
