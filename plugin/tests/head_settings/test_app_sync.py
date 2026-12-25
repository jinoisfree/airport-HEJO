"""맥 앱에 바라는 값의 전달과 결과 판정, 맥별 보고의 수명, 화면 열기 요청(계약 6절 **맥 앱 설정**)."""

from __future__ import annotations

import asyncio
import json
import threading
from pathlib import Path

import pytest

from harness import TestClock, async_test
from hejo_app.errors import ApiError
from hejo_app.head_settings.app_sync import AppSync, Settled
from hejo_app.head_settings.row import UNKNOWN
from hejo_app.store import Store

EXAMPLES = Path(__file__).resolve().parents[3] / "docs" / "api-examples" / "plugin"
KEYS = {"app.theme", "app.pet_size", "app.pet_position"}
A, B, C = "mac-example-1", "mac-example-2", "mac-example-3"
DAY = 24 * 3600


@pytest.fixture
def clock() -> TestClock:
    return TestClock()


@pytest.fixture
def store(tmp_path, clock) -> Store:
    s = Store(tmp_path / "hejo_app" / "hejo.db", clock)
    yield s
    s.close()


@pytest.fixture
def sync(store, clock) -> AppSync:
    return AppSync(store, clock, keys=KEYS, open_wait=0.02)


def report(device: str, *results: tuple, values: dict | None = None, at: str = "2026-01-01T00:00:00Z", **more) -> dict:
    """맥의 보고 본문. 결과는 `(key, revision, ok)` 또는 `(key, revision, ok, reason)`."""
    return {"device_id": device, "active_at": at, "seen_revision": 0, "values": values or {},
            "results": [dict(zip(("key", "revision", "ok", "reason"), r)) for r in results], **more}


def settled_by(sync: AppSync, device: str, *results: tuple) -> list[Settled]:
    return sync.put(report(device, *results))[1]


def seen(sync: AppSync, device: str) -> dict:
    """그 맥이 받는 값을 `{key: (값, 번호)}`로."""
    return {key: (v["value"], v["revision"]) for key, v in sync.get(device)["values"].items()}


def example(name: str) -> dict:
    return json.loads((EXAMPLES / f"{name}.json").read_text(encoding="utf-8"))


# -- 계약 예시 ----------------------------------------------------------------------------------------------------------
def test_contract_examples(sync):
    sync.want("app.theme", "dark", change_id="set_1")
    got = example("app-settings-get-ok")
    assert sync.get(got["request"]["query"]["device_id"]) == got["response"]
    put = example("app-settings-put-ok")
    answer, settled = sync.put(put["request"]["body"])
    assert answer == put["response"]
    assert settled == [Settled("set_1", "applied")]


def test_contract_example_errors(sync):
    bad_get, bad_put = example("app-settings-get-invalid"), example("app-settings-put-invalid")
    with pytest.raises(ApiError) as e:
        sync.get(bad_get["request"]["query"]["device_id"])
    assert (e.value.status, e.value.body()) == (400, bad_get["response"])
    with pytest.raises(ApiError) as e:
        sync.put(bad_put["request"]["body"])
    assert (e.value.status, e.value.body()) == (400, bad_put["response"])


# -- 결과 판정(R8) ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("other, expected", [(None, []), (True, ["applied"]), (False, ["failed"])])
def test_one_of_two_macs_fails(sync, other, expected):
    """두 대 중 한 대가 실패하면, 다른 한 대가 보고 전이면 정해지지 않고 성공이면 applied, 실패면 failed."""
    sync.put(report(A)), sync.put(report(B))
    n = sync.want("app.theme", "dark", change_id="set_1")
    assert settled_by(sync, A, ("app.theme", n, False, "적용하지 못했습니다.")) == []
    results = [] if other is None else [("app.theme", n, other)]
    assert [s.state for s in settled_by(sync, B, *results)] == expected


