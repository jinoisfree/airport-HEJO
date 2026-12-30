"""금융 예약 관리. 헤드가 허용한 요청을 현재 총괄의 위임 전달 한 건에만 묶는다."""

from __future__ import annotations

import hashlib
import json

from .types import ConnectRequest, MemoryStoreP, Refused, ScheduleP, ScopeP, SessionFlags

NO_LEAD = "금융 예약을 관리할 수 있는 금융 총괄이 필요합니다."
NO_TOPIC = "금융 예약을 받을 수 있는 금융 주제를 지정해 주세요."
NO_REQUEST = "사용자가 직접 요청한 금융 예약만 맡길 수 있습니다."
ACTIONS = {"schedule_add", "schedule_change", "schedule_pause", "schedule_resume", "schedule_run", "schedule_remove"}
PREFIX = "schedule:"


def _json(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def digest(delivery, lead, topic, action, values, version=""):
    # 전달 글은 권한도, 중복 판정 기준도 아니다. 원래 전달과 변경값을 위임 행에 묶는다.
    raw = json.dumps([delivery, lead, topic, action, values], sort_keys=True, ensure_ascii=False)
    return PREFIX + hashlib.sha256(raw.encode()).hexdigest() + ":" + version


def encode(text, schedule):
    return _json({"hejo_brief": 2, "text": text, "claude_ids": [], "schedule": schedule})


def _confirmed(action, result):
    """위임에 보관하고 다시 돌려줄 수 있는 쓰기 결과 한 행. 전문·다른 명령의 결과는 받지 않는다."""
    if (not isinstance(result, dict) or not isinstance(result.get("job_id"), str) or not result["job_id"]
            or not isinstance(result.get("profile"), str) or not result["profile"]):
        return False
    keys = {"job_id", "profile"}
    if action == "schedule_run":
        return result.keys() == keys | {"started"} and result["started"] is True
    if action == "schedule_remove":
        return result.keys() == keys | {"status"} and result["status"] == "removed"
    keys.update(("name", "topic_id", "when", "start", "next_run_at"))
    if action == "schedule_add":
        return result.keys() == keys | {"created"} and type(result["created"]) is bool
    return result.keys() == keys | {"state", "last_status"}


def decode(raw):
    try:
        data = json.loads(raw)
    except (TypeError, ValueError, RecursionError):
        return None
    if (not isinstance(data, dict) or data.keys() != {"hejo_brief", "text", "claude_ids", "schedule"}
            or type(data["hejo_brief"]) is not int or data["hejo_brief"] != 2
            or data["claude_ids"] != [] or not isinstance(data["text"], str)):
        return None
    task = data["schedule"]
    if not isinstance(task, dict) or not isinstance(task.get("action"), str) or task["action"] not in ACTIONS:
        return None
    if task.get("state") == "done":
        if task.keys() != {"action", "state", "result"} or not _confirmed(task["action"], task["result"]):
            return None
    elif task.get("state") == "ready":
        if task.keys() != {"action", "state", "values"} or not isinstance(task["values"], dict):
            return None
    elif task.get("state") != "working" or task.keys() != {"action", "state"}:
        return None
    return data


def close_request(mem, delegation):
    """실행하지 않고 끝난 요청도 권한과 원문 사본을 남기지 않는다. 확인된 결과만 보존한다."""
    mid = delegation.target_message_id
    raw = mem.schedule_brief(mid)
    if not raw.startswith("{"):
        return
    data = decode(raw)
    if not data or data["schedule"]["state"] != "done":
        mem.replace_schedule_brief(mid, raw, data["text"] if data else "")


class FinanceSchedules:
    def __init__(self, mem: MemoryStoreP, scope: ScopeP, finance_lead, dev, external, connect):
        self.mem, self.scope, self.finance_lead = mem, scope, finance_lead
        self.dev, self.external, self.connect = dev, external, connect
        self.create_topic = None

    def _private(self, flags):
        return flags and self.external and self.external.is_private(flags)

    def _origin(self, origin):
        topic = self.mem.topic(origin.topic_id)
        if (not topic or topic.archived or not self.scope.is_head(origin.profile, origin.topic_id)
                or self._private(origin)):
            raise Refused(NO_REQUEST)

    def _former(self, origin, desk, action, values):
        """총괄에서 빠진 직원의 금융 예약은 맡길 총괄이 없으므로 헤드가 직접 멈추거나 지운다."""
        self._origin(origin)
        if not self.scope.is_managed(values["profile"]):
            raise Refused(NO_LEAD)
        topic = self.mem.topic(desk.finance_topic(values["profile"], values["job_id"]))
        if not topic or not topic.finance:
            raise Refused(NO_TOPIC)
        return self._execute(desk, action, values, origin.topic_id)

    def _project(self, origin, lead):
        self._origin(origin)
        dev = self.dev() if self.dev else None
        if not lead or not self.scope.is_managed(lead) or (dev and dev.is_lead(lead)):
            raise Refused(NO_LEAD)
        for project in self.mem.projects():
            if project.finance and lead in project.members:
                return project
        raise Refused(NO_LEAD)

    def _target(self, project, lead, topic_id):
        topic = self.mem.topic(topic_id)
        if (not topic or topic.archived or topic.project_id != project.id
                or self._private(self.mem.session_for(topic_id, lead))):
            raise Refused(NO_TOPIC)
        return topic_id

    def _existing(self, desk, project, lead, values):
        owner, job = values["profile"], values["job_id"]
        if values.get("to_profile", owner) != lead or not self.scope.is_managed(owner):
            raise Refused(NO_LEAD)
        current = self._target(project, lead, desk.finance_topic(owner, job))
        if "topic_id" in values:
            return self._target(project, lead, values["topic_id"])
        return current

    def _prior(self, turn, action, profile, values):
        """위임을 마친 뒤 예정 시각이 지났거나 대상 예약을 지웠어도 같은 접수증을 돌려준다."""
        for role, d in self.mem.delegations_linked(turn.delivery_id):
            if role != "sent" or not d.digest.startswith(PREFIX):
                continue
            proposed = dict(values, profile=profile or d.target_profile)
            if action == "schedule_add" and proposed.get("topic_id") is None:
                proposed["topic_id"] = d.target_topic_id
            if d.digest.startswith(digest(turn.delivery_id, d.target_profile, d.target_topic_id, action, proposed)):
                return d
        return None

    def check_send(self, request: ConnectRequest) -> None:
        """전송이 대시보드 루프를 기다리는 동안에도 관리 관계와 사용자 턴이 바뀔 수 있다."""
        origin = self.mem.session_flags(request.origin_session_id)
        turn = self.mem.answering_turn(request.origin_session_id)
        if (not origin or (origin.profile, origin.topic_id) != (request.head_profile, request.origin_topic_id)
                or not turn or turn.delivery_id != request.origin_delivery_id or turn.written_by != "user"
                or turn.message.id != request.origin_message_id or not self.mem.bound_message(turn.delivery_id)):
            raise Refused(NO_REQUEST)
        lead = self.finance_lead()
        if lead != request.target_profile:
            raise Refused(NO_LEAD)
        self._target(self._project(origin, lead), lead, request.topic_id)

    def request(self, flags: SessionFlags, desk: ScheduleP, action: str, *, profile=None, finance=False,
                **values) -> dict | None:
        if action not in ACTIONS:
            return None
        adding = action == "schedule_add"
        turn = self.mem.answering_turn(flags.topic_session_id)
        if adding:
            topic = self.mem.topic(values.get("topic_id") or flags.topic_id)
            if not finance and not (topic and topic.finance):
                return None
            if values.get("topic_id") is None and topic and topic.finance:
                values["topic_id"] = topic.id
        else:
            profile = profile or flags.profile
        prior = self._prior(turn, action, profile, values) if turn else None
        if not prior and not adding and not desk.is_finance(profile, values["job_id"]):
            return None
        if (not turn or turn.written_by != "user" or turn.relay_id or turn.wake_id
                or turn.message.id != values.get("origin_key", turn.message.id)
                or not self.mem.bound_message(turn.delivery_id)):
            raise Refused(NO_REQUEST)
        lead = self.finance_lead()
        if not prior and action in ("schedule_pause", "schedule_remove") and profile != lead:
            return self._former(flags, desk, action, dict(values, profile=profile))
        project = self._project(flags, lead)
        if lead not in desk.staff():
            raise Refused(NO_LEAD)
        if prior:
            if prior.target_profile != lead or prior.head_profile != flags.profile:
                raise Refused(NO_LEAD)
            target = self._target(project, lead, prior.target_topic_id)
            return dict(status="delegated", profile=lead, topic_id=target, delegation_id=prior.id)
        version = ""
        if adding:
            if profile is not None and profile != lead:
                raise Refused(NO_LEAD)
            target = values.get("topic_id")
            if target is None:
                choices = self.mem.topics(project.id, include_archived=False)
                if len(choices) > 1:
                    raise Refused(NO_TOPIC)
                if choices:
                    target = choices[0].id
            if target is not None:
                self._target(project, lead, target)
            start = values.get("start")
            if not target or lead != flags.profile:
                desk.validate_schedule(when=values["when"], **({"start": start} if start is not None else {}))
            if not target:
                if not self.create_topic:
                    raise Refused(NO_TOPIC)
                target = self._target(project, lead, self.create_topic(project.id))
            values.update(profile=lead, topic_id=target)
        else:
            values["profile"] = profile
            target = self._existing(desk, project, lead, values)
            if action == "schedule_change":
                desk.validate_schedule(**{k: values[k] for k in ("profile", "job_id", "when", "start") if k in values})
            version = desk.finance_version(profile, values["job_id"])
        if lead == flags.profile:
            return self._execute(desk, action, values, flags.topic_id)
        task = dict(action=action, state="ready", values=values)
        instruction = ('금융 예약 관리 요청입니다. hejo_finance에 {"command":{"action":"' + action
                       + '"}}만 보내고 확인된 결과를 보고하세요. 가계부 처리 승인이 아닙니다.')
        result = self.connect(flags, profile=lead, topic_id=target, instruction=instruction,
                              _schedule=(turn.delivery_id, task, version))
        return dict(status="delegated", profile=lead, topic_id=target, delegation_id=result.delegation_id)

    @staticmethod
    def _execute(desk, action, values, here):
        if action == "schedule_add":
            return desk.add(**values, finance=True, here=here)
        changes = dict(values)
        owner, job = changes.pop("profile"), changes.pop("job_id")
        return getattr(desk, action.removeprefix("schedule_"))(owner, job, **changes, finance=True, here=here)

    def apply(self, desk: ScheduleP, profile: str, session: str, action: str) -> dict | None:
        if action not in ACTIONS:
            return None
        with self.mem.txn():
            d = self.mem.finance_delegation(profile, session)
            if not d or not d.digest.startswith(PREFIX) or self.finance_lead() != profile:
                return None
            origin = self.mem.session_flags(d.origin_session_id)
            if not origin or (origin.profile, origin.topic_id) != (d.head_profile, d.origin_topic_id):
                return None
            project = self._project(origin, profile)
            target = self._target(project, profile, d.target_topic_id)
            raw = self.mem.schedule_brief(d.target_message_id)
            data = decode(raw)
            if not data or data["schedule"]["action"] != action:
                return None
            task = data["schedule"]
            if task["state"] != "ready":
                return task.get("result")
            values = task["values"]
            version = ""
            if action == "schedule_add":
                if values["origin_key"] != d.origin_message_id:
                    return None
            else:
                if self._existing(desk, project, profile, values) != target:
                    return None
                version = desk.finance_version(values["profile"], values["job_id"])
            if digest(d.origin_delivery_id, profile, target, action, values, version) != d.digest:
                return None
            # 외부 예약 처리 중에는 DB 잠금을 잡지 않는다. 응답을 잃어도 다시 실행하지 않는다.
            working = encode(data["text"], dict(action=action, state="working"))
            if not self.mem.replace_schedule_brief(d.target_message_id, raw, working):
                return None
        result = self._execute(desk, action, values, target)
        if (not _confirmed(action, result) or result["profile"] != profile or result.get("topic_id", target) != target
                or (action != "schedule_add" and values["profile"] == profile and result["job_id"] != values["job_id"])):
            return None
        done = encode(data["text"], dict(action=action, state="done", result=result))
        with self.mem.txn():
            if self.mem.replace_schedule_brief(d.target_message_id, working, done):
                return result
        return None
