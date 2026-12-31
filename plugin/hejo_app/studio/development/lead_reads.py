"""개발팀장의 읽기를 개발 작업에 잇는다(계약 1.9.1절 **팀장의 읽기 op**, 10절 **개발 기억 구역과 팀장의 읽기**).

- 무엇을 읽을 수 있는지를 작업 행·Paseo 세션·팀장 대화에서 모아 읽기 서비스(`head/dev_knowledge.py`, `material.py`)에 준다. 구역의 판정과
  글의 가림은 그 둘이 한다.
- 작업 행의 `decisions`에 세 칸을 둔다. `links`는 관제실에서 그 개발의 지시로 나간 글의 번호들(jobs.JobService가 지시가 전달된 때 쌓는다),
  `read`는 읽은 곳, `given`은 건넨 기억이다.
- 건넨 것은 답을 주기 전에 적는다. 적지 못하면 답도 주지 않는다. 팀장의 Hermes 세션에 남은 글을 빠짐없이 알아야 거둔 뒤에 그 세션을
  다시 쓰지 않을 수 있다.
"""

from __future__ import annotations

import json
import re
from functools import cached_property
from typing import Any, Callable
from uuid import uuid4

from ...errors import ApiError
from ...head.scope import lead_texts
from ...head.types import ConvMessage, DevLinks
from ..guard import require
from . import branches
from . import flow as flows
from . import lead as leads
from .material import _LETTER, ITEMS, Denied, Material, OtherPlan, Sources, note, plan_names

PUBLIC = "public"              # 대상이 HEJO 저장소인 개발
# 계획을 읽지 못한 다른 개발. 이런 커밋은 없으므로 Material이 "일부는 지금 읽지 못함"으로 적는다(없는 것으로 보이지 않게).
_UNREAD = dict(commit="unread", names=("docs/changes/-/handoff.md",))


