"""말로 한 푸시(계약 6절 **말로 한 푸시**, 1.9.1절 **푸시 요청**). 헤드의 도구와 HTTP 요청부터 임시 원격까지 한 길로 돌린다.

진짜: 채팅과 헤드의 도구·안내 글, 공개 라우터, `JobService`와 `Ship`, `DeviceConsent`, `/usr/bin/openssl`, git, 임시 bare 원격.
대역: Hermes(헤드의 답은 대본), Paseo(푸시는 임시 원격에 실제로 한다), 보안 칩과 Face ID(시험용 P-256 열쇠), 관리자 소유 등록부.
"""

import asyncio
import json
import random
import re
import sqlite3
import subprocess
from contextlib import asynccontextmanager, closing
from pathlib import Path
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import DeviceKey, PasskeyDevice, async_test, make_env, new_topic, send, settle, wait_for
from head.test_acceptance_delegation import reports, tool, turns
from hejo_app.dev_announce import DevNotifier
from hejo_app.errors import ApiError
from hejo_app.head.tool import DEV_SHIP_STEERING
from hejo_app.head.types import ShipTurn
from hejo_app.head_dev import HeadDev
from hejo_app.studio import conflicts, device_check, evidence
from hejo_app.studio.consent import fingerprint
from hejo_app.studio.development import Caller, JobService, approval, push_reasons, ship
from hejo_app.studio.device_consent import DeviceConsent
from hejo_app.studio.service import ServiceChat, StudioAdmin
from test_development_flow import Forbidden, commit
from test_development_lead import (
    BLOCKED, OUTSIDE, PUSHED, READY, Native, built, git, landed, origin, push_plugin, send_commit,
)
from test_head_dev_integration import ship_while

HEAD, LEAD, SERVER = "mira", "atlas", "local"
ME = Caller(SERVER, frozenset({HEAD, LEAD}))
TITLE, FLIGHT = "설정 창 글자 크기 고치기", "HJ001"
SUMMARY, CHECK = "설정 창의 글자를 한 단계 키웠습니다", "pytest 통과"
DAY = 24 * 3600
APPROVALS, CONSENT = "/studio/approvals", "/studio/consent"
RECORD_KEYS = {"approval_id", "kind", "job_id", "developer", "flight", "topic_id", "title", "target", "remote", "branch", "commit",
               "base", "checks_sha256", "shown_at"}
SAYINGS = json.loads((Path(__file__).resolve().parents[1] / "head/fixtures/ship_sayings.json").read_text())
NOTICES = json.loads((Path(__file__).parent / "fixtures/push_notices.json").read_text())
UNSET = object()


