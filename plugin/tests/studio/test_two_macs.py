"""앱이 있는 맥과 서버가 다른 컴퓨터일 때의 푸시(계약 6절 **기기 서명**·**푸시 승인**). HTTP 요청부터 임시 원격까지 한 길로 돌린다.

진짜: 공개 라우터, `JobService`, `DeviceConsent`, `/usr/bin/openssl`, git, 임시 bare 원격. 대역: Paseo(보내기는 임시 원격에 실제로 한다),
보안 칩(시험용 P-256 열쇠), 관리자 소유 등록부(열쇠 목록을 바로 넣는다. 파일 확인은 test_device_consent.py).
"""
import json
from types import SimpleNamespace

import pytest

from harness import DeviceKey, async_test, make_env
from hejo_app.studio import conflicts, device_check
from hejo_app.studio.consent import fingerprint
from hejo_app.studio.development import JobService
from hejo_app.studio.device_consent import DeviceConsent
from test_development_flow import CHOICE, CREATE, PUSH_ID, WORKFLOW, Forbidden, Native, commit, git
from test_development_lead import push_address

JOBS, CONSENT, APPROVALS = "/studio/jobs", "/studio/consent", "/studio/approvals"


class Paseo(Native):
    """푸시 준비와 실행만 진짜처럼 한다. 실행은 준비한 커밋 하나를 임시 원격에 강제 없이 올린다."""

    def prepare(self, payload):
        self.raw["managedPush"] = {
            "id": PUSH_ID, "workflowId": WORKFLOW, "epoch": 1, "state": "prepared", "createdAt": "t", "updatedAt": "t",
            "approvedAt": None, "error": "",
            "targets": [dict(t, remoteUrl=push_address(t), exitCode=None, verified=None, alreadyIncluded=False)
                        for t in self.raw["pushTargets"]]}
        return self.raw["managedPush"]

    def execute(self, payload):
        assert payload == {"id": WORKFLOW, "approved": True, "requestId": PUSH_ID}
        [target] = self.raw["managedPush"]["targets"]
        git(target["repository"], "push", "-q", target["remote"], f"{target['commit']}:refs/heads/{target['branch']}")
        self.raw["managedPush"] = dict(self.raw["managedPush"], state="pushed")
        return self.raw["managedPush"]


