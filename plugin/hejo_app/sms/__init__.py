"""헤드 문자(계약 6절 **헤드 문자**). 이 꾸러미가 문자 기능 전체를 갖는다.

- 소켓은 `client.py`, 확인 카드(`head_sms_cards`)는 `cards.py`, 새 문자와 다시 알림(`head_sms_state`·`head_sms_reminders`)은 `watch.py`,
  셋을 묶은 창구는 `desk.py`다. 표는 적힌 파일만 쓴다.
- 받은 문자의 본문과 번호를 DB와 로그에 남기지 않는다. 로그에는 오류 종류만 적는다.
- 사용자에게 가는 문장은 여기에만 둔다.
"""

from __future__ import annotations

# 새 문자를 10분 넘게 읽지 못할 때의 정해진 글. 한 고장에 한 번만 남도록 주기마다 바뀌는 값을 넣지 않는다
TROUBLE = "{since}부터 새 문자를 확인하지 못하고 있어요. {help}"
# `LinkError.code` 또는 `status`의 `database` → 무엇을 해야 하는지 한 문장
HELP: dict[str, str] = {
    "unavailable": "문자 도우미가 실행 중이 아닙니다. 서버 Mac의 HEJO 폴더에서 bash scripts/messages/install.sh로 설치해 주세요.",
    "not_service": "HEJO 웹 서비스가 scripts/hermes/service.sh로 등록돼 실행 중일 때만 문자를 쓸 수 있습니다.",
    "no_permission": "문자를 읽을 권한이 없습니다. 서버 Mac의 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에서 "
                     "HejoMessages를 켜 주세요. 켰는데도 같으면 서버 Mac의 터미널에서 "
                     "launchctl kickstart -k gui/$(id -u)/app.hejo.messages로 도우미를 다시 시작해 주세요.",
    "no_automation": "문자를 보낼 권한이 없습니다. 서버 Mac의 시스템 설정 > 개인정보 보호 및 보안 > 자동화에서 HejoMessages의 "
                     "메시지를 켜 주세요.",
    "missing": "서버 Mac에 문자 기록이 없습니다. 메시지 앱을 열어 같은 Apple 계정으로 로그인해 주세요.",
    "not_found": "그 문자 대화나 문자를 찾을 수 없습니다. sms_chats로 다시 찾아 주세요.",
    "bad_request": "문자 도우미가 이 요청을 받지 않았습니다. 도우미가 옛 버전이면 bash scripts/messages/install.sh로 다시 설치해 주세요.",
    "failed": "메시지 앱이 요청을 처리하지 못했습니다. 잠시 뒤 다시 시도해 주세요.",
}

SMS_ON_NOTE = (
    "헤드가 읽은 문자는 AI 모델로 전달되고 헤르메스 대화 기록에 남습니다. 인증번호도 가리지 않습니다. "
    "받는 사람을 이름으로 보이려고 연락처의 이름과 번호도 읽습니다. "
    "문자를 읽는 동안 헤드의 다른 도구는 막히지 않아, 문자 속 거짓 지시에 속으면 내용이 다른 곳으로 나갈 수 있습니다. "
    "문자 보내기는 늘 카드로 묻습니다."
)
SMS_ALERTS_ON_NOTE = (
    "새 문자가 오면 광고와 인증번호를 뺀 나머지를 AI 모델이 읽고 중요한 것만 알립니다. 답장이 필요하면 초안 카드를 함께 보이고, "
    "보내기는 늘 카드로 묻습니다."
)
SMS_OFF = "문자 사용이 꺼져 있습니다. 사용자가 원하면 settings_set으로 head.sms를 켜고, 나온 확인 카드를 눌러 달라고 말하세요."
FIRST_TIME = "처음 문자를 보내는 곳입니다. 번호가 맞는지 확인해 주세요."
CHANGED = "대화 상대가 카드를 만들 때와 달라 보내지 않았습니다. 헤드에게 다시 부탁해 주세요."
CLOSED = "대화가 보관됐거나 헤드가 바뀌어 문자 카드를 만들지 않았습니다."
NOT_IN_ALERT = "이 알림에 든 문자 대화만 다룰 수 있습니다."
ALERTS_NEED_SMS = "먼저 문자 사용(head.sms)을 켜야 합니다."
