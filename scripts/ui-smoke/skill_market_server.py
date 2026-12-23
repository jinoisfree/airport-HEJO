#!/usr/bin/env python3
"""스킬 장터 화면을 눈으로 확인할 때 쓰는 가짜 Hermes 웹앱(표준 라이브러리만). 실제 Hermes·모델·호스트와 관계가 없다.

  python3 -I scripts/ui-smoke/skill_market_server.py --port N [--skills DIR]

- 로그인: user@example.com / pw_example_1 (docs/api-examples의 가짜 값).
- --skills 는 `<분류>/<스킬>/SKILL.md` 모양의 폴더다. 주면 공식 목록을 거기서 읽고(열 때마다 다시 읽는다), 없으면 작은 예시 목록을 쓴다.
- 나머지 경로는 docs/api-examples의 성공 예시를 그대로 돌려준다.
- `POST /__control` 에 JSON을 보내면 상태를 바꾼다:
    market(false면 장터 경로 404), scan("allow"|"block"|"fail"), install("ok"|"fail"|"no_ledger"|"disabled"), explain("ok"|"fail"),
    install_seconds, refuse(true면 모든 /api 요청의 연결을 끊음), extra_skill("분류/이름")
- `GET /__log` 는 받은 쓰기 요청을 돌려준다. 키 값은 글자 수만 남긴다.
"""
import argparse
import json
import pathlib
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

ROOT = pathlib.Path(__file__).resolve().parents[2]
EXAMPLES = ROOT / "docs" / "api-examples"
PLUGIN = "/api/plugins/hejo_app"
COOKIE = "hermes_session_at=tok_example_1"
AGENTS = [("atlas", "Atlas"), ("mira", "Mira"), ("nova", "Nova")]
SAMPLE = {
    "finance/stocks": "---\nname: stocks\ndescription: Look up stock prices.\n---\n\n# Stocks\n\nUse `scripts/quote.py` to read a price.\n",
    "media/gif-search": "---\nname: gif-search\ndescription: Search and download GIFs.\nrequired_environment_variables:\n"
    "  - name: EXAMPLE_GIF_KEY\n    prompt: Example GIF key\n    help: https://example.com/keys\nprerequisites:\n  commands: [curl, jq]\n---\n\n# GIF Search\n",
}
EXTERNAL = [
    {"name": "meeting-notes", "description": "Turn a meeting transcript into notes and action items.", "source": "skills-sh",
     "identifier": "skills-sh/example/skills/meeting-notes", "trust_level": "community", "repo": "example/skills", "tags": []},
    {"name": "inbox-helper", "description": "Sort an inbox and draft replies.", "source": "github",
     "identifier": "example/skills/inbox-helper", "trust_level": "community", "repo": "example/skills", "tags": []},
]
LOCK = threading.RLock()
CTL = {"market": True, "scan": "allow", "install": "ok", "explain": "ok", "install_seconds": 3, "refuse": False}
LOG: list = []
EXTRA: dict = {}
LEDGER = {p: {} for p, _ in AGENTS}   # 직원 → 식별자 → 이름
ENV = {p: {} for p, _ in AGENTS}      # 직원 → 키 이름(값은 두지 않는다)
OWN = {p: {} for p, _ in AGENTS}
ACTIONS: dict = {}
SKILLS_DIR = None


def example(rel):
    return json.loads((EXAMPLES / rel).read_text(encoding="utf-8"))


def front(text, key):
    match = re.search(rf"^{key}:\s*(.+)$", text, re.M)
    return match.group(1).strip().strip("\"'") if match else ""


def catalog():
    found = {}
    if SKILLS_DIR:
        for path in sorted(SKILLS_DIR.rglob("SKILL.md")):
            found[path.parent.relative_to(SKILLS_DIR).as_posix()] = path.read_text(encoding="utf-8", errors="replace")
    else:
        found.update(SAMPLE)
    found.update(EXTRA)
    return {"official/" + rel: text for rel, text in found.items()}


def official_row(ident, text, profile):
    return {"name": front(text, "name") or ident.rsplit("/", 1)[-1], "description": front(text, "description"), "source": "official",
            "identifier": ident, "trust_level": "builtin", "repo": None, "tags": [], "category": ident.split("/")[1],
            "installed": ident in LEDGER[profile]}


