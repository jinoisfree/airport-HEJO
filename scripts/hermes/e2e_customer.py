#!/usr/bin/env python3
"""e2e-customer.sh 의 파이썬 쪽(**Hermes 파이썬**으로 돈다). 직접 부르지 않는다.

임시 `HERMES_HOME`·임시 `HOME`에서만 돈다. 실제 `hermes_state.SessionDB`와 team-kit `conduit_chat`(`ensure_session`·`append_card`)로 흑우 흉내
프로필(임시)에 고객 세션 2개(instagram·naver_talk)와 카드를 만들고, 플러그인 런타임(`hejo_app.build_runtime` + 실제 `HermesCustomerSessions`)으로 한 주기
발견·가져오기를 돌려 HEJO 주제를 단정한다. 사장의 버튼 글자는 **실제 어댑터(`GatewayAdapter`)** 가 가짜 Hermes 게이트웨이(`tui_gateway.server.dispatch`
대역)로 보내고, 그 대역이 `session.resume`·`prompt.submit` 인자(`profile`·뿌리 session id)와 사용자 턴(프로필, 세션 id, 글)을 기록한다.

실제 `~/.hermes`의 설정·.env·소유자 설정·state.db는 열지 않는다(라이브러리 소스 폴더 읽기만 `home_guard`로 허용, 그 밖의 접근은 즉시 실패).
출력에는 고객 이름·글·경로·id를 쓰지 않는다. 단정은 `통과:`/`실패:` 줄이고 하나라도 실패면 종료 코드 1.
"""

from __future__ import annotations

import argparse
import asyncio
import os
import sys
import threading
import traceback
import types
from pathlib import Path

CHECKS = {"pass": 0, "fail": 0}


def report(ok: bool, label: str) -> None:
    CHECKS["pass" if ok else "fail"] += 1
    print(("통과: " if ok else "실패: ") + label, flush=True)


def check(label: str, condition: bool) -> bool:
    report(bool(condition), label)
    return bool(condition)


class Step:
    """한 단계의 예외를 가둔다. 예외 클래스 이름과 줄 번호만 낸다(메시지에 경로·글이 있을 수 있다)."""

    def __init__(self, label: str):
        self.label = label

    def __enter__(self) -> "Step":
        return self

    def __exit__(self, exc_type, exc, tb) -> bool:
        if exc_type is None:
            return False
        if issubclass(exc_type, AssertionError) and exc.args and isinstance(exc.args[0], str) and exc.args[0].startswith("@"):
            report(False, f"{self.label}: {exc.args[0][1:]}")
        else:
            frames = traceback.extract_tb(tb)
            where = f"{Path(frames[-1].filename).name}:{frames[-1].lineno}" if frames else "?"
            report(False, f"{self.label}: 예외 {exc_type.__name__} ({where})")
        return True


def must(condition: object, what: str) -> None:
    if not condition:
        raise AssertionError("@" + what)


