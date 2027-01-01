"""공유 매니페스트와 프로필별 부여·연결. 승인 자료는 HTTP 밖의 서버에서만 얻는다."""

import copy
import json
import re
from contextlib import nullcontext

from ..errors import ApiError
from .dispatch import Dispatcher
from .guard import require


NAME = r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}"
VERSION = r"[0-9]{1,12}(?:\.[0-9]{1,12}){2}"
DEPENDENCY = rf"(tool|skill):({NAME})@({VERSION})"
IDENTITY = {"kind", "name", "version"}


def matches(value, pattern):
    return isinstance(value, str) and re.fullmatch(pattern, value) is not None


def strings(values, pattern):
    require(isinstance(values, list) and len(values) <= 256)
    require(all(matches(v, pattern) for v in values) and len(set(values)) == len(values))


def identity(body, extra):
    require(isinstance(body, dict) and body.keys() == IDENTITY | extra)
    require(body["kind"] in ("tool", "skill") and matches(body["name"], NAME))
    require(matches(body["version"], VERSION))
    return body["kind"], body["name"], body["version"]


def validate_manifest(body):
    key = identity(body, {"description", "features", "dependencies", "service",
                          "scopes", "sha256", "commit"})
    require(matches(body["sha256"], "[a-f0-9]{64}") and matches(body["commit"], "[a-f0-9]{40}"))
    require(matches(body["description"], r"[^\x00]{0,4096}"))
    strings(body["features"], r"[^\x00]{1,256}")
    strings(body["dependencies"], DEPENDENCY)
    strings(body["scopes"], NAME)
    require(matches(body["service"], NAME) or (body["service"] == "" and not body["scopes"]))
    return key


def trusted(callback, *args):
    require(callback is not None, 503)
    try:
        return callback(*args)
    except ApiError:
        raise
    except Exception:
        raise ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요.", {}) from None


