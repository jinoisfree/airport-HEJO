"""개발실 사진(계약 **개발실 사진**): create·message·tab_create의 images, timeline의 images, 읽기 전용 image 명령.

탭 시험(test_development_archive_tabs)의 가짜 연결부·임시 git 저장소·실제 SQLite를 그대로 쓰고, 연결부의 사진 변환·
업로드 폴더 읽기는 임시 폴더로 시험한다. 실제 Paseo·~/.hermes는 쓰지 않는다.
"""

import base64
import os

import pytest

from hejo_app.studio.paseo import connector as conn_module
from hejo_app.studio.paseo.connector import PaseoConnector, timeline_item

import test_development_archive_tabs as base
from test_development_archive_tabs import cmd, create, denied, run, status

PNG = b"\x89PNG\r\n\x1a\n" + bytes(16)
JPEG = b"\xff\xd8\xff\xe0" + bytes(12)


def shot(data=PNG, mime="image/png"):
    return {"mime": mime, "data_base64": base64.b64encode(data).decode("ascii")}


class Paseo(base.Paseo):
    """사진 인자를 기록하고 image 조회에 답하는 가짜 연결부."""

    def __init__(self, repo):
        super().__init__(repo)
        self.images = {}                              # (session, image_id) → 연결부 반환값
        self.image_calls = []

    def ensure_workspace_session(self, request_id, *, images=None, **kwargs):
        out = super().ensure_workspace_session(request_id, **kwargs)
        self.calls["ensure_workspace_session"][-1]["images"] = images
        return out

    def ensure_tab(self, request_id, *, images=None, **kwargs):
        out = super().ensure_tab(request_id, **kwargs)
        self.calls["ensure_tab"][-1]["images"] = images
        return out

    def send(self, session, text, *, message_id, model=None, reasoning=None, images=None):
        self.sent.append((session, text, message_id, images))

    def image(self, session, image_id):
        self.image_calls.append((session, image_id))
        return self.images.get((session, image_id))


@pytest.fixture
def env(tmp_path):
    # 탭 시험의 고정 장치와 같은 구성이고 연결부만 사진 대역이다.
    repo = tmp_path / "work" / "tool"
    repo.mkdir(parents=True)
    base.git(repo, "init", "-q", "-b", "main")
    (repo / "README.md").write_text("base\n")
    base.git(repo, "add", "README.md")
    base.git(repo, "commit", "-q", "-m", "base")
    from types import SimpleNamespace
    state = SimpleNamespace(repo=repo, ready=["ready"], db=tmp_path / "hermes_home" / "hejo.db")
    state.targets = {"tool": SimpleNamespace(key="tool", repository="example-tools-repository", visibility="private",
                                             branch="main", paths=("src",), checkout=str(repo))}
    state.connector = Paseo(repo)
    state.chat = base.Chat()
    state.service = base.JobService(
        state.db, connector=state.connector, targets=lambda: dict(state.targets),
        inspect=lambda *a, **k: [], consent=lambda *a: False, pusher=lambda r: {},
        guest_tool=lambda job: {}, clock=lambda: 1000.0,
        readiness=lambda: {"state": state.ready[0], "message": "", "guide_url": None},
        chat=state.chat, admin=base.Admin())
    state.chat.jobs = state.service
    return state


# ---- 보내기 ----

def test_create_carries_images_to_the_first_request_once(env):
    job = create(env, images=[shot()])
    sent = env.connector.calls["ensure_workspace_session"]
    assert len(sent) == 1 and sent[0]["images"] == [shot()]
    # 같은 request_id·같은 사진 재전송은 같은 작업, 다른 사진은 409.
    assert create(env, images=[shot()])["job_id"] == job["job_id"]
    denied(409, create, env, images=[shot(JPEG, "image/jpeg")])
    denied(409, create, env)


def test_create_without_images_keeps_the_old_call_shape(env):
    create(env)
    assert env.connector.calls["ensure_workspace_session"][0]["images"] is None


def test_message_sends_images_to_the_paseo_session(env):
    job = create(env)
    out = run(env, job, "message", "req_msg_1", text="이 화면처럼", model=None, reasoning=None,
              images=[shot(), shot(JPEG, "image/jpeg")])
    session, text, _, images = env.connector.sent[-1]
    assert session == job["session"] and text == "이 화면처럼"
    assert images == [shot(), shot(JPEG, "image/jpeg")]
    assert out["job"]["revision"] == job["revision"] + 1
    # 같은 request_id에 다른 사진은 409(사진 지문이 본문 비교에 들어간다).
    denied(409, run, env, job, "message", "req_msg_1", text="이 화면처럼", model=None, reasoning=None,
           images=[shot()])


