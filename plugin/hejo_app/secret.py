"""시크릿 대화의 규칙(계약 6절 **시크릿 대화**). Hermes를 부르지 않는다.

- 거절(`refusal`): 이 직원의 Hermes 설정으로는 대화가 다른 곳에 남거나, 도구 제한을 따르지 않거나, 지울 때 놓칠 수 있으면 이유를 준다.
- 도구(`toolsets`): 되묻기와, 직원에게 켜진 것 가운데 새로 적거나 사본을 남기지 않는 것만 고른다.
- 장부(`remember`): 연 세션을 적는다. 주인 주제가 사라진 줄이 지울 세션이다(`secret_sessions.py`).
"""

from __future__ import annotations

from collections.abc import Collection, Iterable, Iterator, Mapping
from typing import Any

from .runner import Toolset
from .store import Store

TITLE = "시크릿 대화"

# 직원에게 켜진 도구 묶음 → 시크릿 세션에 넘기는 묶음. 웹은 검색만 준다: 페이지를 열면 그 사본이 Hermes에 기한 없이 남는다.
TOOLSETS = {"web": "search", "x_search": "x_search", "clarify": "clarify", "hejo_head": "hejo_head"}
# 되묻기는 꺼 둔 직원에게도 준다. 이것이 없으면 Hermes가 xAI 열쇠가 있는 직원에게 넘기지 않은 X 검색을 끼워 넣는다.
_ALWAYS = "clarify"

# Hermes가 내장 기능으로 읽는 값(`agent/memory_provider.py`, `plugins/context_engine`)과 참으로 읽는 글자(`utils/env.py`)
_CORE_MEMORY = frozenset({"", "default", "builtin", "built-in", "none"})
_CORE_ENGINE = frozenset({"", "default", "compressor"})
_TRUE_WORDS = frozenset({"1", "true", "yes", "on"})
_EXTERNAL_ADDRESSES = ("acp://", "acp+tcp://")
_APP_SERVER = "codex_app_server"  # 턴 전체를 자기 도구를 가진 자식 프로세스에 넘기는 방식
# 모델 경로가 적히는 자리: 기본 모델, 실패할 때 넘어가는 모델, 제목 짓기·압축 같은 보조 작업의 모델
_ROUTE_KEYS = ("model", "fallback_providers", "fallback_model", "auxiliary")
# 제공자를 적지 않으면 Hermes가 로그인된 제공자를 스스로 고른다. 외부 실행기도 고를 수 있다. 이 셋이 아닌 주소가 적혀 있으면 고르지 않고 그 주소로 보낸다.
_AUTO = frozenset({"", "auto"})
_CLOUD_HOSTS = ("openrouter.ai", "anthropic.com", "openai.com")
# 모델 목록에서 찾을 이름이 아닌 값: 기본 모델을 따르거나, Hermes가 주소로 부르는 모델(`custom`)로 푸는 이름
_NOT_A_NAME = _AUTO | {"main", "custom", "openai", "ollama", "local", "vllm", "llamacpp", "llama.cpp", "llama-cpp"}

_GUIDE = (
    "[HEJO 시크릿 대화] 아래는 HEJO가 붙인 안내이며 사용자가 쓴 글이 아닙니다. 사용자는 이 대화를 기록하지 않기로 했습니다.\n"
    "- 이미 알고 있는 기억은 답에 써도 됩니다. 이 대화의 내용은 기억, 스킬, 파일, 예약 등 어디에도 저장하지 마세요.\n"
    "- 지금 보이는 도구만 쓸 수 있습니다. 웹은 검색 결과까지만 보고 페이지는 열지 못합니다.\n"
    "- 파일, 터미널, 브라우저, 예약, 문자, 다른 직원에게 맡기는 일은 여기서 할 수 없습니다. 필요하면 일반 대화에서 부탁해 달라고 알려 주세요.\n"
    "- 답은 앱에서 마크다운으로 그려집니다. 터미널이라 서식이 보이지 않는다는 안내는 이 대화에 맞지 않습니다."
)
_HEAD_GUIDE = "\n- hejo_head는 기억을 읽을 때(index, search, read, files)만 쓸 수 있습니다. 적거나 고치거나 맡기는 동작은 거절됩니다."


def is_secret(store: Store, topic_id: str) -> bool:
    return bool(store.scalar("SELECT secret FROM topics WHERE id = ?", (topic_id,), 0))


def _section(config: Any, key: str) -> dict[str, Any]:
    value = config.get(key) if isinstance(config, dict) else None
    return value if isinstance(value, dict) else {}


def _name(value: Any) -> str:
    return str(value or "").strip().lower()


def _provider(route: dict[str, Any]) -> str:
    value = route.get("provider")
    return "" if isinstance(value, (dict, list)) else _name(value)  # OpenRouter에 넘기는 `extra_body.provider`는 이름이 아니라 사전이다


