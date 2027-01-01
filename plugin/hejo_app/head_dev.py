"""헤드 도구(`hejo_head`의 `dev_*`)가 개발 작업 서비스에 닿는 창구(계약 1.9.1절 **hejo_head**, 6절 **개발 작업**).

헤드 모듈은 서버 id와 편명을 모르고, 개발 작업 서비스는 편명을 모른다. 이 창구가 서버 id를 묶고, 작업이 돌려준 팀장 대화
주제 id로 편명을 붙인다. 개발 작업 서비스는 헤드보다 늦게 붙으므로 부를 때마다 찾는다.
"""

from __future__ import annotations

from typing import Any

from .errors import ApiError
from .head.types import ShipTurn
from .views import topic_flight_code

LOCAL_SERVER = "local"  # 로컬 개발 작업의 서버 id(`api.py`의 `Caller(server_id="local")`와 같은 값)


class HeadDev:
    """`is_lead`·`jobs`·`start`·`tell`·`ship`. 거절은 개발 작업 서비스의 `ApiError`를 그대로 올린다(문장은 헤드 도구가 고른다)."""

    def __init__(self, service, server_id: str = LOCAL_SERVER):
        self.service = service
        self.server_id = server_id

    def _jobs(self):
        jobs = getattr(self.service, "studio_jobs", None)
        if jobs is None:
            raise ApiError(503, "studio_unavailable", "개발팀장이 준비되지 않았습니다.")
        return jobs

    def _flight(self, topic_id: Any) -> str | None:
        if not isinstance(topic_id, str) or not topic_id:
            return None
        row = self.service.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))
        return topic_flight_code(row) if row is not None else None

    def _with_flight(self, row: dict) -> dict:
        return dict(row, flight=self._flight(row.get("topic_id")))

    def is_lead(self, profile: str) -> bool:
        """`connect`를 막을 개발팀장인가. 개발 작업 서비스가 없거나 팀장이 없거나 Paseo가 설치되지 않았으면 거짓."""
        jobs = getattr(self.service, "studio_jobs", None)
        return jobs is not None and jobs.routes_lead(self.server_id, profile)

    def branch(self, profile: str, topic: str, **fields) -> dict:
        return self._jobs().reads.record_branch(self.server_id, profile, topic, fields)

    def jobs(self, head_topic_id: str) -> list[dict]:
        """짝이 있으면 그 작업 하나, 없으면 후보. 짝의 유효한 승인 기록을 `offer`로 붙인다. 편명은 프로젝트마다 매기므로 후보에는 맞추지
        않는다."""
        jobs = self._jobs()
        rows = [self._with_flight(row) for row in jobs.head_jobs(self.server_id, head_topic_id)]
        offers = {offer["flight"]: offer for offer in jobs.ship.offers(head_topic_id)}
        return [dict(row, offer=offers[row["flight"]]) if row["linked"] and row["flight"] in offers else row for row in rows]

    def branch_list(self, profile: str, topic: str) -> list[dict]:
        return self._jobs().reads.head_branches(self.server_id, profile, topic)

    def start(self, *, head_profile: str, head_topic_id: str, origin_key: str, title: str, instruction: str,
              start: bool | dict = True) -> dict:
        """`start`가 `True`면 개발 기본값으로, 객체면 그 항목만 이 개발에서 바꿔 시작하고, `False`면 사용자가 시작 카드로 시작한다."""
        return self._with_flight(self._jobs().head_start(
            self.server_id, head_profile=head_profile, head_topic_id=head_topic_id, origin_key=origin_key,
            title=title, instruction=instruction, start=start))

    def tell(self, *, head_profile: str, head_topic_id: str, origin_key: str, instruction: str,
             topic_id: str | None = None) -> dict:
        return self._with_flight(self._jobs().head_tell(
            self.server_id, head_profile=head_profile, head_topic_id=head_topic_id, origin_key=origin_key,
            instruction=instruction, topic_id=topic_id))

    def close(self, *, head_topic_id: str, origin_key: str, topic_id: str | None = None, force: bool = False) -> dict:
        head = self.service.head

        def allowed(job):
            topics = [head_topic_id, job["topic_id"]]
            if job["head_topic_id"]:
                topics.append(job["head_topic_id"])
            return (head.scope.is_managed(job["lead"]) and head.scope.is_managed(job["developer"])
                    and head.mem.topics_open(topics))

        return self._with_flight(self._jobs().head_close(
            self.server_id, head_topic_id, origin_key, topic_id, force, allowed))

    def ship(self, turn: ShipTurn, do: str, approval_id: str) -> dict:
        """푸시 요청. 편명은 승인 기록에 이미 있다."""
        return self._jobs().ship.ask(turn, do, approval_id)