class LeadReads:
    """JobService의 한 부분. 저장·연결부·대화는 그 서비스의 것을 쓴다."""

    def __init__(self, jobs):
        self.jobs = jobs
        self.guide = leads.lead_guide                 # 새 Hermes 세션에 다시 싣는 첫 안내
        # 조립부가 넣는다. 읽기 서비스(DevKnowledge)가 없으면 knowledge는 503이고, 헤드를 모르면 헤드의 답은 연결에 넣지 않는다.
        self.knowledge = None
        self.branch_allowed = lambda topic, head, lead: False
        self.head_profile: Callable[[], str | None] = lambda: None

    # ---- 개발과 대화의 연결 ----

    @staticmethod
    def target(job: dict) -> str | None:
        """정해진 대상, 아직이면 None. 작업 행의 target은 발주 전에도 만들 때의 값으로 차 있어 그것만으로는 모른다. 헤드의 지시를 받은
        개발은 발주 전에도 대상이 HEJO로 고정이다(JobService.HEAD_TARGET)."""
        if job["session"] is not None or job["order_digest"] is not None:
            return job["target"]
        return PUBLIC if job["head_topic_id"] is not None or job["decisions"].get("links") else None

    def zone_links(self) -> DevLinks:
        """구역 판정이 쓰는 연결. 보관·취소한 작업도 든다. 저장된 값만 읽고 읽기 연결을 쓴다(판정은 다른 쓰기 트랜잭션 안에서도 부른다).
        읽지 못하면 예외다. 받는 쪽(Scope.links)이 그때는 모두 구역 밖으로 본다."""
        head, lead, other, sent = self.head_profile(), {}, set(), {}
        with self.jobs._reader() as db:
            for row in db.execute("""SELECT topic_id, lead, target, session, order_digest, head_topic_id, decisions FROM studio_jobs
                    WHERE mode='lead' AND topic_id IS NOT NULL ORDER BY rowid""").fetchall():
                job = dict(row, decisions=json.loads(row["decisions"]))
                target = self.target(job)
                if target == PUBLIC:
                    lead[job["topic_id"]] = job["lead"]
                    sent.update(dict.fromkeys(job["decisions"].get("links") or (), job["topic_id"]))
                elif target is not None:
                    other.add(job["topic_id"])
            if sent and head:
                # 다음 순번이 아니라 그 글의 전달로 찾는다. 관제실에는 전달 없는 헤드의 안내 글이 끼어 있다. 그 글을 빌려 쓰는
                # 보고·깨우기·후속 전달의 글은 그 글에 대한 답이 아니다.
                for row in db.execute("""SELECT message_id, reply_message_id FROM deliveries WHERE recipient_profile=?
                        AND reply_message_id IS NOT NULL AND head_relay IS NULL AND head_wake IS NULL AND follow_up_of IS NULL
                        AND message_id IN (SELECT value FROM json_each(?))""", (head, json.dumps(list(sent)))).fetchall():
                    sent.setdefault(row["reply_message_id"], sent[row["message_id"]])
        return DevLinks(lead_topics=frozenset(lead), other_topics=frozenset(other), head_messages=sent, leads=lead)

    # ---- 헤드가 직접 나눈 갈래 ----

    @staticmethod
    def _branch_topic(db, topic):
        return db.execute("""SELECT 1 FROM topics t JOIN projects p ON t.project_id=p.id
            WHERE t.id=? AND t.archived=0 AND t.secret=0 AND p.kind='general' AND p.customer_channel IS NULL""",
                          (topic,)).fetchone() is not None

    def record_branch(self, server, head, topic, fields):
        jobs = self.jobs
        lead = jobs._designated(server)
        require(lead and lead != head and self.branch_allowed(topic, head, lead), 403)
        key = fields.get("branch_id")
        try:
            if key is None:
                root = jobs._target(jobs._targets(), PUBLIC)[0]
                item = branches.link(root, **fields)
            with jobs._txn() as db:
                require(jobs.lead_in(db, server) == lead and self._branch_topic(db, topic), 403)
                identity = (server, topic, head, lead)
                if key is None:
                    linked = self._linked(db, identity)
                    for number, saved in linked.items():
                        if branches.same_registration(saved, item):
                            return dict(branch_id=number, title=saved["title"], state=saved["state"])
                    key = "br_" + uuid4().hex
                    item["batch"] = next((old.get("batch") for old in linked.values() if old["state"] == "open"), key)
                    db.execute("INSERT INTO studio_branches(branch_id,server_id,topic_id,head,lead,data) VALUES(?,?,?,?,?,?)",
                               (key, *identity, json.dumps(item, ensure_ascii=False)))
                    if (fresh := getattr(jobs, "new_branches", None)) is not None:
                        fresh[key] = jobs.clock()
                else:
                    row = db.execute("""SELECT data FROM studio_branches WHERE branch_id=? AND server_id=? AND topic_id=?
                                      AND head=? AND lead=?""", (key, *identity)).fetchone()
                    require(row is not None, 404)
                    item = branches.update(json.loads(row["data"]), fields.get("instruction"),
                                           finish=fields.get("finish", False), verification=fields.get("verification"))
                    db.execute("UPDATE studio_branches SET data=? WHERE branch_id=?", (json.dumps(item, ensure_ascii=False), key))
            return dict(branch_id=key, title=item["title"], state=item["state"])
        except Denied:
            raise ApiError(400, "invalid", "갈래를 기록할 수 없습니다.") from None

    def _branches(self, job, key):
        jobs, head, lead = self.jobs, self.head_profile(), job["lead"]
        topic = job["head_topic_id"]
        require(head and head != lead and topic and job["beneficiary"] == head and self.target(job) == PUBLIC
                and job["state"] != "cancelled", 403)
        require(self.branch_allowed(topic, head, lead), 403)
        with jobs._reader() as db:
            require(jobs.lead_in(db, job["server_id"]) == lead and self._branch_topic(db, topic)
                    and self._branch_topic(db, job["topic_id"]), 403)
            return self._linked(db, (job["server_id"], topic, head, lead), key)

    @staticmethod
    def _linked(db, identity, key=None):
        rows = db.execute("""SELECT branch_id, data FROM studio_branches
            WHERE server_id=? AND topic_id=? AND head=? AND lead=? AND (? IS NULL OR branch_id=?) ORDER BY rowid DESC""",
                          (*identity, key, key))
        return {r["branch_id"]: json.loads(r["data"]) for r in rows}

    @staticmethod
    def _summary(items):
        return [dict(branch_id=k, title=v["title"], state=v["state"]) for k, v in items.items()]

    def head_branches(self, server, head, topic):
        jobs = self.jobs
        lead = jobs._designated(server)
        if not head or not lead or head == lead or not self.branch_allowed(topic, head, lead):
            return []
        with jobs._reader() as db:
            if jobs.lead_in(db, server) != lead or not self._branch_topic(db, topic):
                return []
            return self._summary(self._linked(db, (server, topic, head, lead)))

    def ask_branch(self, job, *, branch_id=None, part=None, cursor=None, document=None):
        items = self._branches(job, branch_id)
        if branch_id is None:
            return {"branches": self._summary(items)}
        if branch_id not in items:
            raise Denied("not_found")
        jobs = self.jobs
        root = jobs._target(jobs._targets(), PUBLIC)[0]
        result = branches.inspect(root, items[branch_id], part, jobs._port, cursor, document=document)
        if self._branches(jobs._lead_job(job["job_id"]), branch_id) != items:
            raise Denied("restart")
        return result

    # ---- knowledge ----

    def ask_knowledge(self, job: dict, do: str, *, query=None, old: bool = False, ref=None, source=None, start=None,
                      cursor=None) -> dict:
        """구역 안의 헤드 기억. 거절은 dev_knowledge.Refused다."""
        require(self.target(job) in (None, PUBLIC), 403)
        require(self.knowledge is not None, 503)
        at, cursor = _place(start), None if cursor == "" else cursor
        if do == "index":
            answer = self.knowledge.index(cursor=cursor)
        elif do == "search":
            answer = self.knowledge.search(query, old=old, cursor=cursor)
        elif do == "read":
            answer = self.knowledge.read(ref, start=at)
        else:
            answer = self.knowledge.source(source, start=at)

        def told(decisions):
            given, read = decisions.get("given") or {}, decisions.get("read") or {}
            ranges = [list(r) for r in given.get("ranges", [])]
            values = {}
            if answer.refs or answer.ranges:
                values["given"] = {"refs": list(dict.fromkeys([*given.get("refs", []), *answer.refs])),
                                   "ranges": ranges + [list(r) for r in answer.ranges if list(r) not in ranges]}
            if "text" in answer.result:
                values["read"] = dict(read, knowledge=note(read.get("knowledge"), _span(do, ref or source, at, answer.result)))
            return values

        self._write(job, told)
        return answer.result

    # ---- material ----

    def ask_material(self, job: dict, *, document=None, start=None, find=None, kind=None, cursor=None) -> dict:
        """이 개발의 문서·코드·계획·대화·보고. 인자에 따라 목록·읽기·찾기다. 거절은 material.Denied다."""
        reading = find is None and document is not None
        if kind is not None and find is None or start is not None and not reading or cursor is not None and reading:
            raise Denied("invalid")
        own = _Session(self.jobs, job)
        try:
            material = Material(self._sources(job, own, plans=str(document)[:1] == _LETTER["plan"] if document is not None
                                              else kind in (None, "plan")))
        except ApiError:
            raise Denied("unavailable") from None
        if find is not None:
            return material.find(find, kind=kind, document=document, next=cursor).body
        if not reading:
            return material.list(next=cursor).body
        reply = material.read(document, start)

        def told(decisions):
            read = decisions.get("read") or {}
            return {"read": dict(read, docs=note(read.get("docs"), reply.given))}

        self._write(job, told)
        return reply.body

    def _sources(self, job: dict, own: _Session, *, plans: bool) -> Sources:
        """이 개발에서 읽을 수 있는 것. plans가 거짓이면 계획이 필요 없는 물음이라 기록에서 계획 블록을 찾지 않는다. 발주 전에는 대상이
        정해지지 않았어도 HEJO의 문서와 코드를 읽는다(도구·스킬로 발주하면 그때부터 계획과 보고뿐이다)."""
        jobs, target = self.jobs, self.target(job) or PUBLIC
        public, targets, ordered = target == PUBLIC, jobs._targets(), job["session"] is not None
        checkout = commit = None
        if target in targets:                          # 대상이 정책에서 빠졌으면 세션의 기록만 읽는다
            checkout, branch, _ = jobs._target(targets, target)
            commit = self._commit(job, own, target, checkout, branch)
        return Sources(
            public=public, checkout=checkout, commit=commit, base=job["base"] if ordered else None,
            plans=own.plans() if plans and ordered else (),
            others=self._other_plans(job, checkout) if plans and public and checkout is not None else (),
            topic=job["topic_id"], talk=lambda: self._talk(job), talk_whole=True,
            record=(lambda: own.items) if ordered else None,
            checks=(lambda: (own.raw or {}).get("verification")) if ordered else None,
            read=(job["decisions"].get("read") or {}).get("docs") or {})

    def _talk(self, job: dict) -> list[dict]:
        """팀장 대화의 글 가운데 원문을 줄 수 있는 것. 고르는 자리는 여기 하나다: material은 목록·찾기·본문·쪽·이어 찾기를 모두 이 결과로만
        만든다. 판정은 knowledge와 같다(Scope.lead_texts). 헤드 기억을 읽을 수 없으면 다른 직원의 글은 판정할 수 없어 뺀다."""
        links, topic = self.zone_links(), job["topic_id"]
        rows = [m for m in self.jobs._chat("talk", topic) if m["topic"] == topic]
        texts = [ConvMessage(id=m["id"], topic_id=topic, seq=m["seq"], author_kind=m["author"], author_profile=m["profile"],
                             recipients=tuple(m["to"]), text="", created_at=m["at"]) for m in rows]
        ok = {m.id for m in (lead_texts if self.knowledge is None else self.knowledge.talk)(texts, links)}
        lead = links.leads.get(topic)
        return [dict(m, staff=None if m["author"] == "user" or m["profile"] == lead else m["name"]) for m in rows if m["id"] in ok]

    def _other_plans(self, job: dict, checkout: str) -> tuple[OtherPlan, ...]:
        """진행 중인 다른 HEJO 개발의 계획. 그 개발에서는 세션 기록의 마지막 계획 블록만 본다."""
        jobs = self.jobs
        with jobs._txn() as db:
            rows = db.execute("""SELECT job_id FROM studio_jobs WHERE server_id=? AND job_id<>? AND mode='lead' AND target=?
                AND session IS NOT NULL AND archived=0 AND state NOT IN ('completed','cancelled') AND finished IS NOT 1
                ORDER BY rowid""", (job["server_id"], job["job_id"], PUBLIC)).fetchall()
            others = [jobs._row(db, job["server_id"], job_id=r["job_id"]) for r in rows]
        found, commit = [], jobs.read_head(checkout)
        for other in jobs._sync_archive(others):
            if other["archived"]:
                continue
            place = dict(ref=other["job_id"], title=other["title"], checkout=checkout, public=True, live=True)
            try:
                names = _Session(jobs, other).plans()
            except ApiError:
                if not jobs._live(other)["gone"]:      # 세션이 지워진 개발이면 계획도 없다
                    found.append(OtherPlan(**place, **_UNREAD))
                continue
            if names:
                found.append(OtherPlan(**place, commit=commit, names=names))
        return tuple(found)

    # ---- 읽을 커밋 ----

    def _commit(self, job: dict, own: _Session, target: str, checkout: str, branch: str) -> str | None:
        """이 차례에 읽을 커밋. 처음 읽을 때 정해 적어 두고, 차례가 끝날 때까지 작업 사본의 브랜치가 바뀌어도 그 커밋이다."""
        turn = self._turn(job)

        def pinned(decisions):
            read = decisions.get("read") or {}
            return read.get("commit") if turn is not None and (read.get("turn"), read.get("target")) == (turn, target) else None

        if (commit := pinned(job["decisions"])) is not None:
            return commit
        commit = self._current(job, own, checkout, branch)
        if commit is None:
            return None
        # 한 차례에 함께 부른 둘이 다른 커밋을 정하지 않게, 먼저 적은 것이 이긴다.
        stored = self._write(job, lambda d: {} if pinned(d) else {"read": dict(d.get("read") or {}, turn=turn, target=target,
                                                                           commit=commit)})
        return stored["read"]["commit"]

    def _current(self, job: dict, own: _Session, checkout: str, branch: str) -> str | None:
        """지금 읽을 커밋: 올렸거나 올리는 중이면 그 커밋, 푸시 승인을 기다리면 올릴 커밋, 그 밖에는 작업 사본의 HEAD다. 흐름을 읽지
        못하면 어느 쪽인지 모르므로 503이다."""
        jobs = self.jobs
        if job["push_state"] is not None:
            return job["last_push"]["commit"]
        if job["session"] is not None and job["state"] not in ("completed", "cancelled"):
            if leads.attention(flows.view(own.raw), own.raw, [], "waiting", ["prepare_push"]) == "push":
                commit, _ = jobs._flow_target(leads.push_targets(own.raw), checkout, branch)
                if commit is not None:
                    return commit
        return jobs.read_head(checkout)

    def _turn(self, job: dict) -> str | None:
        """팀장이 지금 답하고 있는 전달. 없으면 None이고 그때 정한 커밋은 다음 부름에 다시 쓰지 않는다."""
        with self.jobs._reader() as db:
            if not self.jobs._has_topics(db):
                return None
            row = db.execute("""SELECT id FROM deliveries WHERE topic_id=? AND recipient_profile=? AND state='running'
                AND steer_of IS NULL ORDER BY seq DESC LIMIT 1""", (job["topic_id"], job["lead"])).fetchone()
        return row["id"] if row is not None else None

    # ---- 거둔 뒤의 세션 교체와 압축(engine.py와 head/learning.py가 부른다) ----

    @staticmethod
    def handed(db, topic_id: str, profile: str) -> bool:
        """이 대화의 이 직원이 개발팀장이고 건넨 기억이 있는지. 전달마다 이벤트 루프에서 부르므로 저장된 값만 본다."""
        rows = db.execute("SELECT decisions FROM studio_jobs WHERE mode='lead' AND topic_id=? AND lead=?", (topic_id, profile))
        return any(json.loads(row["decisions"]).get("given") for row in rows.fetchall())

    def withdrawn(self, topic_id: str, profile: str) -> int:
        """이 팀장에게 건넨 것 가운데 거둔 것의 수. 확인하지 못했으면 모두 거둔 것으로 본다."""
        job = self._job("j.topic_id=? AND j.lead=?", topic_id, profile)
        given = job["decisions"].get("given") if job is not None else None
        if not given:
            return 0
        try:
            return self.knowledge.revoked(given)
        except Exception:                              # noqa: BLE001 - 까닭에는 글이 들어 있을 수 있어 옮기지 않는다
            return max(1, sum(len(v) for v in given.values()))

    def renewed(self, topic_id: str, profile: str, lost: int, merged: bool = False) -> None:
        """이 팀장의 Hermes 세션을 바꿨다: 짝인 헤드 주제에 한 번 알리고 읽은 곳과 건넨 것을 비운다. 여기서 끊기면 건넨 것이 남아 다음
        글에서 세션을 한 번 더 바꾸고, 알림은 같은 키라 다시 들어가지 않는다. `merged`는 헤드와 겸하던 때 들어간 글 때문인지다."""
        job = self._job("j.topic_id=? AND j.lead=?", topic_id, profile)
        if job is None:
            return
        if job["head_topic_id"] is not None:
            # 헤드의 차례를 만들지 않는 안내 글이다. 넣지 못하면 푸시의 안내 글처럼 감시가 다시 넣는다.
            self.jobs.ship._say(job["head_topic_id"], f"withdrawn:{job['job_id']}:{leads.key_hash(job['decisions'].get('given') or {})}",
                                withdrawn_notice(job["title"], lost, merged))
        self._write(job, lambda d: {"read": _emptied(d.get("read")), "given": {}})

    def compacted(self, profile: str, *sessions: str | None) -> None:
        """그 Hermes 세션이 압축됐다. 개발팀장의 대화면 읽은 곳을 비운다. 건넨 것은 요약에 남을 수 있어 비우지 않는다."""
        job = self._job("s.profile=? AND s.hermes_session_id IN (SELECT value FROM json_each(?)) AND j.lead=s.profile", profile,
                        json.dumps([s for s in sessions if isinstance(s, str) and s]), joined=True)
        if job is not None and job["decisions"].get("read"):
            self._write(job, lambda d: {"read": _emptied(d.get("read"), "turn", "target", "commit")})

    # ---- 저장 ----

    def _job(self, where: str, *values, joined: bool = False) -> dict | None:
        jobs = self.jobs
        with jobs._reader() as db:
            row = db.execute(f"""SELECT j.server_id, j.job_id FROM studio_jobs j
                {'JOIN topic_sessions s ON s.topic_id=j.topic_id' if joined else ''} WHERE j.mode='lead' AND {where}
                ORDER BY j.rowid DESC LIMIT 1""", values).fetchone()
            return jobs._row(db, row["server_id"], job_id=row["job_id"]) if row is not None else None

    def _write(self, job: dict, change: Callable[[dict], dict]) -> dict:
        """지금 decisions에 change가 준 칸을 합쳐 쓰고 새 값을 돌려준다. 다른 칸과 updated_at·revision은 그대로다."""
        jobs = self.jobs
        with jobs._txn() as db:
            row = jobs._row(db, job["server_id"], job_id=job["job_id"])
            require(row is not None, 404)
            values = change(row["decisions"])
            decisions = dict(row["decisions"], **values)
            if values:
                jobs._update(db, row, updated_at=row["updated_at"], decisions=decisions)
        return decisions