class StudioService(Dispatcher):
    """verified(kind,name,version)는 설치 해시까지 확인된 매니페스트를 반환한다.

    consent(profile,operation,body,proof)는 그 변경에 대한 기기 서명이 맞을 때만 True다(`DeviceConsent.verify`).
    두 콜백을 기다리는 중에는 운영 DB를 잠그지 않는다. 저장 직전 리비전을 다시 검사한다.
    """

    def __init__(self, store, *, verified=None, consent=None, execute=None):
        super().__init__(store, execute)
        self.verified = verified
        self.consent = consent
        with store.txn():
            store.run("""CREATE TABLE IF NOT EXISTS studio_packages (
                kind TEXT, name TEXT, version TEXT, manifest TEXT NOT NULL,
                PRIMARY KEY(kind,name,version))""")
            store.run("""CREATE TABLE IF NOT EXISTS studio_history (
                profile TEXT, collection TEXT, revision INTEGER, items TEXT NOT NULL,
                PRIMARY KEY(profile,collection,revision))""")

    def packages(self):
        rows = self.store.all("SELECT manifest FROM studio_packages ORDER BY kind,name,version")
        return {"items": [json.loads(r["manifest"]) for r in rows]}

    def _lookup(self, key):
        raw = self.store.scalar(
            "SELECT manifest FROM studio_packages WHERE kind=? AND name=? AND version=?", key)
        return json.loads(raw) if raw else None

    def _checked(self, key, *, candidate=None, grants=None, connections=None):
        # 이미 등록된 불변 버전만 의존할 수 있다. 등록 중인 버전으로 돌아오는 간선도 거부한다.
        checked = {}
        pending = [key]
        while pending:
            current = pending.pop()
            if current in checked:
                continue
            item = candidate if current == key and candidate is not None else self._lookup(current)
            require(item, 404)
            require(trusted(self.verified, *current) == item, 403)
            if grants is not None:
                require(current in grants, 403)
                if item["service"]:
                    allowed = connections.get(item["service"])
                    require(allowed is not None and set(item["scopes"]) <= set(allowed), 403)
            checked[current] = item
            for ref in item["dependencies"]:
                dep = re.fullmatch(DEPENDENCY, ref).groups()
                require(dep != key, 409)
                pending.append(dep)
        return checked[key]

    def register(self, body):
        body = copy.deepcopy(body)
        key = validate_manifest(body)
        old = self._lookup(key)
        require(old is None or old == body, 409)
        self._checked(key, candidate=body)
        with self.store.txn():
            old = self._lookup(key)
            require(old is None or old == body, 409)
            if old is None:
                self.store.run("INSERT INTO studio_packages VALUES (?,?,?,?)", (*key, json.dumps(body)))
            return self.packages()

    def _read(self, profile, collection):
        row = self.store.one("""SELECT revision,items FROM studio_history
            WHERE profile=? AND collection=? ORDER BY revision DESC LIMIT 1""", (profile, collection))
        return {"items": json.loads(row["items"]), "revision": row["revision"]} if row else {
            "items": [], "revision": 0}

    def grants(self, profile):
        return self._read(profile, "grants")

    def connections(self, profile):
        return self._read(profile, "connections")

    @staticmethod
    def _signed(body):
        """요청에서 기기 서명을 떼어 낸다. 서명한 내용은 남은 본문 전체다."""
        require(isinstance(body, dict))
        body = copy.deepcopy(body)
        return body, body.pop("consent", None)

    def _current(self, profile, collection, body):
        require(type(body["revision"]) is int and body["revision"] >= 0)
        current = self._read(profile, collection)
        require(current["revision"] == body["revision"], 409)
        return current

    def _save(self, profile, operation, body, proof, result):
        require(trusted(self.consent, profile, operation, body, proof) is True, 403)
        collection = "connections" if operation == "disconnect" else operation
        with self.store.txn():
            require(self._read(profile, collection)["revision"] == result["revision"], 409)
            result["revision"] += 1
            self.store.run("INSERT INTO studio_history VALUES (?,?,?,?)",
                           (profile, collection, result["revision"], json.dumps(result["items"])))
            return result

    def change_grant(self, profile, body):
        body, proof = self._signed(body)
        kind, name, version = identity(body, {"action", "revision"})
        action = body["action"]
        require(action in ("grant", "update", "rollback", "revoke"))
        result = self._current(profile, "grants", body)
        items = result["items"]
        old = next((i for i in items if (i["kind"], i["name"]) == (kind, name)), None)
        if action == "grant":
            require(old is None, 409)
        else:
            require(old, 404)
            if action == "rollback":
                require(version == old["previous"], 409)
            elif action == "update":
                require(tuple(map(int, version.split("."))) >
                        tuple(map(int, old["version"].split("."))), 409)
            else:
                require(version == old["version"], 409)
            items.remove(old)
        if action != "revoke":
            self._checked((kind, name, version))
            items.append(dict(kind=kind, name=name, version=version,
                              previous=old["version"] if old else None))
        return self._save(profile, "grants", body, proof, result)

    def change_connection(self, profile, body, revoke=False):
        body, proof = self._signed(body)
        fields = {"service", "revision"} if revoke else {"service", "revision", "scopes"}
        require(body.keys() == fields and matches(body["service"], NAME))
        if not revoke:
            strings(body["scopes"], NAME)
        result = self._current(profile, "connections", body)
        items = result["items"]
        old = next((i for i in items if i["service"] == body["service"]), None)
        require(old or not revoke, 404)
        if old:
            items.remove(old)
        if not revoke:
            items.append(dict(service=body["service"], scopes=body["scopes"]))
        return self._save(profile, "disconnect" if revoke else "connections", body, proof, result)