def test_message_without_images_sends_no_images(env):
    job = create(env)
    run(env, job, "message", "req_msg_1", text="계속", model=None, reasoning=None)
    assert env.connector.sent[-1][3] is None


def test_tab_create_and_tab_message_carry_images(env):
    job = create(env)
    out = run(env, job, "tab_create", "req_tab_1", prompt="따로 봐 줘", images=[shot()])
    assert env.connector.calls["ensure_tab"][-1]["images"] == [shot()]
    tab = out["tab"]
    job = out["job"]
    run(env, job, "message", "req_tab_msg_1", text="이것도", tab=tab, images=[shot()])
    assert env.connector.sent[-1][0] == tab and env.connector.sent[-1][3] == [shot()]


@pytest.mark.parametrize("images", [
    [{"mime": "image/svg+xml", "data_base64": base64.b64encode(PNG).decode()}],
    [{"mime": "image/png", "data_base64": "@@not-base64@@"}],
    [{"mime": "image/png", "data_base64": ""}],
    [{"mime": "image/png"}],
    [{"mime": "image/png", "data_base64": base64.b64encode(PNG).decode(), "path": "/tmp/x"}],
    [shot()] * 11,
    "not-a-list",
])
def test_bad_images_are_422(env, images):
    job = create(env)
    denied(422, run, env, job, "message", "req_bad_1", text="사진", model=None, reasoning=None, images=images)
    assert env.connector.sent == []


def test_images_over_total_limit_are_422(env, monkeypatch):
    from hejo_app.studio.development import policy
    monkeypatch.setattr(policy, "ATTACHMENT_MAX_BYTES", len(PNG) * 2)
    job = create(env)
    denied(422, run, env, job, "message", "req_big_1", text="사진", model=None, reasoning=None,
           images=[shot(), shot(), shot()])


def test_images_are_refused_where_they_cannot_reach_a_paseo_session(env):
    chat = base.chat_job(env)
    denied(422, run, env, chat, "message", "req_chat_msg", text="사진", model=None, reasoning=None, images=[shot()])
    env.ready[0] = "daemon_stopped"
    denied(422, create, env, request_id="req_chat_img", model=None, reasoning=None, images=[shot()])
    env.ready[0] = "ready"
    cmd(env, dict(command="lead_set", request_id="req_set_1", profile=base.LEAD))
    denied(422, create, env, request_id="req_lead_img", developer=base.LEAD, images=[shot()])
    lead = create(env, request_id="req_lead_1", developer=base.LEAD)
    denied(422, run, env, lead, "message", "req_lead_msg", text="팀장님", model=None, reasoning=None,
           images=[shot()])
    denied(422, run, env, lead, "message", "req_lead_msg2", text="팀장님", model=None, reasoning=None, to="lead",
           images=[shot()])
    assert env.connector.sent == []


# ---- 기록과 읽기 ----

def _photo_item(seq=1, **extra):
    raw = {"type": "user_message", "text": "이 화면 봐 줘", "messageId": "hejo-x",
           "images": [{"id": "upload_1", "fileName": "image.png", "mimeType": "image/png", "size": 70,
                       "path": "/somewhere/uploads/upload_1/image.png"}]}
    raw.update(extra)
    return timeline_item(raw, seq, "user", at="2026-01-01T00:00:00Z")


def test_status_timeline_shows_images_without_paths(env):
    job = create(env)
    plain = timeline_item({"type": "assistant_message", "text": "봤어요"}, 2, "parent", at="2026-01-01T00:00:01Z")
    env.connector.sessions[job["session"]]["items"] = [_photo_item(), plain]
    timeline = status(env, job)["timeline"]
    first = next(i for i in timeline if i["kind"] == "user_message")
    assert first["images"] == [{"id": "upload_1", "name": "image.png", "mime": "image/png", "size": 70}]
    assert "path" not in str(first)
    assert all("images" not in i for i in timeline if i["kind"] != "user_message")


def test_image_command_reads_only_through_the_connector(env):
    job = create(env)
    env.connector.images[(job["session"], "upload_1")] = {"id": "upload_1", "name": "image.png", "mime": "image/png",
                                                          "data": PNG}
    out = cmd(env, dict(command="image", job_id=job["job_id"], image_id="upload_1"))
    assert out == {"image": {"id": "upload_1", "name": "image.png", "mime": "image/png", "size": len(PNG),
                             "data_base64": base64.b64encode(PNG).decode()}}
    assert status(env, job)["job"]["revision"] == job["revision"]          # 읽기 전용
    denied(404, cmd, env, dict(command="image", job_id=job["job_id"], image_id="upload_9"))
    denied(404, cmd, env, dict(command="image", job_id=job["job_id"], image_id="upload_1", tab="ses_none"))
    denied(422, cmd, env, dict(command="image", job_id=job["job_id"], image_id="../etc"))
    chat = base.chat_job(env)
    denied(404, cmd, env, dict(command="image", job_id=chat["job_id"], image_id="upload_1"))


