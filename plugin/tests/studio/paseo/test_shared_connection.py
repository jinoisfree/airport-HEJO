"""접속 공유 시험. 실제 Discovery·PaseoConnector·WebSocket과 가짜 데몬만 쓴다.

접속은 데몬이 받은 소켓 수로 센다. 순서는 잠자기가 아니라 데몬의 멈춤 지점과 Barrier로 정한다.
"""

from __future__ import annotations

import secrets
import threading

import pytest

from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable
from hejo_app.studio.paseo.discovery import Discovery
from paseo_fake_daemon import FakeDaemon

TIMELINE = "fetch_agent_timeline_request"
SEND = "send_agent_message_request"
FLOW = "plugin.rpc.invoke.request"


def _answer(text):
    return [{"seqStart": 1, "timestamp": "2026-12-15T00:00:00.000Z",
             "item": {"type": "assistant_message", "text": text}}]


class World:
    def __init__(self, tmp_path):
        token = "cred-" + secrets.token_hex(16)
        self.tmp = tmp_path
        self.home = tmp_path / "paseo-home"
        self.home.mkdir()
        credential = self.home / "local-credential"
        credential.write_text(token + "\n")
        credential.chmod(0o600)
        self.daemon = FakeDaemon(token)
        self.daemon.plugins = [{"id": "role-workflow", "enabled": True, "status": "running"}]
        self.daemon.plugin_outputs["workflow.status"] = {"workflows": []}
        self.daemon.plugin_outputs["workflow.control"] = {"ok": True}
        self.environ = {}
        self.locate()
        self.discovery = Discovery(self.environ, user_home=tmp_path / "user", targets=lambda: {"tool": object()},
                                   connect=lambda home, endpoint: PaseoConnector(home, endpoint, timeout=1.0),
                                   paseo_apps=(), which=lambda name: None)

    def locate(self):
        self.environ.update(HEJO_PASEO_HOME=str(self.home), HEJO_PASEO_ENDPOINT=self.daemon.endpoint)

    def job(self, text="완료"):
        workspace = self.daemon.add_workspace()
        session = self.daemon.add_agent(workspace=workspace)
        self.daemon.timelines[session] = _answer(text)
        return workspace, session

    @property
    def paseo(self):
        """서비스처럼 호출마다 Discovery에서 연결부를 새로 얻는다."""
        return self.discovery.connector()

    def sockets(self):
        return self.daemon.tcp_connections()

    def reads(self, workspace, session):
        """읽기 메서드 11개를 한 번씩 부른다."""
        assert self.paseo.catalog()
        assert [t["id"] for t in self.paseo.tabs(workspace)] == [session]
        target = ("session", session)
        assert self.paseo.archived_of([target]) == {target: False}
        assert self.paseo.snapshot(session)["exists"] is True
        assert [i["text"] for i in self.paseo.timeline(session)] == ["완료"]
        assert self.paseo.image(session, "none") is None
        assert self.paseo.caller_of(session, "none") is None
        assert self.paseo.scope_proposal(session) is None
        assert self.paseo.workflow(session) is None
        assert self.paseo.flow_state(session) == {"plugin": "running", "workflow": None}
        assert self.paseo.pending_questions(session) == []
        return 11


@pytest.fixture
def world(tmp_path):
    w = World(tmp_path)
    yield w
    w.daemon.stop()


# ---- 접속 수 ----
@pytest.mark.parametrize("count", [1, 5])
def test_t6_1_reads_share_one_connection(world, count):
    """T-6.1(연결부·Discovery): 작업 수와 관계없이 문맥 하나의 읽기는 접속 1회다."""
    jobs = [world.job() for _ in range(count)]
    with world.discovery.shared():
        assert world.sockets() == 0                    # 첫 읽기 전에는 접속하지 않는다
        for job in jobs:
            world.reads(*job)
        assert world.sockets() == 1
    assert world.daemon.wait_open(0)


def test_t6_1_reads_outside_context_connect_each_time(world):
    """T-6.1: 문맥 밖의 읽기는 지금처럼 호출마다 접속한다. 문맥은 다음 문맥에 접속을 넘기지 않는다."""
    job = world.job()
    calls = world.reads(*job)
    assert world.sockets() == calls
    for n in (1, 2):
        with world.discovery.shared():
            world.reads(*job)
        assert world.sockets() == calls + n


