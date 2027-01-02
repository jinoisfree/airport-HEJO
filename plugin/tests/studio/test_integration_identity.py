"""종결과 승인에 쓰는 실제 작업 식별자를 격리 환경에서 대조한다."""

import asyncio

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio import conflicts
from hejo_app.studio.development import remote
from test_development_lead import (  # noqa: F401 (env fixture)
    READY, approve, built, env, git, managed, ordered, review, status, titled, watched,
)
from test_head_dev_integration import attached, asked, async_test, head_request, make_env, new_topic, settle, start
from test_ship import room


@async_test
async def test_close_targets_only_the_named_review_with_the_same_title(hermes_home, tmp_path):
    async with make_env(hermes_home) as office:
        service, _ = await attached(office, tmp_path)
        first_head, first_origin = await asked(office)
        second_head = (await new_topic(office))[1]
        second_origin = await head_request(office, second_head, "둘째 계획을 검토해 줘")
        first = await start(service, first_head, first_origin, title="계획 검토")
        second = await start(service, second_head, second_origin, title="계획 검토")
        await office.idle()
        await settle(office)
        origin = await head_request(office, second_head, f"{first['flight']} 계획 검토만 닫아 줘")
        args = dict(head_topic_id=second_head, origin_key=origin, topic_id=first["topic_id"])

        result = await asyncio.to_thread(service.head_dev.close, **args)
        assert result["closed"] and result["topic_id"] == first["topic_id"]
        store = office.runtime.store
        first_row = store.one("SELECT archived,revision FROM studio_jobs WHERE topic_id=?", (first["topic_id"],))
        assert first_row["archived"] == 1
        assert (await asyncio.to_thread(service.head_dev.close, **args))["closed"]
        with pytest.raises(ApiError):
            await asyncio.to_thread(service.head_dev.close, **dict(args, topic_id=second["topic_id"]))
        assert store.scalar("SELECT revision FROM studio_jobs WHERE topic_id=?", (first["topic_id"],)) == first_row["revision"]
        assert store.scalar("SELECT archived FROM studio_jobs WHERE topic_id=?", (second["topic_id"],)) == 0


@async_test
async def test_close_rechecks_scope_after_an_already_archived_observation(hermes_home, tmp_path, monkeypatch):
    async with make_env(hermes_home) as office:
        service, jobs = await attached(office, tmp_path)
        head, origin = await asked(office)
        lead = await start(service, head, origin, title="계획 검토")
        await office.idle()
        await settle(office)
        origin = await head_request(office, head)
        office.runtime.store.run("UPDATE studio_jobs SET session='main', workspace='work', runtime='paseo' WHERE topic_id=?",
                                 (lead["topic_id"],))
        scope = service.head.scope
        original = scope.is_managed
        allowed, attempts = [True], []
        monkeypatch.setattr(scope, "is_managed", lambda profile: allowed[0] and original(profile))

        def archived(targets):
            allowed[0] = False
            return {target: True for target in targets}

        jobs.connector.archived_of = archived
        jobs.connector.archive = attempts.append
        result = await asyncio.to_thread(service.head_dev.close, head_topic_id=head, origin_key=origin,
                                         topic_id=lead["topic_id"], force=True)
        assert not result["closed"] and not attempts


@pytest.fixture
def integration_work(env, tmp_path):
    repository = tmp_path / "integration.git"
    git(tmp_path, "init", "-q", "--bare", str(repository))
    git(repository, "fetch", "-q", str(env.repo), "HEAD:refs/heads/main")
    git(env.repo, "remote", "add", "origin", str(repository))
    env.service = env.make(inspect=conflicts.inspect)
    job = ordered(env)
    commit = built(env)
    return job, commit


@pytest.mark.parametrize("connection", ["missing", "other_job"])
@async_test
async def test_an_offer_needs_the_reverse_connection_to_the_lead_topic(hermes_home, tmp_path, connection):
    async with room(hermes_home, tmp_path) as work:
        await work.ready()
        record, message = await work.asked()
        saved = work.row()["approval"]
        dev = work.env.runtime.service.head_dev
        [listed] = await asyncio.to_thread(dev.jobs, work.head)
        assert listed["offer"]["approval_id"] == record["approval_id"]

        if connection == "missing":
            work.change("DELETE FROM studio_chat_topics WHERE topic_id=?", work.lead)
        else:
            work.change("UPDATE studio_chat_topics SET key=? WHERE topic_id=?", "local:job_other", work.lead)

        [listed] = await asyncio.to_thread(dev.jobs, work.head)
        assert "offer" not in listed
        topic = await work.topic()
        assert {"offers", "offer_messages", "sign_request"}.isdisjoint(topic)
        assert work.jobs.ship.offers(work.head) == [] and work.jobs.ship.sign_request(work.head) is None
        assert not (await work.ship(record["approval_id"]))["ok"]
        assert (await work.approve(record, message)).status_code == 409
        assert (await work.approve(record, None)).status_code == 409 and work.sent_nothing()
        assert work.row()["approval"] == saved


