"""hejo_app 플러그인 루트(`$HERMES_HOME/plugins/hejo_app/`로 복사되는 폴더).

백엔드 API는 `dashboard/manifest.json`의 `api` 파일(`dashboard/plugin_api.py`)이 `router`를 내놓아 마운트된다.
에이전트 쪽(Hermes 플러그인 로더가 이 파일의 `register(ctx)`를 부를 때)에는 공용 서식 스킬 하나만 등록한다(10단계 추가 7):
`ctx.register_skill("format", …)` → 직원은 `skill_view('hejo_app:format')`으로 읽는다. 도구·훅은 등록하지 않는다.
스킬은 플러그인 폴더 안에 그대로 두고 `~/.hermes/skills`로 복사하지 않는다.
"""

from __future__ import annotations

import logging
from pathlib import Path

_log = logging.getLogger(__name__)

FORMAT_SKILL_NAME = "format"
FORMAT_SKILL_DESCRIPTION = (
    "HEJO 채팅 답의 서식 규칙(제목·강조·코드·목록·인용·체크·표·색·안내 상자·멘션)과 쓰는 때. "
    "HEJO 앱 채팅 답에만 쓰고 고객에게 보내는 글·외부 전송 인자·파일 내용에는 쓰지 않는다."
)


def format_skill_path() -> Path:
    return Path(__file__).resolve().parent / "hejo_app" / "skills" / "format" / "SKILL.md"


def register(ctx) -> None:
    """공용 서식 스킬 등록. 실패(파일 없음·이름 충돌·`register_skill` 없는 구버전 등)는 경고만 남기고 시작을 막지 않는다."""
    try:
        ctx.register_skill(FORMAT_SKILL_NAME, format_skill_path(), description=FORMAT_SKILL_DESCRIPTION)
    except Exception as exc:  # noqa: BLE001 - 어떤 실패도 플러그인(대시보드 API) 시작을 막지 않는다
        _log.warning("hejo_app 서식 스킬을 등록하지 못했습니다: %s", type(exc).__name__)
