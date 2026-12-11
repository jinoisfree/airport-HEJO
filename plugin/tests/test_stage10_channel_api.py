"""10단계 `PUT·DELETE /projects/{id}/customer-channel`(계약 6절): 검사 순서·오류 코드·멱등·멤버 해제·프로젝트 삭제."""

from __future__ import annotations

import pytest

from harness import async_test, make_env, new_topic
from fake_hermes import FakeHermes

PUT_OK = {"profile": "mira", "sources": ["instagram", "naver_talk"]}
CONNECTED = "2026-01-01T00:00:00Z"  # 시험 시계의 시작 시각 = 첫 연결 시각(보완 1)
PUT_RESULT = {**PUT_OK, "connected_at": CONNECTED}


async def _project(env, name="고객 문의", members=("mira", "atlas"), lead="mira") -> str:
    body = {"name": name, "members": list(members)}
    if lead:
        body["lead"] = lead
    return (await env.ok(await env.post("/projects", body), 201))["id"]


def _channel_of(env, pid):
    import json
    raw = env.runtime.store.scalar("SELECT customer_channel FROM projects WHERE id = ?", (pid,))
    return json.loads(raw) if raw else None


@async_test
async def test_project_has_null_customer_channel_until_connected_and_put_connects_it(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        assert (await env.ok(await env.get(f"/projects/{pid}")))["customer_channel"] is None
        body = await env.ok(await env.put(f"/projects/{pid}/customer-channel", PUT_OK))
        assert body["customer_channel"] == PUT_RESULT and body["id"] == pid
        assert (await env.ok(await env.get(f"/projects/{pid}")))["customer_channel"] == PUT_RESULT
        listed = (await env.ok(await env.get("/projects")))["items"]
        assert [p["customer_channel"] for p in listed] == [PUT_RESULT]


@async_test
async def test_put_is_idempotent_and_replaces_the_whole_channel_for_the_same_project(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        first = await env.ok(await env.put(f"/projects/{pid}/customer-channel", PUT_OK))
        again = await env.ok(await env.put(f"/projects/{pid}/customer-channel", PUT_OK))
        assert again["customer_channel"] == first["customer_channel"]
        changed = await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "atlas", "sources": ["naver_talk"]}))
        assert {k: v for k, v in changed["customer_channel"].items() if k != "connected_at"} == {"profile": "atlas", "sources": ["naver_talk"]}  # 같은 프로젝트에서는 통째로 바뀐다(in_use 아님)


@async_test
async def test_duplicate_sources_keep_the_first_and_the_sent_order(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        body = await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["naver_talk", "instagram", "naver_talk"]}))
        assert body["customer_channel"]["sources"] == ["naver_talk", "instagram"]


