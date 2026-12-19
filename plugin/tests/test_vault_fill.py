"""vault_fill 기본 거부와 시험 전용 배타 대역(계획 3절 6번, AC04B·04C).

실제 브라우저·관리자·클립보드에 연결하지 않는다. 비밀 대신 시험 표식만 쓴다.
"""

import logging

import pytest

from hejo_app.head import vault_fill
from hejo_app.head.vault_fill import BLOCKED, EXCLUSIVE_FILL, FILLED, FillSpec, fill
from hejo_app.head.vault_payment import PaymentTarget

MARKER = b"HEJO-FILL-TEST-MARKER-0001"
ORIGIN = "https://example.com"
URL = ORIGIN + "/login"


def _target(**over):
    base = dict(profile="mira", window="w1", tab="t1", document="d1", navigation=1, url=URL, field="password")
    base.update(over)
    return PaymentTarget(**base)


def _spec(origin=ORIGIN, **over):
    t = _target(**over)
    return FillSpec(t.profile, t.window, t.tab, t.document, t.navigation, t.url, t.field,
                    origin, _target().digest(ORIGIN))


class Document:
    """가상 문서. 입력 이벤트에 숨은 제출을 걸 수 있고, 다른 연결의 DOM 읽기를 기록한다."""

    def __init__(self, hidden_submit=False):
        self.value = b""
        self.submits = 0
        self.hidden_submit = hidden_submit
        self.observed = []  # 다른 연결이 읽은 값

    def observe(self):
        self.observed.append(bytes(self.value))

    def input(self, data):
        self.observe()  # 입력 시점 사이에 다른 연결이 읽으려 한다
        self.value = bytes(data)
        self.observe()
        if self.hidden_submit:
            self.submits += 1  # 표식 없는 자동 제출
        self.observe()


class Adapter:
    """시험 전용 어댑터. exclusive=True는 시험 대역에서만 쓰는 가정이다."""

    def __init__(self, doc, *, exclusive, current=None, current_after=None):
        self.doc = doc
        self.capabilities = frozenset({EXCLUSIVE_FILL}) if exclusive else frozenset()
        self._current = current or _target()
        self._after = current_after
        self.reads = 0
        self.fills = 0
        self.fill_matched = []

    def current(self, spec):
        self.reads += 1
        if self._after is not None and self.reads >= 2:
            return self._after
        return self._current

    def fill_field(self, target, secret):
        self.fills += 1
        self.fill_matched.append(bytes(secret) == MARKER)
        if EXCLUSIVE_FILL in self.capabilities:
            # 배타 대역: 실행기 밖의 읽기와 제출이 막힌 상태를 흉내 낸다.
            self.doc.value = b"<filled>"
        else:
            self.doc.input(secret)
        return True


class Reader:
    def __init__(self, value=MARKER):
        self.calls = 0
        self.issued = []
        self.value = value

    def __call__(self):
        self.calls += 1
        secret = bytearray(self.value)
        self.issued.append(secret)
        return secret


def _no_marker(doc):
    return all(MARKER not in seen for seen in doc.observed) and MARKER not in doc.value


# ── 배타 기능 없음: 기본 거부 ────────────────────────────────────────

def test_without_exclusive_blocks_before_reading(caplog):
    caplog.set_level(logging.DEBUG)
    doc = Document()
    adapter, reader = Adapter(doc, exclusive=False), Reader()
    assert fill(adapter, _spec(), reader) == BLOCKED
    assert reader.calls == 0 and adapter.fills == 0 and adapter.reads == 0
    assert doc.submits == 0 and _no_marker(doc)
    assert MARKER.decode() not in caplog.text


@pytest.mark.parametrize("caps", [None, set(), {EXCLUSIVE_FILL}, [EXCLUSIVE_FILL], frozenset({"fill"})])
def test_capability_must_be_frozenset_with_exclusive(caps):
    adapter, reader = Adapter(Document(), exclusive=False), Reader()
    adapter.capabilities = caps
    assert fill(adapter, _spec(), reader) == BLOCKED
    assert reader.calls == 0 and adapter.fills == 0


def test_observer_between_inputs_sees_nothing_without_exclusive():
    """다른 연결이 입력 시점 사이에 DOM을 읽는 대역. 대조군으로 검출력을 먼저 확인한다."""
    control = Document()
    control.input(MARKER)
    assert not _no_marker(control)  # 대조군: 직접 입력하면 관측 대역이 표식을 본다

    doc = Document()
    for _ in range(3):
        doc.observe()
    assert fill(Adapter(doc, exclusive=False), _spec(), Reader()) == BLOCKED
    doc.observe()
    assert _no_marker(doc)


def test_hidden_auto_submit_gets_no_input_without_exclusive():
    """입력 이벤트에 숨은 제출을 건 문서. 입력이 0이므로 무승인 제출도 0이다."""
    control = Document(hidden_submit=True)
    control.input(b"x")
    assert control.submits == 1  # 대조군: 입력하면 숨은 제출이 걸린다

    doc = Document(hidden_submit=True)
    adapter, reader = Adapter(doc, exclusive=False), Reader()
    assert fill(adapter, _spec(), reader) == BLOCKED
    assert doc.submits == 0 and adapter.fills == 0 and reader.calls == 0