def test_failure_after_success_is_ignored(sync):
    sync.put(report(A)), sync.put(report(B))
    n = sync.want("app.theme", "dark", change_id="set_1", undo=True)
    assert settled_by(sync, A, ("app.theme", n, True)) == [Settled("set_1", "applied", undo=True)]
    assert settled_by(sync, B, ("app.theme", n, False, "실패")) == []
    assert settled_by(sync, A, ("app.theme", n, False, "실패")) == []


def test_success_after_failed_becomes_applied(sync):
    n = sync.want("app.theme", "dark", change_id="set_1")
    assert settled_by(sync, A, ("app.theme", n, False, "적용하지 못했습니다.")) == [
        Settled("set_1", "failed", reason="적용하지 못했습니다.")]
    assert settled_by(sync, B) == []                                    # 새 맥이 와도 failed는 그대로다
    assert seen(sync, B) == {"app.theme": ("dark", n)}
    assert settled_by(sync, B, ("app.theme", n, True)) == [Settled("set_1", "applied")]


def test_the_same_report_twice_settles_once(sync):
    n = sync.want("app.theme", "dark", change_id="set_1")
    m = sync.want("app.pet_size", 100, change_id="set_2")
    body = report(A, ("app.theme", n, True), ("app.pet_size", m, False, "실패"), values={"app.theme": "dark"})
    first, settled = sync.put(body)
    assert {(s.change_id, s.state) for s in settled} == {("set_1", "applied"), ("set_2", "failed")}
    assert sync.put(body) == (first, [])


def test_report_of_a_covered_request_is_ignored(sync):
    """같은 key의 새 값이 옛 값을 덮으면 옛 번호의 성공도 실패도 새 요청의 결과가 아니다."""
    old = sync.want("app.theme", "dark", change_id="set_1")
    new = sync.want("app.theme", "light", change_id="set_2")
    assert seen(sync, A) == {"app.theme": ("light", new)}
    assert settled_by(sync, A, ("app.theme", old, True)) == []
    assert settled_by(sync, A, ("app.theme", old, False, "실패")) == []
    assert settled_by(sync, A, ("app.theme", new, True)) == [Settled("set_2", "applied")]


def test_result_needs_both_key_and_revision(sync):
    n = sync.want("app.theme", "dark", change_id="set_1")
    assert settled_by(sync, A, ("app.pet_size", n, True), ("app.none", 99, True)) == []


# -- 30일 지난 맥 -------------------------------------------------------------------------------------------------------
def test_forgetting_an_old_mac_judges_again_with_the_rest(sync, clock):
    sync.put(report(A))
    clock.advance(10 * DAY)
    sync.put(report(B))
    n = sync.want("app.theme", "dark", change_id="set_1")
    assert settled_by(sync, B, ("app.theme", n, False, "실패")) == []
    clock.advance(20 * DAY)
    assert (sync.known_macs(), sync.tick()) == (2, [])                  # 꼭 30일은 아직 알려진 맥이다
    clock.advance(1)
    assert sync.known_macs() == 1
    assert sync.tick() == [Settled("set_1", "failed", reason="실패")]
    assert sync.tick() == []


def test_no_mac_left_keeps_the_request_unsettled(sync, clock):
    sync.put(report(A)), sync.put(report(B))
    n = sync.want("app.theme", "dark", change_id="set_1")
    settled_by(sync, A, ("app.theme", n, False, "실패"))
    clock.advance(31 * DAY)
    assert sync.tick() == []
    assert (sync.known_macs(), sync.value("app.theme")) == (0, UNKNOWN)
    assert seen(sync, C) == {"app.theme": ("dark", n)}


@pytest.mark.parametrize("ticked", [True, False])
def test_mac_back_after_30_days_is_like_a_new_one(sync, clock, ticked):
    """주기 작업이 아직 지우지 않았어도 같다. 이미 적용된 값은 다시 주지 않고 아직인 값만 준다."""
    sync.put(report(A))
    n = sync.want("app.theme", "dark", change_id="set_1")
    clock.advance(DAY)
    settled_by(sync, B, ("app.theme", n, True))
    waiting = sync.want("app.pet_size", 120, change_id="set_2")
    assert seen(sync, A) == {"app.theme": ("dark", n), "app.pet_size": (120, waiting)}
    clock.advance(30 * DAY)
    if ticked:
        sync.tick()
    assert seen(sync, A) == {"app.pet_size": (120, waiting)}
    sync.put(report(A))
    assert seen(sync, A) == {"app.pet_size": (120, waiting)}


