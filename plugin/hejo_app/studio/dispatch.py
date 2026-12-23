"""활성 전달만 허용하는 고정 도구. 모델 입력과 게이트웨이 문맥을 분리한다."""

import json
import time
import uuid

from ..errors import ApiError
from .guard import require
from .ipc import serve

TOOL_SCHEMA = {
    "name": "hejo_studio",
    "description": "현재 직원에게 부여된 개발실 항목을 조회하고 스킬을 읽거나 도구를 실행합니다.",
    "parameters": {
        "type": "object", "required": ["action"], "additionalProperties": False,
        "properties": {
            "action": {"type": "string", "enum": ["list", "read_skill", "invoke"]},
            "name": {"type": "string"}, "input": {"type": "string", "maxLength": 8192},
        },
    },
}


def validate(args):
    require(isinstance(args, dict), 403)
    action = args.get("action")
    require(action in ("list", "read_skill", "invoke"), 403)
    fields = {"action"} if action == "list" else {"action", "name"}
    if action == "invoke" and "input" in args:
        fields.add("input")
        require(isinstance(args["input"], str) and len(args["input"]) <= 8192)
    require(args.keys() == fields, 403)
    if action != "list":
        require(isinstance(args["name"], str) and args["name"])


def make_handler(ctx, home_profile, relay=None):
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            session = kwargs.get("session_id")
            require(isinstance(session, str) and session.strip(), 403)
            require(registered and registered == origin == ctx.profile_name == home_profile(), 403)
            validate(args)
            require(relay is not None, 503)
            return json.dumps(relay(registered, session, args), ensure_ascii=False)
        except ApiError as exc:
            return json.dumps({"status": exc.status})
        except Exception:
            return json.dumps({"status": 503})

    return handler


class Dispatcher:
    def __init__(self, store, execute):
        self.store = store
        self.execute = execute
        self._active = {}
        self._seen = set()

    def _assigned(self, profile, stored, delivery):
        return self.store.one("""SELECT 1 FROM deliveries d JOIN topic_sessions s
            ON d.topic_session=s.id AND d.topic_id=s.topic_id AND d.recipient_profile=s.profile
            WHERE d.id=? AND d.state='running' AND s.profile=? AND s.hermes_session_id=?""",
                              (delivery, profile, stored))

    def bind(self, profile, stored, effective, delivery):
        with self.store.txn():
            now = time.monotonic()
            for token, (_, _, _, prior, expiry) in list(self._active.items()):
                if prior == delivery or expiry <= now:
                    del self._active[token]
            if not all(isinstance(x, str) and x.strip() for x in (profile, stored, effective, delivery)):
                return None
            if not self._assigned(profile, stored, delivery):
                return None
            token = uuid.uuid4().hex
            self._active[token] = (profile, stored, effective, delivery, now + 3600)
            return token

    def unbind(self, token):
        with self.store.txn():
            self._active.pop(token, None)

    def _session(self, profile, session):
        matches = [(k, v) for k, v in self._active.items() if session in v[1:3]]
        require(len(matches) == 1, 403)
        token, (owner, stored, effective, delivery, expiry) = matches[0]
        require(session == effective, 403)
        require(profile == owner and time.monotonic() < expiry, 403)
        # 묶인 내 질문이 자동 차례 뒤에서 기다리는 동안 온 호출은 그 자동 차례의 것이다(계약 6절 **후속 답**).
        turn = self.store.executing_turn_of(owner, stored)
        require(turn is not None and turn.id == delivery, 403)
        return token

    def serve_peer(self, sock, allow_peer):
        serve(sock, allow_peer, self.dispatch, self._seen)

    def dispatch(self, profile, session, args):
        validate(args)
        with self.store.txn():
            token = self._session(profile, session)
            grants = self.grants(profile)
            if args["action"] == "list":
                return grants
            kind = "skill" if args["action"] == "read_skill" else "tool"
            grant = next((g for g in grants["items"] if g["kind"] == kind and g["name"] == args["name"]), None)
            require(grant, 403)
            key = kind, grant["name"], grant["version"]
            revision = grants["revision"], self.connections(profile)["revision"]

        deadline = time.monotonic() + 60

        def check_access():
            with self.store.txn():
                require(time.monotonic() < deadline, 503)
                require(token == self._session(profile, session), 403)
                current = self.grants(profile)
                connections = self.connections(profile)
                require(revision == (current["revision"], connections["revision"]), 403)
            verified = self._checked(
                key, grants={(i["kind"], i["name"], i["version"]) for i in current["items"]},
                connections={i["service"]: i["scopes"] for i in connections["items"]})

            with self.store.txn():
                require(time.monotonic() < deadline, 503)
                require(token == self._session(profile, session), 403)
                require(revision == (self.grants(profile)["revision"], self.connections(profile)["revision"]), 403)
            return verified

        manifest = check_access()
        require(self.execute is not None, 503)
        # 격리 실행기는 추가 서비스 호출 직전에도 이 함수를 호출한다.
        result = self.execute(manifest, args, check_access)
        check_access()
        return result
