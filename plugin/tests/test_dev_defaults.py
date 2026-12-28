"""개발 기본값의 저장과 검사(계약 6절 **개발 기본값**, 10절). 기대값은 계약과 공통 예시 `studio-defaults-*.json`에서 온다."""

from __future__ import annotations

import json
import threading
from concurrent.futures import ThreadPoolExecutor

import pytest

from harness import REPO_ROOT, TestClock
from hejo_app.dev_defaults import DevDefaults
from hejo_app.errors import ApiError
from hejo_app.store import Store

INITIAL = {
    "method": "parallel", "build": None,
    "plan": {"model": "claude-opus-5-6", "thinking": "high"},
    "implement": {"provider": "claude", "model": "claude-opus-5-6", "thinking": "medium"},
    "review": {"provider": "codex", "model": "gpt-6.3-astra", "thinking": "high"},
}
CLAUDE = {"provider": "claude", "model": "model-example", "thinking": "medium"}
CODEX = {"provider": "codex", "model": "model-example-2", "thinking": "high"}


def example(name: str) -> dict:
    return json.loads((REPO_ROOT / f"docs/api-examples/plugin/studio-defaults-{name}.json").read_text(encoding="utf-8"))


SAVED = example("get-ok")["response"]["values"]


def model(id: str, label: str, *thinking: str) -> dict:
    return {"id": id, "label": label, "is_default": False, "thinking": [{"id": t, "label": t, "is_default": False} for t in thinking]}


class Lists:
    """개발 흐름 플러그인의 모델 목록 대역. 값이 예외이면 그 예외를 올린다."""

    def __init__(self) -> None:
        self.by_provider = {
            "claude": [model("model-example", "Example One", "low", "medium", "high"), model("model-example-mini", "Example Mini", "low"),
                       model("model-plain", "Plain")],
            "codex": [model("model-example-2", "Example Two", "medium", "high"), model("model-other", "Other", "high")],
        }
        self.reads: list[str] = []

    def __call__(self, provider: str) -> list[dict]:
        self.reads.append(provider)
        found = self.by_provider[provider]
        if isinstance(found, Exception):
            raise found
        return found

    def drop(self, provider: str, id: str) -> None:
        self.by_provider[provider] = [m for m in self.by_provider[provider] if m["id"] != id]


UNREADABLE = {"error": ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {}), "empty": []}


def save(store: Store, values: object, revision: object = 0) -> None:
    """이미 저장돼 있던 값."""
    write(store, json.dumps({"values": values, "revision": revision}))


def write(store: Store, text: str) -> None:
    store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('dev_defaults', ?)", (text,))


@pytest.fixture
def store(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    yield store
    store.close()


@pytest.fixture
def lists():
    return Lists()


@pytest.fixture
def defaults(store, lists):
    save(store, SAVED)
    return DevDefaults(store, lists)


def refused(call, *args) -> ApiError:
    with pytest.raises(ApiError) as caught:
        call(*args)
    return caught.value


# -- 읽기와 바꾸기 -------------------------------------------------------------------------------------------------------
def test_first_values_are_the_agreed_ones_and_nothing_is_stored(store, lists):
    assert DevDefaults(store, lists).get() == {"values": INITIAL, "revision": 0}
    assert store.one("SELECT 1 FROM meta WHERE key = 'dev_defaults'") is None and lists.reads == []


def test_changing_one_item_keeps_the_rest(store, lists, defaults):
    sent, expected = example("put-ok")["request"]["body"], example("put-ok")["response"]
    assert defaults.put(sent["values"], sent["revision"]) == {"before": SAVED, "after": expected["values"],
                                                             "revision": expected["revision"]}
    assert DevDefaults(store, lists).get() == expected  # 서버를 다시 시작해도 남는다


def test_changing_several_items_at_once(defaults):
    change = {"method": "cross", "build": "single", "implement": CODEX, "review": None}
    after = SAVED | change
    assert defaults.put(change) == {"before": SAVED, "after": after, "revision": 1}
    assert defaults.put({"plan": {"model": "model-plain", "thinking": ""}})["revision"] == 2  # 추론을 고를 수 없는 모델
    assert defaults.get() == {"values": after | {"plan": {"model": "model-plain", "thinking": ""}}, "revision": 2}


def test_an_old_revision_is_a_conflict(defaults):
    assert defaults.put({"review": None}, 0)["revision"] == 1
    sent = example("put-conflict")["request"]["body"]
    error = refused(defaults.put, sent["values"], sent["revision"])
    assert (error.status, error.body()) == (409, example("put-conflict")["response"])
    assert defaults.get() == {"values": SAVED | {"review": None}, "revision": 1}


def test_resolve_merges_without_storing(lists, defaults):
    """그 건의 값이 먼저이고 기본값은 그대로다. 빈 변경은 지금 기본값을 그대로 검사한다."""
    assert defaults.resolve({"method": "solo"}) == SAVED | {"method": "solo"}
    assert defaults.resolve({}) == SAVED
    assert defaults.get() == {"values": SAVED, "revision": 0}
    lists.drop("codex", "model-example-2")
    assert refused(defaults.resolve, {}).message == "model-example-2 모델은 지금 쓸 수 있는 목록에 없습니다."


# -- 검사 ----------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("change", [
    None, [], "solo", {"stage": "plan"}, {"method": "fast"}, {"method": ["solo"]}, {"build": "both"}, {"build": False},
    {"plan": None}, {"plan": "model-example"}, {"plan": {"model": "model-example"}}, {"plan": {"model": " ", "thinking": "high"}},
    {"plan": {"provider": "claude", "model": "model-example", "thinking": "high"}},
    {"implement": None}, {"implement": {"model": "model-example", "thinking": "high"}}, {"implement": CLAUDE | {"thinking": None}},
    {"implement": CLAUDE | {"provider": "other"}}, {"implement": CLAUDE | {"extra": 1}}, {"review": {}}, {"review": False},
], ids=str)
def test_a_wrong_shape_is_refused(lists, defaults, change):
    for call in (defaults.put, defaults.resolve):
        error = refused(call, change)
        assert (error.status, error.code) == (400, "invalid_request") and error.message
    assert defaults.get() == {"values": SAVED, "revision": 0} and lists.reads == []


