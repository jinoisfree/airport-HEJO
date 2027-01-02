"""check-compat.sh의 임시 게이트웨이에서 학습 동작을 관측한다."""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import re
import shutil
import sys
import time
import uuid
from pathlib import Path


YES_NO = ("yes", "no")
OPTIONAL = (*YES_NO, "none")
RESULTS = ("ok", "error")
MAX_REVIEW_TURNS = 4
MAX_EXTRA_TURNS = 12
NAME = r"[A-Za-z_][A-Za-z_0-9-]*"
NAMES = re.compile(rf"{NAME}(?:,{NAME})*")
RULES = {
    "M1": {
        **{f"{p}_created": YES_NO for p in ("fresh", "fresh_clone")},
        **{f"{p}_turn": ("complete", "failed") for p in ("fresh", "fresh_clone")},
        **{f"{p}_auth": ("match", "mismatch", "none") for p in ("fresh", "fresh_clone")},
        **{f"{p}_has_{m}": YES_NO for p in ("fresh", "fresh_clone", "control")
           for m in ("memory", "soul", "skill")},
        "fresh_config_keys": NAMES,
        **{f"{p}_{field}": NAMES for p in ("fresh", "control")
           for field in ("toolsets", "enabled", "needs_connection")},
    },
    "M2": {
        "review_started": YES_NO, "review_memory_scope": YES_NO, "review_requests": int,
        "review_skill_scope": OPTIONAL, "review_memory_tool_result": (*RESULTS, "none"),
        "review_saw_marker": OPTIONAL, "review_memory_written": YES_NO, "review_chars": int,
        "default_memory_interval": int, "default_skill_interval": int,
    },
    "M3": {
        "compaction_turns": int,
        "compaction_event": YES_NO, "compaction_kind": re.compile(NAME), "compaction_keys": NAMES,
        "compaction_session_changed": OPTIONAL, "compaction_session_known": OPTIONAL,
    },
    "M4": {
        "skill_tool_result": RESULTS,
        "skill_event": YES_NO, "skill_actions": NAMES, "skill_has_name": OPTIONAL,
        "skill_has_session": OPTIONAL, "skill_listed": YES_NO,
    },
    "M5": {
        "provider_memory_tool_result": (*RESULTS, "none"),
        "provider_initialize": YES_NO, "provider_prefetch": YES_NO, "provider_sync_turn": YES_NO,
        "provider_memory_write": YES_NO, "provider_has_session": OPTIONAL, "provider_other_homes": int,
    },
    "M6": {
        "auto_compaction": ("yes", "unobserved"),
        "auto_compaction_event": YES_NO,
        "auto_compaction_session_known": OPTIONAL,
    },
}


class ProbeFailure(Exception):
    """정해진 사유만 전달한다. 외부 예외 메시지나 모델 응답을 넣지 않는다."""


def report(probe, measure):
    rules = RULES[probe]
    values = {}
    try:
        for key, value in measure():
            if key not in rules or key in values:
                raise ProbeFailure("관측 키 오류")
            rule = rules[key]
            if rule is int:
                if key.startswith("default_"):
                    valid = type(value) is int or value == "unset"
                else:
                    valid = type(value) is int and value >= (1 if key == "compaction_turns" else 0)
            elif isinstance(rule, tuple):
                valid = value in rule
            else:
                valid = isinstance(value, str) and rule.fullmatch(value)
            if not valid:
                raise ProbeFailure("관측 값 오류")
            values[key] = value
        if values.keys() != rules.keys():
            raise ProbeFailure("관측 누락")
    except ProbeFailure as exc:
        print(f"FAIL learning {probe}: {exc}")
        return False
    except Exception as exc:
        # 후보 모듈의 오류에도 다른 탐침은 계속한다.
        reason = type(exc).__name__
        if reason not in {"ImportError", "ModuleNotFoundError", "KeyError", "TypeError",
                          "AttributeError", "FileNotFoundError", "TimeoutError", "ValueError",
                          "HermesUnavailable", "RpcError", "HermesError", "JSONDecodeError"}:
            reason = "관측 실행 오류"
        print(f"FAIL learning {probe}: {reason}")
        return False
    for key in rules:
        print(f"OBSERVED learning {key}={values[key]}")
    print(f"PASS learning {probe}", flush=True)
    return True