def git_push(request: dict) -> dict:
    """기기 서명을 확인하고 승인을 쓴 뒤에만 불린다. 강제 옵션 없이 정확한 커밋 하나를, 승인과 맞춰 본 주소(address) 하나에 한 번 보낸다.

    주소는 다시 조회하지 않는다. 인증 정보가 들어 있을 수 있어 예외와 명령의 인자에 넣지 않는다. 성공을 확인하지 못하면 예외를 낸다.
    호출자는 그 경우 결과 불명으로 두고 다시 부르지 않는다.
    """
    import os
    import re
    import secrets
    import subprocess

    from .development import remote

    commit, branch, checkout, address = request["commit"], request["branch"], request["checkout"], request["address"]
    if not (re.fullmatch(r"[0-9a-f]{40}", commit) and re.fullmatch(r"[A-Za-z0-9._/-]{1,200}", branch)
            and ".." not in branch and not branch.startswith(("-", "/")) and request["remote"] == remote.REMOTE
            and os.path.isabs(checkout) and isinstance(address, str) and address):
        raise ValueError("invalid push target")
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")

    def git(*args, timeout=remote.LOCAL_TIMEOUT):
        return subprocess.run(["git", "-C", checkout, *args], env=env, capture_output=True, timeout=timeout, check=False)

    # 그 주소만 가진 이 명령만의 원격으로 보내므로 그 뒤에 바뀐 origin 설정을 따르지 않는다. git은 같은 이름의 설정을 모두 합치므로
    # 사용자의 설정 어디에도 없는 이름이어야 한다.
    name = f"hejo-push-{secrets.token_hex(16)}"
    settings = git("config", "--list")
    if settings.returncode != 0 or name.encode() in settings.stdout:
        raise ValueError("invalid push target")
    # pushurl을 적으면 pushInsteadOf가, 주소 전체를 자신으로 바꾸는 규칙을 두면 더 짧은 insteadOf가 이미 바꾼 주소에 다시 걸리지 않는다.
    env["GIT_CONFIG_COUNT"] = "3"
    for i, key in enumerate((f"remote.{name}.url", f"remote.{name}.pushurl", f"url.{address}.insteadOf")):
        env.update({f"GIT_CONFIG_KEY_{i}": key, f"GIT_CONFIG_VALUE_{i}": address})
    # 보낼 때와 같은 환경에서 git이 실제로 보낼 곳을 확인한다. `git remote get-url`은 작업 사본의 설정에 없는 원격을 모른다고 한다.
    shown = git("remote", "-v")
    sent_to = [line for line in shown.stdout.split(b"\n") if line.startswith(f"{name}\t".encode()) and line.endswith(b" (push)")]
    if shown.returncode != 0 or sent_to != [os.fsencode(f"{name}\t{address} (push)")]:
        raise ValueError("invalid push target")
    done = git("push", "--porcelain", "--no-verify", "--no-follow-tags", "--no-recurse-submodules", name,
               f"{commit}:refs/heads/{branch}", timeout=120)
    if done.returncode != 0:
        raise RuntimeError("push not confirmed")
    return {"state": "pushed", "commit": commit}


CHAT_PROJECT = "AI 개발실 대화"
_CHAT_WAIT = 30.0
_CHAT_HISTORY = 500


