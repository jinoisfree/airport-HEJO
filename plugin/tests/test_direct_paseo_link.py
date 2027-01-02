"""HJ108 20LINK. Synthetic branch records and a separate, read-only hub directory."""
import json
import sqlite3
import unittest
from contextlib import nullcontext
from types import SimpleNamespace
from unittest.mock import patch

from hejo_app import subtask_watch as watch
from hejo_app.errors import ApiError
from hejo_app.head_dev import HeadDev
from hejo_app.studio.development import branch_files, jobs
from hejo_app.studio.development.lead_reads import LeadReads
from hejo_app.studio.development.policy import Caller
from hejo_app.studio.paseo.connector import PaseoConnector, PaseoUnavailable


ROOT = "/sample/work"
BASE = "a" * 40
MAIN, WORKER, OTHER, REVIEW = [f"00000000-0000-4000-8000-{n:012d}" for n in range(1, 5)]
TOPIC, DEV = "control", "development"
OWNER = Caller("local", frozenset(), written_by="user", hub_owner=True)


def agent(key, workspace="direct", **fields):
    row = dict(id=key, workspaceId=workspace, cwd=ROOT, status="idle", title="same",
               labels={}, pendingPermissions=[], updatedAt="2026-01-01T00:00:00Z")
    return dict(row, **fields)


def page(*rows, cursor=None, total=None):
    info = dict(hasMore=cursor is not None, nextCursor=cursor)
    if total is not None:
        info["totalCount"] = total
    return dict(entries=[{"agent": r} for r in rows], pageInfo=info)


class Directory:
    server_info = {"serverId": "test"}
    timeout = 5

    def __init__(self):
        self.pages = {}
        self.agents = {}
        self.timelines = {}
        self.calls = []
        self.offline = False
        self.receipt = None
        self.create_result = None

    def close(self):
        pass

    def request(self, request, response, **kwargs):
        self.calls.append(request)
        if self.offline:
            raise PaseoUnavailable("offline")
        kind = request["type"]
        if kind == "fetch_agent_request":
            return {"agent": self.agents.get(request["agentId"])}
        if kind == "fetch_agent_timeline_request":
            session = request["agentId"]
            return {"agentId": session, "entries": self.timelines.get(session, [])}
        if kind == "fetch_agents_request":
            return self.pages[request["page"].get("cursor")]
        if kind == "creation.subscribe.request" and request["subscribe"] is False:
            return {"snapshot": self.receipt}
        if kind == "workspace.create.request" and self.create_result is not None:
            result, self.create_result = self.create_result, None
            return result
        raise AssertionError("unexpected transport operation")