def test_t6_1_readiness_connects_separately(world):
    """T-6.1: 준비 상태 확인은 문맥 안에서도 따로 접속하고 공유 접속을 건드리지 않는다."""
    _, session = world.job()
    with world.discovery.shared():
        world.paseo.snapshot(session)
        assert world.discovery.readiness(fresh=True)["state"] == "ready"
        assert world.sockets() == 2
        world.paseo.snapshot(session)
        assert world.sockets() == 2


# ---- 장애 ----
@pytest.mark.parametrize("how, code", [("refuse", "unavailable"), ("reject_hello", "auth")])
def test_t6_2c_connection_refused_stops_after_two_attempts(world, how, code):
    """T-6.2c: 접속이 거절되면 시도 2회 뒤 더 시도하지 않는다. 다음 문맥은 새로 시작한다."""
    _, session = world.job()
    setattr(world.daemon, how, True)
    errors = []
    with world.discovery.shared():
        for _ in range(4):
            with pytest.raises(PaseoUnavailable) as exc:
                world.paseo.snapshot(session)
            errors.append((exc.value.code, exc.value.phase))
        assert world.sockets() == 2
    assert errors == [(code, "connect")] * 2 + [("unavailable", "connect")] * 2
    assert world.daemon.requests == []
    setattr(world.daemon, how, False)
    with world.discovery.shared():
        assert world.paseo.snapshot(session)["exists"] is True
    assert world.sockets() == 3


def test_t6_2c_unlocated_daemon_fails_reads_not_context(world):
    """T-6.2c: 위치를 찾지 못해도 문맥은 열리고 읽기가 연결 불가로 실패한다. 찾게 되면 접속 하나를 함께 쓴다."""
    _, session = world.job()
    world.environ.clear()
    with world.discovery.shared():
        for _ in range(3):
            with pytest.raises(PaseoUnavailable) as exc:
                world.paseo.snapshot(session)
            assert exc.value.code == "not_configured"
        assert world.sockets() == 0
        world.locate()
        for _ in range(3):
            assert world.paseo.snapshot(session)["exists"] is True
        assert world.sockets() == 1
    assert world.daemon.wait_open(0)


def test_t6_3a_dropped_read_is_retried_once(world):
    """T-6.3a: 두 번째 읽기에서 한 번 끊기면 새 접속으로 그 읽기를 한 번 다시 해 성공한다."""
    _, session = world.job()
    with world.discovery.shared():
        world.paseo.pending_questions(session)
        world.daemon.drop_response[TIMELINE] = 1
        assert [i["text"] for i in world.paseo.timeline(session)] == ["완료"]
        world.paseo.pending_questions(session)
        assert world.sockets() == 2
    assert len(world.daemon.of_type(TIMELINE)) == 2
    assert world.daemon.wait_open(0)


def test_t6_3a_archived_of_is_retried_too(world):
    """T-6.3a: 대상별 실패를 스스로 삼키는 archived_of도 끊김이면 다시 읽는다."""
    _, session = world.job()
    target = ("session", session)
    world.daemon.drop_response["fetch_agent_request"] = 1
    with world.discovery.shared():
        assert world.paseo.archived_of([target]) == {target: False}
    assert world.sockets() == 2


def test_t6_3a_second_drop_uses_up_attempts(world):
    """T-6.3a: 다시 한 읽기도 끊기면 실패하고, 그 뒤 읽기는 접속 없이 바로 연결 불가다."""
    _, session = world.job()
    world.daemon.drop_response[TIMELINE] = 2
    with world.discovery.shared():
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.timeline(session)
        assert (exc.value.code, exc.value.phase) == ("unavailable", None)
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.pending_questions(session)
        assert (exc.value.code, exc.value.phase) == ("unavailable", "connect")
        assert world.sockets() == 2
    assert world.daemon.types() == [TIMELINE] * 2


def test_t6_3a_failed_reconnect_counts_as_attempt(world):
    """T-6.3a: 끊긴 뒤의 재접속이 실패해도 시도로 센다. 이미 보낸 읽기이므로 phase는 connect가 아니다."""
    _, session = world.job()
    with world.discovery.shared():
        world.paseo.pending_questions(session)
        world.daemon.drop_response[TIMELINE] = 1
        world.daemon.refuse = True
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.timeline(session)
        assert (exc.value.code, exc.value.phase) == ("unavailable", None)
        world.daemon.refuse = False
        with pytest.raises(PaseoUnavailable):
            world.paseo.pending_questions(session)
        assert world.sockets() == 2