# -- 맥이 받는 값 -------------------------------------------------------------------------------------------------------
def test_new_mac_gets_only_what_no_mac_has_applied(sync):
    sync.put(report(A))
    done = sync.want("app.theme", "dark", change_id="set_1")
    settled_by(sync, A, ("app.theme", done, True))
    waiting = sync.want("app.pet_size", 120, change_id="set_2")
    assert seen(sync, B) == {"app.pet_size": (120, waiting)}
    assert sync.get(B)["revision"] == waiting
    assert sync.known_macs() == 1                                       # GET은 맥을 등록하지 않는다
    sync.put(report(B))
    settled_by(sync, A, ("app.pet_size", waiting, True))
    assert seen(sync, B) == {"app.pet_size": (120, waiting)}            # 등록할 때 아직이던 값은 뒤에 적용돼도 계속 준다


def test_known_mac_that_was_off_still_gets_an_applied_value(sync):
    sync.put(report(A)), sync.put(report(B))
    n = sync.want("app.theme", "dark", change_id="set_1")
    settled_by(sync, A, ("app.theme", n, True))
    assert seen(sync, B) == {"app.theme": ("dark", n)}


def test_dropped_request_is_not_sent_or_judged(sync):
    n = sync.want("app.theme", "dark", change_id="set_1")
    m = sync.want("app.pet_size", 120, change_id="set_2")
    sync.drop("set_1")
    assert seen(sync, A) == {"app.pet_size": (120, m)}
    assert settled_by(sync, A, ("app.theme", n, True)) == []


# -- 맥 전용 값 ---------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("ok, state", [(True, "applied"), (False, "failed")])
def test_mac_only_value_is_for_that_mac_alone(sync, ok, state):
    sync.put(report(A)), sync.put(report(B))
    n = sync.want("app.logout", True, change_id="set_1", device_id=A)
    assert seen(sync, A) == {"app.logout": (True, n)}
    assert seen(sync, B) == {} and sync.get(B)["revision"] == n
    assert settled_by(sync, B, ("app.logout", n, ok)) == []             # 다른 맥의 보고로는 정해지지 않는다
    assert [s.state for s in settled_by(sync, A, ("app.logout", n, ok))] == [state]
    assert seen(sync, A) == {}
    assert settled_by(sync, A, ("app.logout", n, ok)) == []


def test_mac_only_value_of_two_macs_do_not_cover_each_other(sync):
    n = sync.want("app.logout", True, change_id="set_1", device_id=A)
    m = sync.want("app.logout", True, change_id="set_2", device_id=B)
    assert (seen(sync, A), seen(sync, B)) == ({"app.logout": (True, n)}, {"app.logout": (True, m)})
    with pytest.raises(ApiError):
        sync.want("app.logout", True, change_id="set_3", device_id="mac@1")


# -- 번호 ---------------------------------------------------------------------------------------------------------------
def test_revision_never_goes_back(tmp_path, clock):
    path = tmp_path / "again" / "hejo.db"
    store = Store(path, clock)
    sync = AppSync(store, clock, keys=KEYS)
    assert sync.get(A) == {"revision": 0, "values": {}}
    assert [sync.want("app.theme", v, change_id=f"set_{v}") for v in ("dark", "light")] == [1, 2]
    assert sync.want("app.logout", True, change_id="set_3", device_id=A) == 3
    settled_by(sync, A, ("app.logout", 3, True))
    sync.drop("set_light")
    store.close()

    store = Store(path, clock)
    sync = AppSync(store, clock, keys=KEYS)
    assert sync.get(A) == {"revision": 3, "values": {}}
    assert sync.want("app.theme", "dark", change_id="set_4") == 4
    store.close()