class ServiceChat:
    """개발 준비가 안 된 동안의 대화 모드 작업을 일반 채팅 서비스 메서드로 처리한다.

    주제는 서버가 관리하는 프로젝트 "AI 개발실 대화"에 두므로 일반 채팅에서도 이어 볼 수 있다. 일반 채팅은
    이벤트 루프 위에서 도는 서비스라 작업 스레드에서 부르면 루프로 넘겨 기다린다. 루프는 요청 경로가 알려 준다.
    """

    def __init__(self, service):
        import threading

        self.service = service
        self.loop = None
        self._lock = threading.Lock()

    def _run(self, fn, *args, timeout=_CHAT_WAIT):
        import asyncio
        import inspect

        async def call():
            result = fn(*args)
            return await result if inspect.isawaitable(result) else result

        loop = self.loop
        try:
            running = asyncio.get_running_loop()
        except RuntimeError:
            running = None
        require(loop is not None and loop.is_running() and running is not loop, 503)
        return asyncio.run_coroutine_threadsafe(call(), loop).result(timeout)

    def commit_delete(self, guard: dict) -> dict:
        from ..topic_delete import commit_delete

        # 작업 스레드가 잠금을 먼저 놓은 뒤 삭제가 실행되는 일이 없도록 완료까지 기다린다.
        return self._run(lambda: commit_delete(self.service, topic_id=guard["topic_id"], job_guard=guard),
                         timeout=None)

    def _schema(self):
        self.service.store.run("CREATE TABLE IF NOT EXISTS studio_chat_topics ("
                               "key TEXT PRIMARY KEY, topic_id TEXT NOT NULL, created_at TEXT NOT NULL)")

    async def _project(self, developer):
        store = self.service.store
        row = store.one("SELECT value FROM meta WHERE key = 'studio_chat_project'")
        project = store.one("SELECT id FROM projects WHERE id = ?", (row["value"],)) if row else None
        if project is None:
            made = await self.service.create_project(dict(name=CHAT_PROJECT, members=[developer], lead=developer))
            project_id = made["id"]
            store.run("INSERT INTO meta(key, value) VALUES ('studio_chat_project', ?) "
                      "ON CONFLICT(key) DO UPDATE SET value = excluded.value", (project_id,))
            return project_id
        project_id = project["id"]
        member = store.one("SELECT 1 FROM project_members WHERE project_id = ? AND profile = ?", (project_id, developer))
        if member is None:
            await self.service.add_members(project_id, dict(profiles=[developer]))
        return project_id

    async def _open(self, developer, title, key):
        self._schema()
        store = self.service.store
        found = store.one("SELECT topic_id FROM studio_chat_topics WHERE key = ?", (key,))
        if found is not None:
            return found["topic_id"]
        project_id = await self._project(developer)
        topic = self.service.create_topic(project_id, dict(title=title[:200]))
        store.run("INSERT INTO studio_chat_topics(key, topic_id, created_at) VALUES (?, ?, ?)",
                  (key, topic["id"], store.now_ts()))
        return topic["id"]

    def open(self, developer: str, title: str, key: str) -> str:
        with self._lock:  # 같은 key의 동시 요청이 주제를 두 번 만들지 않게 한다.
            return self._run(self._open, developer, title, key)

    def send(self, topic_id: str, developer: str, text: str, client_message_id: str, *, written_by: str = "system") -> str:
        """보낸 글의 id를 준다. `written_by`는 글을 실제로 쓴 이다(계약 10절). 말하지 않으면 개발실이 만든 알림이다."""
        body = dict(text=text, to=[developer], client_message_id=client_message_id)
        return self._run(lambda: self.service.send_message(topic_id, body, written_by=written_by))["message"]["id"]

    def notice(self, topic_id: str, key: str, text: str) -> str | None:
        """헤드 대화에 서버의 안내 글을 넣고 글 id를 준다. 같은 key는 한 번만 들어가고 헤드의 턴을 만들지 않는다. 넣을 곳이 없으면 None이다."""
        desk = self.service.head_desk
        return None if desk is None else self._run(desk.notice, topic_id, key, text)

    def _delivered(self, topic_id, client_message_id):
        # 보낸 쪽 id는 글과 같은 트랜잭션에서 적힌다(`Service.send_message`). 있으면 그 글은 저장된 것이다.
        return self.service.store.one("SELECT 1 FROM client_messages WHERE topic_id = ? AND client_message_id = ?",
                                      (topic_id, client_message_id)) is not None

    def delivered(self, topic_id: str, client_message_id: str) -> bool:
        """그 주제에 그 보낸 쪽 id의 글이 저장됐는가. 전달이 시간 초과로 끊겼을 때 실제로 갔는지 확인한다. 읽지 못하면 예외다."""
        return bool(self._run(self._delivered, topic_id, client_message_id))

    def _sent(self, topic_id, client_message_id):
        """보낸 쪽 id로 찾은 글 id. 그 글이 없거나 24시간이 지나 기록이 지워졌으면 None이다."""
        saved = self.service.store.one("SELECT response FROM client_messages WHERE topic_id = ? AND client_message_id = ?",
                                       (topic_id, client_message_id))
        return None if saved is None else json.loads(saved["response"])["message"]["id"]

    def _delivery_open(self, topic_id, client_message_id):
        message_id = self._sent(topic_id, client_message_id)
        if message_id is None:
            return None
        return self.service.store.one("SELECT 1 FROM deliveries WHERE message_id = ? AND state IN ('queued','running') LIMIT 1",
                                      (message_id,)) is not None

    def delivery_open(self, topic_id: str, client_message_id: str) -> bool | None:
        """그 글의 전달이 대기·실행 중인가(다시 시도까지 하나라도). 끝났으면(성공·실패) 거짓, 그 글이 없으면 None. 읽지 못하면 예외다."""
        return self._run(self._delivery_open, topic_id, client_message_id)

    def _answers(self, topic_id, developer, message_id, client_message_id):
        if message_id is None:
            message_id = self._sent(topic_id, client_message_id)  # 이것도 모르면 맞는 전달이 없다
        # 보고·깨우기 전달은 그 글을 빌려 쓸 뿐 그 글의 답이 아니다. 후속 답의 전달에는 어느 글에서 시작한 일인지가 없으므로, 그 세션이
        # 그때까지 이 글 말고 받은 것이 없을 때만 이 글의 답으로 본다.
        # 답에 끼워 넣은 글이 있으면(`steer_of`) 그 글의 답까지 합쳐진 것이다. 받았는지 모르는 글도 그렇게 본다. Hermes가 거절했거나 보내기
        # 전에 답이 끝난 글은 자기 차례로 돌면서 `steer_of`가 지워진다(`Engine._run_steer`). 그 전에는 주제가 바빠서 여기까지 오지 않는다.
        # 자기 오류를 가진 `hermes_error`는 거절된 글을 다시 보내지 않던 이전 판의 줄이다. 답과 함께 닫힌 글은 답의 오류를 그대로 물려받는다.
        rows = self.service.store.all(
            "SELECT m.seq, m.text, EXISTS (SELECT 1 FROM deliveries s WHERE s.steer_of = d.id AND NOT (s.error_code IS 'hermes_error' "
            "AND s.error_message IS NOT d.error_message)) AS merged "
            "FROM deliveries d JOIN messages m ON m.id = d.reply_message_id WHERE d.message_id = ? "
            "AND d.recipient_profile = ? AND d.state IN ('done','failed') AND d.head_relay IS NULL AND d.head_wake IS NULL "
            "AND (d.follow_up_of IS NULL OR NOT EXISTS (SELECT 1 FROM deliveries o WHERE o.topic_session = d.topic_session "
            "AND o.seq < d.seq AND (o.message_id <> d.message_id OR o.head_relay IS NOT NULL OR o.head_wake IS NOT NULL))) "
            "ORDER BY m.seq", (message_id, developer))
        return [dict(seq=int(r["seq"]), text=None if r["merged"] else r["text"] or "") for r in rows]

    def _open_answers(self, topic_id, developer, message_id, client_message_id, private):
        # 답과 보호 상태는 같은 때의 값이어야 한다. 따로 읽으면 그 사이에 주제가 지워지거나 그 세션이 개인 자료를 읽을 수 있다.
        with self.service.store.txn():
            answers = self._answers(topic_id, developer, message_id, client_message_id)
            return [] if not answers or private(topic_id, developer) else answers

    def answers(self, topic_id: str, developer: str, message_id: str | None, client_message_id: str, private) -> list[int]:
        """보낸 글 하나에 이어진 그 직원의 끝난 답들의 순번. 다시 시도한 답과 뒤이은 후속 답도 든다. 글 id를 모르면(None) 보낸 쪽 id로
        찾고, 어느 글인지·어느 글의 답인지 알 수 없는 것은 넣지 않는다. `private(topic_id, developer)`가 참이면 하나도 주지 않는다.
        답의 글은 여기서 주지 않고 `forward`가 보낼 때 읽는다. 읽지 못하면 예외다."""
        return [a["seq"] for a in self._run(self._open_answers, topic_id, developer, message_id, client_message_id, private)]

    def _forward(self, topic_id, developer, client_message_id, asked, seq, compose):
        # 다시 읽은 때부터 글을 적을 때까지 한 트랜잭션이라, 그 사이에 원본 주제가 지워지거나 보호되지 않는다.
        with self.service.store.txn():
            for answer in self._open_answers(*asked):
                if answer["seq"] == seq:
                    body = dict(text=compose(answer["text"]), to=[developer], client_message_id=client_message_id)
                    return self.service.send_message(topic_id, body, written_by="system")["message"]["id"]
        return None

    def forward(self, topic_id: str, developer: str, client_message_id: str, *, asked: tuple, seq: int, compose) -> str | None:
        """`answers(*asked)`가 준 답 하나를 지금 다시 읽어, `compose(글)`로 만든 글을 그 자리에서 보내고 글 id를 준다. 끼워 넣은 글과
        합쳐진 답(합쳐졌는지 모르는 답 포함)은 글 대신 None을 넘긴다. 그 사이 지워지거나 보호된 답이면 보내지 않고 None이다."""
        return self._run(self._forward, topic_id, developer, client_message_id, asked, seq, compose)

    def _send_ended(self, topic_id, developer, text, client_message_id, head_topic_id, head_message_id):
        # 이미 보낸 글이면 처음 응답이 그대로 온다. 두 일 사이에 await가 없어 팀장의 답이 먼저 시작하거나 끝나지 않는다.
        sent = self.service.send_message(topic_id, dict(text=text, to=[developer], client_message_id=client_message_id),
                                         written_by="system")
        desk = self.service.head_desk
        if head_topic_id is None or head_message_id is None or desk is None:
            return
        desk.follow(head_topic_id=head_topic_id, head_message_id=head_message_id, target_profile=developer,
                    target_topic_id=topic_id, target_message_id=sent["message"]["id"],
                    target_delivery_id=sent["deliveries"][0]["id"])

    def send_ended(self, topic_id: str, developer: str, text: str, client_message_id: str, *,
                   head_topic_id: str | None, head_message_id: str | None) -> None:
        """개발의 끝남 알림을 팀장에게 보내고, 헤드가 맡긴 일이면 그 답을 헤드에게 보고하게 잇는다. 어디서 실패해도 예외를 올린다:
        같은 client_message_id로 다시 부르면 글도 위임도 하나뿐이므로 부른 쪽이 다음 주기에 다시 부른다."""
        self._run(self._send_ended, topic_id, developer, text, client_message_id, head_topic_id, head_message_id)

    def interrupt(self, topic_id: str, developer: str) -> None:
        self._run(self.service.interrupt, topic_id, dict(profiles=[developer]))

    def _busy(self, topic_id):
        return self.service.store.one("SELECT 1 FROM deliveries WHERE topic_id = ? AND state IN ('queued','running') "
                                      "LIMIT 1", (topic_id,)) is not None

    def busy(self, topic_id: str) -> bool:
        return bool(self._run(self._busy, topic_id))

    def messages(self, topic_id: str) -> list[dict]:
        return [{k: row[k] for k in ("seq", "author", "text", "at")} for row in self.history(topic_id)]

    def _history(self, topic_id):
        rows = self.service.store.all(
            "SELECT id, seq, author_kind, author_profile, text, created_at FROM (SELECT id, seq, author_kind, author_profile, text, "
            "created_at FROM messages WHERE topic_id = ? ORDER BY seq DESC LIMIT ?) ORDER BY seq", (topic_id, _CHAT_HISTORY))
        return [dict(id=r["id"], seq=int(r["seq"]), author="user" if r["author_kind"] == "user" else "agent",
                     profile=r["author_profile"], text=r["text"] or "", at=r["created_at"]) for r in rows]

    def history(self, topic_id: str) -> list[dict]:
        """팀장 대화 합치기용: id, seq, author(user·agent), profile, text, at(생성 시각)."""
        return self._run(self._history, topic_id)

    def _talk(self, topic_id):
        rows = self.service.store.all(
            "SELECT m.id, m.seq, m.author_kind, m.author_profile, m.recipients, m.text, m.created_at, p.display_name FROM messages m "
            "JOIN topics t ON t.id = m.topic_id LEFT JOIN project_members p ON p.project_id = t.project_id "
            "AND p.profile = m.author_profile WHERE m.topic_id = ? ORDER BY m.seq", (topic_id,))
        return [dict(topic=topic_id, id=r["id"], seq=int(r["seq"]), author="user" if r["author_kind"] == "user" else "agent",
                     profile=r["author_profile"], name=r["display_name"] or r["author_profile"],
                     to=self._recipients(r["recipients"]), text=r["text"] or "", at=r["created_at"]) for r in rows]

    @staticmethod
    def _recipients(saved):
        try:
            found = json.loads(saved or "[]")
        except ValueError:
            return []                                  # 읽지 못한 받는 이는 없는 것이다. 그 글은 팀장에게 주지 않는다
        return [p for p in found if isinstance(p, str)] if isinstance(found, list) else []

    def talk(self, topic_id: str) -> list[dict]:
        """그 주제의 글 전부(한도 없음): topic, id, seq, author, profile·name(답한 직원과 표시 이름), to(받은 직원들), text, at. 팀장이 자기
        대화를 읽을 때(material)만 쓴다. 여기서는 거르지 않는다. 줄 수 있는 글은 LeadReads._talk이 고른다."""
        return self._run(self._talk, topic_id)

    def _topic_of_session(self, profile, hermes_session_id):
        row = self.service.store.one("SELECT topic_id FROM topic_sessions WHERE profile = ? AND hermes_session_id = ?",
                                     (profile, hermes_session_id))
        return row["topic_id"] if row else None

    def topic_of_session(self, profile: str, hermes_session_id: str) -> str | None:
        """Hermes 세션(도구 핸들러의 session_id)이 속한 HEJO 주제. 팀장 도구의 신원 대조에 쓴다."""
        if not (isinstance(profile, str) and isinstance(hermes_session_id, str) and profile and hermes_session_id):
            return None
        return self._run(self._topic_of_session, profile, hermes_session_id)