def yes(condition):
    return "yes" if condition else "no"


def contains(path, marker):
    return path.is_file() and marker in path.read_text(encoding="utf-8")


def model_rows(path, scenario):
    if not path.exists():
        return []
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        fields = dict(word.split("=", 1) for word in line.split() if "=" in word)
        if fields.get("scenario") == scenario:
            rows.append(fields)
    return rows


def tool_result(rows, name):
    # 후속 요청에 같은 결과가 누적된다. 재복습의 중복 생성 거절과 최초 호출을 구별한다.
    for row in rows:
        for item in row["results"].split(","):
            tool, _, result = item.partition(":")
            if tool == name:
                if result not in RESULTS:
                    raise ProbeFailure("도구 결과 불명")
                return result
    return "none"


MARKERS = {
    "memory": ("memories/MEMORY.md", "hejo-default-memory"),
    "soul": ("SOUL.md", "hejo-default-soul"),
    "skill": ("skills/hejo-default-skill/SKILL.md", "hejo-default-skill"),
}
LEARN = "hejo-learn"
PROVIDER = "hejo-provider"
AUTO = "hejo-auto"
SKILL = "hejo-probe-skill"


class Learning:
    def __init__(self, args):
        from hejo_app.adapter import GatewayRunner
        from hejo_app.hermes_admin import HermesAdminAdapter

        self.home = args.home
        self.source = args.src
        self.work = args.work
        self.log = args.model_log
        self.runner = GatewayRunner()
        self.admin = HermesAdminAdapter(self.runner.pool)
        self.session = None
        self.turns = 0
        self.skill_events = None
        self.review_rows = []

    def events(self, probe, event=None, profile=LEARN):
        path = self.home / "hejo_probe/events.jsonl"
        if not path.exists():
            return []
        rows = (json.loads(line) for line in path.read_text(encoding="utf-8").splitlines())
        return [row for row in rows if row["probe"] == probe and (event is None or row["event"] == event)
                and (probe != "hook" or row["home"] == profile)]

    def profile(self, name):
        return self.home / "profiles" / name

    def open_session(self, profile, label=None, **options):
        from hejo_app.runner import SessionRef

        key = "open-" + profile if label is None else f"open-{profile}-{label}"
        opened = self.runner.open_session(profile, idempotency_key=key, cwd=str(self.work), **options)
        return SessionRef(profile, opened.hermes_session_id)

    def turn(self, session, text):
        from hejo_app.runner import TurnRequest

        request = TurnRequest(session, uuid.uuid4().hex, text)

        async def run():
            async for event in self.runner.run_turn(request):
                if event["type"] == "completed":
                    return event["status"] == "complete"
            raise ProbeFailure("턴 종료 누락")

        return asyncio.run(asyncio.wait_for(run(), timeout=120))

    def fresh(self):
        import yaml

        for key, (relative, marker) in MARKERS.items():
            path = self.home / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("a", encoding="utf-8") as target:
                if key == "skill":
                    target.write(f"---\nname: {marker}\ndescription: Compatibility probe\n---\n")
                target.write(f"\n{marker}\n")

        # HEJO의 기본 복제와 달리 첫 요청에서는 clone_from 자체를 빼야 한다.
        result = self.runner.pool.call("default", "profiles.create", {"name": "hejo-fresh"})
        if result.get("ok") is not True or result.get("name") != "hejo-fresh":
            raise ProbeFailure("프로필 생성 미확인")
        self.admin.create_profile("hejo-fresh-clone", description=None, clone_from="hejo-fresh")
        self.admin.create_profile("hejo-control", description=None)
        profiles = {p.name for p in self.runner.list_profiles()}
        for key in ("fresh", "fresh_clone", "control"):
            name = "hejo-" + key.replace("_", "-")
            home = self.profile(name)
            if name not in profiles or not home.is_dir():
                raise ProbeFailure("프로필 누락")
            for field, (relative, marker) in MARKERS.items():
                yield f"{key}_has_{field}", yes(contains(home / relative, marker))
            if key in ("fresh", "control"):
                yield from self.toolsets(key, name)
            if key == "control":
                continue
            yield f"{key}_created", "yes"
            if key == "fresh":
                path = home / "config.yaml"
                config = yaml.safe_load(path.read_text()) if path.exists() else None
                yield "fresh_config_keys", ",".join(sorted((config or {}).keys())) or "none"
            before = len(model_rows(self.log, "learn_plain"))
            complete = self.turn(self.open_session(name), "[[learn:plain]]")
            yield f"{key}_turn", "complete" if complete else "failed"
            auth = {row["auth"] for row in model_rows(self.log, "learn_plain")[before:]}
            if len(auth) != 1:
                raise ProbeFailure("인증 관측 불명")
            yield f"{key}_auth", auth.pop()

    def toolsets(self, key, profile):
        tools = self.admin.list_toolsets(profile)
        if any(not NAMES.fullmatch(t.name) or "," in t.name for t in tools):
            raise ProbeFailure("도구 이름 형식 오류")
        yield f"{key}_toolsets", ",".join(sorted(t.name for t in tools)) or "none"
        yield f"{key}_enabled", ",".join(sorted(t.name for t in tools if t.enabled)) or "none"
        yield f"{key}_needs_connection", ",".join(sorted(t.name for t in tools if not t.configured)) or "none"

    def prepare(self, profile, *, sections=None):
        import yaml

        self.admin.create_profile(profile, description=None)
        for name in ("hejo_learning_probe", "hejo_probe_memory"):
            target = self.profile(profile) / "plugins" / name
            if not target.exists():
                shutil.copytree(self.home / "plugins" / name, target, ignore=shutil.ignore_patterns("__pycache__"))
        path = self.profile(profile) / "config.yaml"
        config = yaml.safe_load(path.read_text())
        if profile == LEARN:
            config.setdefault("memory", {})["nudge_interval"] = 1
            config.setdefault("skills", {})["creation_nudge_interval"] = 1
        elif profile == PROVIDER:
            config.setdefault("memory", {})["provider"] = "hejo_probe_memory"
            enabled = config.setdefault("plugins", {}).setdefault("enabled", [])
            if "hejo_probe_memory" not in enabled:
                enabled.append("hejo_probe_memory")
        elif profile == AUTO:
            config.setdefault("memory", {})["nudge_interval"] = 0
            config.setdefault("skills", {})["creation_nudge_interval"] = 0
        if sections is not None:
            for section, values in sections.items():
                config.setdefault(section, {}).update(values)
        path.write_text(yaml.safe_dump(config), encoding="utf-8")

    def wait_review(self, before):
        deadline = time.monotonic() + 30
        while True:
            rows = model_rows(self.log, "learn_review")[before:]
            if rows:
                # 각 도구 호출 뒤 다음 요청이 오며 마지막 요청에 종료 글로 응답한다.
                expected = 1 + sum(rows[0][key] == "yes" for key in ("skill", "memory"))
                if len(rows) >= expected:
                    return rows
            if time.monotonic() >= deadline:
                raise ProbeFailure("자동 복습 종료 미확인")
            time.sleep(0.2)

    def review(self):
        self.prepare(LEARN)
        self.session = self.open_session(LEARN)
        hooks = len(self.events("hook", "pre_background_review"))
        skills = len(self.events("hook", "on_skill_lifecycle"))
        calls = len(self.events("hook", "post_llm_call"))
        signals = []
        rows = self.review_rows
        for _ in range(MAX_REVIEW_TURNS):
            before = len(model_rows(self.log, "learn_review"))
            if not self.turn(self.session, "[[learn:context-marker]] [[learn:tool]]"):
                raise ProbeFailure("복습 전 턴 실패")
            self.turns += 1
            rows.extend(self.wait_review(before))
            signals = [r["extra"]["skill_review_due"]
                       for r in self.events("hook", "post_llm_call")[calls:]
                       if r["extra"]["skill_review_due"] is not None]
            if any(type(signal) is not bool for signal in signals):
                raise ProbeFailure("스킬 복습 신호 불명")
            if any(signals):
                break
        self.skill_events = self.events("hook", "on_skill_lifecycle")[skills:]
        reviews = self.events("hook", "pre_background_review")[hooks:]
        scopes = [r["extra"]["review_memory"] for r in reviews]
        if not scopes or any(type(scope) is not bool for scope in scopes):
            raise ProbeFailure("복습 범위 미확인")
        markers = {row["saw_marker"] for row in rows}
        if not markers <= set(YES_NO):
            raise ProbeFailure("복습 표식 불명")
        yield "review_started", yes(reviews)
        yield "review_memory_scope", yes(any(scopes))
        yield "review_skill_scope", yes(any(signals)) if signals else "none"
        yield "review_memory_tool_result", tool_result(rows, "memory")
        yield "review_requests", len(rows)
        yield "review_saw_marker", yes("yes" in markers)
        yield "review_memory_written", yes(contains(self.profile(LEARN) / "memories/MEMORY.md", "hejo-probe-review-note"))
        yield "review_chars", max(int(row["chars"]) for row in rows)
        from hermes_cli.config import DEFAULT_CONFIG

        for key, section, option in (
            ("default_memory_interval", "memory", "nudge_interval"),
            ("default_skill_interval", "skills", "creation_nudge_interval"),
        ):
            yield key, DEFAULT_CONFIG.get(section, {}).get(option, "unset")

    def compression(self):
        if self.session is None:
            raise ProbeFailure("압축할 세션 없음")
        for attempt in range(MAX_EXTRA_TURNS + 1):
            if attempt:
                if not self.turn(self.session, "[[learn:plain]]"):
                    raise ProbeFailure("압축 전 턴 실패")
                self.turns += 1
            before = len(self.events("hook", "post_compaction"))
            if self.runner.compress(self.session) is not None:
                break
        else:
            raise ProbeFailure("압축 미실행")
        rows = self.events("hook", "post_compaction")[before:]
        if len(rows) > 1:
            raise ProbeFailure("압축 알림 불명")
        row = rows[0] if rows else None
        old = row["extra"]["old_session_id"] if row else ""
        new = row["session_id"] if row else ""
        yield "compaction_turns", self.turns
        yield "compaction_event", yes(row)
        yield "compaction_kind", (row["extra"]["kind"] or "none") if row else "none"
        yield "compaction_keys", (",".join(row["keys"]) or "none") if row else "none"
        yield "compaction_session_changed", yes(old != new) if old and new else "none"
        yield "compaction_session_known", yes(self.session.hermes_session_id in (old, new)) if old or new else "none"

    def automatic_compression(self):
        self.prepare(AUTO)
        session = self.open_session(AUTO)
        # 요약할 과거 대화를 마련하고 도구 응답을 기다리는 턴 하나에서만 사용량을 높인다.
        for index in range(6):
            if not self.turn(session, f"[[learn:plain]] [[learn:seed]] {index}" + " sample" * 2000):
                raise ProbeFailure("자동 압축 준비 실패")
        start = len(self.events("hook", "post_compaction", AUTO))
        before = len(model_rows(self.log, "learn_auto"))
        if not self.turn(session, "[[learn:auto]]"):
            raise ProbeFailure("자동 압축 턴 실패")
        rows = model_rows(self.log, "learn_auto")[before:]
        if len(rows) < 2 or rows[0]["summary"] != "no" or tool_result(rows, "memory") != "ok":
            raise ProbeFailure("자동 압축 도구 왕복 미확인")
        # 요약 요청만으로는 압축을 확정하지 않는다. 같은 턴의 후속 입력에서 표식을 찾는다.
        events = self.events("hook", "post_compaction", AUTO)[start:]
        ids = {sid for row in events for sid in (row["session_id"], row["extra"]["old_session_id"]) if sid}
        yield "auto_compaction", "yes" if any(r["summary"] == "yes" for r in rows[1:]) else "unobserved"
        yield "auto_compaction_event", yes(events)
        yield "auto_compaction_session_known", yes(session.hermes_session_id in ids) if ids else "none"

    def skill(self):
        if self.skill_events is None:
            raise ProbeFailure("스킬 복습 미확인")
        if not any(row["skill"] == "yes" for row in self.review_rows):
            raise ProbeFailure("복습 요청에 skill_manage 없음")
        result = tool_result(self.review_rows, "skill_manage")
        if result == "none":
            raise ProbeFailure("스킬 도구 결과 미확인")
        rows = self.skill_events
        listed = any(skill.name == SKILL for skill in self.admin.list_skills(LEARN))
        yield "skill_tool_result", result
        yield "skill_event", yes(rows)
        yield "skill_actions", ",".join(row["extra"]["action"] for row in rows) or "none"
        yield "skill_has_name", yes(any(row["extra"]["skill_name"] for row in rows)) if rows else "none"
        yield "skill_has_session", yes(any(row["session_id"] for row in rows)) if rows else "none"
        yield "skill_listed", yes(listed)

    def provider(self):
        self.prepare(PROVIDER)
        session = self.open_session(PROVIDER)
        before = len(model_rows(self.log, "learn_tool"))
        if not self.turn(session, "[[learn:tool]]"):
            raise ProbeFailure("제공자 턴 실패")
        deadline = time.monotonic() + 5
        yield "provider_memory_tool_result", tool_result(model_rows(self.log, "learn_tool")[before:], "memory")
        while True:
            rows = self.events("memory")
            own = [row for row in rows if row["home"] == PROVIDER]
            seen = {row["event"] for row in own}
            remaining = deadline - time.monotonic()
            if "on_memory_write" in seen or remaining <= 0:
                break
            time.sleep(min(0.2, remaining))
        for event in ("initialize", "prefetch", "sync_turn", "on_memory_write"):
            yield "provider_" + event.removeprefix("on_"), yes(event in seen)
        yield "provider_has_session", yes(any(row["session_id"] for row in own)) if own else "none"
        yield "provider_other_homes", len(rows) - len(own)


