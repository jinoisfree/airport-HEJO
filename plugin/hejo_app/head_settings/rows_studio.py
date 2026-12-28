"""설정 줄: 개발 기본값. 사용자가 말한 모델 이름을 실제 목록에서 찾는 일만 하고, 검사와 저장은 앱의 설정 칸과 같은 `DevDefaults`에 맡긴다.

받는 값은 바꿀 항목만 담은 객체이고, 줄에 남는 이전 값·새 값은 늘 전체 값이다(되돌리면 전체가 이전 값이 된다).
"""

from __future__ import annotations

import asyncio
import functools
from typing import Any

from ..dev_defaults import BUILD_NAMES, PLAN_PROVIDER, WORKER_NAMES, DevDefaults
from ..head.types import Refused
from ..studio.development.flow import PROVIDERS
from ..studio.development.lead import METHOD_NAMES
from .row import At, Ctx, Row


def _defaults(ctx: Ctx) -> DevDefaults:
    if ctx.service.dev_defaults is None:
        raise Refused("AI 개발실이 아직 준비되지 않아 개발 기본값을 다룰 수 없습니다.")
    return ctx.service.dev_defaults


async def _read(ctx: Ctx, _at: At) -> dict[str, Any]:
    return _defaults(ctx).get()["values"]


# -- 모델 이름 찾기 ------------------------------------------------------------------------------------------------------
def _match(models: list[dict[str, Any]], text: str) -> list[dict[str, Any]]:
    """id가 같은 것, 이름이 같은 것, 일부가 맞는 것 차례로 본다. 대소문자는 가리지 않는다."""
    text = text.strip().casefold()
    names = [(m, m["id"].casefold(), m["label"].casefold()) for m in models]
    return ([m for m, id_, _label in names if text == id_] or [m for m, _id, label in names if text == label]
            or [m for m, id_, label in names if text in id_ or text in label])


def _worker(defaults: DevDefaults, item: str, now: dict[str, Any], given: dict[str, Any]) -> dict[str, Any]:
    """항목 하나의 전체 값. 말하지 않은 것은 지금 값이다. 찾지 못한 이름과 틀린 모양은 그대로 두어 검사가 거절한다."""
    worker = {**now, **given}
    text = given.get("model")
    if not isinstance(text, str) or not text.strip() or given.get("provider", PLAN_PROVIDER) not in PROVIDERS:
        return worker
    if item == "plan":
        places = [(PLAN_PROVIDER,)]
    elif "provider" in given:
        places = [(given["provider"],)]
    elif now:  # 지금 제공자에 없을 때만 다른 제공자를 본다
        places = [(now["provider"],), tuple(p for p in PROVIDERS if p != now["provider"])]
    else:
        places = [PROVIDERS]
    for providers in places:
        found = _match([{**model, "provider": p} for p in providers for model in defaults.catalog(p)], text)
        if len(found) > 1:
            raise Refused(f"{text} 이름에 맞는 모델이 여럿이니 하나를 골라 주세요: {', '.join(m['id'] for m in found)}")
        if found:
            return worker | {"model": found[0]["id"]} | ({} if item == "plan" else {"provider": found[0]["provider"]})
    return worker


def _resolve(defaults: DevDefaults, value: Any) -> dict[str, Any]:
    """이름을 찾고 합쳐서 검사한 전체 값. 막히는 호출이다. 제공자별 목록은 한 번씩만 읽는다."""
    defaults = DevDefaults(defaults.store, functools.cache(defaults.models))
    if isinstance(value, dict):
        now = defaults.get()["values"]
        value = value | {item: _worker(defaults, item, now[item] or {}, value[item])
                         for item in WORKER_NAMES if isinstance(value.get(item), dict)}
    return defaults.resolve(value)


async def _parse(ctx: Ctx, _at: At, value: Any) -> dict[str, Any]:
    defaults = _defaults(ctx)
    while True:
        now = defaults.get()
        after = await asyncio.to_thread(_resolve, defaults, value)
        if defaults.get() == now:  # 목록을 읽는 사이 앱에서 바꿨으면 그 값 위에서 다시 합친다
            return after


async def _write(ctx: Ctx, _at: At, value: dict[str, Any], _confirmed: bool) -> None:
    """전체 값을 쓰므로, 검사하는 사이 앱에서 바꾼 값을 덮지 않게 지금 판을 함께 준다."""
    defaults = _defaults(ctx)
    await asyncio.to_thread(defaults.put, value, defaults.get()["revision"])


# -- 보기 ----------------------------------------------------------------------------------------------------------------
async def _choices(ctx: Ctx, _at: At) -> list[Any]:
    """제공자별 실제 모델 목록. 읽지 못한 제공자는 까닭을 싣는다."""
    return [{"provider": c["provider"], "error": c["error"]} if c["error"] else
            {"provider": c["provider"], "models": [{"id": m["id"], "label": m["label"], "thinking": [t["id"] for t in m["thinking"]]}
                                                   for m in c["models"]]}
            for c in await asyncio.to_thread(_defaults(ctx).choices)]


def _show(value: Any) -> str:
    if value is None:
        return "알 수 없음"
    method = METHOD_NAMES[value["method"]] + (f"({BUILD_NAMES[value['build']]})" if value["build"] else "")
    workers = [f"{name} " + (f"{worker['model']} ({worker['thinking'] or '추론 없음'})" if (worker := value[item]) else "끔")
               for item, name in WORKER_NAMES.items()]
    if value["method"] == "solo":
        return f"{method} · {workers[0]} · 쓰지 않음: {', '.join(workers[1:])}"
    return " · ".join([method, *workers])


ROWS: tuple[Row, ...] = (
    Row(key="studio.dev_defaults", label="개발 기본값", area="studio", read=_read, parse=_parse, write=_write, choices=_choices,
        show=_show),
)