class StudioAdmin:
    """개발팀장 지정용 직원 확인·툴셋 켜기(JobService의 admin). 이벤트 루프 밖에서만 부른다(ServiceChat과 같은 규칙)."""

    def __init__(self, service, chat):
        self.service, self.chat = service, chat

    def display_name(self, profile: str) -> str | None:
        async def find():
            info = (await self.service._profiles()).get(profile)
            return None if info is None else self.service._identity(info)["display_name"]
        return self.chat._run(find)

    def check_lead(self, profile: str, db=None) -> None:
        """`db`는 지정을 저장하는 트랜잭션의 연결이다. 그 안에서는 서비스의 저장소 잠금을 기다리지 않게 그 연결로만 읽는다."""
        self.service.refuse_head_and_lead(profile, "dev_lead", db)

    def set_toolset(self, profile: str, name: str, enabled: bool) -> None:
        self.service.admin.set_toolset(profile, name, enabled)


def studio_library(service, chat):
    """개발팀장 도구 library op의 라이브러리 현황: 등록된 꾸러미(종류·이름·버전·설명)와 직원별 부여. 경로·비밀은 싣지 않는다."""
    def read() -> dict:
        studio = service.studio
        packages = [{k: m.get(k) for k in ("kind", "name", "version", "description") if k in m}
                    for m in studio.packages()["items"]]

        async def names():
            return sorted(await service._profiles())
        grants = {}
        for profile in chat._run(names):
            items = studio.grants(profile)["items"]
            if items:
                grants[profile] = [{k: g.get(k) for k in ("name", "version", "kind") if k in g} for g in items]
        return {"packages": packages, "grants": grants}
    return read