def test_t6_3b_timed_out_read_is_not_retried(world):
    """T-6.3b: 답이 없는 읽기는 한 번만 보낸다. 늦게 온 그 답은 다음 읽기에 섞이지 않는다."""
    _, session = world.job("옛 답")
    world.daemon.hold_response[TIMELINE] = 1
    with world.discovery.shared():
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.timeline(session)
        assert exc.value.code == "timeout"
        assert len(world.daemon.of_type(TIMELINE)) == 1
        world.daemon.timelines[session] = _answer("새 답")
        world.daemon.release.set()                     # 이제야 옛 요청에 답한다
        assert [i["text"] for i in world.paseo.timeline(session)] == ["새 답"]
        assert world.sockets() == 2
    assert world.daemon.wait_open(0)


def test_t6_3c_rejected_read_keeps_connection(world):
    """T-6.3c: 데몬이 읽기를 거절해도 접속은 그대로 쓴다."""
    _, session = world.job()
    world.daemon.plugin_errors["workflow.status"] = "Request failed: boom"
    with world.discovery.shared():
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.flow_state(session)
        assert exc.value.code == "rejected"
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.timeline("00000000-0000-4000-8000-000000000000")
        assert exc.value.code == "not_found"
        assert world.paseo.snapshot(session)["exists"] is True
        assert world.sockets() == 1
    assert len(world.daemon.of_type(FLOW)) == 1


def test_malformed_read_drops_connection_without_retry(world):
    """design 6절 오류 표: 형식 오류는 접속을 버리지만 그 읽기를 다시 하지 않는다."""
    workspace, session = world.job()
    world.daemon._h_fetch_agents_request = lambda m: ("fetch_agents_response", {"entries": None})
    with world.discovery.shared():
        assert world.paseo.tabs(workspace) is None
        assert world.sockets() == 1 and len(world.daemon.of_type("fetch_agents_request")) == 1
        assert world.paseo.snapshot(session)["exists"] is True
        assert world.sockets() == 2


# ---- 쓰기 ----
def test_t6_4a_writes_connect_separately(world):
    """T-6.4a: 문맥 안의 쓰기는 각각 따로 접속하고 공유 접속은 살아 있다."""
    workspace, session = world.job()
    native = dict(cwd="/w", title="작업", model=None, reasoning=None, prompt="시작", message_id="hejo-m")
    writes = [
        lambda p: p.send(session, "계속", message_id="hejo-1"),
        lambda p: p.ensure_session("r1", cwd="/w", title="작업", model=None, reasoning=None,
                                   guest_tool={"command": "/usr/bin/true", "args": [], "env": {}}),
        lambda p: p.ensure_workspace_session("r2", **native),
        lambda p: p.ensure_tab("r3", workspace=workspace, **native),
        lambda p: p.interrupt(session),
        lambda p: p.compact(session, message_id="hejo-2"),
        lambda p: p.flow_invoke("workflow.control", {}),
        lambda p: p.archive(("session", session)),
        lambda p: p.unarchive(("session", session)),
    ]
    with world.discovery.shared():
        world.paseo.snapshot(session)
        for n, write in enumerate(writes, start=1):
            write(world.paseo)
            assert world.daemon.wait_open(1)           # 쓰기 접속은 닫히고 공유 접속만 남는다
            assert world.sockets() == 1 + n
            assert world.paseo.snapshot(session)["exists"] is True
            assert world.sockets() == 1 + n
    assert world.daemon.wait_open(0)


def test_t6_4a_answer_check_connects_separately(world):
    """T-6.4a: 답을 보낸 뒤의 대기 확인도 쓰기에 딸린 것이라 공유 접속을 쓰지 않는다."""
    _, session = world.job()
    world.daemon.add_permission(session, {"id": "p1", "kind": "tool", "name": "Bash"})
    world.daemon.silent_permission_resolved = True
    with world.discovery.shared():
        assert [q["id"] for q in world.paseo.pending_questions(session)] == ["p1"]
        world.paseo.answer_question(session, "p1", action_id="accept")
        assert world.sockets() == 3                    # 공유 1, 답 1, 확인 1
        assert world.paseo.pending_questions(session) == []
        assert world.sockets() == 3