class Macs:
    """서버의 작업 하나와, 그 서버에 등록된 맥 한 대."""

    def __init__(self, env, tmp_path):
        self.env, self.clock = env, [1_767_225_600.0]
        self.remote, self.repo = tmp_path / "remote.git", tmp_path / "work" / "tool"
        self.remote.mkdir(), self.repo.mkdir(parents=True)
        git(self.remote, "init", "-q", "--bare", "-b", "main")
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "remote", "add", "origin", str(self.remote))
        self.base = commit(self.repo, "README.md", "base\n")
        git(self.repo, "push", "-q", "origin", "main")
        self.paseo = Paseo(self.repo)
        self.paseo.replies = {"workflow.push-prepare": self.paseo.prepare, "workflow.push-execute": self.paseo.execute}
        self.mac = DeviceKey(tmp_path)
        self.registered = {self.mac.id: self.mac.key}
        targets = {"tool": SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private",
                                           branch="main", paths=("src",), checkout=str(self.repo))}
        service = env.runtime.service
        service.studio_consent = DeviceConsent(
            clock=lambda: self.clock[0], registry=lambda: device_check.Registry(dict(self.registered), False))
        service.studio.consent = service.studio_consent.verify
        service.studio_jobs = JobService(
            service.store.path, connector=self.paseo, targets=lambda: targets, inspect=conflicts.inspect,
            consent=service.studio_consent, pusher=Forbidden("pusher"), guest_tool=Forbidden("guest_tool"),
            clock=lambda: self.clock[0])

    def landed(self):
        return git(self.remote, "rev-parse", "refs/heads/main")

    def executions(self):
        return len(self.paseo.calls("workflow.push-execute"))

    async def start(self):
        self.env.fake.add_profile("dev", "Dev")
        self.env.fake.add_profile("helper", "Helper")
        self.job = (await self.env.ok(await self.env.post(JOBS, CREATE)))["job"]
        return self

    def report(self, name="src/tool.py", text="print('ok')\n"):
        """개발이 끝나 커밋을 남기고 푸시 대상을 보고한다."""
        head = commit(self.repo, name, text)
        self.paseo.raw.update(startChoice=CHOICE, phase="execute", progress="active", pushTargets=[
            dict(repository=str(self.repo), remote="origin", branch="main", commit=head)])
        return head

    async def review(self, request="prep_1"):
        shown = await self.env.ok(await self.env.post(JOBS, dict(
            command="prepare_push", request_id=request, job_id=self.job["job_id"], revision=self.job["revision"])))
        return shown["push"]

    async def ticket(self):
        response = await self.env.post(CONSENT, {})
        assert response.headers["cache-control"] == "no-store"
        return await self.env.ok(response)

    async def sign(self, record, *, key=None, profile="dev", operation="push", ticket=None, **options):
        """앱이 화면의 승인 기록으로 스스로 지문을 내고 서명한다."""
        body = {"approval": record, "message_id": None} if operation == "push" else record
        return (key or self.mac).proof(ticket or await self.ticket(), fingerprint(profile, operation, body), **options)

    async def approve(self, record, proof):
        return await self.env.post(APPROVALS, {"approval_id": record["approval_id"], "consent": proof})

    async def refused(self, status, record, proof):
        """거절되고 원격과 실행 횟수가 그대로다."""
        before = self.landed(), self.executions()
        response = await self.approve(record, proof)
        assert response.status_code == status, response.text
        assert (self.landed(), self.executions()) == before
        return response.json()["error"]


@pytest.fixture
def macs(hermes_home, tmp_path):
    def run(scenario):
        @async_test
        async def go():
            async with make_env(hermes_home) as env:
                await scenario(await Macs(env, tmp_path).start())
        go()
    return run


def test_push_is_approved_by_another_mac_and_sent_once(macs):
    async def scenario(m):
        head = m.report()
        push = await m.review()
        record = push["approval"]
        assert push["conflicts"] == [] and push["reasons"] == [] and record["commit"] == head and record["base"] == m.base
        assert (await m.ticket())["devices"] == [{"id": m.mac.id, "kind": "mac"}]
        assert m.landed() == m.base                                   # 검토만으로는 아무것도 보내지 않는다
        done = await m.env.ok(await m.approve(record, await m.sign(record)))
        assert done["push"] == {"state": "pushed", "commit": head} and done["job"]["state"] == "completed"
        assert m.landed() == head and m.executions() == 1
        assert str(m.repo) not in json.dumps(done) and "example-tools-repository" not in json.dumps(done)
        await m.refused(409, record, await m.sign(record))            # 쓴 승인은 새 서명으로도 다시 쓰지 않는다
    macs(scenario)


def test_wrong_branch_checkout_still_sends_the_approved_commit(macs):
    """작업 사본이 다른 브랜치이고 로컬 main이 다른 곳을 가리켜도 승인한 커밋만 원격 main에 간다."""
    async def scenario(m):
        git(m.repo, "checkout", "-q", "-b", "work/feature")
        head = m.report()
        git(m.repo, "branch", "-f", "main", git(m.repo, "commit-tree", "-m", "elsewhere", f"{m.base}^{{tree}}"))
        assert "wrong_branch" in conflicts.inspect(str(m.repo), "main", m.base, ("src",))
        record = (await m.review())["approval"]
        done = await m.env.ok(await m.approve(record, await m.sign(record)))
        assert done["push"] == {"state": "pushed", "commit": head} and m.landed() == head
    macs(scenario)