def build_jobs(db_path, consent, environ=None, *, chat=None, user_home=None, discovery=None, admin=None, library=None,
               notify=None):
    """개발 작업 서비스. 개발 세션 위치는 운영자 환경 값, 없으면 이 계정의 Paseo 홈에서 찾는다(설정은 고치지 않는다).

    준비가 안 됐으면 새 작업은 chat 모드로 일반 채팅 서비스(chat)에 보낸다. Paseo를 설치하거나 시작하지 않는다.
    """
    import os
    from pathlib import Path

    from . import conflicts, evidence
    from .development import JobService, basesync
    from .paseo import PaseoUnavailable
    from .paseo.discovery import Discovery

    environ = os.environ if environ is None else environ
    if discovery is None:
        discovery = Discovery(environ, user_home=Path(user_home) if user_home else Path.home(),
                              targets=evidence.load_targets)

    class _Lazy:
        """찾은 루프백 데몬에만 붙는다. 못 찾으면 모든 호출이 연결 불가다."""

        def shared(self):
            """조회 한 번 동안 접속을 함께 쓰는 문맥(`Discovery.shared`). 연결부가 아니라 찾는 쪽이 갖는다."""
            share = getattr(discovery, "shared", None)
            return nullcontext() if share is None else share()

        def known_catalog(self):
            known = getattr(discovery, "known_catalog", None)
            return known() if known else (None, [])

        def __getattr__(self, name):
            if name == "supports_compact":
                return False
            try:
                return getattr(discovery.connector(), name)
            except PaseoUnavailable:
                raise
            except Exception:
                raise PaseoUnavailable("development session host is unavailable", code="not_configured") from None

    def guest_tool(job):
        helper = discovery.helper()
        require(helper is not None, 503)
        return {"command": helper, "args": ["tool-bridge", job["job_id"]], "env": {}}

    return JobService(Path(db_path), connector=_Lazy(), targets=evidence.load_targets, inspect=conflicts.inspect,
                      consent=consent, pusher=git_push, guest_tool=guest_tool, readiness=discovery.readiness, chat=chat,
                      admin=admin, library=library, base_sync=basesync.sync, notify=notify)