# -- 가짜 Hermes 게이트웨이(`tui_gateway.server.dispatch` 대역) ---------------------------------------------------------
class FakeGateway:
    """어댑터가 부르는 JSON-RPC 일부. 실제 Hermes처럼 `session.resume`은 `profile`이 있어야 그 프로필의 state.db에서 세션을 찾는다(없으면 4007).
    `prompt.submit`은 받은 글을 (프로필, 세션 id, 글)로 기록하고(사용자 턴) 어시스턴트 답 한 행을 임시 state.db에 쓴다(고객 카드 표지 없음)."""

    def __init__(self, root: Path, session_db_cls):
        self.root = root
        self.db_cls = session_db_cls
        self.requests: list[dict] = []
        self.runtime: dict[str, tuple[str, str]] = {}   # 런타임 id → (프로필, 저장 id)
        self.user_turns: list[tuple[str, str, str]] = []  # prompt.submit 으로 들어온 사용자 턴: (프로필, 그 세션 id, 글)
        self._lock = threading.Lock()
        self._next = 0

    def _db_path(self, profile: str) -> Path:
        return self.root / "profiles" / profile / "state.db"

    def dispatch(self, req: dict, transport):
        with self._lock:
            self.requests.append(req)
        method, params, rid = req["method"], req.get("params") or {}, req["id"]

        def ok(result: dict) -> dict:
            return {"jsonrpc": "2.0", "id": rid, "result": result}

        def err(code: int, message: str) -> dict:
            return {"jsonrpc": "2.0", "id": rid, "error": {"code": code, "message": message}}

        if method == "client.capabilities":
            return ok({})
        if method == "session.resume":
            profile, stored = params.get("profile"), params.get("session_id")
            if not profile or not stored:
                return err(4007, "session not found")
            path = self._db_path(profile)
            if not path.is_file():
                return err(4007, "session not found")
            with self.db_cls(path, read_only=True) as db:
                if db.get_session(stored) is None:
                    return err(4007, "session not found")
                tip = db.get_compression_tip(stored) or stored
            with self._lock:
                self._next += 1
                runtime_id = f"rt_{self._next}"
                self.runtime[runtime_id] = (profile, stored)
            return ok({"session_id": runtime_id, "resumed": tip, "session_key": tip})
        if method == "prompt.submit":
            with self._lock:
                bound = self.runtime.get(params.get("session_id", ""))
            if bound is None:
                return err(4001, "session not found")
            profile, stored = bound
            text = params.get("text", "")
            with self.db_cls(self._db_path(profile), read_only=True) as db:
                tip = db.get_compression_tip(stored) or stored
            with self._lock:
                self.user_turns.append((profile, tip, text))  # 사장의 답 = 그 고객 세션(tip)의 평범한 사용자 턴
            # 직원의 답: 고객 카드 표지(`customer_delivery_id`)가 없는 어시스턴트 행. (사용자 행은 쓰지 않는다: `SessionDB`가 user 행을 읽으면 Hermes 에이전트
            # 모듈 부트스트랩이 따라와 이 별개 프로세스에서 실제 홈을 열려 한다. 실제 Hermes 프로세스 안에서는 일어나지 않는 일이다.)
            with self.db_cls(self._db_path(profile)) as db:
                db.append_message(tip, "assistant", "처리했어요.")

            def push() -> None:
                for kind, payload in (("message.start", {}), ("message.complete", {"text": "처리했어요.", "status": "complete"})):
                    transport.write({"jsonrpc": "2.0", "method": "event",
                                     "params": {"type": kind, "session_id": params["session_id"], "payload": payload}})

            threading.Thread(target=push, daemon=True).start()
            return ok({"status": "streaming"})
        return err(-32601, "unknown")

    def calls(self, method: str) -> list[dict]:
        with self._lock:
            return [r for r in self.requests if r["method"] == method]


def install_fake_gateway(gateway: FakeGateway) -> None:
    server = types.ModuleType("tui_gateway.server")
    server.dispatch = gateway.dispatch  # type: ignore[attr-defined]
    package = types.ModuleType("tui_gateway")
    package.server = server  # type: ignore[attr-defined]
    sys.modules["tui_gateway"] = package
    sys.modules["tui_gateway.server"] = server