def test_unsigned_or_foreign_signatures_send_nothing(macs, tmp_path):
    async def scenario(m):
        m.report()
        record = (await m.review())["approval"]
        response = await m.env.post(APPROVALS, {"approval_id": record["approval_id"]})
        assert response.status_code == 403                            # 로그인만으로는 승인이 아니다
        await m.refused(403, record, await m.sign(record, key=DeviceKey(tmp_path)))                   # 등록되지 않은 열쇠
        server = DeviceKey(tmp_path)                                  # 서버의 프로그램이 만든 열쇠로 등록된 맥을 사칭
        await m.refused(403, record, await m.sign(record, key=server, device=m.mac.id))
        used = await m.ticket()
        await m.refused(403, record, await m.sign(dict(record, title="다른 제목"), ticket=used))
        await m.refused(403, record, await m.sign(record, ticket=used))                               # 거절된 시도도 번호를 쓴다
        for changed in (dict(record, commit=m.base), dict(record, branch="release"), dict(record, job_id="job_other"),
                        dict(record, base=None), dict(record, checks_sha256="0" * 64), dict(record, shown_at=record["shown_at"] + 1)):
            await m.refused(403, record, await m.sign(changed))       # 화면과 저장된 승인이 한 칸이라도 다름
        connection = dict(revision=0, service="calendar", scopes=["read"])
        await m.refused(403, record, await m.sign(connection, profile="dev", operation="connections"))
        late = await m.sign(record)
        m.clock[0] += 61
        await m.refused(403, record, late)                            # 만료된 번호
        m.registered.clear()
        await m.refused(403, record, await m.sign(record))            # 해제한 맥
        m.registered[m.mac.id] = m.mac.key
        assert (await m.env.ok(await m.approve(record, await m.sign(record))))["push"]["state"] == "pushed"
    macs(scenario)


def test_push_signature_cannot_change_a_connection(macs):
    async def scenario(m):
        m.report()
        record = (await m.review())["approval"]
        body = dict(revision=0, service="calendar", scopes=["read"])
        path = "/agents/dev/studio/connections"
        assert (await m.env.put(path, body)).status_code == 403
        assert (await m.env.put(path, dict(body, consent=await m.sign(record)))).status_code == 403
        assert (await m.env.get(path)).json() == {"revision": 0, "items": []}
        proof = await m.sign(body, operation="connections")
        assert (await m.env.put(path, dict(body, consent=proof))).status_code == 200
        assert (await m.env.put(path, dict(body, revision=1, consent=proof))).status_code == 403
    macs(scenario)


def test_changes_after_the_review_are_refused_and_shown_again(macs):
    async def scenario(m):
        m.report()
        record = (await m.review())["approval"]
        assert (await m.review("prep_2"))["approval"] == record       # 창을 다시 열어도 같은 승인이다
        newer = m.report("src/tool.py", "print('changed')\n")
        await m.refused(409, record, await m.sign(record))
        fresh = (await m.review("prep_3"))["approval"]
        assert fresh["commit"] == newer and fresh["approval_id"] != record["approval_id"]
        assert (await m.env.ok(await m.approve(fresh, await m.sign(fresh))))["push"] == {"state": "pushed", "commit": newer}
        assert m.landed() == newer and m.executions() == 1
    macs(scenario)


def test_remote_that_moved_blocks_the_review_and_the_approval(macs, tmp_path):
    async def scenario(m):
        m.report()
        record = (await m.review())["approval"]
        other = tmp_path / "other"
        other.mkdir()
        git(other, "clone", "-q", str(m.remote), ".")
        ahead = commit(other, "OTHER.md", "ahead\n")
        git(other, "push", "-q", "origin", "HEAD:refs/heads/main")
        error = await m.refused(409, record, await m.sign(record))
        assert "remote_moved" in [reason["code"] for reason in error["details"]["reasons"]]
        blocked = await m.review("prep_2")
        assert blocked["approval"] is None and "remote_moved" in blocked["conflicts"] and m.landed() == ahead
    macs(scenario)
