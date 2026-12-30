"""hejo_app 플러그인 루트(`$HERMES_HOME/plugins/hejo_app/`로 복사되는 폴더).

백엔드 API는 `dashboard/manifest.json`의 `api` 파일(`dashboard/plugin_api.py`)이 `router`를 내놓아 마운트된다.
에이전트 쪽(Hermes 플러그인 로더가 이 파일의 `register(ctx)`를 부를 때)에는 공용 서식 스킬을 등록한다(10단계 추가 7):
`ctx.register_skill("format", …)` → 직원은 `skill_view('hejo_app:format')`으로 읽는다. 개발실 도구(hejo_studio·hejo_devroom)와
금융 총괄 도구(hejo_finance), 헤드 도구(hejo_head), 헤드 보안 입력·격리 탐색 도구(hejo_secure_input·hejo_browser), 기기 도구(hejo_device),
직원 고르기 도구(hejo_choice), 금고 잠금 요청 도구(hejo_vault_request)는
공개 문맥이 지원될 때만 등록한다.
스킬은 플러그인 폴더 안에 그대로 두고 `~/.hermes/skills`로 복사하지 않는다.
"""

from __future__ import annotations

import logging
from functools import partial
from importlib import import_module
from pathlib import Path

_log = logging.getLogger(__name__)

FORMAT_SKILL_NAME = "format"
HOOK_SECONDS = 2  # 훅(도구 관문·학습 알림)이 HEJO 본체의 답을 기다리는 상한
# HEJO 본체에 묻는 직원 도구: (모듈, 로그에 쓰는 이름). 모듈은 `TOOL_SCHEMA`와 `make_handler(ctx, home_profile, relay)`를 내놓는다.
# 도구를 더할 때는 여기에 한 줄, 본체의 `runtime.RELAYED_TOOLS`에 한 줄을 더한다. 개발팀장·금융 총괄·헤드 도구의 툴셋은
# 그 역할로 지정된 직원에게만 켠다(계약 1.9.1).
RELAYED_TOOLS = (
    ("studio", "개발실"),
    ("studio.devroom", "개발팀장"),
    ("finance_tool", "금융 총괄"),
    ("head.tool", "헤드"),
    ("device_tool", "기기"),
    ("choice_tool", "고르기"),
)
FORMAT_SKILL_DESCRIPTION = (
    "HEJO 채팅 답의 서식 규칙(제목·강조·코드·목록·인용·체크·표·색·안내 상자·멘션)과 쓰는 때. "
    "HEJO 앱 채팅 답에만 쓰고 고객에게 보내는 글·외부 전송 인자·파일 내용에는 쓰지 않는다."
)


def format_skill_path() -> Path:
    return Path(__file__).resolve().parent / "hejo_app" / "skills" / "format" / "SKILL.md"