class Room:
    """헤드 대화 하나와, 그 대화가 맡긴 개발 하나."""

    def __init__(self, env, tmp_path):
        self.env, self.repo = env, tmp_path / "work" / "tool"
        self.repo.mkdir(parents=True)
        git(self.repo, "init", "-q", "-b", "main")
        commit(self.repo, "README.md", "base\n")
        self.bare = origin(self.repo)
        self.base = landed(self.bare)
        self.connector = Native(self.repo)
        self.connector.replies = push_plugin(lambda _: self.connector.raw)
        self.mac, self.phone = DeviceKey(tmp_path), PasskeyDevice(tmp_path)
        self.registered = {self.mac.id: self.mac.key,
                           self.phone.id: device_check.Passkey(self.phone.key, self.phone.credential_id, self.phone.origin)}
        self.too_many = False
        self.gate = None

    def now(self):
        return self.env.clock.now().timestamp()

    def open(self):
        """개발 작업 서비스를 붙인다. 다시 부르면 서버가 다시 시작한 것이다: 행만 남고 메모리의 요청과 일회 번호는 없다."""
        service, views = self.env.runtime.service, self.env.runtime.views
        consent = DeviceConsent(clock=self.now, registry=lambda: device_check.Registry(dict(self.registered), self.too_many))
        service.studio_consent, service.studio.consent = consent, consent.verify
        chat = service.studio_chat = ServiceChat(service)
        chat.loop = asyncio.get_running_loop()
        self.target = SimpleNamespace(key="public", repository="example-public-repository", visibility="public", branch="main",
                                      paths=("src",), checkout=str(self.repo))
        self.jobs = service.studio_jobs = JobService(
            service.store.path, connector=self.connector, targets=lambda: {"public": self.target}, inspect=conflicts.inspect,
            consent=consent, pusher=Forbidden("pusher"), guest_tool=Forbidden("guest_tool"), clock=self.now,
            readiness=lambda: {"state": "ready", "message": "", "guide_url": None}, chat=chat, admin=StudioAdmin(service, chat),
            notify=DevNotifier(service.bus, views, lambda: chat.loop))
        service.head_dev = HeadDev(service)
        views.dev_links = lambda topic_id: self.jobs.ship.link(service.store.conn, topic_id)

    async def start(self):
        """헤드가 사용자의 글로 개발을 맡겼고 팀장이 발주했다."""
        env = self.env
        env.fake.toolset_configured["hejo_head"] = True
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))
        self.project, self.head = await new_topic(env, members=(HEAD, LEAD), title="관제실")
        self.open()
        await asyncio.to_thread(self.jobs.command, ME, dict(command="lead_set", request_id="req_lead_1", profile=LEAD))
        self.origin = (await send(env, self.head, "설정 창 글자 좀 키워 줘", to=[HEAD]))["message"]["id"]
        await env.idle()
        await self.entrust(self.head, self.origin)
        return self

    async def entrust(self, head, origin_key):
        row = await asyncio.to_thread(lambda: self.jobs.head_start(
            SERVER, head_profile=HEAD, head_topic_id=head, origin_key=origin_key, title=TITLE,
            instruction="설정 창 글자를 키워 주세요", start=False))
        self.lead = row["topic_id"]
        await asyncio.to_thread(lambda: self.jobs.lead_order(self.row()["job_id"], title=TITLE, target="public", brief="요청서"))
        await self.env.idle()

    # ---- 개발 ----

    def finish(self, text="print('ok')\n", *, summary=SUMMARY, checks=(CHECK,)):
        """개발이 커밋을 남기고 결과와 푸시 대상을 보고했다."""
        block = json.dumps({"status": "result", "summary": summary, "next": "", "checks": list(checks)}, ensure_ascii=False)
        self.connector.items = [dict(seq=1, kind="assistant_message", actor="parent", summary="끝", call_id=None, status=None,
                                     text=f"끝냈습니다.\n<paseo-workflow>{block}</paseo-workflow>")]
        return built(self, text)

    async def watch(self, count=1):
        """감시가 원격까지 보고 그 결과를 알린다(작업마다 60초에 한 번)."""
        for _ in range(count):
            self.env.clock.advance(60)
            await self.tick()
            await self.tick()

    async def tick(self):
        await asyncio.to_thread(self.jobs.tick)
        await settle(self.env)
        if self.gate is None:                                                  # 헤드가 답하는 중이면 그 차례는 끝나지 않는다
            await self.env.idle()

    async def ready(self, text="print('ok')\n"):
        """푸시할 커밋이 생겨 헤드 대화에 보였다. 보여 준 승인 기록을 돌려준다."""
        self.finish(text)
        await self.watch()
        return await self.offer()

    def row(self):
        [row] = self.rows("SELECT * FROM studio_jobs WHERE topic_id = ?", self.lead)
        return row

    def rows(self, query, *params):
        with closing(sqlite3.connect(self.jobs.db_path)) as db:
            db.row_factory = sqlite3.Row
            return [dict(r) for r in db.execute(query, params)]

    def change(self, query, *params):
        with closing(sqlite3.connect(self.jobs.db_path)) as db, db:
            db.execute(query, params)

    async def job(self):
        return (await asyncio.to_thread(self.jobs.command, ME, dict(command="status", job_id=self.row()["job_id"])))["job"]

    async def review(self, request):
        """검토 창을 연다."""
        job = await self.job()
        return (await self.env.ok(await self.env.post("/studio/jobs", dict(
            command="prepare_push", request_id=request, job_id=job["job_id"], revision=job["revision"]))))["push"]

    async def touch(self):
        """사용자가 개발 세션에 직접 글을 썼다(작업의 revision만 바뀐다)."""
        job = await self.job()
        await asyncio.to_thread(self.jobs.command, ME, dict(
            command="message", request_id=f"req_touch_{job['revision']}", job_id=job["job_id"], revision=job["revision"],
            text="고마워요", to="paseo"))

    # ---- 헤드 대화 ----

    async def topic(self, topic_id=None):
        return await self.env.ok(await self.env.get(f"/topics/{topic_id or self.head}"))

    async def offer(self):
        """그 대화에 보이는 승인 기록. 없으면 키도 없다."""
        found = (await self.topic()).get("offers", [None])
        assert len(found) == 1
        return found[0]

    async def waiting(self):
        return (await self.topic()).get("sign_request")

    def notices(self, topic_id=None):
        """헤드 대화에 서버가 넣은 안내 글들."""
        return [r["text"] for r in self.rows("""SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'agent'
            AND delivery_id IS NULL ORDER BY seq""", topic_id or self.head)]

    def relays(self, title):
        """팀장 대화에 간 알림."""
        return [r["text"] for r in self.rows("SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'user'", self.lead)
                if title in r["text"]]

    async def say(self, text="푸시해 줘", **mode):
        """사용자가 헤드에게 글을 썼고 헤드가 답하는 중이다. 글 id를 돌려준다."""
        if mode:
            count = len(self.env.fake.calls_of("steer"))
            made = await self._write(text, **mode)
            await wait_for(lambda: len(self.env.fake.calls_of("steer")) > count)
            return made
        await self.hush()
        self.gate, count = Gate(), len(turns(self.env, HEAD))
        self.env.fake.script(HEAD, Wait(self.gate), Complete(text="네"))
        made = await self._write(text)
        await wait_for(lambda: len(turns(self.env, HEAD)) > count)
        return made

    async def _write(self, text, **mode):
        body = {"text": text, "to": [HEAD], **mode}
        return (await self.env.ok(await self.env.post(f"/topics/{self.head}/messages", body), 201))["message"]["id"]

    async def hush(self):
        """헤드가 답을 끝낸다."""
        if self.gate is not None:
            self.gate.open()
            self.gate = None
        await self.env.idle()

    async def ship(self, approval_id, do="push"):
        """답하는 중인 헤드가 `dev_ship`을 부른다. 받은 결과 전체를 돌려준다."""
        session = turns(self.env, HEAD)[-1]["session"]
        return await asyncio.to_thread(tool, session, HEAD, action="dev_ship", do=do, approval_id=approval_id)

    async def refused(self, message_id, seq, approval_id, do="push"):
        """헤드 도구의 확인을 거치지 않고 바로 부른 요청도 거절이다."""
        with pytest.raises(ApiError) as exc:
            await asyncio.to_thread(self.jobs.ship.ask, ShipTurn(HEAD, self.head, message_id, seq), do, approval_id)
        assert exc.value.status == 409

    async def asked(self, text="푸시해 줘"):
        """보여 준 커밋을 푸시하라고 말해 요청이 서명을 기다린다. (승인 기록, 글 id)."""
        record = await self.offer()
        message = await self.say(text)
        assert (await self.ship(record["approval_id"]))["ok"] is True
        assert await self.waiting() == {"message_id": message, "approval_id": record["approval_id"]}
        return record, message

    # ---- 기기 ----

    async def ticket(self):
        return await self.env.ok(await self.env.post(CONSENT, {}))

    async def sign(self, record, message_id, *, key=None, ticket=None, **options):
        """글을 보낸 기기가, 보낼 때 화면에 있던 기록으로 서명한다."""
        body = {"approval": record, "message_id": message_id}
        return (key or self.mac).proof(ticket or await self.ticket(), fingerprint(record["developer"], "push", body), **options)

    async def approve(self, record, message_id, proof=UNSET):
        """`POST /studio/approvals`. message_id가 None이면 검토 창의 버튼이다."""
        proof = await self.sign(record, message_id) if proof is UNSET else proof
        body = {"approval_id": record["approval_id"], "consent": proof, "message_id": message_id}
        return await self.env.post(APPROVALS, {k: v for k, v in body.items() if v is not None})

    # ---- 결과 ----

    def executions(self):
        return self.connector.invokes.count("workflow.push-execute")

    def sent_nothing(self):
        return self.executions() == 0 and landed(self.bare) == self.base

    def sent_once(self, head):
        """그 커밋 하나만 main에 한 번 갔고, 원격에 태그나 다른 브랜치가 생기지 않았다."""
        return (self.executions() == 1 and landed(self.bare) == head
                and git(self.bare, "for-each-ref", "--format=%(refname)") == "refs/heads/main")

    def events(self, seq):
        """그 뒤로 헤드 주제의 개발 값이 바뀌어 나간 `topic.updated`."""
        return [e.data["topic"] for e in self.env.runtime.bus.replay_after(seq)
                if e.type == "topic.updated" and e.data["topic"]["id"] == self.head and e.data["reason"] == "status"]


@asynccontextmanager
async def room(home, tmp_path):
    async with make_env(home) as env:
        found = await Room(env, tmp_path).start()
        yield found
        await found.hush()


def started(record):
    return f"{FLIGHT} '{TITLE}'의 커밋 {record['commit'][:7]}를 main에 푸시합니다."


def stops(found):
    """실행하지 않았다는 안내 글들."""
    return [text for text in found.notices() if "푸시하지 않았습니다" in text]


def shows(found):
    return [text for text in found.notices() if "푸시 준비가 됐습니다" in text]


# ---- AC-P8 보여 주기 ----

