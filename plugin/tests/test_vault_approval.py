"""앱의 확인을 다른 직원·작업·세션으로 옮기거나 여러 번 쓸 수 없다."""

from concurrent.futures import ThreadPoolExecutor

from hejo_app.head import vault_approval


def test_single_use_and_revocation(monkeypatch):
    now = 100.0
    monkeypatch.setattr(vault_approval, "monotonic", lambda: now)
    tickets = vault_approval.VaultTickets()
    binding = ("session-a", "atlas", "list")
    for other in [("session-b", "atlas", "list"), ("session-a", "nova", "list"),
                  ("session-a", "atlas", "remove")]:
        ticket = tickets.issue(*binding)
        assert not tickets.consume(ticket, *other)
        assert not tickets.consume(ticket, *binding)

    ticket = tickets.issue(*binding)
    assert not vault_approval.VaultTickets().consume(ticket, *binding)
    now += 60
    assert not tickets.consume(ticket, *binding)

    ticket = tickets.issue(*binding)
    now += 59.99
    with ThreadPoolExecutor(max_workers=8) as workers:
        assert sum(workers.map(lambda _: tickets.consume(ticket, *binding), range(32))) == 1
