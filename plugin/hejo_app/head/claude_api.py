"""클로드 기억 연결의 입력 검증과 응답 모양(계약 6절)."""

from dataclasses import asdict
from threading import RLock

from .. import errors
from ..constants import HEAD_CLAUDE_MAX_FOLDERS, HEAD_CLAUDE_MAX_FILES, HEAD_MEMORY_LIMIT_DEFAULT, HEAD_MEMORY_LIMIT_MAX
from .api_ops import _query_int
from .types import ClaudeMemoryP, MemoryStoreP


def _invalid(field: str) -> errors.ApiError:
    return errors.ApiError(400, "invalid", "기억 폴더를 확인해 주세요.", {"field": field})


class ClaudeMemoryApi:
    def __init__(self, mem: MemoryStoreP, reader: ClaudeMemoryP):
        self.mem, self.reader = mem, reader
        self._settings_lock = RLock()

    def get(self) -> dict:
        with self._settings_lock:
            revision = self.mem.claude_settings()["revision"]
            return {"revision": revision, "folders": [asdict(f) for f in self.reader.folders()],
                    "candidates": self.reader.discover()}

    def put(self, body: dict) -> dict:
        if not isinstance(body, dict) or set(body) != {"revision", "folders"}:
            raise _invalid("folders")
        revision = body["revision"]
        if type(revision) is not int or revision < 0:
            raise _invalid("revision")
        if not isinstance(body["folders"], list) or len(body["folders"]) > HEAD_CLAUDE_MAX_FOLDERS:
            raise _invalid("folders")
        # 저장된 경로는 다시 검사하지 않는다. 폴더가 사라져도 끄거나 뺄 수 있고, 안전 검사는 읽을 때마다 한다.
        saved = [f["path"] for f in self.mem.claude_settings()["folders"]]
        folders = []
        for folder in body["folders"]:
            if (not isinstance(folder, dict) or set(folder) != {"path", "enabled"}
                    or not isinstance(folder["enabled"], bool)):
                raise _invalid("folders")
            path = folder["path"] if folder["path"] in saved else self.reader.normalize(folder["path"])
            if path is None or any(f["path"] == path for f in folders):
                raise _invalid("folders")
            folders.append({"path": path, "enabled": folder["enabled"]})
        with self._settings_lock:
            self.mem.save_claude_settings(revision, folders)
            self.reader.clear()
            return self.get()

    def discover(self, body: dict) -> dict:
        if not isinstance(body, dict) or set(body) != {"root"}:
            raise _invalid("root")
        root = self.reader.normalize(body["root"])
        if root is None:
            raise _invalid("root")
        return {"candidates": self.reader.discover(root)}

    def items(self, query: dict[str, str]) -> dict:
        cursor = query.get("cursor", "0")
        if not cursor.isascii() or not cursor.isdigit():
            raise errors.invalid_cursor()
        # 매우 긴 숫자도 끝 이후의 유효한 위치다. int 변환의 자릿수 한도를 넘기지 않는다.
        largest = HEAD_CLAUDE_MAX_FOLDERS * HEAD_CLAUDE_MAX_FILES
        start = int((cursor.lstrip("0") or "0")[:len(str(largest)) + 1])
        try:
            limit = _query_int(query, "limit", HEAD_MEMORY_LIMIT_DEFAULT, 1, HEAD_MEMORY_LIMIT_MAX)
        except ValueError:
            raise errors.invalid_request("limit은 범위 안의 정수여야 합니다.", "limit") from None
        items = self.reader.items(query.get("folder_id"))
        if query.get("q", "").strip():
            matches = {i.id for i in self.reader.search(query["q"], largest)}
            items = [i for i in items if i.id in matches]
        page = []
        for item in items[start:start + limit]:
            row = asdict(item)
            del row["body"]
            page.append(row)
        return {"items": page, "next_cursor": str(start + limit) if start + limit < len(items) else None}

    def item(self, memory_id: str) -> dict:
        item = self.reader.get(memory_id)
        if not item:
            raise errors.ApiError(404, "not_found", "클로드 기억을 찾을 수 없습니다.", {"id": memory_id})
        return asdict(item)