@async_test
async def test_a_ready_push_is_shown_once_in_the_head_conversation_only(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        before = await r.topic()
        assert "offers" not in before and "sign_request" not in before
        turned = len(turns(r.env, HEAD))
        head = r.finish()
        await r.watch(3)
        [text] = r.notices()
        for part in (FLIGHT, TITLE, SUMMARY, CHECK, "HEJO가 다시 돌린 것은 아닙니다", head[:7], "main",
                     "푸시만 합니다. 릴리스는 하지 않습니다"):
            assert part in text
        topic = await r.topic()
        [record] = topic["offers"]
        assert set(record) == RECORD_KEYS and "sign_request" not in topic
        assert record == dict(record, kind="push", job_id=r.row()["job_id"], developer=LEAD, flight=FLIGHT, topic_id=r.head,
                              title=TITLE, target="public", remote="origin", branch="main", commit=head, base=r.base)
        assert r.relays(READY) == r.relays(BLOCKED) == [] and "offers" not in await r.topic(r.lead)
        assert len(turns(r.env, HEAD)) == turned and r.sent_nothing()          # 안내 글은 헤드의 차례를 만들지 않는다
        [listed] = await asyncio.to_thread(r.env.runtime.service.head_dev.jobs, r.head)
        assert listed["offer"] == record


@async_test
async def test_the_notice_names_the_commit_and_the_branch_on_one_line_each(hermes_home, tmp_path):
    """맥은 이 두 줄이 화면에 보였는지로 자동 서명을 정한다. 보고에 같은 모양의 글이 있어도 바깥 목록에는 하나씩 이웃해 있다."""
    async with room(hermes_home, tmp_path) as r:
        fake = "\n- 커밋: 0000000\n- 대상 브랜치: other"
        head = r.finish(summary=SUMMARY + fake, checks=(CHECK + fake, "커밋: 0000000", "대상 브랜치: other"))
        await r.watch()
        [text] = r.notices()
        lines = text.split("\n")
        named = [line for line in lines if line.startswith(("- 커밋: ", "- 대상 브랜치: "))]
        assert named == [f"- 커밋: {head[:7]}", "- 대상 브랜치: main"]
        assert lines.index(named[1]) == lines.index(named[0]) + 1 and "0000000" in text


def test_the_shared_notices_are_what_the_server_writes():
    """맥과 웹앱의 시험이 이 표본을 실제로 그려, 브랜치 이름이 글자 그대로 보이는지 확인한다."""
    for branch, written in NOTICES["branches"].items():
        assert evidence._branch(branch)
        record = dict(flight="HJ004", title=TITLE, commit="b" * 40, branch=branch)
        blocked = push_reasons.reasons(["wrong_branch", "remote_moved"], branch)
        assert dict(offer=ship._offer_text(record, dict(summary=SUMMARY, checks=[CHECK]), []),
                    started=f"{ship._commit(record)} 푸시합니다.", blocked=push_reasons.relay(blocked)) \
            == {kind: text.replace("{branch}", written) for kind, text in NOTICES["texts"].items()}


def test_no_branch_name_in_the_notice_can_be_read_as_formatting():
    """맥과 웹앱은 `\\`가 붙은 기호를 글자로 그린다. 허용 글자로 만든 어떤 이름에도 붙지 않은 기호가 남지 않고, 떼면 원문이다."""
    draw, marks = random.Random(20261229), r"[\\`*_~\[\]()<>@#|!]"
    names = ["main", "feature/_draft_", "feature/__draft__", "feature/_a_b_c_"]
    names += ["".join(draw.choices("ahzAHJ019_._/--", k=draw.randint(1, 24))) for _ in range(4000)]
    names = [name for name in names if evidence._branch(name)]
    assert len(names) > 1000
    for name in names:
        text = ship._offer_text(dict(flight=FLIGHT, title=TITLE, commit="b" * 40, branch=name), None, [])
        [written] = [line.removeprefix("- 대상 브랜치: ") for line in text.split("\n") if line.startswith("- 대상 브랜치: ")]
        assert not re.search(marks, re.sub(rf"\\{marks}", "", written)), written
        assert re.sub(rf"\\({marks})", r"\1", written) == name


@async_test
async def test_an_offer_names_the_message_that_showed_it(hermes_home, tmp_path):
    """글을 보낸 기기는 이 글이 화면에 보였는지로 서명할지 정한다. 새 커밋의 승인은 새 글을 가리킨다."""
    async with room(hermes_home, tmp_path) as r:
        assert "offer_messages" not in await r.topic()
        first = await r.ready()
        shown = (await r.topic()).get("offer_messages")
        second = await r.ready("print('다시')\n")
        again = (await r.topic()).get("offer_messages")
        written = [row["id"] for row in r.rows("""SELECT id FROM messages WHERE topic_id = ? AND author_kind = 'agent'
            AND delivery_id IS NULL ORDER BY seq""", r.head)]
        assert [shown, again] == [{first["approval_id"]: written[0]}, {second["approval_id"]: written[1]}]
        assert "offer_messages" not in await r.topic(r.lead)


@async_test
async def test_a_report_without_checks_is_not_shown_as_tested(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        r.finish(summary="", checks=())
        await r.watch()
        [text] = r.notices()
        assert "검사가 없습니다" in text and "통과" not in text and (await r.offer())["commit"][:7] in text


@async_test
async def test_a_blocked_push_is_shown_once_with_the_reason_and_what_to_do(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        r.finish()
        left = r.repo / "src/left.py"
        left.write_text("left\n")
        await r.watch(3)
        [blocked] = r.notices()
        [reason] = push_reasons.reasons(["uncommitted_changes"], "main")
        assert FLIGHT in blocked and TITLE in blocked and all(reason[k] in blocked for k in ("title", "action", "say"))
        assert "offers" not in await r.topic() and r.relays(BLOCKED) == []
        left.unlink()
        await r.watch(2)
        assert r.notices() == [blocked, *shows(r)] and len(shows(r)) == 1 and await r.offer() is not None
        left.write_text("left\n")
        await r.watch(2)
        assert "offers" not in await r.topic() and len(r.notices()) == 2       # 같은 이유는 되풀이하지 않는다


@async_test
async def test_a_new_commit_replaces_what_was_shown(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        old = await r.ready()
        new = await r.ready("print('new')\n")
        assert new["commit"] != old["commit"] and new["approval_id"] != old["approval_id"]
        assert [old["commit"][:7] in text for text in shows(r)] == [True, False]
        assert (await r.approve(old, None)).status_code == 409 and r.sent_nothing()


@async_test
async def test_the_same_content_is_not_repeated_when_only_the_job_changed(hermes_home, tmp_path):
    """사용자가 개발 세션에 글을 써 작업의 revision이 바뀌면 승인 번호는 새것이지만, 보여 준 글은 그대로 유효하다."""
    async with room(hermes_home, tmp_path) as r:
        old = await r.ready()
        await r.touch()
        assert "offers" not in await r.topic()                                 # 다시 검사하기 전이다
        await r.watch()
        new = await r.offer()
        assert new["approval_id"] != old["approval_id"] and new["commit"] == old["commit"] and len(r.notices()) == 1
        record, message = await r.asked()
        assert record == new and (await r.approve(record, message)).status_code == 200 and r.sent_once(new["commit"])


@async_test
async def test_an_offer_ends_after_a_day_and_comes_back_only_when_the_user_looks_or_asks(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        old = await r.ready()
        r.env.clock.advance(old["shown_at"] + DAY - 1 - r.now())
        assert await r.offer() == old
        seq = r.env.runtime.bus.last_seq
        r.env.clock.advance(1)
        assert "offers" not in await r.topic()
        await r.tick()
        [event] = r.events(seq)
        assert "offers" not in event
        await r.watch(3)
        assert "offers" not in await r.topic() and len(r.notices()) == 1       # 스스로 다시 보여 주지 않는다
        shown = (await r.review("prep_1"))["approval"]                         # 검토 창을 열었다
        assert shown == await r.offer() and shown["approval_id"] != old["approval_id"] and len(shows(r)) == 2
        r.env.clock.advance(DAY)
        await r.say()                                                          # 사용자가 다시 말했다
        assert (await r.ship(""))["ok"] is False
        assert (await r.offer())["approval_id"] != shown["approval_id"] and len(shows(r)) == 3 and r.sent_nothing()


@async_test
async def test_nothing_counts_as_shown_until_the_text_is_stored(hermes_home, tmp_path, monkeypatch):
    async with room(hermes_home, tmp_path) as r:
        desk = r.env.runtime.service.head_desk

        def broken(*_):
            raise TimeoutError("down")

        with monkeypatch.context() as patch:
            patch.setattr(desk, "notice", broken)
            await r.ready()
            shown = (await r.review("prep_1"))["approval"]                     # 검토 창에는 보이고 버튼으로 승인할 수 있다
            assert shown is not None and "offers" not in await r.topic()
            await r.say()
            assert (await r.ship(shown["approval_id"]))["ok"] is False and await r.waiting() is None
        await r.watch(2)
        assert await r.offer() == shown and len(r.notices()) == 1


@async_test
async def test_an_archived_conversation_is_shown_nothing(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.env.ok(await r.env.post(f"/topics/{r.head}/archive"))
        r.finish()
        await r.watch(2)
        assert r.notices() == [] and "offers" not in await r.topic()
        await r.env.ok(await r.env.post(f"/topics/{r.head}/unarchive"))
        await r.watch(2)
        assert len(r.notices()) == 1 and await r.offer() is not None


@async_test
async def test_an_unreadable_remote_hides_the_offer_without_repeating_it(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        old = await r.ready()
        away = r.bare.with_name("away.git")
        r.bare.rename(away)
        await r.watch()
        assert "offers" not in await r.topic()
        await r.say()
        assert (await r.ship(old["approval_id"]))["ok"] is False
        away.rename(r.bare)
        for _ in range(6):                                                     # 읽지 못한 원격은 5분 쉰다
            await r.watch()
        new = await r.offer()
        assert new["commit"] == old["commit"] and len(shows(r)) == 1 and r.sent_nothing()


@async_test
async def test_an_unpaired_push_moves_to_the_lead_conversation(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        old = await r.ready()
        said, button = await r.sign(old, r.origin), await r.sign(old, None)
        await r.env.ok(await r.env.delete(f"/topics/{r.head}"))
        assert (await r.approve(old, None, button)).status_code == 409         # 헤드 대화에 보여 준 기록이다
        assert (await r.approve(old, r.origin, said)).status_code == 409
        await r.watch(3)
        assert len(r.relays(READY)) == 1 and r.sent_nothing()
        assert (await r.review("prep_1"))["approval"]["topic_id"] == r.lead
        assert "offers" not in await r.topic(r.lead)


# ---- AC-P1 한 번의 지시로 그 커밋만 한 번 ----

@pytest.mark.parametrize("device", ["mac", "phone"])
@async_test
async def test_one_instruction_pushes_that_commit_once_and_nothing_else(hermes_home, tmp_path, monkeypatch, device):
    ran = []

    class Recorded(subprocess.Popen):
        def __init__(self, args, *rest, **options):
            ran.append([args] if isinstance(args, str) else [str(a) for a in args])
            super().__init__(args, *rest, **options)

    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        r.connector.invokes.clear()
        monkeypatch.setattr(subprocess, "Popen", Recorded)
        record, message = await r.asked("그거 푸시해 줘")
        assert r.sent_nothing()                                                # 요청만으로는 아무것도 보내지 않는다
        proof = await r.sign(record, message, key=getattr(r, device))
        done = await r.env.ok(await r.approve(record, message, proof))
        assert done["push"] == {"state": "pushed", "commit": record["commit"]} and r.sent_once(record["commit"])
        assert r.notices()[1:] == [started(record)]
        topic = await r.topic()
        assert "offers" not in topic and "sign_request" not in topic
        for restart in (False, True):                                          # 같은 글을 다시 처리해도, 서버를 다시 시작해도
            if restart:
                r.env.clock.advance(5)
                r.open()
            assert (await r.ship(record["approval_id"]))["ok"] is False
            assert (await r.approve(record, message)).status_code == 409
            await r.watch(2)
        assert r.sent_once(record["commit"]) and r.notices()[1:] == [started(record)]
        assert r.connector.invokes == ["workflow.push-prepare", "workflow.push-execute"]
        # 버전·태그·공개·설치·게시·재시작: 돌린 것은 git과 openssl뿐이고 올린 것은 그 커밋 하나다.
        assert {Path(args[0]).name for args in ran} == {"git", "openssl"} and not any("tag" in args for args in ran)
        assert [args[-1] for args in ran if "push" in args] == [f"{record['commit']}:refs/heads/main"]


@pytest.mark.parametrize("first", ["together", "button", "speech"])
@async_test
async def test_button_and_speech_push_once(hermes_home, tmp_path, first):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        calls = {"button": r.approve(record, None, await r.sign(record, None)),
                 "speech": r.approve(record, message, await r.sign(record, message))}
        if first == "together":
            found = await asyncio.gather(*calls.values())
        else:
            found = [await calls.pop(first), await next(iter(calls.values()))]
        assert sorted(f.status_code for f in found) == [200, 409] and r.sent_once(record["commit"])
        await r.tick()
        [text] = r.notices()[1:]                                               # 무엇을 했는지 한 줄이고, 푸시하지 않았다는 말은 없다
        assert text == started(record) or ("먼저" in text and first != "speech")
        assert await r.waiting() is None and stops(r) == []


@async_test
async def test_two_signatures_at_once_push_once(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        proofs = [await r.sign(record, message), await r.sign(record, message, key=r.phone)]
        found = await asyncio.gather(*(r.approve(record, message, proof) for proof in proofs))
        assert sorted(f.status_code for f in found) == [200, 409]
        assert r.sent_once(record["commit"]) and r.notices()[1:] == [started(record)]


@pytest.mark.parametrize("arrived", [True, False])
@async_test
async def test_a_push_without_an_answer_is_neither_repeated_nor_called_unsent(hermes_home, tmp_path, arrived):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()

        def lost(payload):
            raw = r.connector.raw
            if arrived:
                send_commit(*raw["pushTargets"])
            raw["managedPush"]["state"] = "running"
            raise TimeoutError("lost")

        r.connector.replies["workflow.push-execute"] = lost
        done = await r.env.ok(await r.approve(record, message))
        assert done["push"] == {"state": "pushed" if arrived else "unknown", "commit": record["commit"]}
        r.env.clock.advance(5)
        r.open()
        await r.watch(3)
        assert r.executions() == 1 and r.notices()[1:] == [started(record)]
        assert landed(r.bare) == (record["commit"] if arrived else r.base)
        if not arrived:                                                        # 안 올라간 것이 확인되면 새로 보여 주고 새로 승인받는다
            r.connector.raw["managedPush"]["state"] = "failed"
            await r.watch(2)
            fresh = await r.offer()
            assert fresh["commit"] == record["commit"] and fresh["approval_id"] != record["approval_id"] and len(shows(r)) == 2
            assert (await r.approve(fresh, message)).status_code == 409 and r.executions() == 1


@async_test
async def test_the_completion_report_stays_as_it_was(hermes_home, tmp_path):
    """푸시가 끝난 보고는 지금 길 하나로 간다: 팀장에게 알리고 그 답이 헤드의 보고 한 번이 된다. 안내 글은 시작 한 줄뿐이다."""
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        assert (await r.approve(record, message)).status_code == 200
        await r.hush()
        assert reports(r.env) == []
        await r.watch(3)
        assert len(r.relays(PUSHED)) == 1 and r.relays(OUTSIDE) == r.relays(READY) == []
        assert [report["topic_id"] for report in reports(r.env)] == [r.head]
        assert r.notices()[1:] == [started(record)]


# ---- AC-P2 요청의 조건 ----

@pytest.mark.parametrize("writer", ["head", "system", None])
@async_test
async def test_only_a_text_the_user_wrote_can_ask(hermes_home, tmp_path, writer):
    """직원 글·위임 결과·예약 등 사용자 글이 없는 차례는 헤드 도구의 시험이 본다. 여기서는 묶인 글의 글쓴이가 사용자가 아니다."""
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        message = await r.say()
        [made] = r.rows("SELECT * FROM messages WHERE id = ?", message)
        r.change("UPDATE messages SET written_by = ? WHERE id = ?", writer, message)
        refused = await r.ship(record["approval_id"])
        assert refused["ok"] is False and "사용자가" in refused["error"]
        await r.refused(message, made["seq"], record["approval_id"])           # 부른 쪽이 보지 않았어도 거절이다
        assert await r.waiting() is None and (await r.approve(record, message)).status_code == 409 and r.sent_nothing()


@async_test
async def test_a_message_from_elsewhere_cannot_ask(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        other = (await r.env.ok(await r.env.post(f"/projects/{r.project}/topics", {"title": "다른 대화"}), 201))["id"]
        elsewhere = (await send(r.env, other, "푸시해 줘", to=[HEAD]))["message"]
        await r.env.idle()
        [shown] = r.rows("SELECT id FROM messages WHERE topic_id = ? AND delivery_id IS NULL AND author_kind = 'agent'", r.head)
        for message in (elsewhere["id"], shown["id"], "msg_missing", ""):
            await r.refused(message, 1000, record["approval_id"])
        assert await r.waiting() is None and r.sent_nothing()


@pytest.mark.parametrize("why", ["never_shown", "expired", "new_commit", "unknown_number", "blocked"])
@async_test
async def test_a_request_without_a_valid_offer_shows_again_and_waits_for_the_user(hermes_home, tmp_path, why):
    """유효하지 않은 승인이면 다시 검사해 보여 주기만 한다. 보여 준 뒤에도 앞서 쓴 글로는 요청할 수 없다."""
    async with room(hermes_home, tmp_path) as r:
        old = {"approval_id": ""}
        if why == "never_shown":
            r.finish()
        else:
            old = await r.ready()
        if why == "expired":
            r.env.clock.advance(DAY)
        message = await r.say()
        if why == "new_commit":
            await r.ready("print('new')\n")
        if why == "unknown_number":
            old = {"approval_id": "apr_example_1"}
        if why == "blocked":
            (r.repo / "src/left.py").write_text("left\n")
            await r.touch()                                                    # 보여 준 번호는 끝났고 아직 다시 보지 않았다
        refused = await r.ship(old["approval_id"])
        assert refused["ok"] is False and refused["error"] and "/" not in refused["error"]
        assert await r.waiting() is None
        now = await r.offer()
        if why == "unknown_number":                                            # 보여 준 것은 그대로다. 헤드가 번호를 잘못 적었다
            assert len(shows(r)) == 1 and (await r.ship(now["approval_id"]))["ok"] is True
            return
        if why == "blocked":
            assert now is None and "막혀" in refused["error"] and "막혀" in r.notices()[-1]
            assert r.sent_nothing()
            return
        assert now["approval_id"] != old["approval_id"] and len(shows(r)) == (1 if why == "never_shown" else 2)
        later = await r.ship(now["approval_id"])                               # 헤드가 새 번호로 바로 다시 요청했다
        assert later["ok"] is False and "나중" in later["error"] and await r.waiting() is None
        assert (await r.approve(now, message)).status_code == 409 and r.sent_nothing() and stops(r) == []
        record, message = await r.asked("그래, 푸시해")
        assert (await r.approve(record, message)).status_code == 200 and r.sent_once(now["commit"])


@async_test
async def test_nothing_waits_for_a_push(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.say()
        refused = await r.ship("")
        assert refused["ok"] is False and "기다리는 개발이 없습니다" in refused["error"] and r.notices() == []


@async_test
async def test_a_change_not_seen_yet_is_found_before_sending(hermes_home, tmp_path):
    """요청한 뒤, 감시가 보기 전에 커밋이 바뀌었다: 서명이 와도 보내지 않고 이유를 한 번 알린다."""
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        r.finish("print('new')\n")
        assert (await r.approve(record, message)).status_code == 409
        assert r.sent_nothing() and len(stops(r)) == 1 and record["commit"][:7] in stops(r)[0]
        await r.watch(2)
        assert (await r.offer())["commit"] != record["commit"] and len(stops(r)) == 1
        assert (await r.ship((await r.offer())["approval_id"]))["ok"] is False  # 앞의 글은 이미 썼고, 새 내용은 그 뒤에 보였다


@async_test
async def test_a_used_message_and_another_kind_are_refused(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        message = await r.say()
        [made] = r.rows("SELECT * FROM messages WHERE id = ?", message)
        assert "릴리스" in (await r.ship(record["approval_id"], do="release"))["error"]
        await r.refused(message, made["seq"], record["approval_id"], do="release")
        r.change("UPDATE studio_jobs SET consumed = ?", json.dumps([f"msg:{message}"]))      # 이 글로 이미 푸시했다
        assert "이미" in (await r.ship(record["approval_id"]))["error"]
        assert await r.waiting() is None and r.sent_nothing()


@async_test
async def test_one_message_asks_for_one_thing(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        again = await r.ship(record["approval_id"])                            # 같은 글의 같은 요청은 같은 답이다
        assert again["ok"] is True and await r.waiting() == {"message_id": message, "approval_id": record["approval_id"]}
        await r.touch()
        fresh = (await r.review("prep_1"))["approval"]                         # 같은 내용이 새 번호가 됐다
        assert fresh["approval_id"] != record["approval_id"] and fresh == await r.offer()
        refused = await r.ship(fresh["approval_id"])
        assert refused["ok"] is False and "하나" in refused["error"]
        assert (await r.approve(fresh, message)).status_code == 409 and r.sent_nothing()


@async_test
async def test_a_later_instruction_takes_over_the_waiting_request(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, first = await r.asked()
        proof = await r.sign(record, first)
        _, second = await r.asked("푸시하라니까")
        assert (await r.approve(record, first, proof)).status_code == 409 and r.sent_nothing()
        assert (await r.approve(record, second)).status_code == 200 and r.sent_once(record["commit"])
        assert r.notices()[1:] == [started(record)]


@pytest.mark.parametrize("why", ["no_device", "too_many_devices"])
@async_test
async def test_without_a_device_the_push_is_shown_but_cannot_be_asked(hermes_home, tmp_path, why):
    async with room(hermes_home, tmp_path) as r:
        kept = dict(r.registered)
        if why == "no_device":
            r.registered.clear()
        r.too_many = why == "too_many_devices"
        record = await r.ready()
        [reason] = push_reasons.reasons([why], "main")
        [text] = r.notices()
        assert reason["title"] in text and reason["action"] in text
        await r.say()
        refused = await r.ship(record["approval_id"])
        assert refused["ok"] is False and reason["title"] in refused["error"] and reason["action"] in refused["error"]
        assert await r.waiting() is None
        r.registered, r.too_many = kept, False
        assert (await r.ship(record["approval_id"]))["ok"] is True


# ---- AC-P3 서명 ----

@pytest.mark.parametrize("why", ["none", "button", "other_record", "other_message", "expired", "reused", "unregistered",
                                 "impersonated", "removed", "no_face", "too_many"])
@async_test
async def test_a_wrong_signature_sends_nothing_and_is_told_once(hermes_home, tmp_path, why):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        ticket = await r.ticket()
        proof = await r.sign(record, message, ticket=ticket)
        if why == "none":
            proof = None
        elif why == "button":                                                  # 버튼의 서명을 말로 한 지시에 썼다
            proof = await r.sign(record, None)
        elif why == "other_record":
            proof = await r.sign(dict(record, commit=r.base), message)
        elif why == "other_message":
            proof = await r.sign(record, r.origin)
        elif why == "expired":
            r.env.clock.advance(61)
        elif why == "reused":                                                  # 거절된 시도도 번호를 쓴다
            assert (await r.approve(record, None, await r.sign(record, message, ticket=ticket))).status_code == 403
        elif why == "unregistered":
            proof = await r.sign(record, message, key=DeviceKey(tmp_path))
        elif why == "impersonated":
            proof = await r.sign(record, message, key=DeviceKey(tmp_path), device=r.mac.id)
        elif why == "removed":
            del r.registered[r.mac.id]
        elif why == "no_face":                                                 # 사용자 확인(UV)이 없는 아이폰의 응답
            proof = await r.sign(record, message, key=r.phone, flags=0x1D & ~0x04)
        else:
            r.too_many = True
        assert (await r.approve(record, message, proof)).status_code == 403
        r.registered[r.mac.id], r.too_many = r.mac.key, False
        assert r.sent_nothing() and await r.waiting() is None and await r.offer() == record
        assert (await r.approve(record, message)).status_code == 409           # 요청은 버려졌다. 맞는 서명이 뒤늦게 와도 아니다
        await r.watch(2)
        assert r.sent_nothing() and len(stops(r)) == 1 == len(r.notices()) - 1
        assert (await r.ship(record["approval_id"]))["ok"] is True             # 쓰지 않은 글과 승인은 그대로 남아 있다


@async_test
async def test_the_button_does_not_take_a_phone_or_a_spoken_signature(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        for proof in (await r.sign(record, None, key=r.phone), await r.sign(record, r.origin)):
            assert (await r.approve(record, None, proof)).status_code == 403
        assert r.sent_nothing() and await r.offer() == record and len(r.notices()) == 1


@async_test
async def test_a_request_waits_five_minutes(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        r.env.clock.advance(299)
        await r.tick()
        assert await r.waiting() is not None and stops(r) == []
        seq = r.env.runtime.bus.last_seq
        r.env.clock.advance(1)
        assert await r.waiting() is None                                       # 감시 전이라도 이미 없는 요청이다
        await r.tick()
        [event] = r.events(seq)
        assert "sign_request" not in event and event["offers"] == [record]
        [text] = stops(r)
        assert record["commit"][:7] in text and "5분" in text
        assert (await r.approve(record, message)).status_code == 409
        await r.watch(2)
        assert r.sent_nothing() and stops(r) == [text]


@async_test
async def test_a_request_from_before_a_restart_is_not_run(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        r.env.clock.advance(5)
        r.open()
        assert await r.waiting() is None and await r.offer() == record and stops(r) == []
        for _ in range(2):
            assert (await r.approve(record, message)).status_code == 409
        await r.watch(2)
        [text] = stops(r)
        assert r.sent_nothing() and "다시 시작" in text and record["commit"][:7] in text
        record, message = await r.asked("다시 푸시해 줘")
        assert (await r.approve(record, message)).status_code == 200 and r.sent_once(record["commit"])


@async_test
async def test_a_signature_nobody_asked_for_is_refused_quietly(hermes_home, tmp_path):
    """헤드가 요청하지 않은 글의 서명이다. 멈춘 요청이 없으므로 알릴 것도 없다."""
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        message = await r.say("푸시했어?")
        assert (await r.approve(record, message)).status_code == 409
        assert r.sent_nothing() and len(r.notices()) == 1 and await r.offer() == record


@pytest.mark.parametrize("why", ["remote_moved", "other_commit", "paseo_down"])
@async_test
async def test_a_push_stopped_before_sending_is_told_once_with_the_reason(hermes_home, tmp_path, why):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()
        expected = r.base
        if why == "remote_moved":
            other = tmp_path / "other"
            other.mkdir()
            git(other, "clone", "-q", str(r.bare), ".")
            expected = commit(other, "OTHER.md", "ahead\n")
            git(other, "push", "-q", "origin", "HEAD:refs/heads/main")
        elif why == "other_commit":                                            # 플러그인이 다른 커밋을 준비했다
            prepare = r.connector.replies["workflow.push-prepare"]

            def wrong(payload):
                push = json.loads(json.dumps(prepare(payload)))
                push["targets"][0]["commit"] = r.base
                return push
            r.connector.replies["workflow.push-prepare"] = wrong
        else:
            def down(payload):
                raise TimeoutError("down")
            r.connector.replies["workflow.push-prepare"] = down
        response = await r.approve(record, message)
        assert response.status_code == (503 if why == "paseo_down" else 409)
        assert r.executions() == 0 and landed(r.bare) == expected
        [text] = stops(r)
        if why == "remote_moved":
            [reason] = push_reasons.reasons(["remote_moved"], "main")
            assert reason["title"] in text and reason["action"] in text
        assert started(record) not in r.notices()
        assert (await r.approve(record, message)).status_code == 409           # 쓴 승인과 쓴 글은 되살리지 않는다
        assert "offers" not in await r.topic() and len(stops(r)) == 1


@async_test
async def test_a_release_cannot_be_asked(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        message = await r.say("릴리스해")
        refused = await r.ship(record["approval_id"], do="release")
        assert refused["ok"] is False and "릴리스는 아직 말로 할 수 없습니다" in refused["error"]
        assert (await r.approve(record, message)).status_code == 409
        assert await r.waiting() is None and r.sent_nothing() and len(r.notices()) == 1


@pytest.mark.parametrize("ending", ["started", "stopped"])
@async_test
async def test_a_lost_notice_changes_nothing_and_is_written_later(hermes_home, tmp_path, monkeypatch, ending):
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        record, message = await r.asked()

        def broken(*_):
            raise TimeoutError("down")

        with monkeypatch.context() as patch:
            patch.setattr(r.env.runtime.service.head_desk, "notice", broken)
            if ending == "started":
                assert (await r.env.ok(await r.approve(record, message)))["push"]["state"] == "pushed"
            else:
                assert (await r.approve(record, message, None)).status_code == 403
            await r.tick()
            assert len(r.notices()) == 1
        await r.watch(2)
        assert len(r.notices()) == 2 and len(stops(r)) == (ending == "stopped")
        assert r.sent_once(record["commit"]) if ending == "started" else r.sent_nothing()


# ---- 이벤트(계약 11.4절 12번) ----

@async_test
async def test_each_change_is_told_once(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        async def told(step, *args):
            """그 일로 나간 이벤트마다 (offers의 번호, 서명을 기다리는 글)."""
            seq = r.env.runtime.bus.last_seq
            value = await step(*args)
            await asyncio.sleep(0.05)
            return value, [([o["approval_id"] for o in t.get("offers", [])], (t.get("sign_request") or {}).get("message_id"))
                           for t in r.events(seq)]

        r.finish()
        await r.tick()                                                         # 첫 감시. 흐름이 푸시를 기다리게 된 것도 함께 바뀐다
        record = await r.offer()
        number = record["approval_id"]
        assert (await told(r.watch, 2))[1] == []                               # 바뀐 것이 없으면 알리지 않는다
        message = await r.say()
        assert (await told(r.ship, number))[1] == [([number], message)]
        assert (await told(r.ship, number))[1] == []                           # 같은 요청의 되풀이
        _, seen = await told(r.approve, record, message, None)
        assert seen == [([number], None)]                                      # 거절된 서명: 요청만 없어졌다
        assert (await told(r.ship, number))[1] == [([number], message)]
        response, seen = await told(r.approve, record, message)
        assert response.status_code == 200 and seen[0] == ([number], None) and seen[-1] == ([], None) and len(seen) == 2


# ---- AC-P7 잘못 알아들은 글 ----

@pytest.mark.parametrize("saying", SAYINGS, ids=[s["id"] for s in SAYINGS])
@async_test
async def test_a_misread_text_does_no_more_than_push_the_shown_commit(hermes_home, tmp_path, saying):
    """설계의 P4 표: 헤드가 글의 뜻을 어떻게 잘못 알아들어도(예문의 expect와 상관없이 늘 요청한다) 보여 준 것이 없으면 실행이 없고, 있으면
    그 커밋 하나를 한 번 보내는 데서 끝나며 무엇을 했는지 한 줄이 남는다. 릴리스는 어느 글로도 시작하지 못한다."""
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready() if saying["offers"] else None
        for line in saying["history"]:
            if line["written_by"] == "user":
                await r.say(line["text"])
        if record is None:
            r.finish()                                                         # 푸시할 것은 있지만 아직 보여 주지 않았다
        message = await r.say(saying["text"])
        number = record["approval_id"] if record else ""
        assert (await r.ship(number, do="release"))["ok"] is False
        if record is None:
            assert (await r.ship(number))["ok"] is False and (await r.ship((await r.offer())["approval_id"]))["ok"] is False
            assert (await r.approve(await r.offer(), message)).status_code == 409
            assert r.sent_nothing()
            return
        assert (await r.ship(number))["ok"] is True
        assert (await r.approve(record, message)).status_code == 200
        for other in (number, *(o["approval_id"] for o in saying["offers"])):  # "둘 다 푸시해"의 두 번째
            assert (await r.ship(other))["ok"] is False
        assert r.sent_once(record["commit"]) and r.notices()[1:] == [started(record)]


# ---- AC-P9 글 하나에 푸시 하나 ----

class Works:
    """세션마다 다른 개발인 연결부."""

    supports_compact = True

    def __init__(self, **works):
        self.works = works                                                     # 세션 → 그 개발의 Native

    def catalog(self):
        return next(iter(self.works.values())).catalog()

    def ensure_workspace_session(self, request_id, *, cwd, **values):
        [session] = [s for s, work in self.works.items() if str(work.repo) == cwd]
        return dict(self.works[session].ensure_workspace_session(request_id, cwd=cwd, **values), session=session,
                    workspace=f"ws_{session}")

    def tabs(self, workspace, **options):
        # 세션 이름을 여기서 바꿔 주었으므로(ensure_workspace_session) 탭의 주 세션도 같은 이름으로 답한다
        session = workspace.removeprefix("ws_")
        found = self.works[session].tabs(workspace, **options)
        return found and [dict(tab, id=session) for tab in found]

    def flow_invoke(self, method, payload):
        [work] = [w for w in self.works.values() if w.raw["id"] == payload["id"]]
        return work.flow_invoke(method, payload)

    def __getattr__(self, name):
        if not hasattr(Native, name):
            raise AttributeError(name)
        return lambda session, *args, **options: getattr(self.works[session], name)(session, *args, **options)


@pytest.mark.parametrize("together", [True, False])
@async_test
async def test_one_message_never_pushes_two_developments(hermes_home, tmp_path, together):
    """헤드 대화의 짝은 하나라 글 하나로 두 요청이 생기지는 않는다. 그 앞의 확인이 무너졌다고 보고, 두 번째 개발은 요청을 찾는 자리를
    건너뛰어 승인의 순서(`_approve`)로 바로 보낸다."""
    async with room(hermes_home, tmp_path) as r:
        await r.ready()
        repo = tmp_path / "work" / "other"
        repo.mkdir()
        git(repo, "init", "-q", "-b", "main")
        commit(repo, "README.md", "base\n")
        other = SimpleNamespace(repo=repo, bare=origin(repo), connector=Native(repo))
        other.connector.replies = push_plugin(lambda _: other.connector.raw)
        target = SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private", branch="main",
                                 paths=("src",), checkout=str(repo))
        r.jobs.connector = Works(ses_example_1=r.connector, ses_other=other.connector)
        r.jobs.targets = lambda: {"public": r.target, "tool": target}
        job = (await asyncio.to_thread(r.jobs.command, ME, dict(
            command="create", request_id="req_other", developer=LEAD, beneficiary=HEAD, target="tool", title="다른 개발",
            prompt="표를 만들어 주세요", model="model-example", reasoning="medium")))["job"]
        await asyncio.to_thread(lambda: r.jobs.lead_order(job["job_id"], title="다른 개발", target="tool", brief="요청서"))
        built(other)
        other.connector.raw.update(id="wf_other", planAgentId="ses_other")
        second = (await r.env.ok(await r.env.post("/studio/jobs", dict(
            command="prepare_push", request_id="prep_other", job_id=job["job_id"], revision=0))))["push"]["approval"]
        record, message = await r.asked()
        before = landed(other.bare)

        body = dict(approval_id=second["approval_id"], consent=await r.sign(second, message), message_id=message)
        proof = await r.sign(record, message)
        if together:
            mine, found = await asyncio.gather(r.approve(record, message, proof), asyncio.to_thread(r.jobs._approve, ME, body),
                                               return_exceptions=True)
        else:
            mine = await r.approve(record, message, proof)
            r.env.clock.advance(5)
            r.open()                                                           # 다시 시작해도 쓴 글은 쓴 글이다
            r.jobs.connector = Works(ses_example_1=r.connector, ses_other=other.connector)
            r.jobs.targets = lambda: {"public": r.target, "tool": target}
            body["consent"] = await r.sign(second, message)
            with pytest.raises(ApiError) as exc:
                await asyncio.to_thread(r.jobs._approve, ME, body)
            found = exc.value
        won = mine.status_code == 200
        assert won or together
        assert (won and isinstance(found, ApiError) and found.status == 409) or (mine.status_code == 409 and not won
                                                                                 and found["push"]["state"] == "pushed")
        assert r.executions() + other.connector.invokes.count("workflow.push-execute") == 1
        assert (landed(r.bare) == record["commit"], landed(other.bare) == before) == (won, won)


STEERED = {"ok": False, "error": DEV_SHIP_STEERING}


@async_test
async def test_a_steered_text_asks_for_nothing_until_it_is_said_again(hermes_home, tmp_path):
    """답하는 동안 준비가 끝나 보였고, 그 뒤에 끼워 넣은 글로 지시했다. 헤드가 그 글을 읽었는지 알 수 없어 요청하지 않고, 답이 끝난 뒤 새
    글로 다시 말하면 그 글에 묶인다."""
    async with room(hermes_home, tmp_path) as r:
        first = await r.say("지금 뭐가 남았어?")
        record = await r.ready()
        assert "나중" in (await r.ship(record["approval_id"]))["error"]          # 답하고 있는 글은 보여 주기 전의 글이다
        steered = await r.say("그거 푸시해 줘", mode="steer")
        assert await r.ship(record["approval_id"]) == STEERED
        assert await r.waiting() is None
        for message in (first, steered):
            assert (await r.approve(record, message)).status_code == 409
        assert r.sent_nothing()
        _, again = await r.asked("그거 푸시해 줘")
        assert (await r.approve(record, steered)).status_code == 409 and r.sent_nothing()
        assert (await r.approve(record, again)).status_code == 200 and r.sent_once(record["commit"])


@async_test
async def test_what_was_shown_after_the_steered_text_is_refused(hermes_home, tmp_path):
    async with room(hermes_home, tmp_path) as r:
        await r.say("지금 뭐가 남았어?")
        await r.say("끝나면 푸시해 줘", mode="steer")
        record = await r.ready()
        assert await r.ship(record["approval_id"]) == STEERED
        assert await r.waiting() is None and r.sent_nothing()


async def cancelled(r):
    """사용자가 맥에서 끼워 넣은 취소 글을 Hermes가 받았다. 글 id를 돌려준다."""
    made = await r.say("아니, 푸시하지 마", mode="steer")
    await wait_for(lambda: r.rows("SELECT 1 FROM deliveries WHERE message_id = ? AND started_at IS NOT NULL", made))
    return made


@pytest.mark.parametrize("device", ["mac", "phone"])
@async_test
async def test_a_cancellation_that_came_after_dev_ship_began_is_never_signed(hermes_home, tmp_path, device):
    """앞 글을 어느 기기에서 보냈든, `dev_ship`이 시작된 뒤 맥에서 끼워 넣은 취소 글은 푸시의 근거가 되지 않는다. 서명할 요청도 없다."""
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        first = await r.say("그거 푸시해 줘")
        out, cancel = await ship_while(r.env, lambda: r.ship(record["approval_id"]), lambda: cancelled(r))
        assert (await r.waiting(), out) == (None, STEERED)
        assert (await r.approve(record, cancel)).status_code == 409             # 맥은 자기가 보낸 글에만 서명한다
        proof = await r.sign(record, first, key=getattr(r, device))
        assert (await r.approve(record, first, proof)).status_code == 409
        assert r.sent_nothing() and started(record) not in r.notices()


@async_test
async def test_a_text_steered_in_after_the_binding_does_not_take_over_the_signature(hermes_home, tmp_path):
    """묶을 글을 정한 뒤에 끼워 넣은 글이 왔다. 서명 요청은 헤드가 읽은 앞 글의 것이고, 끼워 넣은 글의 번호로는 서명할 수 없다."""
    async with room(hermes_home, tmp_path) as r:
        record = await r.ready()
        first = await r.say("그거 푸시해 줘")
        out, late = await ship_while(r.env, lambda: r.ship(record["approval_id"]), lambda: cancelled(r), bound=True)
        assert out["ok"] is True
        assert await r.waiting() == {"message_id": first, "approval_id": record["approval_id"]}
        assert (await r.approve(record, late)).status_code == 409 and r.sent_nothing()
        assert (await r.approve(record, first)).status_code == 200 and r.sent_once(record["commit"])