def test_t6_4b_dropped_write_is_not_resent(world):
    """T-6.4b: 쓰기를 받은 뒤 끊겨도 다시 보내지 않는다. 접속부터 거절되면 phase가 connect다."""
    _, session = world.job()
    with world.discovery.shared():
        world.paseo.snapshot(session)
        world.daemon.drop_response[SEND] = 1
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.send(session, "계속", message_id="hejo-1")
        assert (exc.value.code, exc.value.phase) == ("unavailable", None)
        assert len(world.daemon.of_type(SEND)) == 1 and world.sockets() == 2

        world.daemon.refuse = True
        with pytest.raises(PaseoUnavailable) as exc:
            world.paseo.send(session, "계속", message_id="hejo-2")
        assert (exc.value.code, exc.value.phase) == ("unavailable", "connect")
        assert len(world.daemon.of_type(SEND)) == 1 and world.sockets() == 3

        assert world.paseo.snapshot(session)["exists"] is True      # 공유 접속은 그대로다
        assert world.sockets() == 3


# ---- 스레드·겹침·닫기 ----
def test_t6_4c_each_thread_has_its_own_connection(world):
    """T-6.4c: 동시에 연 두 스레드는 접속을 하나씩 쓰고, 문맥이 없는 스레드에는 영향이 없다."""
    _, session = world.job()
    inside, leave = threading.Barrier(3, timeout=10), threading.Event()
    errors = []

    def work():
        try:
            with world.discovery.shared():
                world.paseo.snapshot(session)
                inside.wait()
                assert leave.wait(10)
                world.paseo.snapshot(session)
        except BaseException as exc:
            errors.append(exc)

    threads = [threading.Thread(target=work) for _ in range(2)]
    for t in threads:
        t.start()
    inside.wait()
    assert world.daemon.wait_open(2)
    assert world.sockets() == 2
    world.paseo.snapshot(session)
    world.paseo.snapshot(session)
    assert world.sockets() == 4                        # 이 스레드는 문맥 밖이라 호출마다 접속한다
    leave.set()
    for t in threads:
        t.join(10)
    assert errors == [] and world.sockets() == 4
    assert world.daemon.wait_open(0)


def test_t6_4c_nested_context_uses_outer(world):
    """T-6.4c: 겹쳐 열면 바깥 문맥의 접속을 쓰고, 안쪽이 끝나도 닫지 않는다."""
    _, session = world.job()
    with world.discovery.shared():
        with world.discovery.shared():
            world.paseo.snapshot(session)
        world.paseo.snapshot(session)
        with world.paseo.shared():
            world.paseo.snapshot(session)
        world.paseo.snapshot(session)
        assert world.sockets() == 1
    assert world.daemon.wait_open(0)


def test_t6_4c_connection_is_closed_on_error(world):
    """T-6.4c: 예외로 나가도 닫고, 그 뒤 읽기는 문맥 밖의 읽기다."""
    _, session = world.job()
    with pytest.raises(RuntimeError):
        with world.discovery.shared():
            world.paseo.snapshot(session)
            raise RuntimeError("stop")
    assert world.daemon.wait_open(0)
    world.paseo.snapshot(session)
    world.paseo.snapshot(session)
    assert world.sockets() == 3
    assert world.daemon.wait_open(0)


# ---- 탭 전체 읽기 ----
def test_t2_3e_archived_key_only_in_full_read(world):
    """T-2.3e(CONN): 전체 읽기에만 archived가 실리고 다른 값과 기본 읽기의 모양은 그대로다."""
    workspace = world.daemon.add_workspace()
    opened = world.daemon.add_agent(workspace=workspace, title="열림")
    stored = world.daemon.add_agent(workspace=workspace, title="보관", status="running", archived=True)
    world.daemon.add_permission(stored, {"id": "p1", "kind": "tool", "name": "Bash"})
    basic = world.paseo.tabs(workspace)
    keys = {"id", "title", "state", "pending", "created_at"}
    assert [t["id"] for t in basic] == [opened] and set(basic[0]) == keys
    full = world.paseo.tabs(workspace, include_archived=True)
    assert [(t["id"], t["state"], t["pending"], t["archived"]) for t in full] == [
        (opened, "waiting", 0, False), (stored, "running", 1, True)]
    assert all(set(t) == keys | {"archived"} for t in full)
