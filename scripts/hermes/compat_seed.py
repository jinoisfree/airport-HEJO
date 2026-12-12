"""업데이트 전 검사기의 고객 세션 씨앗(후보 Hermes의 파이썬으로 돈다). 공개 저장 인터페이스만 쓴다(계약 16절).

`python compat_seed.py <프로필 홈> <작업 폴더>`: 그 프로필 저장소에 메시징 출처(`instagram`) 고객 세션 하나를 만든다.
압축 계보 2구간(뿌리 → 이어진 세션), 이어진 세션의 요약 행, 같은 `message_uid`로 다시 실린 행, 카드 행(`conduit_show` 도구 호출 +
`display_metadata.customer_delivery_id`), 카드 없는 고객 글 행. 기대 결과(가져오기): 카드 1개, 글 1개. 출력은 개수뿐이다.
"""

from __future__ import annotations

import json
import sys
import time
from pathlib import Path


def main() -> int:
    home, workspace = Path(sys.argv[1]), str(Path(sys.argv[2]).resolve())
    from persistence.conversation.messages import NewMessage
    from persistence.conversation.sessions import NewSession
    from persistence_assembly import open_persistence, profile_scope

    root, tip = "instagram_hejocompat0000000000000000a1", "instagram_hejocompat0000000000000000a2"
    now = time.time()
    board = {"cards": [{"type": "draft", "title": "답장 초안", "body": "주문 확인 후 2일 안에 보내 드립니다."}], "next": ["승인", "수정"], "markdown": "**답장 초안**"}
    store = open_persistence(profile_scope(home=home))
    try:
        store.sessions.create(NewSession(session_id=root, source="instagram", cwd=workspace))
        store.sessions.set_title(root, "고객 A")
        store.messages.append(root, NewMessage(role="user", content="배송은 언제 시작되나요?", timestamp=now, message_uid="u-1"))
        store.messages.append(root, NewMessage(role="assistant", content="확인해 볼게요.", timestamp=now + 1, message_uid="a-1",
                                               display_metadata={"customer_delivery_id": "cd-text-1"}))
        store.sessions.end(root, "compression")
        store.sessions.create(NewSession(session_id=tip, source="instagram", cwd=workspace, parent_session_id=root))
        store.messages.append(tip, NewMessage(role="assistant", content="(요약) 배송 문의", timestamp=now + 2, compressed_summary=True))
        store.messages.append(tip, NewMessage(role="assistant", content="확인해 볼게요.", timestamp=now + 1, message_uid="a-1",
                                              display_metadata={"customer_delivery_id": "cd-text-1"}))
        call = {"id": "call_card1", "type": "function", "function": {"name": "conduit_show", "arguments": json.dumps(board, ensure_ascii=False)}}
        store.messages.append(tip, NewMessage(role="assistant", content=None, timestamp=now + 3, message_uid="c-1", tool_calls=(call,),
                                              display_metadata={"customer_delivery_id": "cd-card-1"}))
        store.messages.append(tip, NewMessage(role="tool", content=json.dumps({"ok": True}), timestamp=now + 3, tool_name="conduit_show",
                                              tool_call_id="call_card1"))
        lineage = store.lineage.lineage(tip)
    finally:
        store.close()
    print(f"seeded sessions=2 lineage={len(lineage)}")
    return 0 if len(lineage) == 2 else 1


if __name__ == "__main__":
    sys.exit(main())
