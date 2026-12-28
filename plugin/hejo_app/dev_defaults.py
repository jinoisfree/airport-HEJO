"""서버마다 하나인 개발 기본값(계약 6절 **개발 기본값**). `meta`의 `dev_defaults`를 읽고 쓰는 유일한 모듈이다(계약 10절).

- 바꾸는 입구는 앱의 설정 칸(`PUT /studio/defaults`)과 설정 줄 `studio.dev_defaults` 둘이고, 검사와 저장은 여기 하나다.
- 모델 목록은 저장하지 않고 검사할 때마다 읽는다. 몇 초 걸릴 수 있으므로 이벤트 루프에서는 `resolve`·`put`을 스레드로 넘긴다.
- 어느 스레드에서 불러도 된다. 목록을 읽는 동안에는 저장소를 잡지 않고, 저장하는 순간에 그 사이 값이 바뀌었는지 다시 본다.
"""

from __future__ import annotations

import copy
import json
import logging
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Callable

from .errors import ApiError
from .store import Store
from .studio.development.flow import PROVIDERS
from .studio.development.lead import METHOD_NAMES

log = logging.getLogger("hejo_app")

BUILD_NAMES = {"single": "단일모델구현", "parallel": "병렬모델구현"}
WORKER_NAMES = {"plan": "계획", "implement": "구현", "review": "검증"}
PLAN_PROVIDER = "claude"  # 계획은 개발 세션의 모델이라 제공자를 고르지 않는다

_KEY = "dev_defaults"
_ITEMS = ("method", "build", *WORKER_NAMES)
_INITIAL = {
    "method": "parallel",
    "build": None,
    "plan": {"model": "claude-opus-5-6", "thinking": "high"},
    "implement": {"provider": "claude", "model": "claude-opus-5-6", "thinking": "medium"},
    "review": {"provider": "codex", "model": "gpt-6.3-astra", "thinking": "high"},
}


def _invalid(message: str) -> ApiError:
    return ApiError(400, "invalid_request", message, {})


def _listed(names: dict[str, str]) -> str:
    return ", ".join(f"{value}({name})" for value, name in names.items())


def _check_shape(change: Any) -> None:
    if not isinstance(change, dict) or not set(change) <= set(_ITEMS):
        raise _invalid(f"바꿀 항목은 {', '.join(_ITEMS)} 가운데 필요한 것만 담은 객체여야 합니다.")
    if "method" in change and change["method"] not in tuple(METHOD_NAMES):
        raise _invalid(f"진행 방식(method)은 {_listed(METHOD_NAMES)} 가운데 하나여야 합니다.")
    if change.get("build") not in (None, *BUILD_NAMES):
        raise _invalid(f"구현 방식(build)은 {_listed(BUILD_NAMES)} 가운데 하나이거나 null이어야 합니다.")
    for item, name in WORKER_NAMES.items():
        if item not in change or (item == "review" and change[item] is None):
            continue
        worker, fields = change[item], ("model", "thinking") if item == "plan" else ("provider", "model", "thinking")
        if (not isinstance(worker, dict) or set(worker) != set(fields) or not all(isinstance(v, str) for v in worker.values())
                or not worker["model"].strip()):
            raise _invalid(f"{name}({item})은 {', '.join(fields)} 값을 모두 글로 담은 객체여야 합니다.")
        if item != "plan" and worker["provider"] not in PROVIDERS:
            raise _invalid(f"{name}({item})의 provider는 {', '.join(PROVIDERS)} 가운데 하나여야 합니다.")


def _merge(now: dict[str, Any], change: Any) -> dict[str, Any]:
    """바꿀 항목만 덮어쓴 전체 값. 교차개발에서 벗어나면 구현 방식은 저절로 비고, 교차개발이 되면 함께 정해야 한다."""
    _check_shape(change)
    values = {**now, **change}
    if values["method"] != "cross":
        if change.get("build") is not None:
            raise _invalid("구현 방식(build)은 진행 방식이 교차개발(cross)일 때만 정할 수 있습니다.")
        values["build"] = None
    elif values["build"] is None:
        raise _invalid(f"교차개발은 구현 방식(build)을 {_listed(BUILD_NAMES)} 가운데 하나로 함께 정해야 합니다.")
    if values["method"] == "parallel" and values["implement"]["provider"] != PLAN_PROVIDER:
        raise _invalid("병렬개발은 계획과 구현의 제공자가 같아야 하니 구현을 Claude 모델로 고르거나 진행 방식을 교차개발로 바꿔 주세요.")
    return values


