"""시험용 저장소 시드. 계약 예시가 요구하는 '앞 상태'를 같은 id로 DB에 직접 만든다(공개 API로는 임의의 id를 못 정한다).

`Seeder`는 서비스를 거치지 않고 행을 넣고, 마지막에 `baseline()`으로 '마지막으로 알린 상태'를 지금 사실에 맞춰 이벤트 없이 고정한다.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

from hejo_app.runtime import Runtime

T0 = "2026-01-01T00:00:00Z"
CUSTOMER_CONNECTED_AT = "2026-01-01T00:10:00Z"  # 계약 예시(customer-channel-put-ok·projects-get-customer-channel)의 `connected_at`
EXAMPLES = Path(__file__).resolve().parents[2] / "docs" / "api-examples"


class Seeder:
    def __init__(self, runtime: Runtime):
        self.rt = runtime
        self.store = runtime.store

    # -- 기본 행 ------------------------------------------------------------------------------------------------
    def project(self, project_id: str, name: str, *, lead: str | None = None, next_flight_no: int = 1,
                members: list[tuple[str, str, str | None]] = (), created_at: str = T0, workspace: str | None = None,
                customer_channel: dict | None = None, customer_connected_at: str | None = None) -> None:
        if workspace is not None:
            os.makedirs(workspace, exist_ok=True)
        self.store.run(
            "INSERT INTO projects(id, name, description, lead_profile, next_flight_no, workspace_path, customer_channel, customer_connected_at, "
            "created_at, updated_at) VALUES (?, ?, '', ?, ?, ?, ?, ?, ?, ?)",
            (project_id, name, lead, next_flight_no, workspace,
             json.dumps(customer_channel, ensure_ascii=False) if customer_channel else None,
             (customer_connected_at or CUSTOMER_CONNECTED_AT) if customer_channel else None, created_at, created_at),
        )
        for profile, display, role in members:
            self.store.run(
                "INSERT INTO project_members(project_id, profile, display_name, role, joined_at) VALUES (?, ?, ?, ?, ?)",
                (project_id, profile, display, role, created_at),
            )

    def topic(self, topic_id: str, project_id: str, flight_no: int, title: str, *, archived: bool = False,
              last_message_at: str | None = None, origin: dict | None = None) -> None:
        self.store.run(
            "INSERT INTO topics(id, project_id, flight_no, title, archived, created_at, updated_at, last_message_at, origin, origin_session_id) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (topic_id, project_id, flight_no, title, int(archived), T0, T0, last_message_at,
             json.dumps(origin, ensure_ascii=False) if origin else None, origin["hermes_session_id"] if origin else None),
        )

    def session(self, session_id: str, topic_id: str, profile: str, *, hermes_session_id: str | None = None,
                last_seen_seq: int = 0, used: int | None = None, limit: int | None = None, percent: int | None = None,
                context_updated_at: str | None = None, cwd: str | None = None) -> None:
        self.store.run(
            "INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, last_seen_seq, context_used, context_limit, "
            "context_percent, context_updated_at, cwd, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (session_id, topic_id, profile, hermes_session_id, last_seen_seq, used, limit, percent, context_updated_at, cwd, T0),
        )

    def user_message(self, message_id: str, topic_id: str, seq: int, text: str, recipients: list[str], *, created_at: str = T0) -> None:
        self.store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at, completed_at, written_by) "
            "VALUES (?, ?, ?, 'user', ?, 'completed', ?, ?, ?, 'user')",
            (message_id, topic_id, seq, text, json.dumps(recipients), created_at, created_at),
        )

    def agent_message(self, message_id: str, topic_id: str, seq: int, profile: str, delivery_id: str | None, text: str, *,
                      state: str = "completed", cleared: bool = False, created_at: str = T0, card: dict | None = None,
                      hermes_message_uid: str | None = None) -> None:
        done = state in ("completed", "failed", "cancelled")
        with self.store.txn():
            ordinal = self.store.next_ord() if state == "completed" else None
            self.store.run(
                "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, cleared, "
                "created_at, completed_at, completed_ord, card, hermes_message_uid) VALUES (?, ?, ?, 'agent', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (message_id, topic_id, seq, profile, delivery_id, text, state, int(cleared), created_at, created_at if done else None, ordinal,
                 json.dumps(card, ensure_ascii=False) if card else None, hermes_message_uid),
            )

    def delivery(self, delivery_id: str, message_id: str, topic_id: str, project_id: str, profile: str, session_id: str,
                 state: str, reply_message_id: str | None = None, *, error_code: str | None = None) -> None:
        finished = state in ("done", "failed")
        with self.store.txn():
            ordinal = self.store.next_ord() if finished else None
            self.store.run(
                "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, reply_message_id, "
                "error_code, error_message, created_at, finished_at, finished_ord) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (delivery_id, message_id, topic_id, project_id, profile, session_id, state, reply_message_id, error_code,
                 "시드" if error_code else None, T0, T0 if finished else None, ordinal),
            )

    def pending_approval(self, pending_id: str, project_id: str, topic_id: str, delivery_id: str, profile: str, *,
                         created_at: str, state: str = "pending", resolved_by: str | None = None, resolved_at: str | None = None,
                         request_id: str = "req_example_1", pattern_key: str = "terminal:rm") -> None:
        payload = {"tool_name": "terminal", "command": "rm -rf ./build", "description": "빌드 폴더를 지우는 명령",
                   "pattern_key": pattern_key, "offers": ["once", "session", "always", "deny"]}
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, resolution, "
            "resolved_by, created_at, resolved_at) VALUES (?, 'approval', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (pending_id, project_id, topic_id, delivery_id, profile, request_id, json.dumps(payload), state,
             json.dumps({"choice": "deny"}) if state == "resolved" else None, resolved_by, created_at, resolved_at),
        )

    def pending_question(self, pending_id: str, project_id: str, topic_id: str, delivery_id: str, profile: str, *,
                         created_at: str, request_id: str = "srv_example_2") -> None:
        payload = {"questions": [{"qid": "q1", "question": "지출 분류를 어떤 단위로 나눌까요?", "choices": ["월별", "카테고리별"], "multi_select": False}]}
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, created_at) "
            "VALUES (?, 'question', ?, ?, ?, ?, ?, ?, 'pending', ?)",
            (pending_id, project_id, topic_id, delivery_id, profile, request_id, json.dumps(payload), created_at),
        )

    def settings(self, topic_id: str, profile: str, *, provider: str | None, model_id: str | None, reasoning: str | None,
                 permission: str = "Ask", updated_at: str = "2026-01-01T00:05:00Z") -> None:
        self.store.run(
            "INSERT INTO agent_settings(topic_id, profile, model_provider, model_id, reasoning, permission, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (topic_id, profile, provider, model_id, reasoning, permission, updated_at),
        )

    def attachment(self, attachment_id: str, topic_id: str, name: str, mime: str, data: bytes = b"\x89PNG\r\n\x1a\n") -> None:
        """첨부 행과 파일(권한 600)을 만든다."""
        import os
        from hejo_app.attachments import attachments_dir

        directory = attachments_dir(self.store)
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / attachment_id
        path.write_bytes(data)
        os.chmod(path, 0o600)
        self.store.run(
            "INSERT INTO attachments(id, topic_id, name, mime, size, kind, path, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (attachment_id, topic_id, name, mime, len(data), "image" if mime.startswith("image/") else "file", str(path), T0),
        )

    def activity(self, activity_id: str, message_id: str, kind: str, name: str, context: str | None, *,
                 started_at: str, ended_at: str | None, state: str = "done") -> None:
        self.store.run(
            "INSERT INTO message_activities(id, message_id, kind, name, label, context, state, started_at, ended_at) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (activity_id, message_id, kind, name, name, context, state, started_at, ended_at),
        )

    def events(self, first: int, last: int) -> None:
        """보관된 이벤트 표를 first..last 번호로 채우고 카운터를 맞춘다."""
        for seq in range(first, last + 1):
            self.store.run(
                "INSERT INTO events(seq, type, data, created_at) VALUES (?, 'agent.status', ?, ?)",
                (seq, json.dumps({"project_id": "p", "profile": "x", "status": "STANDBY", "previous": "STANDBY", "topic_id": None}), T0),
            )
        self.rt.bus.resync()

    def set_epoch(self, epoch: str) -> None:
        self.store.run("UPDATE meta SET value = ? WHERE key = 'db_epoch'", (epoch,))

    def baseline(self) -> None:
        """'마지막으로 알린 상태'를 지금 사실에 맞춰 이벤트 없이 고정한다."""
        for row in self.store.all("SELECT id FROM topics"):
            self.rt.announcer.baseline_topic(row["id"])
        for row in self.store.all("SELECT project_id, profile FROM project_members"):
            self.rt.announcer.baseline_agent(row["project_id"], row["profile"])


TEAM = [("mira", "Mira", "writer"), ("nova", "Nova", "researcher"), ("atlas", "Atlas", "developer")]


def contract_world(seed: Seeder, *, proj4: str = "list") -> None:
    """계약 예시(`docs/api-examples/plugin/`)가 앞 상태로 요구하는 id·관계를 한꺼번에 만든다.

    - proj_example_1: 담당 atlas, 멤버 mira·nova·atlas. topic_example_1(HJ108, 허락 대기), topic_example_2(HJ107), topic_example_5(메시지 6개).
    - proj_example_2: 멤버 nova, 담당 없음. topic_example_3(HJ003, 질문 대기).
    - proj_example_3: 멤버 mira·nova, 담당 mira, 주제 없음.
    - proj_example_4: 멤버 nova, 담당 nova. `proj4="list"`면 주제 1001·1000·999·998, `"hj1000"`이면 주제 없이 다음 편명이 1000.
    """
    home = os.path.realpath(os.path.expanduser("~"))  # 시험에서는 임시 HOME
    for name in ("Documents/blog", "Documents/landing", "Documents/portfolio", "Docker"):  # 작업 폴더·자동완성 예시가 쓰는 폴더
        os.makedirs(os.path.join(home, name), exist_ok=True)

    def ws(name: str) -> str:
        return os.path.join(home, "HEJO", name)

    seed.project("proj_example_1", "랜딩 페이지", lead="atlas", next_flight_no=109, members=TEAM, workspace=ws("랜딩 페이지"))
    seed.project("proj_example_2", "가계부 자동화", members=[("nova", "Nova", "researcher")], next_flight_no=4, workspace=ws("가계부 자동화"))
    seed.project("proj_example_3", "블로그 연재", lead="mira", members=[("mira", "Mira", "writer"), ("nova", "Nova", "researcher")],
                 workspace=ws("블로그 연재"))
    if proj4 == "list":
        seed.project("proj_example_4", "대형 프로젝트", lead="nova", next_flight_no=1002, members=[("nova", "Nova", "researcher")],
                     workspace=ws("대형 프로젝트"))
    else:
        seed.project("proj_example_4", "대형 프로젝트", lead="nova", next_flight_no=1000, members=[("nova", "Nova", "researcher")],
                     workspace=ws("대형 프로젝트"))

    # topic_example_1 (HJ108): mira·atlas 세션, atlas가 마지막으로 답을 끝냄, atlas의 진행 중 전달 + 허락 대기
    seed.topic("topic_example_1", "proj_example_1", 108, "프리뷰 페이지 띄우기", last_message_at="2026-01-01T00:10:00Z")
    seed.session("tsess_example_1", "topic_example_1", "mira", hermes_session_id="sess_example_mira")
    seed.session("tsess_example_2", "topic_example_1", "atlas", hermes_session_id="sess_example_atlas",
                 used=12840, limit=200000, percent=6, context_updated_at="2026-01-01T00:05:00Z")
    seed.user_message("msg_example_1", "topic_example_1", 1, "@mira @atlas 페이지 시안을 만들어줘", ["mira", "atlas"])
    seed.agent_message("msg_example_2", "topic_example_1", 2, "mira", "dlv_example_1", "시안을 만들었어요.")
    seed.agent_message("msg_example_3", "topic_example_1", 3, "atlas", "dlv_example_2", "시안을 코드로 옮겼습니다.")
    seed.delivery("dlv_example_1", "msg_example_1", "topic_example_1", "proj_example_1", "mira", "tsess_example_1", "done", "msg_example_2")
    seed.delivery("dlv_example_2", "msg_example_1", "topic_example_1", "proj_example_1", "atlas", "tsess_example_2", "done", "msg_example_3")
    seed.user_message("msg_example_4", "topic_example_1", 4, "@atlas 프리뷰를 띄워줘", ["atlas"])
    seed.agent_message("msg_example_6", "topic_example_1", 5, "atlas", "dlv_example_4", "", state="streaming")
    seed.delivery("dlv_example_4", "msg_example_4", "topic_example_1", "proj_example_1", "atlas", "tsess_example_2", "running", "msg_example_6")
    seed.pending_approval("pnd_example_1", "proj_example_1", "topic_example_1", "dlv_example_4", "atlas", created_at="2026-01-01T00:05:00Z")
    seed.pending_approval("pnd_example_3", "proj_example_1", "topic_example_1", "dlv_example_4", "atlas", created_at="2026-01-01T00:12:00Z",
                          state="resolved", resolved_by="user", resolved_at="2026-01-01T00:15:00Z", request_id="req_example_0")
    seed.settings("topic_example_1", "atlas", provider="example-provider", model_id="model-example-1", reasoning="High")

    # topic_example_2 (HJ107): mira 세션만, 끝낸 답 없음(취소된 답) → default_recipient는 담당에 따라 달라진다
    seed.topic("topic_example_2", "proj_example_1", 107, "헤드라인 후보 5개", last_message_at="2026-01-01T00:10:00Z")
    seed.session("tsess_example_3", "topic_example_2", "mira", hermes_session_id="sess_example_mira2")
    seed.user_message("msg_example_21", "topic_example_2", 1, "@mira 헤드라인 후보를 뽑아줘", ["mira"])
    seed.agent_message("msg_example_22", "topic_example_2", 2, "mira", "dlv_example_21", "", state="cancelled")
    seed.delivery("dlv_example_21", "msg_example_21", "topic_example_2", "proj_example_1", "mira", "tsess_example_3", "failed",
                  "msg_example_22", error_code="interrupted")

    # topic_example_5: 메시지 6개(마지막 3개: 사용자 → mira 답 → atlas 답(허락받음))
    seed.topic("topic_example_5", "proj_example_1", 106, "경쟁 사이트 분석", last_message_at="2026-01-01T00:05:00Z")
    seed.session("tsess_example_5a", "topic_example_5", "mira", hermes_session_id="sess_example_mira5")
    seed.session("tsess_example_5b", "topic_example_5", "atlas", hermes_session_id="sess_example_atlas5")
    seed.user_message("msg_example_51", "topic_example_5", 1, "시작하자", ["mira"])
    seed.agent_message("msg_example_52", "topic_example_5", 2, "mira", "dlv_example_51", "좋아요.")
    seed.delivery("dlv_example_51", "msg_example_51", "topic_example_5", "proj_example_1", "mira", "tsess_example_5a", "done", "msg_example_52")
    seed.user_message("msg_example_53", "topic_example_5", 3, "자료 모아줘", ["mira"])
    seed.user_message("msg_example_11", "topic_example_5", 4, "@mira @atlas 경쟁 사이트 레이아웃을 정리해줘", ["mira", "atlas"])
    seed.agent_message("msg_example_12", "topic_example_5", 5, "mira", "dlv_example_11", "경쟁 사이트 세 곳의 레이아웃을 표로 정리했어요.")
    seed.agent_message("msg_example_13", "topic_example_5", 6, "atlas", "dlv_example_12", "화면 캡처를 저장하고 비교했습니다.", cleared=True)
    seed.delivery("dlv_example_11", "msg_example_11", "topic_example_5", "proj_example_1", "mira", "tsess_example_5a", "done", "msg_example_12")
    seed.delivery("dlv_example_12", "msg_example_11", "topic_example_5", "proj_example_1", "atlas", "tsess_example_5b", "done", "msg_example_13")
    seed.activity("act_example_3", "msg_example_13", "tool", "web_search", "경쟁 사이트 화면 캡처 방법",
                  started_at="2026-01-01T00:01:00Z", ended_at="2026-01-01T00:02:00Z")
    seed.activity("act_example_4", "msg_example_13", "skill", "skill_view", "screenshot-compare",
                  started_at="2026-01-01T00:03:00Z", ended_at="2026-01-01T00:04:00Z")

    # 첨부(topic_example_1): att_example_1(이미지)·att_example_2(파일)·att_example_11..21(이미지 11개)
    seed.attachment("att_example_1", "topic_example_1", "screenshot.png", "image/png")
    seed.attachment("att_example_2", "topic_example_1", "report.pdf", "application/pdf", b"%PDF-1.4 example")
    for n in range(11, 22):
        seed.attachment(f"att_example_{n}", "topic_example_1", f"image{n}.png", "image/png")

    # topic_example_3 (HJ003, proj_example_2): nova의 질문 대기. 끝낸 답도 담당도 없어 받는 직원이 없다.
    seed.topic("topic_example_3", "proj_example_2", 3, "지출 분류", last_message_at="2026-01-01T00:10:00Z")
    seed.session("tsess_example_6", "topic_example_3", "nova", hermes_session_id="sess_example_nova")
    seed.user_message("msg_example_31", "topic_example_3", 1, "@nova 지출을 분류해줘", ["nova"])
    seed.agent_message("msg_example_32", "topic_example_3", 2, "nova", "dlv_example_6", "", state="streaming")
    seed.delivery("dlv_example_6", "msg_example_31", "topic_example_3", "proj_example_2", "nova", "tsess_example_6", "running", "msg_example_32")
    seed.pending_question("pnd_example_2", "proj_example_2", "topic_example_3", "dlv_example_6", "nova", created_at="2026-01-01T00:10:00Z")

    # proj_example_4
    if proj4 == "list":
        for n in (1001, 1000, 999, 998):
            tid = f"topic_example_{n}"
            seed.topic(tid, "proj_example_4", n, f"{n}번째 주제", last_message_at="2026-01-01T00:10:00Z")
            seed.session(f"tsess_p4_{n}", tid, "nova", hermes_session_id=f"sess_p4_{n}")
            seed.user_message(f"msg_p4_{n}_u", tid, 1, "@nova 안녕", ["nova"])
            if n == 1001:
                seed.agent_message(f"msg_p4_{n}_a", tid, 2, "nova", f"dlv_p4_{n}", "", state="streaming")
                seed.delivery(f"dlv_p4_{n}", f"msg_p4_{n}_u", tid, "proj_example_4", "nova", f"tsess_p4_{n}", "running", f"msg_p4_{n}_a")
            else:
                seed.agent_message(f"msg_p4_{n}_a", tid, 2, "nova", f"dlv_p4_{n}", "안녕하세요.")
                seed.delivery(f"dlv_p4_{n}", f"msg_p4_{n}_u", tid, "proj_example_4", "nova", f"tsess_p4_{n}", "done", f"msg_p4_{n}_a")

    customer_world(seed)

    # 이벤트 보관 구간: 보관 하한(94) 밖의 since는 만료, since a1b2-100은 정상(예시 events-since-expired·events-subscribe)
    seed.set_epoch("a1b2")
    seed.events(95, 105)
    seed.baseline()


INSTAGRAM_SESSION = "instagram_0000000000000000000000000000a001"
NAVER_SESSION = "naver_talk_0000000000000000000000000000b001"


def customer_world(seed: Seeder) -> None:
    """10단계 고객 채널 예시(`customer-channel-*`, `topics-*-customer`, `messages-list-card*`, `messages-send-customer-button`)의 앞 상태.

    - proj_example_5 "고객 문의": 멤버 mira·atlas, 담당 mira, 고객 채널 `{profile: mira, sources: [instagram, naver_talk]}`.
    - topic_example_11(HJ001, instagram, 고객 A): 메시지 5개(고객 채널 글 → 카드 → 사용자 `승인` → mira 답 → 카드). 예시 파일의 카드 보드를 그대로 쓴다.
    - topic_example_12(HJ002, naver_talk): 읽지 못한 카드 한 개(`card: null`, 본문 `카드를 읽지 못했어요`).
    """
    cards = json.loads((EXAMPLES / "plugin" / "messages-list-card.json").read_text(encoding="utf-8"))["response"]["items"]
    home = os.path.realpath(os.path.expanduser("~"))
    seed.project("proj_example_5", "고객 문의", lead="mira", next_flight_no=3,
                 members=[("mira", "Mira", "writer"), ("atlas", "Atlas", "developer")],
                 workspace=os.path.join(home, "HEJO", "고객 문의"),
                 customer_channel={"profile": "mira", "sources": ["instagram", "naver_talk"]}, customer_connected_at=CUSTOMER_CONNECTED_AT)
    ws = seed.store.scalar("SELECT workspace_path FROM projects WHERE id = 'proj_example_5'")
    seed.topic("topic_example_11", "proj_example_5", 1, "고객 A", last_message_at="2026-01-01T00:05:12Z",
               origin={"kind": "customer", "source": "instagram", "hermes_session_id": INSTAGRAM_SESSION})
    seed.session("tsess_example_11", "topic_example_11", "mira", hermes_session_id=INSTAGRAM_SESSION, cwd=ws)
    seed.agent_message("msg_example_41", "topic_example_11", 1, "mira", None, cards[0]["text"], created_at="2026-01-01T00:00:30Z",
                       hermes_message_uid="uid-example-41")
    seed.agent_message("msg_example_42", "topic_example_11", 2, "mira", None, cards[1]["text"], created_at="2026-01-01T00:01:00Z",
                       card=cards[1]["card"], hermes_message_uid="uid-example-42")
    seed.user_message("msg_example_43", "topic_example_11", 3, "승인", ["mira"], created_at="2026-01-01T00:05:00Z")
    seed.agent_message("msg_example_44", "topic_example_11", 4, "mira", "dlv_example_41", cards[3]["text"], created_at="2026-01-01T00:05:01Z")
    seed.delivery("dlv_example_41", "msg_example_43", "topic_example_11", "proj_example_5", "mira", "tsess_example_11", "done", "msg_example_44")
    seed.agent_message("msg_example_45", "topic_example_11", 5, "mira", None, cards[4]["text"], created_at="2026-01-01T00:05:12Z",
                       card=cards[4]["card"], hermes_message_uid="uid-example-45")
    seed.topic("topic_example_12", "proj_example_5", 2, "톡톡 · 고객 B", last_message_at="2026-01-01T00:12:00Z",
               origin={"kind": "customer", "source": "naver_talk", "hermes_session_id": NAVER_SESSION})
    seed.session("tsess_example_12", "topic_example_12", "mira", hermes_session_id=NAVER_SESSION, cwd=ws)
    seed.agent_message("msg_example_46", "topic_example_12", 1, "mira", None, "카드를 읽지 못했어요", created_at="2026-01-01T00:12:00Z",
                       hermes_message_uid="uid-example-46")