@pytest.mark.parametrize("method,build,change,expected", [
    ("parallel", None, {"method": "cross"}, None),              # 교차개발은 구현 방식을 함께 정해야 한다
    ("parallel", None, {"build": "single"}, None),
    ("solo", None, {"build": "parallel"}, None),
    ("cross", "single", {"build": None}, None),
    ("cross", "single", {"method": "solo", "build": "single"}, None),
    ("parallel", None, {"method": "cross", "build": "parallel"}, ("cross", "parallel")),
    ("cross", "single", {"build": "parallel"}, ("cross", "parallel")),
    ("cross", "single", {"method": "solo"}, ("solo", None)),    # 교차개발이 아니면 null이다
    ("cross", "single", {"method": "parallel", "build": None}, ("parallel", None)),
])
def test_build_follows_the_method(store, defaults, method, build, change, expected):
    save(store, SAVED | {"method": method, "build": build})
    if expected is None:
        assert refused(defaults.put, change).status == 400 and defaults.get()["revision"] == 0
    else:
        after = defaults.put(change)["after"]
        assert (after["method"], after["build"]) == expected


def test_parallel_needs_the_same_provider_for_plan_and_implement(store, defaults):
    error = refused(defaults.put, {"implement": CODEX})
    assert error.status == 400 and "병렬개발" in error.message
    assert defaults.get() == {"values": SAVED, "revision": 0}
    save(store, SAVED | {"method": "cross", "build": "single", "implement": CODEX})
    assert refused(defaults.put, {"method": "parallel"}).status == 400
    assert defaults.put({"method": "parallel", "implement": CLAUDE})["after"]["implement"] == CLAUDE


def test_a_missing_model_is_not_stored(defaults):
    sent = example("put-invalid")["request"]["body"]
    error = refused(defaults.put, sent["values"], sent["revision"])
    assert (error.status, error.body()) == (400, example("put-invalid")["response"])
    for item in ("implement", "review"):
        assert refused(defaults.put, {item: CLAUDE | {"model": "model-example-2"}}).status == 400  # 다른 제공자의 모델이다
    assert defaults.get() == {"values": SAVED, "revision": 0}


@pytest.mark.parametrize("model,thinking,told", [("model-example-mini", "high", "low"), ("model-plain", "low", "빈 글")])
def test_an_unsupported_thinking_is_not_stored(defaults, model, thinking, told):
    error = refused(defaults.put, {"plan": {"model": model, "thinking": thinking}})
    assert error.status == 400 and model in error.message and told in error.message
    assert defaults.get() == {"values": SAVED, "revision": 0}


@pytest.mark.parametrize("why", UNREADABLE)
@pytest.mark.parametrize("provider", ["claude", "codex"])
def test_an_unreadable_list_stores_nothing(lists, defaults, provider, why):
    lists.by_provider[provider] = UNREADABLE[why]
    for call in (defaults.put, defaults.resolve):
        error = refused(call, {"plan": {"model": "model-example", "thinking": "low"}})
        assert (error.status, error.code) == (503, "studio_unavailable")
    assert defaults.get() == {"values": SAVED, "revision": 0}