# -- 본 시험 ----------------------------------------------------------------------------------------------------------
async def scenario(args: argparse.Namespace, root: Path, work: Path, hermes_state, conduit_chat) -> None:
    from hejo_app.adapter import GatewayAdapter, HermesCustomerSessions
    from hejo_app.runtime import build_runtime
    from fake_hermes import FakeHermes

    profile = args.profile
    profile_home = root / "profiles" / profile
    SessionDB = hermes_state.SessionDB

    # 1) 설정: customer-channel.sh enable 이 쓴 두 파일을 team-kit 의 실제 읽기 구현이 같은 값으로 읽는다
    with Step("설정 읽기"):
        must(conduit_chat.destination(profile_home) == "conduit", "customer_chat.delivery 가 conduit 이 아니다")
        name, folder = conduit_chat.project_settings(profile_home)
        must(name == args.project and folder == work.resolve(), "소유자 설정의 프로젝트·폴더가 쓴 값과 다르다")
        report(True, "team-kit 이 customer_chat.delivery=conduit 와 소유자 설정의 프로젝트·폴더를 쓴 값 그대로 읽음")
    cwd = conduit_chat.project_settings(profile_home)[1]

    # 2) 고객 세션 2개(실제 SessionDB) + 카드(실제 append_card)
    sessions: dict[str, str] = {}
    cards: dict[str, dict] = {}
    with Step("고객 세션·카드 만들기"):
        sessions["instagram"] = conduit_chat.ensure_session(profile_home, key="e2e-customer-a", title="고객 A", cwd=cwd, source="instagram")
        sessions["naver_talk"] = conduit_chat.ensure_session(profile_home, key="e2e-customer-b", title="톡톡 고객 B", cwd=cwd, source="naver_talk")
        must(sessions["instagram"].startswith("instagram_") and sessions["naver_talk"].startswith("naver_talk_"), "세션 id 모양")
        for source, kind in (("instagram", "waiting"), ("naver_talk", "decision")):
            board = conduit_chat.customer_card(
                kind, "고객 문의", customer="질문입니다", reply="안내 초안입니다.", basis="안내 문서")
            cards[source] = board
            uid = conduit_chat.append_card(profile_home, sessions[source], board["cards"], next=board["next"],
                                           markdown=board["markdown"], client_id=f"e2e-card-{source}")
            must(isinstance(uid, str) and uid, "append_card 가 메시지 uid 를 돌려주지 않았다")
        with SessionDB(profile_home / "state.db", read_only=True) as db:
            rows = {s: db.get_session(sid) for s, sid in sessions.items()}
        must(all(rows.values()), "세션이 state.db 에 없다")
        must(all(os.path.realpath(r["cwd"]) == str(cwd) for r in rows.values()), "고객 세션 cwd 가 프로젝트 작업 폴더가 아니다")
        report(True, "임시 state.db 에 고객 세션 2개(instagram·naver_talk, cwd=프로젝트 작업 폴더)와 카드 붙이기")
    if len(sessions) != 2 or not cards:
        return

    # 3) 플러그인 런타임: 실제 어댑터(러너) + 가짜 관리자 + 실제 HermesCustomerSessions(임시 홈의 프로필 state.db)
    fake_admin = FakeHermes()
    fake_admin.add_profile(profile, "Black Cow", "assistant")
    gateway = FakeGateway(root, SessionDB)
    install_fake_gateway(gateway)
    reader = HermesCustomerSessions()

    class E2eRunner(GatewayAdapter):
        """세션·턴 메서드는 **실제 어댑터** 그대로. 프로필·모델 목록처럼 Hermes 웹앱(fastapi)을 거치는 읽기만 가짜 관리자에 맡긴다."""

        def list_profiles(self):
            return fake_admin.list_profiles()

        def list_models(self, profile):
            return fake_admin.list_models(profile)

    runtime = build_runtime(root, E2eRunner(), fake_admin, customers=reader, poll=False)
    service = runtime.service
    try:
        project = await service.create_project({"name": args.project, "members": [profile], "lead": profile, "workspace_path": str(work)})
        pid = project["id"]
        service.put_customer_channel(pid, {"profile": profile, "sources": ["instagram", "naver_talk"]})

        def topics(**extra) -> list[dict]:
            return service.list_topics(pid, {"limit": "100", "include_archived": "true", **extra})["items"]

        def messages(tid: str) -> list[dict]:
            return service.list_messages(tid, {"limit": "100"})["items"]

        with Step("발견·가져오기 한 주기"):
            stats = await runtime.customers.run_once()
            must(stats.topics == 2 and stats.messages == 2 and stats.skipped == 0, "첫 주기 결과(주제 2·메시지 2·건너뜀 0)가 아니다")
            report(True, "한 주기: 새 주제 2개·카드 메시지 2개·건너뜀 0")
        listed = topics()
        by_source = {t["origin"]["source"]: t for t in listed if t.get("origin")}
        with Step("주제 origin·세션 묶임"):
            must(len(listed) == 2 and set(by_source) == {"instagram", "naver_talk"}, "HEJO 주제가 고객마다 하나씩 2개가 아니다")
            for source, sid in sessions.items():
                topic = by_source[source]
                must(topic["origin"] == {"kind": "customer", "source": source, "hermes_session_id": sid}, "origin 이 맞지 않는다")
                bound = runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic["id"], profile))
                must(bound == sid, "(주제, 직원) 세션이 고객 뿌리 세션에 묶이지 않았다")
            report(True, "HEJO 주제 2개: origin(kind=customer, source, hermes_session_id)이 맞고 (주제, 직원) 세션이 그 고객 세션에 묶임")
        with Step("카드 메시지"):
            for source in sessions:
                items = messages(by_source[source]["id"])
                must(len(items) == 1 and items[0]["author_kind"] == "agent" and items[0]["author_profile"] == profile, "직원 메시지 한 개가 아니다")
                must(items[0]["card"] == {"cards": cards[source]["cards"], "next": cards[source]["next"], "markdown": cards[source]["markdown"]},
                     "카드가 team-kit 이 붙인 보드와 같지 않다")
                must(items[0]["text"] == cards[source]["markdown"] and items[0]["state"] == "completed", "text·state")
            report(True, "카드 메시지 가져옴: 직원 메시지(card = 붙인 보드 그대로, text = markdown, completed)")
        with Step("재실행 중복 없음"):
            again = await runtime.customers.run_once()
            must(again.topics == 0 and again.messages == 0, "두 번째 주기가 새로 만들었다")
            must(len(topics()) == 2 and sum(len(messages(t["id"])) for t in topics()) == 2, "주제·메시지 개수가 달라졌다")
            report(True, "다시 돌려도 주제·메시지 중복 없음")

        # 4) 버튼 글자 전송 → 실제 어댑터 → 가짜 게이트웨이 → 그 고객 세션의 사용자 턴
        topic_a, root_a, root_b = by_source["instagram"], sessions["instagram"], sessions["naver_talk"]
        with Step("버튼 글자 전송"):
            buttons = cards["instagram"]["next"]
            must(buttons and all(isinstance(b, str) and b for b in buttons), "카드에 next 버튼이 없다")
            button = buttons[0]
            sent = service.send_message(topic_a["id"], {"text": button})
            must([d["recipient_profile"] for d in sent["deliveries"]] == [profile], "받는 직원이 연결 프로필이 아니다")
            await runtime.engine.idle()
            resumes, submits = gateway.calls("session.resume"), gateway.calls("prompt.submit")
            must(len(resumes) == 1 and resumes[0]["params"] == {"session_id": root_a, "profile": profile},
                 "session.resume 인자가 {뿌리 session id, profile} 이 아니다")
            must(len(submits) == 1 and submits[0]["params"]["text"] == button, "prompt.submit 글이 버튼 글자와 다르다")
            must(gateway.runtime[submits[0]["params"]["session_id"]] == (profile, root_a), "prompt.submit 이 그 고객 세션의 런타임 세션이 아니다")
            must(not gateway.calls("session.create"), "HEJO 가 새 Hermes 세션을 열었다")
            turns_a = [t for t in gateway.user_turns if t[:2] == (profile, root_a)]
            turns_b = [t for t in gateway.user_turns if t[:2] == (profile, root_b)]
            must(turns_a == [(profile, root_a, button)] and len(gateway.user_turns) == 1, "그 고객 세션에 버튼 글자 사용자 턴이 정확히 하나 들어가지 않았다")
            must(turns_b == [], "다른 고객 세션에 사용자 턴이 들어갔다")
            report(True, "버튼 글자가 그 고객 세션의 사용자 턴으로 들어감(resume={뿌리 id, profile}, submit 글=버튼 글자, 다른 고객 세션 0건)")
        with Step("HEJO 턴 행은 가져오지 않음"):
            before = [len(messages(t["id"])) for t in topics()]
            again = await runtime.customers.run_once()
            after = [len(messages(t["id"])) for t in topics()]
            must(again.messages == 0 and before == after, "HEJO 턴의 사용자 글·답을 고객 카드로 다시 가져왔다")
            report(True, "HEJO 턴이 남긴 사용자·어시스턴트 행(고객 카드 표지 없음)은 다시 가져오지 않음")

        # 5) 보관 후 재문의 되살림
        with Step("보관 주제는 다시 만들지 않음"):
            service.archive_topic(topic_a["id"])
            quiet = await runtime.customers.run_once()
            must(quiet.topics == 0 and quiet.revived == 0, "조용한 주기에 보관 주제가 바뀌었다")
            row = service.get_topic(topic_a["id"])
            must(row["archived"] is True and len(topics()) == 2, "보관 주제가 되살아났거나 새 주제가 생겼다")
            report(True, "보관한 주제는 새 카드가 없으면 그대로이고 새 주제도 생기지 않음")
        with Step("재문의 되살림"):
            board = conduit_chat.customer_card("sent", "고객 문의", reply="안내를 보냈습니다.")
            conduit_chat.append_card(profile_home, root_a, board["cards"], next=board["next"], markdown=board["markdown"], client_id="e2e-card-again")
            seen = runtime.bus.replay_after(0)
            last_seq = seen[-1].seq if seen else 0
            revived = await runtime.customers.run_once()
            must(revived.revived == 1 and revived.messages == 1 and revived.topics == 0, "되살림 주기 결과가 맞지 않다")
            must(service.get_topic(topic_a["id"])["archived"] is False and len(topics()) == 2, "보관이 풀리지 않았거나 새 주제가 생겼다")
            names = [e.type for e in runtime.bus.replay_after(last_seq)]
            must("topic.updated" in names and "message.created" in names, "topic.updated·message.created 이벤트가 없다")
            report(True, "보관한 주제에 고객 카드가 새로 붙으면 보관 해제 + topic.updated + message.created")
        with Step("끝 상태"):
            final = await runtime.customers.run_once()
            must(final.topics == 0 and final.messages == 0, "마지막 주기가 중복을 만들었다")
            must(len(messages(topic_a["id"])) == 4 and len(messages(by_source["naver_talk"]["id"])) == 1, "메시지 개수(카드·내 글·직원 답·새 카드)")
            report(True, "마지막 주기 중복 없음, 메시지 수 일치(instagram 4·naver_talk 1)")
    finally:
        await runtime.shutdown()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)       # 임시 HERMES_HOME(루트 홈)
    parser.add_argument("--work", required=True)       # 프로젝트·고객 채널 작업 폴더(임시 HOME 아래)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--agent-dir", required=True)
    parser.add_argument("--teamkit-lib", required=True)
    parser.add_argument("--profile", default="black-cow")
    parser.add_argument("--project", required=True)
    args = parser.parse_args()

    root, work = Path(args.root).resolve(), Path(args.work).resolve()
    home = Path(os.environ.get("HOME", "")).resolve()
    if os.environ.get("HERMES_HOME") != str(root) and Path(os.environ.get("HERMES_HOME", "")).resolve() != root:
        print("거부: HERMES_HOME 이 --root 와 다르다", file=sys.stderr)
        return 2
    if not (root.is_dir() and work.is_dir() and str(work).startswith(str(home) + os.sep)):
        print("거부: 임시 홈·작업 폴더 배치가 맞지 않다", file=sys.stderr)
        return 2
    sys.dont_write_bytecode = True
    repo = Path(args.repo).resolve()
    sys.path.insert(0, str(repo / "plugin" / "tests"))
    import home_guard  # 시험용 방어(plugin/tests): 실제 ~/.hermes 접근은 읽기 허용 폴더 밖이면 즉시 실패

    home_guard.install()
    # 읽기만 허용: Hermes 소스·team-kit 소스, 그리고 Hermes 파이썬 자체의 표준 라이브러리·사이트 패키지(실제 홈 아래에 있을 수 있다)
    allowed = {args.agent_dir, args.teamkit_lib, sys.prefix, sys.base_prefix, sys.exec_prefix, *[p for p in sys.path if p]}
    for folder in allowed:
        home_guard.allow_read_only(folder)
    for folder in (args.agent_dir, args.teamkit_lib):
        sys.path.insert(0, folder)
    sys.path.insert(0, str(repo / "plugin"))

    try:
        import hermes_state
        from hermes_team_services import conduit_chat
    except ImportError as exc:
        print(f"실패: Hermes 라이브러리를 import 하지 못했다({type(exc).__name__})", file=sys.stderr)
        return 3

    try:
        asyncio.run(scenario(args, root, work, hermes_state, conduit_chat))
    except (Exception, SystemExit) as exc:  # noqa: BLE001 - Hermes 가 import 실패를 SystemExit 으로 알리기도 한다
        report(False, f"예기치 못한 오류 {type(exc).__name__}")
    with Step("실제 ~/.hermes 접근 없음"):
        must(not home_guard.violations, f"실제 ~/.hermes 접근 시도 {len(home_guard.violations)}건")
        report(True, "실제 ~/.hermes 접근 0건(읽기 허용 소스 폴더 밖)")
    print(f"e2e-customer 단정: 통과 {CHECKS['pass']} · 실패 {CHECKS['fail']}")
    return 1 if CHECKS["fail"] else 0


if __name__ == "__main__":
    sys.exit(main())
