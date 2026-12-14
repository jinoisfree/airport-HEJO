"""현재 주제에 답하는 한국어 매일 요청의 미리보기. 등록·실행 권한은 부여하지 않는다."""

from dataclasses import dataclass
from datetime import datetime, timedelta
import re
from zoneinfo import ZoneInfo


@dataclass(frozen=True)
class Daily:
    first: datetime
    prompt: str


_SEOUL = ZoneInfo("Asia/Seoul")
_CLOCK = re.compile(
    r"(?:(오전|오후|아침)\s*)?([0-9]{1,2})"
    r"(?:\s*시(?:\s*([0-9]{1,2})\s*분|\s*(반)(?=에|\s|$))?|:([0-9]{2})(?![0-9:]))(?:\s*에)?"
)
_DAILY = re.compile(r"매일(?=$|[\s,0-9]|오전|오후|아침|내일|오늘)")
_START = re.compile(r"(오늘|내일)\s*부터")
_OTHER_TIME = re.compile(
    r"매일|매주|매달|매월|주말|평일|요일|오늘부터|내일|모레|부터|까지|마다|동안|"
    r"오전|오후|아침|저녁|새벽|정오|자정|시간대|현지|[0-9](?:시|분|초|월|일|:)|"
    r"^(?:쯤|전후|즈음|정도)|예약|취소|중지|중단|하지마|하지말|[?？]|UTC|GMT|[A-Z]{2}T"
)
_EXTERNAL = re.compile(
    r"에게|한테|께|고객|다른주제|다른대화|외부|채널|단톡|메신저|카톡|카카오|슬랙|텔레그램|"
    r"디스코드|메일|문자|전송|발송|공유|전달|보내|보낼|게시|올려|배포|발신|통지|"
    r"slack|telegram|discord|kakao|mail|sms|webhook|send|post|https?://|[@#]",
    re.IGNORECASE,
)


def _check_prompt(prompt: str) -> None:
    compact = "".join(prompt.split())
    if not compact or _OTHER_TIME.search(compact) or re.match(r"(경|반)(에|\s|$)", prompt):
        raise ValueError("매일 실행할 시각 하나와 할 일을 명확히 적어 주세요.")
    # 본인이 명시된 경우만 수신 조사 검사에서 제외한다. 복수 수신처는 그대로 검사한다.
    scoped = re.sub(r"(?<![가-힣])(?:나|저)(?:에게|한테)", "", prompt)
    if _EXTERNAL.search("".join(scoped.split())):
        raise ValueError("예약 결과는 현재 주제에서만 받을 수 있어요.")


def parse_daily(text: str, now: datetime) -> Daily | None:
    """일정 표현은 문장 앞에서만 소비한다. 일반 글은 통과시키고 불분명한 예약은 거절한다."""
    prompt = text.strip()
    if not _DAILY.search(prompt):
        return None
    if not (_CLOCK.search(prompt) or re.search(r"예약|알려|알림|보고해|보내|부터|반복|요약해|\d:", prompt)):
        return None
    daily = False
    start = clock = None
    while True:
        if not daily and (match := _DAILY.match(prompt)):
            daily = True
        elif start is None and (match := _START.match(prompt)):
            start = match[1]
        elif clock is None and (match := _CLOCK.match(prompt)):
            clock = match
        else:
            break
        prompt = prompt[match.end():].lstrip().removeprefix(",").lstrip()
    if not daily or clock is None:
        raise ValueError("매일 실행할 한국 시각과 할 일을 차례로 적어 주세요.")
    period, hours, minutes, half, digital = clock.groups()
    hour = int(hours)
    minute = 30 if half else int(minutes or digital or 0)
    if period:
        if not 1 <= hour <= 12:
            raise ValueError("오전·오후 시각은 1시에서 12시 사이로 적어 주세요.")
        hour = hour % 12 + (12 if period == "오후" else 0)
    elif digital is None and 1 <= hour <= 12:
        raise ValueError("오전·오후를 표시하거나 24시간제 시:분으로 적어 주세요.")
    if hour > 23 or minute > 59:
        raise ValueError("실행 시각을 확인해 주세요.")
    _check_prompt(prompt)
    if now.utcoffset() is None:
        raise ValueError("현재 시각에 시간대가 필요합니다.")
    local = now.astimezone(_SEOUL)
    first = local.replace(hour=hour, minute=minute, second=0, microsecond=0)
    if first <= local and start == "오늘":
        raise ValueError("오늘 실행할 시각이 이미 지났어요.")
    if start == "내일" or first <= local:
        first += timedelta(days=1)
    return Daily(first, prompt)