def run_learning(driver, *, cost=False):
    # M3의 추가 턴이 스킬 목록에 영향을 주기 전에 M2 결과를 관측한다.
    probes = {"M1": driver.fresh, "M2": driver.review, "M4": driver.skill,
              "M3": driver.compression, "M5": driver.provider, "M6": driver.automatic_compression}
    passed = [report(probe, run) for probe, run in probes.items()]
    if cost:
        from compat_cost import run_cost

        passed.append(run_cost(driver))
    return 0 if all(passed) else 1


def isolated_root(home, *inside):
    """check-compat.sh가 만든 임시 루트. 임시 홈이 HERMES_HOME이 아니거나 넘긴 경로가 루트 밖이면 None."""
    home = home.resolve()
    root = home.parent.parent
    if (root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[A-Za-z0-9]{6}", root.name)
            and home == root / "h/.hermes" == Path(os.environ["HERMES_HOME"]).resolve()
            and all(path.resolve().is_relative_to(root) for path in inside)):
        return root
    return None


def main():
    parser = argparse.ArgumentParser()
    for option in ("src", "hermes-bin", "password-file", "home", "work", "model-log", "plugin-root"):
        parser.add_argument("--" + option, required=True, type=Path)
    parser.add_argument("--base", required=True)
    parser.add_argument("--cost", action="store_true")
    args = parser.parse_args()
    args.home = args.home.resolve()
    if not isolated_root(args.home, args.work):
        return 2
    sys.dont_write_bytecode = True
    sys.path[:0] = [str(args.plugin_root), str(args.src)]
    driver = Learning(args)
    try:
        return run_learning(driver, cost=args.cost)
    finally:
        driver.runner.pool.close()


if __name__ == "__main__":
    sys.exit(main())