def register(ctx) -> None:
    """공용 서식 스킬 등록. 실패(파일 없음·이름 충돌·`register_skill` 없는 구버전 등)는 경고만 남기고 시작을 막지 않는다."""
    try:
        ctx.register_skill(FORMAT_SKILL_NAME, format_skill_path(), description=FORMAT_SKILL_DESCRIPTION)
    except Exception as exc:  # noqa: BLE001 - 어떤 실패도 플러그인(대시보드 API) 시작을 막지 않는다
        _log.warning("hejo_app 서식 스킬을 등록하지 못했습니다: %s", type(exc).__name__)

    _register_learning(ctx)
    if not callable(getattr(ctx, "register_tool", None)):
        return
    for module, label in RELAYED_TOOLS:
        try:
            from .hejo_app.adapter import tool_home_profile

            tool = import_module(f"{__name__}.hejo_app.{module}")
            name = tool.TOOL_SCHEMA["name"]
            ctx.register_tool(name=name, toolset=name, schema=tool.TOOL_SCHEMA,
                              handler=tool.make_handler(ctx, tool_home_profile, partial(_ask_body, name)))
        except Exception as exc:  # noqa: BLE001 - 한 도구의 실패가 다른 도구를 막지 않는다
            _log.warning("%s 도구를 등록하지 못했습니다: %s", label, type(exc).__name__)

    try:
        from .hejo_app.adapter import process_hermes_home, tool_home_profile
        from .hejo_app.head import secure_input_ipc
        from .hejo_app.head.secure_input_tool import TOOL_SCHEMA as SECURE_SCHEMA, make_handler as make_secure_handler

        def dispatch_secure_input(profile, session, args):
            # 도구 프로세스에서는 웹 UI의 DB나 카드 저장소를 열지 않는다.
            return secure_input_ipc.request(process_hermes_home(), profile, session, args)

        # 보안 입력 도구(계약 6절 "보안 입력 카드", 75차). 툴셋은 헤드로 지정된 직원에게만 켠다. 300초까지 기다리는 동기 도구다.
        ctx.register_tool(name=SECURE_SCHEMA["name"], toolset=SECURE_SCHEMA["name"],
                          schema=SECURE_SCHEMA, handler=make_secure_handler(ctx, tool_home_profile, dispatch_secure_input))
    except Exception:
        _log.warning("hejo_secure_input failed: registration")

    try:
        from .hejo_app.head import secure_browser_ipc
        from .hejo_app.head.secure_browser_tool import TOOL_SCHEMA as BROWSER_SCHEMA, make_handler as make_browser_handler

        def dispatch_secure_browser(profile, session, args):
            return secure_browser_ipc.request(process_hermes_home(), profile, session, args)

        ctx.register_tool(name=BROWSER_SCHEMA["name"], toolset=SECURE_SCHEMA["name"], schema=BROWSER_SCHEMA,
                          handler=make_browser_handler(ctx, tool_home_profile, dispatch_secure_browser))
    except Exception:
        _log.warning("hejo_browser failed: registration")

    try:
        from .hejo_app.adapter import tool_home_profile
        from .hejo_app.head.vault_request_tool import TOOL_SCHEMA as VAULT_SCHEMA, make_handler as vault_handler

        location = Path(__file__).resolve().parent
        if location.parents[2].name == "profiles" and location.parent.name == "plugins":
            from .hejo_app.head.vault_request_tool import register_staff
            from .hejo_app.hermes_gateway import profile_home

            if (ctx.profile_name == location.parents[1].name
                    and location == profile_home(ctx.profile_name).resolve(strict=True) / "plugins" / "hejo_app"):
                register_staff(ctx)
            return

        def request_lock(profile, session, manager):
            return _ask_body(VAULT_SCHEMA["name"], profile, session, manager) == "true"

        ctx.register_tool(name=VAULT_SCHEMA["name"], toolset=VAULT_SCHEMA["name"],
                          schema=VAULT_SCHEMA, handler=vault_handler(ctx, tool_home_profile, request_lock))
    except Exception:
        _log.warning("금고 잠금 요청 도구를 등록하지 못했습니다.")

    _register_tool_guard(ctx)


def _ask_body(tool, profile, session, args, *, hook=False) -> str:
    """HEJO 본체에 묻는 길 하나. 도구와 훅은 게이트웨이 프로세스에서 돌고 본체(DB·전송)는 웹앱 프로세스에 있다.
    본체의 `runtime.RELAYED_TOOLS`에서 같은 이름의 함수가 답한다. 실패는 `errors.RelayError`다.
    훅은 도구를 부를 때마다 오므로 짧게 기다리고, 본체가 꺼져 있다는 기록을 매번 남기지 않는다."""
    from .hejo_app.adapter import process_hermes_home
    from .hejo_app.tool_relay import RelayError, request

    if hook:
        # 거절하기 전 본인에게 보이는 시간까지 기다린다. 이 물음은 헤드로 확인된 세션에서만 온다(`ResultGuard.before`).
        hold = tool == "guard" and isinstance(args, dict) and (args.get("phase"), args.get("name")) == ("before", "computer_use")
        return request(process_hermes_home(), tool, profile, session, args, timeout=6 if hold else HOOK_SECONDS)
    try:
        return request(process_hermes_home(), tool, profile, session, args)
    except RelayError as exc:
        _log.warning("%s 통로 실패: %s", tool, exc)
        raise


def _register_learning(ctx) -> None:
    try:
        register_hook = getattr(ctx, "register_hook", None)
        if not callable(register_hook):
            return
        profile = ctx.profile_name
        if not isinstance(profile, str) or not profile.strip():
            return
        from .hejo_app.adapter import tool_home_profile
    except Exception:
        _log.warning("학습 알림 등록 문맥을 확인하지 못했습니다.")
        return

    def callback(hook):
        def observe(session_id=None, **kwargs):
            try:
                session = session_id or kwargs.get("old_session_id")  # 압축 뒤에는 새 번호가 없을 수 있다
                if not session or ctx.profile_name != profile or tool_home_profile() != profile:
                    return
                # 스킬 본문이나 경로가 섞인 다른 값은 보내지 않는다.
                notice = {key: kwargs.get(key) for key in ("old_session_id", "action", "skill_name")}
                _ask_body(hook, profile, session, notice, hook=True)
            except Exception as exc:
                # 알림의 원문과 예외에는 스킬 본문이나 경로가 있을 수 있다. 본체가 꺼져 있으면 알릴 곳이 없다.
                if getattr(exc, "sent", True):
                    _log.warning("학습 알림을 처리하지 못했습니다 (%s).", hook)
        return observe

    for hook in ("post_compaction", "on_skill_lifecycle"):
        try:
            register_hook(hook, callback(hook))
        except Exception:
            _log.warning("학습 알림을 등록하지 못했습니다 (%s).", hook)