class DirectLink(unittest.TestCase):
    def setUp(self):
        db = self.db = sqlite3.connect(":memory:")
        db.row_factory = sqlite3.Row
        self.addCleanup(db.close)
        db.executescript("""
            CREATE TABLE projects(id, kind, customer_channel);
            INSERT INTO projects VALUES ('p','general',NULL);
            CREATE TABLE topics(id PRIMARY KEY, project_id, archived, secret, origin, origin_session_id);
            INSERT INTO topics VALUES ('control','p',0,0,NULL,NULL), ('development','p',0,0,NULL,NULL),
                ('other','p',0,0,NULL,NULL), ('secret','p',0,1,NULL,NULL);
            CREATE TABLE studio_jobs(server_id, job_id, topic_id, head_topic_id, session, workspace,
                                     lead, beneficiary, target, state);
        """)
        for statement in jobs._LEAD_SCHEMA[:2]:
            db.execute(statement)
        db.execute("INSERT INTO studio_leads VALUES ('local','lead','sample','now')")
        db.execute("INSERT INTO studio_jobs VALUES ('local','job',?,?,?,'owned','lead','head','public','active')",
                   (DEV, TOPIC, MAIN))
        self.port = Directory()
        self.port.agents[WORKER] = agent(WORKER)
        self.port.pages[None] = page(self.port.agents[WORKER])
        job = self.job = jobs.JobService.__new__(jobs.JobService)
        job._reader = lambda: nullcontext(db)
        job._txn = lambda: db
        job._hub_noted = None
        job.clock = lambda: 1800000000
        job.targets = lambda: {"public": {"checkout": "/sample/public", "branch": "main"}}
        job.connector = PaseoConnector()
        job.connector._connect = lambda *args: self.port
        job.reads = LeadReads(job)
        job.reads.head_profile = lambda: "head"
        job.reads.branch_allowed = lambda topic, head, lead: (head, lead) == ("head", "lead")
        store = SimpleNamespace(conn=db, one=lambda q, args: db.execute(q, args).fetchone(),
                                all=lambda q, args: db.execute(q, args).fetchall())
        head = SimpleNamespace(mem=SimpleNamespace(protected=lambda key: False))
        self.service = SimpleNamespace(studio_jobs=job, store=store, head=head)
        self.dev = HeadDev(self.service)
        self.watcher = self.service.subtask_watch = watch.SubtaskWatch(self.service)
        self.pair = dict(db.execute("SELECT * FROM studio_jobs").fetchone())

    def register(self, topic=TOPIC, **changes):
        fields = dict(title="same", selector="feature", implementation=WORKER,
                      instruction="sample task", base=BASE)
        fields.update(changes)
        inventory = f"worktree {ROOT}\0HEAD {BASE}\0branch refs/heads/feature\0\0"
        answers = {
            ("worktree", "list", "--porcelain", "-z"): inventory,
            ("rev-parse", "--path-format=absolute", "--git-common-dir"): "/sample/common\n",
            ("rev-parse", "--show-toplevel"): ROOT + "\n",
            ("symbolic-ref", "HEAD"): "refs/heads/feature\n",
            ("merge-base", "--is-ancestor", BASE, BASE): "",
        }
        def synthetic_git(root, *args):
            self.assertIn(root, (ROOT, "/sample/public"))
            return answers[args].encode()

        with patch.object(branch_files.git, "_exec", synthetic_git), \
                patch.object(branch_files, "os", SimpleNamespace(path=SimpleNamespace(
                    realpath=lambda p: p, islink=lambda p: False, join=lambda *args: "/".join(args)))):
            return self.dev.branch("head", topic, **fields)

    def projection(self, topic=TOPIC, *, checked=100, retain=False):
        # Run the real directory, poll, refresh and permission checks without starting a watcher.
        registered = watch._registered(self.job, "head", "lead")
        batches = {key: batch for key, batch in registered.items() if self.watcher._allowed(key, "head", "lead")}
        rows = {key: ("head", "lead", batch) for key, batch in batches.items()}
        cached = self.watcher.cache.values() if retain else ()
        known = {item["id"]: item for _, _, data in cached for item in data["items"]}
        values = watch._poll(self.job.connector, batches, known, snapshots=self.watcher._snapshots)
        loop = SimpleNamespace(time=lambda: checked)
        with patch.object(watch, "asyncio", SimpleNamespace(get_running_loop=lambda: loop)):
            self.watcher.cache, self.watcher.deadlines, _ = self.watcher._refresh(rows, values, known, checked)
        return self.watcher.get(topic)

    def hub(self, caller=OWNER):
        return self.job._cmd_hub_list(caller, {"command": "hub_list"})

    def test_registered_workspace_change_must_not_follow_same_folder(self):
        self.register()
        timestamp = "2026-01-01T00:00:00Z"
        self.port.agents[WORKER]["lastUserMessageAt"] = timestamp
        self.port.timelines[WORKER] = [dict(seqStart=1, timestamp=timestamp,
                                           item=dict(type="user_message", messageId="direct-source"))]
        self.assertIn("instruction_id", self.projection()["items"][0])
        self.assertEqual(self.port.calls[-1]["type"], "fetch_agent_timeline_request")
        before = len(self.port.calls)
        self.port.agents[WORKER] = agent(WORKER, workspace="different", lastUserMessageAt=timestamp)
        self.assertIsNone(self.projection(), "workspace changed but id and cwd still match")
        self.assertEqual([call["type"] for call in self.port.calls[before:]], ["fetch_agent_request"])

    def test_missing_or_invalid_previous_evidence_cannot_renew_or_upgrade_a_branch(self):
        key = self.register()["branch_id"]
        for missing in ("workspace", "server", "updatedAt", "invalid timestamp"):
            with self.subTest(missing=missing):
                self.port.agents[WORKER] = agent(WORKER)
                self.port.server_info = {"serverId": "test"}
                confirmed = self.projection()
                self.assertEqual(confirmed["items"], [dict(id=key, title="same", state="waiting")])
                deadline = self.watcher.deadlines[key]

                self.port.agents[WORKER].update(status="running", activeTurn={"turnId": "sample"})
                if missing == "workspace":
                    self.port.agents[WORKER]["workspaceId"] = None
                elif missing == "server":
                    self.port.server_info = {}
                else:
                    self.port.agents[WORKER]["updatedAt"] = None if missing == "updatedAt" else "invalid"
                self.assertEqual(self.projection(checked=105, retain=True), confirmed)
                self.assertEqual(self.watcher.deadlines[key], deadline)
                self.assertIsNone(self.projection(checked=deadline, retain=True))
                self.assertNotIn(key, self.watcher.deadlines)

    def test_initially_unsupported_evidence_does_not_hide_legacy_status(self):
        key = self.register()["branch_id"]
        self.port.server_info = {}
        row = self.port.agents[WORKER] = agent(WORKER, workspace=None, updatedAt=None)
        self.assertEqual(self.projection()["items"], [dict(id=key, title="same", state="waiting")])
        deadline = self.watcher.deadlines[key]
        row.update(status="running", activeTurn={"turnId": "sample"})
        self.assertEqual(self.projection(checked=105, retain=True)["items"][0]["state"], "working")
        self.assertGreater(self.watcher.deadlines[key], deadline)

    def test_hub_incomplete_second_page_is_not_empty_success(self):
        self.port.pages = {None: page(agent(MAIN, "owned"), cursor="next", total=2),
                           "next": page()}
        self.assertEqual(self.hub(), {"state": "disconnected", "items": []})

    def test_paired_job_and_directory_do_not_register_a_branch(self):
        self.assertEqual((self.pair["head_topic_id"], self.pair["topic_id"]), (TOPIC, DEV))
        self.assertEqual(self.job.reads._branches(self.pair, None), {})
        self.assertIsNone(self.projection())
        self.assertEqual([item["agent_id"] for item in self.hub()["items"]], [WORKER])
        self.assertEqual(self.dev.branch_list("head", TOPIC), [])
        self.assertIsNone(self.projection())

    def create(self):
        # The connector's generic creation result carries no origin topic or branch authority.
        return self.job.connector.ensure_workspace_session(
            "synthetic-create", cwd=ROOT, title="same", model=None, reasoning=None,
            prompt="fixture", message_id="sample")

    def test_synthetic_create_resume_explicit_registration_and_deduplication(self):
        self.port.create_result = dict(workspace={"id": "direct"}, agent={"id": WORKER})
        created = self.create()
        self.assertEqual(created, dict(workspace="direct", session=WORKER, created=True))
        self.assertIsNone(self.projection())
        self.port.receipt = dict(phase="completed", workspaceId="direct", agentId=WORKER)
        resumed = self.create()
        self.assertEqual(resumed, dict(created, created=False))
        self.assertEqual(sum(c["type"] == "workspace.create.request" for c in self.port.calls), 1)
        self.assertEqual(self.dev.branch_list("head", TOPIC), [])
        # A separate authorized record is the only existing input to the watch.
        registered = self.register(implementation=created["session"])
        self.assertEqual(self.register(implementation=resumed["session"], selector=ROOT), registered)
        key = registered["branch_id"]
        self.assertEqual(list(self.job.reads._branches(self.pair, None)), [key])
        self.assertEqual(self.projection()["items"], [dict(id=key, title="same", state="waiting")])
        self.assertEqual(self.dev.branch_list("head", TOPIC), [registered])
        self.assertEqual(dict(self.db.execute("SELECT * FROM studio_jobs").fetchone()), self.pair)

    def test_resume_record_and_live_workspace_disagree(self):
        self.port.receipt = dict(phase="completed", workspaceId="direct", agentId=WORKER)
        self.port.agents[WORKER] = agent(WORKER, workspace="different")
        with self.assertRaises(PaseoUnavailable):
            self.create()

    def test_resume_must_match_full_session_id(self):
        self.port.receipt = dict(phase="completed", workspaceId="direct", agentId=WORKER)
        self.port.agents[WORKER] = agent(OTHER)
        with self.assertRaises(PaseoUnavailable):
            self.create()

    def test_unknown_or_inconsistent_creation_leaves_no_branch(self):
        self.port.create_result = dict(workspace={"id": "direct"}, agent={"id": WORKER},
                                       creation={"agentId": OTHER})
        with self.assertRaises(PaseoUnavailable):
            self.create()
        self.port.receipt = dict(outcomeUnknown=True)
        with self.assertRaises(PaseoUnavailable):
            self.create()
        self.assertEqual(sum(c["type"] == "workspace.create.request" for c in self.port.calls), 1)
        self.assertEqual(self.dev.branch_list("head", TOPIC), [])
        self.assertIsNone(self.projection())

    def test_owner_topic_render_rechecks_access_and_origin(self):
        rt = SimpleNamespace(service=self.service, head=self.service.head)
        request = SimpleNamespace(state=SimpleNamespace())
        topic = {"id": TOPIC}
        with patch.object(watch, "is_hub_owner", return_value=True) as owner:
            render = watch.for_request(rt, request)
            self.assertTrue(request.state.no_store)
            self.assertNotIn("subtasks", render(topic))
            self.register()
            value = self.projection()
            self.assertEqual(render(topic)["subtasks"], value)
            for flag in ("archived", "secret", "origin"):
                self.assertNotIn("subtasks", render(dict(topic, **{flag: True})))
            self.assertNotIn("subtasks", render({"id": DEV}))
            owner.return_value = False
            self.assertNotIn("subtasks", render(topic))
            self.assertIsNone(watch.for_request(rt, request))

    def test_record_rejected_before_watch_and_not_recovered_by_matching_title(self):
        for fields in (dict(selector="not-registered"), dict(implementation=WORKER[:8]),
                       dict(verification=WORKER), dict(base="short")):
            with self.subTest(fields=fields):
                with self.assertRaises(ApiError) as err:
                    self.register(**fields)
                self.assertEqual(err.exception.status, 400)
                self.assertIsNone(self.projection())
        with self.assertRaises(ApiError) as err:
            self.register(topic="secret")
        self.assertEqual(err.exception.status, 403)
        self.assertEqual(self.db.execute("SELECT count(*) FROM studio_branches").fetchone()[0], 0)
        self.assertFalse(self.port.calls)

    def test_origin_and_role_isolation_and_revocation(self):
        key = self.register()["branch_id"]
        self.port.agents[OTHER] = agent(OTHER)
        other = self.register(topic="other", implementation=OTHER)["branch_id"]
        self.assertNotEqual(key, other)
        self.assertEqual([i["id"] for i in self.projection()["items"]], [key])
        self.assertEqual([i["id"] for i in self.projection("other")["items"]], [other])
        self.assertIsNone(self.projection(DEV))
        self.assertEqual(self.dev.branch_list("other-head", TOPIC), [])
        self.assertEqual(watch._registered(self.job, "head", "other-lead"), {})
        with self.assertRaises(ApiError) as err:
            self.dev.branch("head", TOPIC, branch_id=other, instruction="not this topic")
        self.assertEqual(err.exception.status, 404)
        self.job.reads.branch_allowed = lambda *args: False
        self.assertIsNone(self.watcher.get(TOPIC))
        with self.assertRaises(ApiError) as err:
            self.register()
        self.assertEqual(err.exception.status, 403)

    def test_model_change_reconnect_and_new_full_id(self):
        key = self.register()["branch_id"]
        self.port.agents[WORKER].update(status="running", activeTurn={"turnId": "sample"},
                                        model="old", effectiveThinkingOptionId="low")
        first = self.projection()
        self.port.agents[WORKER].update(model="new", effectiveThinkingOptionId="medium")
        second = self.projection()
        self.assertNotEqual(first["revision"], second["revision"])
        self.assertEqual([(i["id"], i["model"], i["reasoning"]) for i in second["items"]],
                         [(key, "new", "medium")])
        self.assertNotIn(WORKER, json.dumps(second))
        self.assertNotIn(ROOT, json.dumps(second))
        self.port.offline = True
        self.assertIsNone(self.projection())  # cold read, no stale cache supplied
        self.port.offline = False
        self.assertEqual(self.projection(), second)
        self.port.agents[WORKER] = agent(OTHER)
        self.port.agents[OTHER] = agent(OTHER)
        self.assertIsNone(self.projection())
        self.port.agents[WORKER] = agent(WORKER, cwd="/sample/other")
        self.assertIsNone(self.projection())
        replacement = self.register(implementation=OTHER)["branch_id"]
        self.assertNotEqual(replacement, key)
        self.assertEqual([i["id"] for i in self.projection()["items"]], [replacement])

    def test_monitor_independent_of_registration_and_owned_workspace_exclusion(self):
        self.port.pages = {None: page(agent(MAIN, "owned"), agent(WORKER, "owned"),
                                      agent(OTHER, "owned"), agent(REVIEW, "free"), total=4)}
        self.port.agents[WORKER] = agent(WORKER, "owned")
        before = self.hub()
        self.assertEqual(before["state"], "connected")
        self.assertEqual([r["agent_id"] for r in before["items"]], [REVIEW])
        self.register()
        self.assertEqual(len(self.projection()["items"]), 1)
        self.assertEqual(self.hub(), before)
        for key in (MAIN, WORKER, OTHER):
            with self.assertRaises(ApiError) as denied:
                self.job._hub_check(key, "owned")
            self.assertEqual(denied.exception.status, 404)

    def test_directory_late_same_name_on_last_page_and_reconnect(self):
        self.port.pages[None] = page(agent(OTHER, "manual"))
        self.assertEqual([r["agent_id"] for r in self.hub()["items"]], [OTHER])
        self.port.pages = {None: page(agent(OTHER, "manual"), cursor="last", total=2),
                           "last": page(agent(WORKER), total=2)}
        self.port.offline = True
        self.assertEqual(self.hub(), dict(state="disconnected", items=[]))
        self.port.offline = False
        rows = self.hub()["items"]
        self.assertEqual([(r["server_id"], r["agent_id"], r["name"], r["state"]) for r in rows],
                         [("test", OTHER, "same", "finished"), ("test", WORKER, "same", "finished")])
        self.assertEqual(self.port.calls[-1]["page"]["cursor"], "last")
        self.assertEqual(self.port.calls[-1]["filter"], dict(includeArchived=False, excludeSubagents=True))

    def test_directory_denial_empty_excluded_and_errors(self):
        self.port.pages[None] = page()
        self.assertEqual(self.hub(), dict(state="connected", items=[]))
        for caller in (Caller("local", frozenset(), written_by="user"),
                       Caller("local", frozenset(), written_by="head", hub_owner=True),
                       Caller("other", frozenset(), written_by="user", hub_owner=True)):
            count = len(self.port.calls)
            with self.assertRaises(ApiError) as denied:
                self.hub(caller)
            self.assertEqual(denied.exception.status, 403)
            self.assertEqual(len(self.port.calls), count)
        for flags in (dict(internal=True), dict(background=True), dict(archivedAt="past"),
                      dict(labels={"paseo.parent-agent-id": MAIN})):
            with self.subTest(flags=flags):
                self.port.pages[None] = page(agent(WORKER, **flags))
                self.assertEqual(self.hub(), dict(state="connected", items=[]))
        self.port.pages[None] = page(agent(WORKER), {"id": "short"})
        partial = self.hub()
        self.assertEqual((partial["state"], partial["skipped"], len(partial["items"])), ("connected", 1, 1))
        self.port.pages[None] = page({"id": "short"})
        self.assertEqual(self.hub(), dict(state="disconnected", skipped=1, items=[]))
        for bad in (page(agent(WORKER), agent(WORKER)), page(agent(WORKER), total=2),
                    dict(entries=[], pageInfo={"hasMore": True})):
            with self.subTest(bad=bad):
                self.port.pages[None] = bad
                self.assertEqual(self.hub(), dict(state="disconnected", items=[]))