def test_product_ego_adapter_does_not_declare_exclusive():
    vault_ego = pytest.importorskip("hejo_app.head.vault_ego")
    cls = getattr(vault_ego, "EgoFillTarget", None)
    if cls is None:
        pytest.skip("EgoFillTarget 없음")
    assert EXCLUSIVE_FILL not in getattr(cls, "capabilities", frozenset())


def test_module_has_no_submit_path():
    import inspect
    source = inspect.getsource(vault_fill)
    assert ".submit(" not in source and "submit_" not in source


# ── 시험 전용 배타 대역 ─────────────────────────────────────────────

def test_exclusive_double_fills_once_and_wipes(caplog):
    caplog.set_level(logging.DEBUG)
    doc = Document(hidden_submit=True)
    adapter, reader = Adapter(doc, exclusive=True), Reader()
    result = fill(adapter, _spec(), reader)
    assert result == FILLED
    assert reader.calls == 1 and adapter.fills == 1 and adapter.fill_matched == [True]
    assert reader.issued[0] == bytearray(len(MARKER))  # 사용 후 0으로 덮어씀
    assert doc.submits == 0 and _no_marker(doc)
    assert MARKER.decode() not in caplog.text and MARKER.decode() not in repr(result)


def test_same_spec_cannot_fill_twice():
    spec = _spec()
    first = Adapter(Document(), exclusive=True)
    assert fill(first, spec, Reader()) == FILLED
    second, reader = Adapter(Document(), exclusive=True), Reader()
    assert fill(second, spec, reader) == BLOCKED
    assert reader.calls == 0 and second.fills == 0


@pytest.mark.parametrize("current", [
    _target(document="d2"),
    _target(navigation=2),
    _target(tab="t2"),
    _target(window="w2"),
    _target(profile="other"),
    _target(field="username"),
    _target(url=URL + "?next=1"),
    _target(url="https://example.com.attacker.test/login"),
    _target(url="https://examp1e.com/login"),
    _target(url="http://example.com/login"),
])
def test_exclusive_rejects_changed_target_before_reading(current):
    adapter, reader = Adapter(Document(), exclusive=True, current=current), Reader()
    assert fill(adapter, _spec(), reader) == BLOCKED
    assert reader.calls == 0 and adapter.fills == 0


def test_exclusive_rejects_target_changed_after_read_and_wipes():
    adapter = Adapter(Document(), exclusive=True, current_after=_target(document="d2"))
    reader = Reader()
    assert fill(adapter, _spec(), reader) == BLOCKED
    assert reader.calls == 1 and adapter.fills == 0
    assert reader.issued[0] == bytearray(len(MARKER))


@pytest.mark.parametrize("origin", [
    "http://example.com", "https://example.com.attacker.test", "https://examp1e.com",
    "https://EXAMPLE.com", "https://example.com:443", "https://example.com/",
])
def test_exclusive_rejects_bad_or_lookalike_origin(origin):
    adapter, reader = Adapter(Document(), exclusive=True), Reader()
    assert fill(adapter, _spec(origin=origin), reader) == BLOCKED
    assert reader.calls == 0 and adapter.fills == 0


def test_spec_with_wrong_approved_digest_is_blocked():
    spec = _spec()
    bad = FillSpec(spec.staff, spec.window, spec.tab, spec.document, spec.navigation, spec.url,
                   spec.field, spec.origin, "0" * 64)
    adapter, reader = Adapter(Document(), exclusive=True), Reader()
    assert fill(adapter, bad, reader) == BLOCKED
    assert reader.calls == 0


@pytest.mark.parametrize("value", [None, b"bytes", bytearray()])
def test_missing_or_wrong_secret_type_is_blocked(value):
    adapter = Adapter(Document(), exclusive=True)
    assert fill(adapter, _spec(), lambda: value) == BLOCKED
    assert adapter.fills == 0


def test_adapter_error_hides_secret_and_wipes(caplog):
    caplog.set_level(logging.DEBUG)

    class Leaky(Adapter):
        def fill_field(self, target, secret):
            raise RuntimeError("leak " + bytes(secret).decode())

    adapter, reader = Leaky(Document(), exclusive=True), Reader()
    assert fill(adapter, _spec(), reader) == BLOCKED  # 예외를 다시 던지지 않는다
    assert reader.issued[0] == bytearray(len(MARKER))
    assert MARKER.decode() not in caplog.text


def test_read_error_message_not_logged(caplog):
    caplog.set_level(logging.DEBUG)

    def boom():
        raise RuntimeError(MARKER.decode())

    assert fill(Adapter(Document(), exclusive=True), _spec(), boom) == BLOCKED
    assert MARKER.decode() not in caplog.text


def test_spec_repr_hides_target():
    assert URL not in repr(_spec()) and "mira" not in repr(_spec())