def _register_tool_guard(ctx) -> bool:
    """먼저 말 걸기의 도구 관문(계약 1.9.1절 **도구 관문**): Hermes 공개 훅 `pre_tool_call` 하나를 등록한다.
    등록에 성공한 프로필만 관문 준비 상태가 되고, 준비되지 않은 프로필의 헤드는 먼저 말을 걸지 않는다(6절 **먼저 말 걸기**의 시작 조건).
    훅을 지원하지 않거나 등록이 실패하면 건너뛰고 기존 기능은 그대로다. 콜백은 예외를 밖으로 내지 않는다(Hermes는 훅의 예외를 거부로 보지 않는다)."""
    register_hook = getattr(ctx, "register_hook", None)
    if not callable(register_hook):
        return False
    try:
        import sys
        import types

        from .hejo_app.constants import HEAD_GUARD_STATE_MODULE
        from .hejo_app.head.mac_guard import ResultGuard

        profile = ctx.profile_name
        if not (isinstance(profile, str) and profile):
            return False
        activity = _ToolActivity(profile)
        results = ResultGuard(profile, _ask_body)

        def guard(tool_name=None, args=None, task_id=None, **kwargs):
            # 웹앱과 게이트웨이가 별도 프로세스여도 사용자 조작 중인 탭에 도구를 보내지 않는다.
            if isinstance(tool_name, str) and (tool_name.startswith("browser_") or tool_name in (
                    "hejo_browser", "hejo_secure_input", "tool_call")):
                try:
                    from .hejo_app.head.browser_control import wait_for_browser

                    allowed = wait_for_browser(profile)
                except Exception:
                    allowed = False
                if not allowed:
                    return {"action": "block", "message": (
                        "사용자 조작으로 이전 요청을 중단했습니다. 같은 탭의 현재 결과부터 확인하세요. "
                        "주문·결제를 다시 시도하지 마세요.")}
            verdict = None
            session = kwargs.get("session_id")
            try:
                # 깨우기 턴인지는 HEJO 본체만 안다. 본체가 없으면 깨우기 턴도 없다(보통 턴을 막지 않는다).
                if session:
                    verdict = results.before(tool_name, session, kwargs.get("tool_call_id"), args)
            except Exception as exc:  # noqa: BLE001
                if getattr(exc, "sent", True):  # 본체가 있는데 답하지 못했다
                    _log.warning("도구 관문의 답을 받지 못했습니다 (%s).", type(exc).__name__)
                # 본체에서 헤드 전달임을 확인할 수 없으면 다른 프로필·예약 작업에도 영향을 주지 않는다.
            # 관문이 막지 않기로 한 뒤에만 AI 도구 구간을 연다(차단된 호출은 열지 않는다).
            if not (isinstance(verdict, dict) and verdict.get("action") == "block"):
                activity.enter(tool_name, kwargs)
            return verdict

        register_hook("pre_tool_call", guard)
        try:
            register_hook("transform_tool_result", results.transform)
            results.ready = True
        except Exception:
            _log.warning("도구 결과 보호 훅을 등록하지 못했습니다.")
        activity.register(register_hook, results)
        # 준비 상태는 프로세스 공용 자리에 적는다(런타임이 아직 불러와지지 않았어도 된다. `runtime._guard_profiles`와 같은 자리).
        state = sys.modules.get(HEAD_GUARD_STATE_MODULE)
        if state is None or not isinstance(getattr(state, "profiles", None), set):
            state = types.ModuleType(HEAD_GUARD_STATE_MODULE)
            state.profiles = set()
            sys.modules[HEAD_GUARD_STATE_MODULE] = state
        state.profiles.add(profile)
        return True
    except Exception as exc:  # noqa: BLE001
        _log.warning("도구 관문을 등록하지 못했습니다: %s", type(exc).__name__)
        return False


