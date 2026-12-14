"""공유 매니페스트와 프로필별 부여·연결. 승인 자료는 HTTP 밖의 서버에서만 얻는다."""

import copy
import json
import re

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

    consent(profile,operation,body)는 그 변경에 대한 별도 동의를 검사한다.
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

    def _change(self, profile, collection, body, revoke=False):
        require(type(body["revision"]) is int and body["revision"] >= 0)
        current = self._read(profile, collection)
        require(current["revision"] == body["revision"], 409)
        operation = "disconnect" if revoke else collection
        require(trusted(self.consent, profile, operation, copy.deepcopy(body)) is True, 403)
        return current

    def _save(self, profile, collection, result):
        require(self._read(profile, collection)["revision"] == result["revision"], 409)
        result["revision"] += 1
        self.store.run("INSERT INTO studio_history VALUES (?,?,?,?)",
                       (profile, collection, result["revision"], json.dumps(result["items"])))
        return result

    def change_grant(self, profile, body):
        body = copy.deepcopy(body)
        kind, name, version = identity(body, {"action", "revision"})
        action = body["action"]
        require(action in ("grant", "update", "rollback", "revoke"))
        result = self._change(profile, "grants", body)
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
        with self.store.txn():
            return self._save(profile, "grants", result)

    def change_connection(self, profile, body, revoke=False):
        body = copy.deepcopy(body)
        fields = {"service", "revision"} if revoke else {"service", "revision", "scopes"}
        require(isinstance(body, dict) and body.keys() == fields and matches(body["service"], NAME))
        if not revoke:
            strings(body["scopes"], NAME)
        result = self._change(profile, "connections", body, revoke)
        items = result["items"]
        old = next((i for i in items if i["service"] == body["service"]), None)
        require(old or not revoke, 404)
        if old:
            items.remove(old)
        if not revoke:
            items.append(dict(service=body["service"], scopes=body["scopes"]))
        with self.store.txn():
            return self._save(profile, "connections", result)


def git_push(request: dict) -> dict:
    """사용자 확인 일회 동의가 소비된 뒤에만 불린다. 강제 옵션 없이 정확한 커밋 하나를 한 번 보낸다.

    성공을 확인하지 못하면 예외를 낸다. 호출자는 그 경우 결과 불명으로 두고 다시 부르지 않는다.
    """
    import os
    import re
    import subprocess

    commit, branch, remote = request["commit"], request["branch"], request["remote"]
    if not (re.fullmatch(r"[0-9a-f]{40}", commit) and re.fullmatch(r"[A-Za-z0-9._/-]{1,200}", branch)
            and ".." not in branch and not branch.startswith(("-", "/")) and re.fullmatch(r"[A-Za-z0-9._-]{1,100}", remote)
            and not remote.startswith("-") and os.path.isabs(request["checkout"])):
        raise ValueError("invalid push target")
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    done = subprocess.run(["git", "-C", request["checkout"], "push", "--porcelain", "--no-verify", remote,
                           f"{commit}:refs/heads/{branch}"], env=env, capture_output=True, timeout=120, check=False)
    if done.returncode != 0:
        raise RuntimeError("push not confirmed")
    return {"state": "pushed", "commit": commit}


def build_jobs(db_path, consent, environ=None):
    """개발 작업 서비스. 개발 세션 연결과 서명된 헬퍼 위치는 운영자가 명시한 환경 값으로만 정한다."""
    import os
    from pathlib import Path

    from . import conflicts, evidence
    from .development import JobService
    from .guard import require
    from .paseo import PaseoConnector, PaseoUnavailable

    environ = os.environ if environ is None else environ

    class _Lazy:
        """설정이 없으면 모든 호출이 연결 불가다. 기본 데몬으로 조용히 붙지 않는다."""

        def __getattr__(self, name):
            home, endpoint = environ.get("HEJO_PASEO_HOME"), environ.get("HEJO_PASEO_ENDPOINT")
            if not home or not endpoint:
                raise PaseoUnavailable("development session host is not configured", code="endpoint")
            return getattr(PaseoConnector(Path(home), endpoint), name)

    def guest_tool(job):
        helper = environ.get("HEJO_STUDIO_HELPER", "")
        require(os.path.isabs(helper) and os.path.isfile(helper) and not os.path.islink(helper), 503)
        return {"command": helper, "args": ["tool-bridge", job["job_id"]], "env": {}}

    return JobService(Path(db_path), connector=_Lazy(), targets=evidence.load_targets, inspect=conflicts.inspect,
                      consent=consent, pusher=git_push, guest_tool=guest_tool)