def test_restored_server_continues_after_the_number_a_mac_has_seen(sync):
    """서버 DB를 옛 백업으로 되돌리면 번호가 작아진다. 맥은 이미 본 번호보다 큰 요청만 적용한다."""
    answer, _settled = sync.put(report(A) | {"seen_revision": 40})
    assert answer == {"revision": 40, "values": {}}
    assert sync.want("app.theme", "dark", change_id="set_1") == 41
    assert seen(sync, A) == {"app.theme": ("dark", 41)}
    assert sync.put(report(B) | {"seen_revision": 3})[0]["revision"] == 41      # 작은 번호는 되돌리지 않는다


def test_requests_and_reports_survive_a_restart(store, clock):
    before = AppSync(store, clock, keys=KEYS)
    before.put(report(A)), before.put(report(B))
    n = before.want("app.theme", "dark", change_id="set_1")
    before.put(report(A, ("app.theme", n, False, "실패"), values={"app.theme": "light"}, at="2026-01-01T09:00:00Z"))
    after = AppSync(store, clock, keys=KEYS)
    assert (after.known_macs(), after.value("app.theme")) == (2, "light")
    assert [s.state for s in settled_by(after, B, ("app.theme", n, False, "실패"))] == ["failed"]


def test_threads_get_different_revisions(sync):
    got: list[int] = []
    threads = [threading.Thread(target=lambda i=i: got.append(sync.want("app.theme", i, change_id=f"set_{i}"))) for i in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert sorted(got) == list(range(1, 9))


# -- 이전 값 ------------------------------------------------------------------------------------------------------------
def test_value_is_from_the_mac_used_last(sync):
    assert sync.value("app.theme") is UNKNOWN
    sync.put(report(A, values={"app.theme": "dark"}, at="2026-01-01T09:00:00Z"))
    sync.put(report(B, values={"app.theme": "light"}, at="2026-01-01T08:00:00Z"))   # 보고는 늦었지만 먼저 쓴 맥
    assert sync.value("app.theme") == "dark"
    sync.put(report(B, values={"app.theme": "light"}, at="2026-01-01T10:00:00Z"))
    assert sync.value("app.theme") == "light"


def test_null_is_a_value_and_missing_is_unknown(sync):
    sync.put(report(A, values={"app.pet_position": None, "app.none": 1}))
    assert sync.value("app.pet_position") is None
    assert sync.value("app.theme") is UNKNOWN
    assert sync.value("app.none") is UNKNOWN                            # 모르는 key는 버린다


def test_reported_keys_come_from_the_app_rows(store, clock, monkeypatch):
    from types import SimpleNamespace

    from hejo_app.head_settings import rows_app

    monkeypatch.setattr(rows_app, "ROWS", (SimpleNamespace(key="app.theme", mac_only=False),
                                           SimpleNamespace(key="app.server_add", mac_only=True)))
    sync = AppSync(store, clock)
    sync.put(report(A, values={"app.theme": "dark", "app.server_add": "https://example.com"}))
    assert (sync.value("app.theme"), sync.value("app.server_add")) == ("dark", UNKNOWN)


# -- 화면 열기 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_open_goes_to_the_mac_used_last_and_waits_for_it(store, clock):
    sync = AppSync(store, clock, keys=KEYS, open_wait=5)
    sync.put(report(A, at="2026-01-01T09:00:00Z")), sync.put(report(B, at="2026-01-01T08:00:00Z"))
    announced = []
    task = asyncio.create_task(sync.open("vault", "topic_1", lambda: announced.append(sync.open_topics())))
    await asyncio.sleep(0)
    assert announced == [["topic_1"]]                                   # 요청을 둔 뒤에 알린다
    assert "open" not in sync.get(B)
    request = sync.get(A)["open"]
    assert request == {"id": request["id"], "screen": "vault", "expires_at": "2026-01-01T00:01:00Z"}
    sync.put(report(B, at="2026-01-01T08:00:00Z", opened=request["id"]))    # 부탁받지 않은 맥의 말은 듣지 않는다
    sync.put(report(A, at="2026-01-01T09:00:00Z", opened="opn_other"))
    await asyncio.sleep(0)
    assert not task.done() and sync.open_topics() == ["topic_1"]
    answer, _ = await asyncio.to_thread(sync.put, report(A, at="2026-01-01T09:00:00Z", opened=request["id"]))
    assert "open" not in answer and sync.open_topics() == []
    assert await asyncio.wait_for(task, 2) is True


@async_test
async def test_open_request_lives_60_seconds(sync, clock):
    sync.put(report(A))
    assert await sync.open("vault", "topic_1") is False                 # 기다림이 끝나도 요청은 남는다
    clock.advance(59)
    assert sync.get(A)["open"]["screen"] == "vault"
    clock.advance(1)
    assert "open" not in sync.get(A) and "open" not in sync.put(report(A))[0]
    assert sync.open_topics() == []


@async_test
async def test_open_without_a_mac_makes_no_request(sync):
    announced = []
    assert await sync.open("vault", "topic_1", lambda: announced.append(1)) is False
    sync.put(report(A))
    assert (announced, sync.open_topics(), "open" in sync.get(A)) == ([], [], False)


@async_test
async def test_new_open_request_replaces_the_old_one(sync):
    def broken():
        raise RuntimeError("알림 실패")

    sync.put(report(A))
    await sync.open("vault", "topic_1")
    old = sync.get(A)["open"]["id"]
    assert await sync.open("login", "topic_2", broken) is False         # 알림이 실패해도 요청은 남는다
    assert sync.get(A)["open"]["screen"] == "login"
    sync.put(report(A, opened=old))
    assert sync.open_topics() == ["topic_2"]


# -- 본문 검사 ----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("device", [None, "", "a" * 65, "mac_1", "맥-1", "mac-1\n", 7])
def test_bad_device_id(sync, device):
    for call in (lambda: sync.get(device), lambda: sync.put(report(device))):
        with pytest.raises(ApiError) as e:
            call()
        assert (e.value.status, e.value.code, e.value.message) == (400, "invalid_request", "device_id가 필요합니다.")


@pytest.mark.parametrize("body", [
    None, [], "x",
    {k: v for k, v in report(A).items() if k != "values"},
    report(A, name="비밀값"),
    report(A, at="2026-01-01"), report(A, at="2026-13-01T00:00:00Z"), report(A, at=None),
    {**report(A), "seen_revision": -1}, {**report(A), "seen_revision": True}, {**report(A), "seen_revision": "1"},
    {**report(A), "values": []},
    report(A, values={"app.theme": "비밀값" * 1000}),
    report(A, values={"app.pet_size": float("nan")}),
    report(A, values={"app.theme": "\ud800"}),
    report(A, values={f"app.k{i}": 1 for i in range(101)}),
    {**report(A), "results": {}}, {**report(A), "results": ["비밀값"]},
    report(A, *[("app.theme", 1, True)] * 101),
    report(A, ("app.theme", 1)), report(A, ("app.theme", 1, 1)), report(A, ("app.theme", "1", True)), report(A, (1, 1, True)),
    report(A, ("app.theme", 1, False, "가" * 201)), report(A, ("app.theme", 1, False, None)),
    {**report(A), "results": [{"key": "app.theme", "revision": 1, "ok": True, "비밀값": 1}]},
    report(A, opened=""), report(A, opened=None), report(A, opened="o" * 65),
])
def test_bad_report_is_rejected_and_changes_nothing(sync, body):
    sync.want("app.theme", "dark", change_id="set_1")
    with pytest.raises(ApiError) as e:
        sync.put(body)
    assert (e.value.status, e.value.code) == (400, "invalid_request")
    text = json.dumps(e.value.body(), ensure_ascii=False)
    assert "비밀값" not in text and A not in text
    assert sync.known_macs() == 0 and seen(sync, B) == {"app.theme": ("dark", 1)}


def test_report_at_the_limits_is_accepted(sync):
    n = sync.want("app.theme", "dark", change_id="set_1")
    _answer, settled = sync.put(report("a" * 64, ("app.theme", n, False, "가" * 200), values={"app.theme": "a" * 4094}))
    assert settled == [Settled("set_1", "failed", reason="가" * 200)]
