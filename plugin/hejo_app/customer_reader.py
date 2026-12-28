"""`CustomerSessionReader`의 실제 구현(10단계, 계약 2절·16절): 연결 프로필의 Hermes 세션 저장소를 공개 저장 인터페이스
(`persistence_assembly.open_persistence_reader`)로 **읽기만** 한다. 저장소를 만들거나 이행·복구하지 않는다.

읽기 실패는 `CustomerSessionsUnavailable`(사유 코드)이고 발견 주기가 그 주기만 건너뛴다. 저장소 파일이 아직 없으면 오류가 아니라
빈 결과다(고객이 아직 없음). 사유는 `HermesCompat`에도 알려 `GET /health`의 `hermes.missing`에 보인다. Hermes 모듈은 함수 안에서만
지연 import한다.
"""

from __future__ import annotations

from typing import Any, Callable

from .hermes_gateway import HermesCompat, profile_home
from .runner import CustomerRow, CustomerSession, CustomerSessionsUnavailable, HermesError, HermesUnavailable

RESUMED_SOURCE = "desktop"  # HEJO에서 답한 고객 대화의 `source`. Hermes가 이어받으며 바꾸므로 출처는 세션 id의 앞부분으로 가린다


class PersistenceCustomerSessions:
    def __init__(self, compat: HermesCompat | None = None) -> None:
        self._compat = compat

    def _note(self, reason: str | None) -> None:
        if self._compat is not None:
            self._compat.note_reader(reason)

    def _read(self, profile: str, work: Callable[[Any, Any], Any], empty: Any) -> Any:
        try:
            home = profile_home(profile)
        except HermesUnavailable as exc:
            self._note("hermes_import_failed")
            raise CustomerSessionsUnavailable("hermes_import_failed") from exc
        except HermesError as exc:
            self._note("profile_dir_unresolved")
            raise CustomerSessionsUnavailable("profile_dir_unresolved") from exc
        try:
            import persistence  # type: ignore[import-not-found]
            from persistence.conversation import messages as msgs, sessions as sess  # type: ignore[import-not-found]
            from persistence_assembly import open_persistence_reader, profile_scope, store_exists  # type: ignore[import-not-found]
        except ImportError as exc:
            self._note("hermes_import_failed")
            raise CustomerSessionsUnavailable("hermes_import_failed") from exc
        try:
            if not store_exists(profile_scope(home=home)):
                self._note(None)
                return empty  # 저장소가 아직 없다(고객이 아직 없음)
            with open_persistence_reader(home) as store:
                value = work(store, (sess, msgs))
        except (AttributeError, TypeError) as exc:  # 공개 이름·시그니처가 바뀜(버전 차이)
            self._note("hermes_api_changed")
            raise CustomerSessionsUnavailable("hermes_api_changed") from exc
        except persistence.PersistenceError as exc:
            reason = "db_locked" if type(exc).__name__ == "StoreContention" else "db_error"
            self._note(reason)
            raise CustomerSessionsUnavailable(reason) from exc
        except Exception as exc:  # noqa: BLE001 - 읽기 실패는 사유 코드만 올린다(예외 메시지·경로는 올리지 않는다)
            self._note("read_failed")
            raise CustomerSessionsUnavailable("read_failed") from exc
        self._note(None)
        return value

    def list_root_sessions(self, profile: str, sources: tuple[str, ...]) -> list[CustomerSession]:
        def work(store: Any, mods: tuple[Any, Any]) -> list[CustomerSession]:
            sess = mods[0]
            query = sess.SessionQuery(sources=(*sources, RESUMED_SOURCE), include_children=False, project_compression_tips=False,
                                      include_archived=True, include_hidden=True)
            found: list[tuple[float, CustomerSession]] = []
            for entry in store.sessions.list_sessions(query, sess.SessionWindow(limit=None)):
                row = entry.session
                session_id = str(row.session_id)
                source = next((s for s in sources if session_id.startswith(f"{s}_")), None)
                if source is None:
                    continue  # 고객 대화가 아니다. 주기마다 도는 조회라 이런 세션의 계보는 읽지 않는다
                lineage = store.lineage.lineage(session_id)
                if lineage and str(lineage[0]) != session_id:
                    continue  # 압축으로 이어진 뒤쪽 세션
                found.append((float(row.started_at or 0), CustomerSession(
                    id=session_id, source=source, cwd=row.cwd or None, title=row.title or None)))
            found.sort(key=lambda item: item[0])  # 오래된 고객부터(편명이 문의 순서를 따르게)
            return [session for _, session in found]

        return self._read(profile, work, [])

    def read_history(self, profile: str, root_session_id: str) -> list[CustomerRow]:
        def work(store: Any, mods: tuple[Any, Any]) -> list[CustomerRow]:
            msgs = mods[1]
            request = msgs.TranscriptRead(view=msgs.TranscriptView.DISPLAY)
            rows: list[CustomerRow] = []
            seen: set[Any] = set()
            for segment in store.lineage.chain(root_session_id) or ():
                for record in store.messages.read_transcript(segment, request):
                    row = record.as_wire_row()
                    if row.get("_compressed_summary"):
                        continue
                    identity = row.get("message_uid") or row["id"]
                    if identity in seen:
                        continue
                    seen.add(identity)
                    metadata = row.get("display_metadata")
                    rows.append(CustomerRow(
                        id=int(row["id"]), role=str(row.get("role") or ""), message_uid=row.get("message_uid") or None,
                        content=row.get("content") if isinstance(row.get("content"), str) else None,
                        tool_calls=tuple(c for c in (row.get("tool_calls") or ()) if isinstance(c, dict)),
                        display_metadata=metadata if isinstance(metadata, dict) else None,
                        timestamp=float(row.get("timestamp") or 0),
                    ))
            return rows

        return self._read(profile, work, [])
