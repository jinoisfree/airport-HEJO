"""10단계 추가 7: 직원 답 서식 안내.

- 서버 설정 `format_guide`(bool, 기본 true): 플러그인 DB `meta`에 저장한다(앱 공통 설정, `GET·PUT /settings`).
- 직원별 값(`PUT /agents/{profile}/config`의 `format_guide`): `meta`의 키 `format_guide:<profile>`에 `"1"`·`"0"`으로 둔다.
  키가 없으면 그 직원은 앱 공통 설정을 따른다. 전달 때 쓰는 값은 직원별 값이 있으면 그것, 없으면 앱 공통 설정이다.
- (주제, 직원) 세션의 **첫 전달**에 `context_block` 앞에 짧은 안내(8줄 이내)를 붙이고 `topic_sessions.format_guide_sent_at`에
  붙인 시각을 적는다. 같은 세션에는 한 번만 붙이고, 압축하면(`POST …/compress`가 `compressed: true`) 표시를 지워 다음 전달에 다시 붙인다.
"""

from __future__ import annotations

import json
from typing import Any

from . import errors
from .constants import FORMAT_GUIDE_MARKER, FORMAT_GUIDE_MAX_LINES, FORMAT_GUIDE_META_KEY, FORMAT_SKILL_NAME
from .hermes_gateway import profile_home
from .runner import HermesError, HermesUnavailable
from .running_record import INSTALLED_COMMIT_NAME
from .store import Store

GUIDE_TEXT = "\n".join([
    f"{FORMAT_GUIDE_MARKER} 이 채팅 답은 앱에서 마크다운으로 그려집니다. 짧은 답에는 서식을 쓰지 않습니다.",
    "- 보고 첫 줄은 `# 제목` 한 줄 결론, 묶음은 `##`. 굵게는 핵심 낱말에만. 아이디·파일·명령은 `인라인 코드`.",
    "- 목록은 `-`·`1.`, 인용 `>`은 고객·원문 글에만, 표는 3열 이상 비교에만, 코드 블록은 명령·로그를 보여 줄 때만.",
    "- 글자 색은 기한 주황·위험 빨강(한 답에 3곳 이하). 안내 상자 `> [!주의]`·`> [!완료]`는 주의·완료에만.",
    "- 고객에게 보내는 글·외부 전송(톡톡·인스타·메일·슬랙) 인자·파일에 쓰는 내용에는 이 서식을 쓰지 않습니다.",
])
SKILL_LINE = f"- 자세한 규칙은 skill_view('{FORMAT_SKILL_NAME}'). 그 스킬이 안 보이면 이 요약만 따릅니다."
assert len(GUIDE_TEXT.splitlines()) + 1 <= FORMAT_GUIDE_MAX_LINES


def get(store: Store) -> bool:
    """서버 설정 `format_guide`. 저장한 적이 없으면 true."""
    return store.scalar("SELECT value FROM meta WHERE key = ?", (FORMAT_GUIDE_META_KEY,)) != "0"


def parse(body: dict[str, Any]) -> bool | None:
    """`PUT /settings` 본문의 `format_guide` 검사(없으면 None). 불리언이 아니면(`"no"`·`0`·`null` 포함) 400 `invalid_value`(`details.field`)."""
    if "format_guide" not in body:
        return None
    value = body["format_guide"]
    if not isinstance(value, bool):
        raise errors.invalid_value("format_guide는 true 또는 false여야 합니다.", "format_guide")
    return value


def set_enabled(store: Store, enabled: bool) -> bool:
    store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
              (FORMAT_GUIDE_META_KEY, "1" if enabled else "0"))
    return enabled


def _profile_key(profile: str) -> str:
    return f"{FORMAT_GUIDE_META_KEY}:{profile}"


def get_for_profile(store: Store, profile: str) -> bool | None:
    """직원별 값. 저장한 적이 없으면 None(앱 공통 설정을 따른다)."""
    value = store.scalar("SELECT value FROM meta WHERE key = ?", (_profile_key(profile),))
    return None if value is None else value != "0"