def lookup(ident):
    text = catalog().get(ident)
    if text is not None:
        return official_row(ident, text, AGENTS[0][0]), text
    for row in EXTERNAL:
        if row["identifier"] == ident:
            return row, f"---\nname: {row['name']}\ndescription: {row['description']}\n---\n\n# {row['name']}\n\n{row['description']}\n"
    return None, ""


def skills_of(profile):
    rows = [{"name": n, "description": d, "category": None, "locked": False, "enabled": True, "usage": 0, "provenance": "bundled"}
            for n, d in (("ascii-video", "Make ASCII videos."), ("obsidian", "Read and write notes in Obsidian."))]
    return rows + list(OWN[profile].values())


def finish(name):
    with LOCK:
        act = ACTIONS[name]
        if act["done"] or time.time() < act["ends"]:
            return
        act["done"] = True
        profile, kind = act["profile"], act["kind"]
        if kind == "install":
            row, text = lookup(act["target"])
            mode = act["mode"]
            act["code"] = 1 if mode == "fail" else 0
            act["lines"].append("Error: download failed" if mode == "fail" else "Installed")
            if mode in ("ok", "disabled"):
                LEDGER[profile][act["target"]] = row["name"]
                OWN[profile][row["name"]] = {"name": row["name"], "description": row["description"], "category": row.get("category"),
                                             "locked": False, "enabled": mode == "ok", "usage": 0, "provenance": "hub", "content": text}
        elif kind == "uninstall":
            act["code"] = 0
            OWN[profile].pop(act["target"], None)
            for ident in [i for i, n in LEDGER[profile].items() if n == act["target"]]:
                del LEDGER[profile][ident]
        else:
            act["code"] = 0