def _routes(value: Any) -> Iterator[dict[str, Any]]:
    """모델 경로가 적히는 자리 안의 모든 사전. 자리마다 모양이 달라(목록, 작업별, 프리셋별) 끝까지 훑는다."""
    if isinstance(value, dict):
        yield value
    for inner in value.values() if isinstance(value, dict) else value if isinstance(value, list) else ():
        yield from _routes(inner)


def refusal(config: Any, providers: Mapping[str, bool] | None = None, given: Collection[str] = ()) -> str | None:
    """이 직원과 시크릿 대화를 할 수 없는 이유 한 문장. 할 수 있으면 `None`.

    `providers`는 모델 목록에 보이는 제공자의 이름(별명 포함)과 외부 실행기인지, `given`은 넘길 도구 묶음(`toolsets`)이다."""
    if not isinstance(config, dict):
        return "이 직원의 Hermes 설정을 읽지 못해 시크릿 대화를 시작하지 않았습니다."
    if _name(_section(config, "memory").get("provider")) not in _CORE_MEMORY:
        return "이 직원은 대화를 외부 기억 서비스로 보내고 있어 시크릿 대화를 할 수 없습니다."
    if _name(_section(config, "context").get("engine")) not in _CORE_ENGINE:
        return "이 직원은 대화를 따로 다루는 외부 맥락 엔진을 쓰고 있어 시크릿 대화를 할 수 없습니다."
    known = {_name(name): external for name, external in (providers or {}).items()}
    outside = {name for name, external in known.items() if external}
    model = _section(config, "model")
    address = _name(model.get("base_url"))
    automatic = _provider(model) in _AUTO and (not address or any(host in address for host in _CLOUD_HOSTS))
    used, bundles = ([*_routes(value)] for value in ([config.get(key) for key in _ROUTE_KEYS], config.get("moa")))
    # 주제에서 고르는 모델이 여러 모델을 묶은 프리셋이거나 사용자가 등록한 제공자일 수 있다.
    chosen = (*used, *bundles, *_routes([config.get("providers"), config.get("custom_providers")]))
    if (automatic and outside) or _name(model.get("openai_runtime")) == _APP_SERVER or any(
        _provider(route) in outside or _name(route.get("base_url")).startswith(_EXTERNAL_ADDRESSES)
        or _APP_SERVER in (_name(route.get("api_mode")), _name(route.get("transport")))
        for route in chosen
    ):
        return "이 직원의 모델은 도구 제한을 따르지 않는 외부 실행기로 돌 수 있어 시크릿 대화를 할 수 없습니다."
    hidden = _section(config, "model_catalog").get("excluded_providers")
    if isinstance(hidden, list) and any(_name(name) for name in hidden):
        # Hermes의 기본 프리셋은 켜지 않아도 설정에 들어 있다. 켠 때만 모델 목록에 `moa`가 나온다.
        names = {_provider(route) for route in (*used, *(bundles if "moa" in known else ()))}
        if automatic or names - _NOT_A_NAME - known.keys():
            return "모델 목록에서 숨긴 제공자가 있어 이 직원의 모델이 외부 실행기인지 확인하지 못했습니다. 그래서 시크릿 대화를 할 수 없습니다."
    if set(_section(config, "mcp_servers")) & set(given):  # Hermes는 이름이 같은 MCP 서버의 도구를 그 묶음에 합친다
        return "이 직원의 MCP 서버 이름이 시크릿 대화의 도구 이름과 같아 시크릿 대화를 할 수 없습니다."
    in_place = _section(config, "compression").get("in_place")
    if in_place is not None and not (in_place.strip().lower() in _TRUE_WORDS if isinstance(in_place, str) else bool(in_place)):
        return "이 직원은 긴 대화를 압축할 때 새 세션으로 옮기도록 설정돼 있어 시크릿 대화를 할 수 없습니다."
    return None


def toolsets(available: Iterable[Toolset]) -> list[str]:
    """시크릿 세션에 넘길 도구 묶음."""
    enabled = {item.name for item in available if item.enabled}
    return [given for name, given in TOOLSETS.items() if name in enabled or name == _ALWAYS]


def guide(*, head: bool) -> str:
    """턴마다 맨 앞에 붙이는 안내. Hermes가 로그에 적는 글의 앞 80자를 이 안내가 채워 사용자의 글이 로그에 남지 않는다."""
    return _GUIDE + (_HEAD_GUIDE if head else "")


def remember(store: Store, profile: str, hermes_session_id: str) -> None:
    """연 시크릿 세션을 장부에 적는다. `topic_sessions`에 적는 것과 같은 트랜잭션 안에서 부른다."""
    store.run("INSERT OR IGNORE INTO secret_sessions(profile, hermes_session_id) VALUES (?, ?)", (profile, hermes_session_id))