def test_the_whole_result_is_checked_not_only_the_change(lists, defaults):
    lists.drop("codex", "model-example-2")
    assert refused(defaults.put, {"plan": {"model": "model-example", "thinking": "low"}}).status == 400
    assert defaults.put({"review": None})["revision"] == 1


def test_values_solo_does_not_use_are_kept_and_do_not_block(lists, defaults):
    lists.by_provider["claude"] = [model("model-new", "New", "high")]
    lists.by_provider["codex"] = UNREADABLE["error"]
    solo = {"method": "solo", "plan": {"model": "model-new", "thinking": "high"}}
    assert defaults.put(solo)["after"] == SAVED | solo
    assert lists.reads == ["claude"]
    assert refused(defaults.put, {"implement": CLAUDE | {"thinking": "low"}}).status == 400  # 새로 정하는 값은 본다
    assert refused(defaults.put, {"method": "parallel", "review": None}).status == 400       # 다시 쓰게 되면 본다
    assert defaults.get() == {"values": SAVED | solo, "revision": 1}


@pytest.mark.parametrize("why", UNREADABLE)
def test_choices_are_the_real_lists_and_say_why_one_is_missing(lists, defaults, why):
    """계약의 예시와 같은 모양: 읽지 못한 제공자는 목록이 비고 까닭이 있으며 다른 제공자는 그대로다."""
    lists.by_provider["codex"] = UNREADABLE[why]
    claude, codex = defaults.choices()
    assert claude == {"provider": "claude", "models": lists.by_provider["claude"], "error": None}
    assert (codex["provider"], codex["models"]) == ("codex", []) and codex["error"].endswith("요.")
    told = example("get-choices")["response"]["choices"]
    assert [c.keys() for c in told] == [claude.keys(), codex.keys()]
    assert told[0]["models"][0].keys() == claude["models"][0].keys()
    if why == "empty":
        assert codex["error"] == told[1]["error"]


def test_each_list_is_read_once(lists, defaults):
    defaults.put({"method": "solo"})
    assert lists.reads == ["claude"]
    lists.reads.clear()
    defaults.resolve({"method": "cross", "build": "single", "implement": CODEX})
    assert sorted(lists.reads) == ["claude", "codex"]


# -- 깨진 저장값과 동시 변경 ----------------------------------------------------------------------------------------------
@pytest.mark.parametrize("text", [
    "{", "[]", "null", "{}", json.dumps({"values": SAVED}), json.dumps({"values": SAVED, "revision": "1"}),
    json.dumps({"values": {"method": "solo"}, "revision": 3}), json.dumps({"values": SAVED | {"plan": None}, "revision": 3}),
    json.dumps({"values": SAVED | {"build": "single"}, "revision": 3}),
])
def test_broken_storage_shows_the_first_values_until_the_next_save(store, lists, text):
    write(store, text)
    defaults = DevDefaults(store, lists)
    assert defaults.get() == {"values": INITIAL, "revision": 0}
    assert store.scalar("SELECT value FROM meta WHERE key = 'dev_defaults'") == text  # 읽기만으로 덮지 않는다
    assert defaults.put(SAVED, 0) == {"before": INITIAL, "after": SAVED, "revision": 1}
    assert defaults.get() == {"values": SAVED, "revision": 1}


def together(defaults: DevDefaults, *puts: tuple) -> list:
    """모두 같은 판을 읽은 뒤에야 목록 읽기를 끝내는 동시 저장. 결과나 오류를 차례대로 준다."""
    gate, seen, models = threading.Barrier(len(puts)), threading.local(), defaults.models

    def slow(provider: str) -> list[dict]:
        if not hasattr(seen, "waited"):
            seen.waited = True
            gate.wait(10)
        return models(provider)

    def put(args: tuple) -> object:
        try:
            return defaults.put(*args)
        except ApiError as exc:
            return exc

    defaults.models = slow
    with ThreadPoolExecutor(len(puts)) as pool:
        return list(pool.map(put, puts))


def test_two_changes_at_the_same_time_both_remain(defaults):
    plan = {"model": "model-example", "thinking": "low"}
    results = together(defaults, ({"plan": plan},), ({"review": None},))
    assert sorted(r["revision"] for r in results) == [1, 2]
    assert defaults.get() == {"values": SAVED | {"plan": plan, "review": None}, "revision": 2}


def test_only_one_of_two_changes_to_the_same_revision_is_stored(defaults):
    results = together(defaults, ({"plan": {"model": "model-example", "thinking": "low"}}, 0), ({"review": None}, 0))
    lost, = [r for r in results if isinstance(r, ApiError)]
    won, = [r for r in results if not isinstance(r, ApiError)]
    assert (lost.status, lost.code) == (409, "conflict")
    assert defaults.get() == {"values": won["after"], "revision": 1}