class _ToolActivity:
    """AI 브라우저 도구 구간(설계 5.5 **AI 조작 구간**)의 게이트웨이 쪽. 관문이 허용한 `browser_` 도구에서
    `head/browser_activity`의 구간을 열고, 같은 도구 호출의 `post_tool_call`·같은 세션의 `pre_api_request`·
    `pre_llm_call`·`on_session_end`·`agent_loop_stopped`에서 닫는다.

    - 종료 훅 `post_tool_call`과 `pre_api_request`가 둘 다 등록된 등록에서만 구간을 연다(하나라도 실패하면 포인터 기능 꺼짐).
    - `hejo_secure_input`·`hejo_browser`(사용자 조작·격리 브라우저)는 열지 않는다. Tool Search 다리 `tool_call`은
      Hermes가 풀어서 실제 도구 이름으로 `pre_tool_call`을 다시 부르므로 다리 자체로는 열지 않는다. 그 경우
      `post_tool_call`은 다리 이름으로 한 번만 오므로 닫을 때는 이름이 아니라 같은 (세션, 도구 호출 id)로 찾는다.
    - 콜백은 예외를 밖으로 내지 않고 늘 None을 돌려준다(`pre_llm_call`의 반환값은 대화 문맥이 된다).
    """

    def __init__(self, profile: str):
        import threading

        self.profile = profile
        self.ready = False
        self._lock = threading.Lock()
        # (세션, 도구 호출 id) → 이 호출로 연 횟수. 메모리에만 둔다.
        self._open: dict[tuple[str, str], int] = {}

    @staticmethod
    def _activity():
        from .hejo_app.head import browser_activity

        return browser_activity

    @staticmethod
    def _session(kwargs) -> str | None:
        session = kwargs.get("session_id")
        return session if isinstance(session, str) and session else None

    @staticmethod
    def _call(kwargs) -> str:
        call = kwargs.get("tool_call_id")
        return call if isinstance(call, str) else ""

    def register(self, register_hook, results) -> None:
        def finish(**kwargs):
            results.end(self._session(kwargs))
            self.end_session(**kwargs)

        closers = 0
        # `pre_api_request`는 모델을 부를 때마다 온다(`pre_llm_call`은 턴마다 한 번뿐이다). 도구가 `post_tool_call`
        # 없이 끝나도 다음 모델 호출 전에 구간이 닫힌다.
        for hook, callback in (("post_tool_call", self.after_tool), ("pre_api_request", self.end_session)):
            try:
                register_hook(hook, callback)
                closers += 1
            except Exception:  # noqa: BLE001 - 예외 문구는 남기지 않는다
                _log.warning("AI 도구 구간 훅을 등록하지 못했습니다 (%s).", hook)
        for hook, callback in (("pre_llm_call", self.end_session), ("on_session_end", finish),
                               ("agent_loop_stopped", self.stop_all)):
            try:
                register_hook(hook, callback)
            except Exception:  # noqa: BLE001
                _log.warning("AI 도구 구간 훅을 등록하지 못했습니다 (%s).", hook)
        self.ready = closers == 2

    def enter(self, tool_name, kwargs) -> None:
        try:
            if not (self.ready and isinstance(tool_name, str) and tool_name.startswith("browser_")):
                return
            session = self._session(kwargs)
            if session is None:
                return
            key = (session, self._call(kwargs))
            with self._lock:
                self._activity().enter(self.profile, session)
                self._open[key] = self._open.get(key, 0) + 1
        except Exception:  # noqa: BLE001
            _log.warning("AI 도구 구간을 열지 못했습니다.")

    def after_tool(self, **kwargs) -> None:
        try:
            session = self._session(kwargs)
            if session is None:
                return None
            with self._lock:
                count = self._open.pop((session, self._call(kwargs)), 0)
                for _ in range(count):
                    self._activity().leave(self.profile, session)
        except Exception:  # noqa: BLE001
            _log.warning("AI 도구 구간을 닫지 못했습니다.")
        return None

    def end_session(self, **kwargs) -> None:
        try:
            session = self._session(kwargs)
            if session is None:
                return None
            with self._lock:
                for key in [key for key in self._open if key[0] == session]:
                    del self._open[key]
                self._activity().leave_session(self.profile, session)
        except Exception:  # noqa: BLE001
            _log.warning("AI 도구 구간을 닫지 못했습니다.")
        return None

    def stop_all(self, **kwargs) -> None:
        # `agent_loop_stopped`에는 세션 id가 없다(session_key뿐). 이 프로필의 구간을 모두 닫는다.
        try:
            with self._lock:
                self._open.clear()
                self._activity().leave_all(self.profile)
        except Exception:  # noqa: BLE001
            _log.warning("AI 도구 구간을 닫지 못했습니다.")
        return None