def start(kind, target, profile):
    with LOCK:
        name = "skills-update" if kind == "update" else f"skills-{kind}-{re.sub('[^a-z0-9]+', '-', target.lower())}-{profile}"
        ACTIONS[name] = {"kind": kind, "target": target, "profile": profile, "pid": 4000 + len(ACTIONS), "done": False, "code": None,
                         "ends": time.time() + CTL["install_seconds"], "mode": CTL["install"], "lines": ["Fetching: " + target]}
        return {"ok": True, "pid": ACTIONS[name]["pid"], "name": name}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, payload, headers=()):
        raw = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        for key, value in headers:
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PUT(self):
        self.route("PUT")

    def do_DELETE(self):
        self.route("DELETE")

    def do_PATCH(self):
        self.route("PATCH")

    def route(self, method):
        url = urlparse(self.path)
        path, query = unquote(url.path), {k: v[-1] for k, v in parse_qs(url.query).items()}
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(raw) if raw else {}
        if path == "/__control":
            with LOCK:
                extra = body.pop("extra_skill", None)
                if extra:
                    EXTRA[extra] = f"---\nname: {extra.split('/')[-1]}\ndescription: A brand new skill.\n---\n\n# New\n"
                CTL.update(body)
            return self.reply(200, CTL)
        if path == "/__log":
            return self.reply(200, LOG)
        if CTL["refuse"] and path.startswith("/api"):
            self.close_connection = True
            return self.connection.close()
        if method != "GET":
            shown = {k: (f"<{len(v)}자>" if k == "value" else v) for k, v in body.items()} if isinstance(body, dict) else body
            LOG.append({"method": method, "path": path, "body": shown})
        if path == "/api/status":
            return self.reply(200, example("hermes/status-gated.json")["response"])
        if path == "/api/auth/providers":
            return self.reply(200, example("hermes/auth-providers-ok.json")["response"])
        if path == "/auth/password-login":
            ok = body.get("username") == "user@example.com" and body.get("password") == "pw_example_1"
            cookies = [("Set-Cookie", c) for c in example("hermes/auth-password-login-ok.json")["response_headers"]["Set-Cookie"]]
            return self.reply(200 if ok else 401, {"ok": True, "next": "/"} if ok else {"detail": "Invalid credentials"}, cookies if ok else ())
        if COOKIE not in (self.headers.get("Cookie") or ""):
            return self.reply(401, {"error": "unauthenticated", "detail": "Unauthorized", "reason": "no_cookie", "login_url": "/login"})
        if path == "/api/auth/me":
            return self.reply(200, example("hermes/auth-me-ok.json")["response"])
        if path.startswith(PLUGIN):
            return self.plugin(method, path[len(PLUGIN):], query, body)
        return self.hermes(method, path, query, body)

    def hermes(self, method, path, query, body):
        profile = body.get("profile") or query.get("profile") or AGENTS[0][0]
        if profile not in LEDGER:
            return self.reply(404, {"detail": f"Profile '{profile}' does not exist."})
        if path.startswith("/api/skills/hub") and not CTL["market"]:
            return self.reply(404, {"detail": "Not Found"})
        if path == "/api/skills/hub/official":
            return self.reply(200, {"skills": [official_row(i, t, profile) for i, t in sorted(catalog().items())]})
        if path == "/api/skills/hub/sources":
            return self.reply(200, {"index_available": True, "featured": [], "sources": [
                {"id": "official", "label": "Official catalog", "searchable": True}, {"id": "skills-sh", "label": "skills.sh", "searchable": True},
                {"id": "github", "label": "GitHub", "rate_limited": True, "searchable": True}, {"id": "clawhub", "label": "ClawHub", "searchable": True}],
                "installed": {i: {"name": n, "trust_level": "builtin", "scan_verdict": "safe"} for i, n in LEDGER[profile].items()}})
        if path == "/api/skills/hub/search":
            q, source = query.get("q", "").lower(), query.get("source", "all")
            hits = [r for r in EXTERNAL if (source in ("all", r["source"])) and q in (r["name"] + r["description"]).lower()]
            return self.reply(200, {"results": hits, "source_counts": {}, "timed_out": ["lobehub"], "installed": {}})
        if path == "/api/skills/hub/preview":
            row, text = lookup(query.get("identifier", ""))
            if row is None:
                return self.reply(404, {"detail": "Skill not found: " + query.get("identifier", "")})
            return self.reply(200, {**{k: row[k] for k in ("name", "description", "source", "identifier", "trust_level", "repo", "tags")},
                                    "skill_md": text, "files": ["SKILL.md"]})
        if path == "/api/skills/hub/scan":
            time.sleep(0.6)
            if CTL["scan"] == "fail":
                return self.reply(502, {"detail": "Hub scan failed: timeout"})
            row, _ = lookup(query.get("identifier", ""))
            name = "skills-scan-blocked" if CTL["scan"] == "block" else "skills-scan-ok"
            return self.reply(200, {**example(f"hermes/{name}.json")["response"], "name": row["name"], "identifier": row["identifier"]})
        if path == "/api/skills/hub/install":
            return self.reply(200, start("install", body["identifier"], profile))
        if path == "/api/skills/hub/uninstall":
            return self.reply(200, start("uninstall", body["name"], profile))
        if path == "/api/skills/hub/update":
            return self.reply(200, start("update", "all", profile))
        if path == "/api/skills/hub/updates":
            return self.reply(200, {"updates": []})
        match = re.fullmatch(r"/api/actions/([^/]+)/status", path)
        if match and match.group(1) in ACTIONS:
            finish(match.group(1))
            act = ACTIONS[match.group(1)]
            return self.reply(200, {"name": match.group(1), "running": not act["done"], "exit_code": act["code"], "pid": act["pid"], "lines": act["lines"]})
        if path == "/api/skills" and method == "GET":
            return self.reply(200, [{k: v for k, v in r.items() if k != "content"} for r in skills_of(profile)])
        if path == "/api/skills" and method == "POST":
            if any(r["name"] == body["name"] for r in skills_of(profile)):
                return self.reply(400, {"detail": f"A skill named '{body['name']}' already exists."})
            OWN[profile][body["name"]] = {"name": body["name"], "description": front(body["content"], "description"), "category": body.get("category"),
                                          "locked": False, "enabled": True, "usage": 0, "provenance": "agent", "content": body["content"]}
            return self.reply(200, {"success": True})
        if path == "/api/skills/content":
            name = query.get("name") or body.get("name")
            row = next((r for r in skills_of(profile) if r["name"] == name), None)
            if row is None:
                return self.reply(404, {"detail": f"Skill '{name}' not found."})
            if method == "PUT":
                OWN[profile][name] = {**row, "content": body["content"]}
                return self.reply(200, {"success": True})
            return self.reply(200, {"name": name, "content": row.get("content") or f"---\nname: {name}\ndescription: {row['description']}\n---\n\n# {name}\n"})
        if path == "/api/skills/lock":
            row = next((r for r in skills_of(profile) if r["name"] == body["name"]), None)
            if row is None:
                return self.reply(404, {"detail": "not found"})
            OWN[profile][body["name"]] = {**row, "locked": body["locked"]}
            return self.reply(200, {"ok": True, "name": body["name"], "locked": body["locked"]})
        if path == "/api/env":
            if method == "PUT":
                ENV[profile][body["key"]] = True
                return self.reply(200, {"ok": True, "key": body["key"]})
            if method == "GET":
                row = example("hermes/skills-env-ok.json")["response"]["EXAMPLE_API_KEY"]
                return self.reply(200, {**{k: {**row, "is_set": True, "category": "custom", "custom": True} for k in ENV[profile]}, "OPENAI_API_KEY": {**row, "provider": "openai", "category": "provider"}})
        if path == "/api/messaging/platforms":
            return self.reply(200, example("hermes/skills-messaging-platforms-ok.json")["response"])
        return self.reply(404, {"detail": "Not Found"})

    def plugin(self, method, path, query, body):
        ok = lambda name: self.reply(200, example(f"plugin/{name}.json")["response"])  # noqa: E731
        if path == "/health":
            return ok("health-ok")
        if path == "/projects" and method == "GET":
            data = example("plugin/projects-list-ok.json")["response"]
            data["page"].update(after=None)
            return self.reply(200, data)
        if path == "/agents":
            return self.reply(200, {"items": [{"profile": p, "display_name": n, "role": None, "avatar_version": None} for p, n in AGENTS]})
        match = re.fullmatch(r"/agents/([^/]+)/config", path)
        if match:
            data = example("plugin/agent-config-get-ok.json")["response"]
            data["profile"] = match.group(1)
            data["toolsets"].append({"name": "skills", "enabled": True, "configured": True, "description": "익힌 요령을 찾아 쓰기"})
            data["skills"] = [{"name": r["name"], "enabled": r["enabled"]} for r in skills_of(match.group(1))]
            return self.reply(200, data)
        match = re.fullmatch(r"/agents/([^/]+)/skills/([^/]+)", path)
        if match:
            row = next(r for r in skills_of(match.group(1)) if r["name"] == match.group(2))
            OWN[match.group(1)][row["name"]] = {**row, "enabled": body["enabled"]}
            return self.reply(200, {"name": row["name"], "enabled": body["enabled"]})
        if path == "/skills/requirements":
            text = body["skill_md"]
            names = re.findall(r"^\s+- name:\s*([A-Z][A-Z0-9_]+)", text.split("\n---", 1)[0], re.M)
            commands = re.search(r"commands:\s*\[([^\]]*)\]", text)
            return self.reply(200, {"keys": [{"name": n, "prompt": n, "help": "https://example.com/keys", "optional": False, "blocked": None} for n in names],
                                    "commands": [c.strip() for c in commands.group(1).split(",")] if commands else []})
        if path == "/skills/explain":
            if not body["generate"]:
                return self.reply(200, {"explanation": None, "origin": None, "reason": None})
            time.sleep(1.5)
            if CTL["explain"] == "fail":
                return self.reply(502, example("plugin/skills-explain-failed.json")["response"])
            return ok("skills-explain-ok" if body["identifier"].startswith("skills-sh/") else "skills-explain-not-public")
        if path == "/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            try:
                while not CTL["refuse"]:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    time.sleep(5)
            except OSError:
                pass
            self.close_connection = True
            return None
        canned = {"/summary": "summary-ok", "/head": "head-get-unassigned", "/settings": "workspace-settings-get-ok", "/app/release": None}
        if method == "GET" and canned.get(path):
            return ok(canned[path])
        if method == "GET" and (path.endswith("/topics") or path.endswith("/messages") or path in ("/pending", "/topics")):
            return self.reply(200, {"items": [], "page": {"limit": 30, "before": None, "after": None, "bytes_capped": False}})
        if path == "/finance":
            return ok("finance-ok")
        return self.reply(404, {"error": {"code": "not_found", "message": "시험 서버에 없는 경로입니다."}})


def main():
    global SKILLS_DIR
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--skills", type=pathlib.Path)
    args = parser.parse_args()
    SKILLS_DIR = args.skills
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