def test_image_is_not_a_capability(env):
    job = create(env)
    assert "image" not in status(env, job)["job"]["capabilities"]


# ---- 연결부 ----

def test_timeline_item_keeps_only_valid_image_fields():
    item = _photo_item()
    assert item["images"] == [{"id": "upload_1", "name": "image.png", "mime": "image/png", "size": 70}]
    bad = _photo_item(images=[{"id": "../x", "fileName": "a", "mimeType": "image/png", "size": 1}])
    assert "images" not in bad
    assert "images" not in timeline_item({"type": "user_message", "text": "글"}, 1, "user")


class _Conn:
    def __init__(self):
        self.sent = []

    def request(self, message, response_type, **kwargs):
        self.sent.append(message)
        return {"accepted": True}


def test_connector_send_puts_images_in_paseo_shape():
    c = PaseoConnector()
    conn = _Conn()
    c._with = lambda fn: fn(conn)
    sid = "12345678-1234-1234-1234-123456789abc"
    c.send(sid, "글", message_id="hejo-m1", images=[shot()])
    assert conn.sent[-1]["images"] == [{"data": shot()["data_base64"], "mimeType": "image/png"}]
    c.send(sid, "글", message_id="hejo-m2")
    assert "images" not in conn.sent[-1]


def _connector_with(tmp_path, monkeypatch, images):
    home = tmp_path / "paseo-home"
    (home / "uploads").mkdir(parents=True)
    c = PaseoConnector(home=home)
    c._resolve = lambda: (home, None)
    c._with = lambda fn: fn(None)
    entries = [{"item": {"type": "user_message", "text": "x", "images": images}}]
    monkeypatch.setattr(PaseoConnector, "_parent_entries", staticmethod(lambda conn, session, limit: entries))
    return home, c


SID = "12345678-1234-1234-1234-123456789abc"


def test_connector_reads_an_image_inside_the_upload_folder(tmp_path, monkeypatch):
    path = tmp_path / "paseo-home" / "uploads" / "upload_1" / "image.png"
    home, c = _connector_with(tmp_path, monkeypatch, [{"id": "upload_1", "fileName": "image.png",
                                                       "mimeType": "image/png", "size": len(PNG), "path": str(path)}])
    path.parent.mkdir()
    path.write_bytes(PNG)
    assert c.image(SID, "upload_1") == {"id": "upload_1", "name": "image.png", "mime": "image/png", "data": PNG}
    assert c.image(SID, "upload_2") is None


def test_connector_refuses_files_outside_uploads_links_and_non_images(tmp_path, monkeypatch):
    outside = tmp_path / "secret.png"
    outside.write_bytes(PNG)
    home, c = _connector_with(tmp_path, monkeypatch, [])
    folder = home / "uploads" / "upload_1"
    folder.mkdir()
    os.symlink(outside, folder / "link.png")
    (folder / "note.txt").write_bytes(b"text")
    cases = [
        {"id": "upload_1", "fileName": "secret.png", "mimeType": "image/png", "size": 1, "path": str(outside)},
        {"id": "upload_1", "fileName": "link.png", "mimeType": "image/png", "size": 1, "path": str(folder / "link.png")},
        {"id": "upload_1", "fileName": "note.txt", "mimeType": "text/plain", "size": 4, "path": str(folder / "note.txt")},
        {"id": "upload_1", "fileName": "x.png", "mimeType": "image/png", "size": 1, "path": "relative/x.png"},
        {"id": "upload_1", "fileName": "x.png", "mimeType": "image/png", "size": 1,
         "path": str(home / "uploads" / "x.png")},
    ]
    for case in cases:
        monkeypatch.setattr(PaseoConnector, "_parent_entries",
                            staticmethod(lambda conn, session, limit, case=case: [
                                {"item": {"type": "user_message", "text": "x", "images": [case]}}]))
        assert c.image(SID, "upload_1") is None, case["path"]


def test_connector_refuses_oversized_files(tmp_path, monkeypatch):
    home, c = _connector_with(tmp_path, monkeypatch, [])
    folder = home / "uploads" / "upload_1"
    folder.mkdir()
    (folder / "big.png").write_bytes(PNG * 4)
    monkeypatch.setattr(conn_module, "IMAGE_READ_LIMIT", len(PNG))
    monkeypatch.setattr(PaseoConnector, "_parent_entries", staticmethod(lambda conn, session, limit: [
        {"item": {"type": "user_message", "text": "x", "images": [
            {"id": "upload_1", "fileName": "big.png", "mimeType": "image/png", "size": 1,
             "path": str(folder / "big.png")}]}}]))
    assert c.image(SID, "upload_1") is None