@async_test
async def test_lost_reverse_connection_during_device_lookup_cannot_register_request(hermes_home, tmp_path, monkeypatch):
    async with room(hermes_home, tmp_path) as work:
        record = await work.ready()
        await work.say()
        original = work.jobs._reasons
        [saved] = work.rows("SELECT key FROM studio_chat_topics WHERE topic_id=?", work.lead)

        def changed(review, **device):
            problems = original(review, **device)
            work.change("UPDATE studio_chat_topics SET key=? WHERE topic_id=?", "local:job_other", work.lead)
            return problems

        monkeypatch.setattr(work.jobs, "_reasons", changed)
        result = await work.ship(record["approval_id"])
        assert not result["ok"]

        work.change("UPDATE studio_chat_topics SET key=? WHERE topic_id=?", saved["key"], work.lead)
        assert (await work.offer())["approval_id"] == record["approval_id"]
        assert await work.waiting() is None and work.sent_nothing()


@async_test
async def test_replaced_workflow_during_request_review_does_not_offer_the_old_target(hermes_home, tmp_path, monkeypatch):
    async with room(hermes_home, tmp_path) as work:
        work.finish()
        await work.say()
        workflow = work.connector.raw

        def changed(*args, **values):
            found = conflicts.inspect(*args, **values)
            work.connector.raw = dict(workflow, id="wf_replacement")
            return found

        monkeypatch.setattr(work.jobs, "inspect", changed)
        result = await work.ship("apr_example_1")
        assert not result["ok"] and await work.offer() is None and await work.waiting() is None
        assert not work.notices() and work.sent_nothing()


@pytest.mark.parametrize("change,reason", [
    ("repository", "outside_target"), ("remote", "outside_target"), ("branch", "outside_target"),
    ("multiple", "multiple_targets"), ("old_commit", "head_moved"),
])
def test_prepare_requires_one_current_integration_target(env, integration_work, change, reason):
    job, commit = integration_work
    accepted = review(env, job, "prepare-current")
    assert accepted["approval"]["commit"] == commit and accepted["approval"]["branch"] == "main"

    targets = env.connector.raw["pushTargets"]
    if change == "multiple":
        targets.append(dict(targets[0]))
    else:
        changes = {"repository": str(env.repo.parent), "remote": "other", "branch": "review",
                   "old_commit": git(env.repo, "rev-parse", "HEAD^")}
        targets[0]["commit" if change == "old_commit" else change] = changes[change]
    rejected = review(env, job, "prepare-other")
    assert rejected["approval"] is None and reason in rejected["conflicts"]
    assert not any(method.startswith("workflow.push-") for method in env.connector.invokes)


@pytest.mark.parametrize("path", ["direct", "watch"])
def test_replaced_workflow_during_inspection_cannot_offer_old_commit(env, integration_work, path):
    job, commit = integration_work
    workflow = env.connector.raw

    def replaced(*args, **values):
        found = conflicts.inspect(*args, **values)
        env.connector.raw = dict(workflow, id="wf_replacement")
        return found

    env.service.inspect = replaced
    if path == "direct":
        with pytest.raises(ApiError) as failure:
            review(env, job, "prepare-replaced")
        assert failure.value.status == 409
    else:
        watched(env)
        assert titled(env, READY) == []

    env.service.inspect = conflicts.inspect
    assert review(env, job, "prepare-unchanged")["approval"]["commit"] == commit


def test_replaced_workflow_after_preparation_does_not_execute_approval(env, integration_work, monkeypatch):
    job, commit = integration_work
    record = review(env, job, "prepare-current")["approval"]
    assert record["commit"] == commit
    before = remote.read(str(env.repo), "main")
    raw = env.connector.raw

    def prepare(_):
        result = managed(raw, "prepared")
        env.connector.raw = dict(raw, id="wf_replacement")
        return result

    executed = []
    env.connector.replies = {"workflow.push-prepare": prepare, "workflow.push-execute": executed.append}
    monkeypatch.setattr(env.service, "pusher", executed.append)
    with pytest.raises(ApiError) as failure:
        approve(env, record)
    assert failure.value.status == 409 and not executed
    assert remote.read(str(env.repo), "main") == before
    assert not status(env, job)["job"].get("pushed")