class _Session:
    """한 번의 부름에서 그 개발의 Paseo 세션을 읽은 것. 쓸 때 한 번만 읽고, 읽지 못하면 503이다."""

    def __init__(self, jobs, job: dict):
        self._jobs, self._job = jobs, job

    @cached_property
    def raw(self) -> dict | None:
        return self._jobs._push_flow(self._job)

    @cached_property
    def items(self) -> list:
        """기록의 최근 항목. 항목의 글은 전문이다."""
        found = self._jobs._port("timeline", self._job["session"], ITEMS, full=True)
        require(isinstance(found, list), 503)
        return found

    def plans(self) -> tuple[str, ...]:
        return plan_names(self.items) or plan_names(self.items, (self.raw or {}).get("id"))


def withdrawn_notice(title: str, lost: int, merged: bool = False) -> str:
    """헤드 대화에 넣는 안내 글. 거둔 기억의 내용과 번호는 싣지 않는다."""
    why = [f"거두기 전에 팀장에게 건넨 항목이 {lost}개 있었습니다."] if lost else []
    if merged:
        why.append("팀장이 헤드를 겸하던 때의 대화라 헤드에게만 주는 기억이 들어 있을 수 있습니다.")
    return (f"개발 '{' '.join(title.split())}': {' '.join(why)} 팀장은 새 세션으로 이어 갑니다.\n"
            f"{'거두기 전에' if lost else '그동안'} 팀장의 기억에 옮겨졌을 수 있습니다. 필요하면 팀장의 기억을 직접 정리해 주세요.")