def effective(store: Store, profile: str) -> bool:
    """이 직원에게 실제로 쓰는 값: 직원별 값이 있으면 그것, 없으면 앱 공통 설정."""
    own = get_for_profile(store, profile)
    return get(store) if own is None else own


def parse_for_profile(value: Any) -> bool | None:
    """`PUT /agents/{profile}/config` 본문의 `format_guide` 값 검사. `true`·`false`는 저장할 값, `null`은 직원별 값 지우기.
    그 밖의 값은 400 `invalid_value`(`details.field`)."""
    if value is not None and not isinstance(value, bool):
        raise errors.invalid_value("format_guide는 true, false 또는 null이어야 합니다.", "format_guide")
    return value


def set_for_profile(store: Store, profile: str, enabled: bool | None) -> None:
    """직원별 값을 저장한다. None이면 지워서 앱 공통 설정을 따르게 한다."""
    if enabled is None:
        store.run("DELETE FROM meta WHERE key = ?", (_profile_key(profile),))
        return
    store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
              (_profile_key(profile), "1" if enabled else "0"))


def _customer_topic(store: Store, topic_id: str) -> bool:
    """고객 채널 주제(`origin.kind == "customer"`, 묶인 고객 세션이 있는 주제)인지."""
    row = store.one("SELECT origin, origin_session_id FROM topics WHERE id = ?", (topic_id,))
    if row is None:
        return False
    if row["origin_session_id"] is not None:
        return True
    try:
        origin = json.loads(row["origin"]) if row["origin"] else None
    except ValueError:
        return False
    return isinstance(origin, dict) and origin.get("kind") == "customer"


def needed(store: Store, session: Any) -> bool:
    """이번 전달에 안내를 붙일지: 받는 직원의 실제 값(`effective`)이 켜져 있고 이 세션에 아직(또는 압축 뒤로는 아직) 붙이지 않았을 때.

    고객 채널 주제에는 설정과 무관하게 붙이지 않는다. 고객 채널 도구는 카드 뒤 첫 사장 메시지가 버튼 글자와
    정확히 같은지로 선택을 확인하므로, 앞에 글이 붙으면 선택이 거부된다. 붙이지 않으므로 표시도 적지 않는다.
    """
    if session["format_guide_sent_at"] is not None or not effective(store, session["profile"]):
        return False
    return not _customer_topic(store, session["topic_id"])


def _has_format_skill(profile: str) -> bool:
    """서식 스킬은 플러그인 전체 사본(`.installed-commit`이 있는 설치)이 등록하므로 그 사본이 있는 직원만 읽을 수 있다."""
    try:
        return (profile_home(profile) / "plugins" / "hejo_app" / INSTALLED_COMMIT_NAME).is_file()
    except (HermesError, HermesUnavailable):
        return False


def with_guide(context_block: str | None, profile: str) -> str:
    guide = f"{GUIDE_TEXT}\n{SKILL_LINE}" if _has_format_skill(profile) else GUIDE_TEXT
    return guide if not context_block else f"{guide}\n\n{context_block}"


def mark_sent(store: Store, session_id: str) -> None:
    store.run("UPDATE topic_sessions SET format_guide_sent_at = ? WHERE id = ?", (store.now_ts(), session_id))


def clear_mark(store: Store, session_id: str) -> None:
    """압축 뒤 첫 전달에 다시 붙이도록 표시를 지운다. 고객 채널 주제의 표시는 바꾸지 않는다(안내를 붙이지 않는 주제)."""
    topic_id = store.scalar("SELECT topic_id FROM topic_sessions WHERE id = ?", (session_id,))
    if topic_id is None or _customer_topic(store, topic_id):
        return
    store.run("UPDATE topic_sessions SET format_guide_sent_at = NULL WHERE id = ?", (session_id,))