class DevDefaults:
    """`models(provider)`는 그 제공자의 실제 목록 `[{id, label, is_default, thinking: [{id, label, is_default}]}]`을 준다."""

    def __init__(self, store: Store, models: Callable[[str], list[dict[str, Any]]]):
        self.store, self.models = store, models

    def get(self) -> dict[str, Any]:
        """`{values, revision}`. 저장한 적이 없으면 처음 값이다."""
        saved = self.store.scalar("SELECT value FROM meta WHERE key = ?", (_KEY,))
        if saved is not None:
            try:
                saved = json.loads(saved)
                if set(saved["values"]) == set(_ITEMS) and type(saved["revision"]) is int:
                    return {"values": _merge(_INITIAL, saved["values"]), "revision": saved["revision"]}
            except (ValueError, TypeError, KeyError, ApiError):
                pass
            # 멈추면 앱과 말 어느 쪽으로도 고칠 수 없다. 처음 값으로 보이고, 다음에 저장할 때 바로잡힌다.
            log.warning("저장된 개발 기본값의 모양이 틀려 처음 값을 씁니다.")
        return {"values": copy.deepcopy(_INITIAL), "revision": 0}

    def resolve(self, change: Any) -> dict[str, Any]:
        """지금 기본값에 `change`를 합쳐 검사한 전체 값. 저장하지 않는다. 막히는 호출이다."""
        return self._checked(self.get()["values"], change)

    def put(self, change: Any, revision: int | None = None) -> dict[str, Any]:
        """합쳐서 검사하고 저장한다. `revision`을 주면 그 판일 때만, 안 주면 지금 값 위에 저장한다. 막히는 호출이다."""
        while True:
            now = self.get()
            if revision is not None and revision != now["revision"]:
                raise ApiError(409, "conflict", "기본값이 그사이 바뀌었습니다. 다시 확인하세요.", {})
            after = {"values": self._checked(now["values"], change), "revision": now["revision"] + 1}
            with self.store.txn():
                if self.get() == now:  # 목록을 읽는 사이 다른 변경이 저장됐으면 그 위에서 다시 한다
                    self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                                   (_KEY, json.dumps(after, ensure_ascii=False)))
                    return {"before": now["values"], "after": after["values"], "revision": after["revision"]}

    def catalog(self, provider: str) -> list[dict[str, Any]]:
        """그 제공자의 실제 모델 목록. 읽지 못하면 503이다. 막히는 호출이다."""
        models = self.models(provider)
        if not models:
            raise ApiError(503, "studio_unavailable", "지금 쓸 수 있는 모델 목록을 읽지 못했으니 잠시 뒤 다시 시도하세요.", {})
        return models

    def choices(self) -> list[dict[str, Any]]:
        """고를 수 있는 실제 목록 `[{provider, models, error}]`. 읽지 못한 제공자는 목록이 비고 까닭(error)이 있다. 막히는 호출이다."""
        def listed(provider: str) -> dict[str, Any]:
            try:
                return {"provider": provider, "models": self.catalog(provider), "error": None}
            except ApiError as exc:
                return {"provider": provider, "models": [], "error": exc.message}

        with ThreadPoolExecutor(len(PROVIDERS)) as pool:
            return list(pool.map(listed, PROVIDERS))

    def _checked(self, now: dict[str, Any], change: Any) -> dict[str, Any]:
        values = _merge(now, change)
        catalogs: dict[str, list[dict[str, Any]]] = {}
        for item in WORKER_NAMES:
            worker = values[item]
            # 단독개발은 구현과 검증을 쓰지 않는다. 남겨 둔 값은 목록에서 사라졌어도 막지 않고, 새로 정한 값은 본다.
            unused = item != "plan" and values["method"] == "solo" and worker == now[item]
            if worker is None or unused:
                continue
            provider = worker.get("provider", PLAN_PROVIDER)
            if provider not in catalogs:
                catalogs[provider] = self.catalog(provider)
            model = next((m for m in catalogs[provider] if m["id"] == worker["model"]), None)
            if model is None:
                raise _invalid(f"{worker['model']} 모델은 지금 쓸 수 있는 목록에 없습니다.")
            levels = [level["id"] for level in model["thinking"]]
            if worker["thinking"] not in (levels or [""]):  # 추론을 고를 수 없는 모델의 추론은 빈 글이다
                raise _invalid(f"{model['id']} 모델의 추론(thinking)은 {', '.join(levels)} 가운데 하나여야 합니다." if levels else
                               f"{model['id']} 모델은 추론을 고를 수 없으니 추론(thinking)을 빈 글로 두세요.")
        return values
