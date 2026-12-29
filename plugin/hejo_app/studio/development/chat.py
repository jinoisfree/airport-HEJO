"""대화 모드 연결 규약. 개발 준비가 안 됐을 때 개발 담당과의 일반 주제를 일반 채팅과 같은 경로로 쓴다.

구현은 서버 조립부가 일반 채팅 서비스 위에 만든다. 개발 작업 서비스는 이 규약만 부른다.
"""

from __future__ import annotations

from typing import Callable, Protocol


class ChatPort(Protocol):
    def commit_delete(self, guard: dict) -> dict:
        """작업 잠금이 유지되는 동안 주제와 작업 삭제를 같은 트랜잭션에서 끝낸다."""

    def open(self, developer: str, title: str, key: str) -> str:
        """서버 관리 프로젝트 "AI 개발실 대화"에 개발 담당과의 주제를 만들고 topic_id를 돌려준다. key마다 하나다."""

    def send(self, topic_id: str, developer: str, text: str, client_message_id: str, *, written_by: str = "system") -> str:
        """일반 채팅과 같은 경로로 보내고 그 글의 id를 준다. client_message_id마다 한 번만 보낸다. written_by는 글을 실제로 쓴
        이(user·head·system, 계약 10절)이고, 말하지 않으면 서버가 만든 글이다."""

    def answers(self, topic_id: str, developer: str, message_id: str | None, client_message_id: str,
                private: Callable[[str, str], bool]) -> list[int]:
        """보낸 글 하나에 이어진 그 직원의 끝난 답들의 순번. 글 id를 모르면(None) 보낸 쪽 id로 찾는다. 이어졌는지 알 수 없는 답은 넣지
        않고, private(주제, 직원)이 참이면 하나도 주지 않는다. 답과 그 판정은 같은 때의 값이다. 읽지 못하면 예외다."""

    def forward(self, topic_id: str, developer: str, client_message_id: str, *, asked: tuple, seq: int,
                compose: Callable[[str | None], str]) -> str | None:
        """answers(*asked)가 준 답 하나를 다시 읽어 compose(글)로 만든 글을 send처럼 보낸다. 다른 글과 합쳐진 답은 글 대신 None을
        넘긴다. 다시 읽기와 보내기 사이에는 아무것도 끼지 않는다. 이제 줄 수 없는 답이면 보내지 않고 None, 읽지 못하면 예외다."""

    def delivery_open(self, topic_id: str, client_message_id: str) -> bool | None:
        """그 글의 전달이 대기·실행 중인지. 끝났으면(성공·실패) 거짓, 그 글이 없으면 None, 읽지 못하면 예외다."""

    def send_ended(self, topic_id: str, developer: str, text: str, client_message_id: str, *,
                   head_topic_id: str | None, head_message_id: str | None) -> None:
        """끝남 알림을 보내고, 헤드가 맡긴 일이면 그 답을 헤드에게 보고하게 잇는다. 실패하면 예외이고 같은 id로 다시 불러도 하나다."""

    def notice(self, topic_id: str, key: str, text: str) -> str | None:
        """헤드 대화에 안내 글을 넣고 글 id를 준다. key마다 한 번만 들어가고 헤드의 차례를 만들지 않는다. 넣을 곳이 없으면 None이다."""

    def interrupt(self, topic_id: str, developer: str) -> None:
        """진행 중인 답만 멈춘다."""

    def busy(self, topic_id: str) -> bool:
        """지금 답하는 중인지."""

    def messages(self, topic_id: str) -> list[dict]:
        """[{"seq": int, "author": "user" | "agent", "text": str}]. 생성 시각이 있으면 at도 전한다."""

    def talk(self, topic_id: str) -> list[dict]:
        """그 주제의 글 전부 [{topic, id, seq, author, profile, name, to, text, at}]. profile·name은 답한 직원과 표시 이름, to는 받은
        직원들이다. 한도가 없고 거르지 않는다(팀장이 자기 대화를 읽을 때 쓰며, 줄 수 있는 글은 LeadReads._talk이 고른다)."""


def notice(readiness: dict) -> str:
    """첫 요청 앞에 붙이는 한 줄 안내. 준비 상태 이유와 공식 안내 주소만 싣는다."""
    line = f"[개발 준비 안내] {readiness['message']}"
    if readiness.get("guide_url"):
        line += f" 안내: {readiness['guide_url']}"
    return line