@async_test
async def test_validation_errors_have_contract_codes_and_store_nothing(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        path = f"/projects/{pid}/customer-channel"

        async def put_error(body, status, code, **details):
            r = await env.put(path, body)
            assert r.status_code == status, r.text
            err = r.json()["error"]
            assert err["code"] == code, err
            for key, value in details.items():
                assert err["details"][key] == value, err
            assert _channel_of(env, pid) is None  # 아무것도 저장하지 않았다

        await put_error({"profile": "mira", "sources": []}, 400, "invalid_value", field="sources")
        await put_error({"profile": "mira", "sources": ["kakao"]}, 400, "invalid_value", field="sources")
        await put_error({"profile": "mira", "sources": ["instagram", "kakao"]}, 400, "invalid_value", field="sources")
        await put_error({"sources": ["instagram"]}, 400, "invalid_request", field="profile")
        await put_error({"profile": 7, "sources": ["instagram"]}, 400, "invalid_request", field="profile")
        await put_error({"profile": "mira"}, 400, "invalid_request", field="sources")
        await put_error({"profile": "mira", "sources": "instagram"}, 400, "invalid_request", field="sources")
        await put_error({"profile": "mira", "sources": [1]}, 400, "invalid_request", field="sources")
        await put_error({"profile": "mira", "sources": ["instagram"], "extra": 1}, 400, "invalid_request", field="extra")
        await put_error({"profile": "nova", "sources": ["instagram"]}, 422, "not_a_member", profiles=["nova"])
        assert (await env.put(path, [1])).status_code == 400
        assert (await env.request("PUT", path)).status_code == 400  # 본문 없음


@async_test
async def test_check_order_is_404_then_form_then_sources_then_member_then_in_use(tmp_path):
    async with make_env(tmp_path / "h") as env:
        other = await _project(env, name="다른")
        await env.ok(await env.put(f"/projects/{other}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        pid = await _project(env, members=("atlas",), lead=None)
        path = f"/projects/{pid}/customer-channel"
        # 없는 프로젝트가 본문 오류보다 먼저(404)
        r = await env.put("/projects/proj_missing/customer-channel", {"nonsense": True})
        assert r.status_code == 404 and r.json()["error"]["code"] == "project_not_found"
        # 본문 형식이 sources 값보다 먼저
        r = await env.put(path, {"sources": ["kakao"]})
        assert r.json()["error"]["code"] == "invalid_request"
        # sources 값이 멤버보다 먼저
        r = await env.put(path, {"profile": "mira", "sources": ["kakao"]})
        assert r.json()["error"]["code"] == "invalid_value"
        # 멤버가 사용 중보다 먼저: mira는 이 프로젝트 멤버가 아니고 다른 프로젝트에 연결돼 있다
        r = await env.put(path, {"profile": "mira", "sources": ["instagram"]})
        assert r.status_code == 422 and r.json()["error"]["code"] == "not_a_member"


@async_test
async def test_one_profile_connects_to_one_project_only(tmp_path):
    async with make_env(tmp_path / "h") as env:
        first = await _project(env, name="첫째")
        second = await _project(env, name="둘째")
        await env.ok(await env.put(f"/projects/{first}/customer-channel", PUT_OK))
        r = await env.put(f"/projects/{second}/customer-channel", {"profile": "mira", "sources": ["instagram"]})
        assert r.status_code == 409
        err = r.json()["error"]
        assert err["code"] == "customer_channel_in_use" and err["details"] == {"profile": "mira", "project_id": first}
        assert _channel_of(env, second) is None
        # 다른 직원은 둘째 프로젝트에 연결할 수 있다
        assert (await env.put(f"/projects/{second}/customer-channel", {"profile": "atlas", "sources": ["instagram"]})).status_code == 200
        # 끊으면 그 직원을 다른 프로젝트에 다시 연결할 수 있다
        await env.ok(await env.delete(f"/projects/{first}/customer-channel"))
        assert (await env.put(f"/projects/{second}/customer-channel", {"profile": "mira", "sources": ["instagram"]})).status_code == 200


@async_test
async def test_delete_is_idempotent_and_404_for_unknown_project(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        body = await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))  # 연결이 없어도 200
        assert body["customer_channel"] is None
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", PUT_OK))
        body = await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        assert body["customer_channel"] is None and _channel_of(env, pid) is None
        assert (await env.ok(await env.delete(f"/projects/{pid}/customer-channel")))["customer_channel"] is None
        r = await env.delete("/projects/proj_missing/customer-channel")
        assert r.status_code == 404 and r.json()["error"]["code"] == "project_not_found"


@async_test
async def test_removing_the_connected_member_clears_the_channel_but_other_members_do_not(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", PUT_OK))
        project = await env.ok(await env.delete(f"/projects/{pid}/members/atlas"))  # 연결 직원이 아니면 그대로
        assert project["customer_channel"] == PUT_RESULT
        project = await env.ok(await env.delete(f"/projects/{pid}/members/mira"))
        assert project["customer_channel"] is None and project["lead_profile"] is None
        assert _channel_of(env, pid) is None
        # 해제한 직원은 다른 프로젝트에 연결할 수 있다
        other = await _project(env, name="다른")
        assert (await env.put(f"/projects/{other}/customer-channel", {"profile": "mira", "sources": ["instagram"]})).status_code == 200


@async_test
async def test_connect_and_disconnect_emit_no_events(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        before = env.runtime.bus.last_seq
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", PUT_OK))
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        assert env.runtime.bus.last_seq == before


@async_test
async def test_deleting_the_project_removes_customer_topics_and_frees_the_session_and_profile(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid = await _project(env)
        ws = env.runtime.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (pid,))
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        env.customers.add_session("mira", "instagram_0000000000000000000000000000c001", cwd=ws, title="고객 C")
        env.customers.add_card("mira", "instagram_0000000000000000000000000000c001")
        await env.runtime.customers.run_once()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics WHERE origin_session_id IS NOT NULL") == 1
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE hermes_message_uid IS NOT NULL") == 1
        await env.ok(await env.delete(f"/projects/{pid}"))
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 0
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages") == 0
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_sessions") == 0
        # 같은 프로필을 새 프로젝트에 다시 연결하면 그 세션에 새 주제가 생긴다(Hermes 세션은 그대로)
        again = await _project(env, name="다시")
        ws2 = env.runtime.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (again,))
        env.customers.sessions["mira"][0] = type(env.customers.sessions["mira"][0])(
            id="instagram_0000000000000000000000000000c001", source="instagram", cwd=ws2, title="고객 C")
        await env.ok(await env.put(f"/projects/{again}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        await env.runtime.customers.run_once()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics WHERE project_id = ?", (again,)) == 1