def _place(value: Any) -> Any:
    """knowledge의 `from` → 자리. 도구 호출에서는 수가 글자로 올 수 있다. 다른 모양은 그대로 넘겨 없는 번호와 같은 거절이 되게 한다."""
    if value in (None, ""):
        return 0
    return int(value) if isinstance(value, str) and re.fullmatch(r"[0-9]{1,12}", value) else value


def _span(do: str, mark: str, at: int, result: dict) -> dict:
    """건넨 기억·원문 한 조각의 읽은 곳(material.note의 모양). 글의 끝을 알기 전에는 크기가 없다."""
    end, version = at + len(result["text"]), str(result.get("version", ""))
    return dict(document=mark, name=do, basis=version, mark=version, size=None if "next" in result else end, cut=None, span=[at, end])


def _emptied(read: dict | None, *kept: str) -> dict:
    """읽은 곳을 비운 값(kept 칸은 둔다). 자료마다 닿았던 끝은 남겨, 같은 곳을 다시 읽은 것과 새로 나아간 것을 가를 수 있게 한다."""
    read = read or {}
    reached = dict(read.get("reached") or {})
    for number, entry in (read.get("docs") or {}).items():
        before, end = reached.get(number) or {}, max(end for _, end in entry["spans"])
        reached[number] = {"mark": entry["mark"], "end": max(end, before["end"]) if before.get("mark") == entry["mark"] else end}
    return dict({k: read[k] for k in kept if k in read}, **({"reached": reached} if reached else {}))
