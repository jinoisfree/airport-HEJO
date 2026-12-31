"""헤드 갈래의 작업 사본 경계. 임시 저장소만 쓴다."""

import pytest

from test_lead_material import FAKE_GH, PaseoConnector, commit, daemon, daemon_entry, git, write
from hejo_app.studio.development import branch_files as files
from hejo_app.studio.development.material import Denied


@pytest.fixture
def pair(tmp_path):
    main, work = (tmp_path.resolve() / name for name in ("main", "work"))
    git(tmp_path, "init", "-q", str(main))
    base = commit(main, {"plugin/a.py": "before\n", "plugin/delete.py": "gone\n"})
    git(main, "worktree", "add", "-qb", "feature", str(work))
    return str(main), work, base


def test_all_layers(pair):
    main, work, base = pair
    commit(work, {"plugin/a.py": "committed\n"})
    git(work, "rm", "plugin/delete.py")
    write(work, {"plugin/new.py": "staged\n"})
    git(work, "add", "plugin/new.py")
    write(work, {"plugin/a.py": "committed\nworking\n", "plugin/untracked.py": FAKE_GH + "\n" + "가" * 25000 + "끝"})
    ref = files.bind(main, "feature", base)
    assert ref == files.bind(main, str(work), base)
    snap = files.read(main, ref)
    assert "-before" in snap.text and "+committed" in snap.text and "+working" in snap.text
    assert "-gone" in snap.text and "+staged" in snap.text and "끝" in snap.text
    assert FAKE_GH not in snap.text and "[가림]" in snap.text
    assert snap == files.read(main, ref)
    write(work, {"plugin/a.py": "changed"})
    assert snap.basis != files.read(main, ref).basis
    git(work, "switch", "-qc", "other")
    with pytest.raises(Denied):
        files.read(main, ref)


def test_only_registered_worktrees(pair):
    main, work, base = pair
    link = work.parent / "alias"
    link.symlink_to(work)
    other = work.parent / "other"
    git(work, "clone", "-q", main, str(other))
    for path in (other, link, work / "plugin", str(work) + "/../work", "../work"):
        with pytest.raises(Denied):
            files.bind(main, str(path), base)
    for bad in ("HEAD", "--help", "0" * 40):
        with pytest.raises(Denied):
            files.bind(main, str(work), bad)


def test_skip_links_private_and_nested(pair):
    main, work, base = pair
    outside = work.parent / "outside"
    outside.write_text("hidden")
    (work / "plugin/a.py").unlink()
    (work / "plugin/a.py").symlink_to(outside)
    (work / "plugin/sub").symlink_to(work.parent)
    (work / "plugin/hard.py").hardlink_to(outside)
    git(work, "init", "-q", "plugin/tmp")
    write(work, {"plugin/tmp/a.py": "hidden", ".env.py": "hidden", "private.txt": "hidden"})
    snap = files.read(main, files.bind(main, "feature", base))
    assert "hidden" not in snap.text and "읽지 못함" in snap.text


def test_report_checks_session_folder_and_only_last_message(daemon):
    conn = PaseoConnector(daemon.home, daemon.endpoint, timeout=2)
    agent = daemon.add_agent()
    daemon.timelines[agent] = [
        daemon_entry(1, "private", "user_message"), daemon_entry(2, "earlier"),
        daemon_entry(3, "검증" * 25000 + "끝"), daemon_entry(4, "private", "reasoning")]
    assert conn.branch_report(agent, "/other") is None
    assert conn.branch_report(agent, "/w") == {"status": "idle", "report": "검증" * 25000 + "끝"}
    daemon.agents[agent]["id"] = "wrong"
    assert conn.branch_report(agent, "/w") is None


def test_pages_reject_mixed_versions():
    body = "가" * 45000 + "끝"
    first = files.page("base", body)
    second = files.page("base", body, first["next"])
    last = files.page("base", body, second["next"])
    assert first["text"] + second["text"] + last["text"] == body
    assert len(first["text"]) == 20000 and "next" not in last
    for base, value in [("base", body + "!"), ("other", body)]:
        with pytest.raises(Denied, match="restart"):
            files.page(base, value, first["next"])


def test_when_paseo_slow_only_report_missing(monkeypatch):
    import threading
    from hejo_app.studio.development import branch_files
    release = threading.Event()

    def slow(*args):
        assert release.wait(4)
        return {"status": "idle", "report": "late"}

    try:
        monkeypatch.setattr(branch_files, "WAIT", 0.05)
        assert "읽지 못함" in files.report(slow, "a", "/w")
    finally:
        release.set()
    fast = lambda *args: {"status": "idle", "report": "판정 " + FAKE_GH}
    assert files.report(fast, "a", "/w") == "idle\n판정 [가림]"


def test_record_not_a_session_browser(pair, daemon):
    from hejo_app.studio.development import branches
    main, work, base = pair
    worker, verifier = daemon.add_agent(), daemon.add_agent()
    initial = branches.link(main, "테스트", "feature", worker, verifier, "첫 지시", base)
    item = branches.update(initial, "추가 지시 " + FAKE_GH)
    closed = branches.update(item, finish=True)
    assert initial["state"] == "open" and closed["state"] == "closed"
    assert initial["instructions"] == ["첫 지시"]
    calls = []

    def port(method, agent, root):
        calls.append((method, agent, root))
        return {"status": "idle", "report": "구현" if agent == worker else "판정"}

    def ask(part):
        return branches.inspect(main, closed, part, port)["text"]

    assert "추가 지시 [가림]" in ask("instructions") and not calls
    assert "판정" in ask("verification") and "구현" in ask("implementation")
    assert calls == [("branch_report", agent, str(work)) for agent in (verifier, worker)]
    with pytest.raises(Denied):
        ask(daemon.add_agent())
    with pytest.raises(Denied):
        branches.update(closed, "새 지시")
    with pytest.raises(Denied):
        branches.link(main, "기타", "feature", "prefix", verifier, "지시", base)
    git(work, "switch", "-qc", "unrelated")
    with pytest.raises(Denied):
        ask("verification")
    assert len(calls) == 2


def test_nested_repo_inside_plan_path(pair):
    from hejo_app.studio.development import material
    _, work, _ = pair
    plan = "docs/changes/other/handoff.md"
    write(work, {plan: "plan"})
    assert material._working_file(str(work), plan) == b"plan"
    git(work, "init", "-q", "docs/changes/other")
    assert material._working_file(str(work), plan) is None
