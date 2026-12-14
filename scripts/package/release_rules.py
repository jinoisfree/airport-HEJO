"""앱 릴리스 규칙(빌드 번호·압축 파일 이름). build-app.sh와 publish-app.sh가 함께 쓰는 한 곳이다. 표준 라이브러리만 쓴다.

- 빌드 번호(CFBundleVersion)는 UTC 시각 12자리 `YYYYMMDDHHMM`(연도 2024~2099, 실제 있는 날짜·시각)이다. 개발용 `0`은 빌드에만 쓴다.
- 클라이언트는 더 작은 빌드를 받지 않으므로 미래 시각의 빌드를 한 번 게시하면 그 뒤로는 갱신이 막힌다. 그래서 게시는 지금 UTC
  시각에 `FUTURE_SLACK_MINUTES`분을 더한 값보다 큰 빌드를 거부한다(넘기는 옵션 없음).
- 게시 스크립트가 만드는 압축 파일 이름은 `HEJO-<버전>-<빌드 12자리>.zip`, 같은 빌드를 다른 바이트로 다시 게시할 때는
  `HEJO-<버전>-<빌드 12자리>-<sha256 앞 8자>.zip`이다. 게시 스크립트는 이 이름에 맞는 파일만 지운다.

명령줄: `python3 -I release_rules.py check-build <값> [--allow-dev]` → 올바르면 종료 0, 아니면 이유를 표준 오류에 쓰고 종료 1.
"""

from __future__ import annotations

import datetime as _dt
import re
import sys

DEV_BUILD = "0"
FUTURE_SLACK_MINUTES = 10
YEAR_MIN, YEAR_MAX = 2024, 2099
VERSION_PATTERN = r"[0-9A-Za-z._-]{1,64}"
ARCHIVE_NAME_RE = re.compile(r"HEJO-(?P<version>%s)-(?P<build>[0-9]{12})(?:-(?P<sha8>[0-9a-f]{8}))?\.zip" % VERSION_PATTERN)
TEMP_NAME_RE = re.compile(r"\.publish-(?:zip|json)-[0-9a-f]{12}\.tmp")
STAMP_FORMAT = "%Y%m%d%H%M"  # 출력(strftime)에만 쓴다


def build_problem(value: object) -> str | None:
    """빌드 번호가 올바른 UTC 시각 12자리가 아니면 이유(한국어 한 줄), 맞으면 None."""
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{12}", value):
        return "빌드 번호는 12자리 숫자 YYYYMMDDHHMM(UTC)여야 한다"
    year = int(value[:4])
    if not YEAR_MIN <= year <= YEAR_MAX:
        return "빌드 번호의 연도가 %d~%d가 아니다" % (YEAR_MIN, YEAR_MAX)
    try:  # 자리를 잘라 읽는다(strptime은 한 자리 월·일도 받아 자리를 잘못 나눌 수 있다)
        _dt.datetime(year, int(value[4:6]), int(value[6:8]), int(value[8:10]), int(value[10:12]))
    except ValueError:
        return "빌드 번호가 실제 있는 날짜·시각(월 1~12, 그 달의 날, 시 0~23, 분 0~59)이 아니다"
    return None


def latest_allowed(now: _dt.datetime | None = None) -> str:
    """게시할 수 있는 가장 큰 빌드 번호: 지금 UTC 시각 + FUTURE_SLACK_MINUTES분."""
    now = now or _dt.datetime.now(_dt.timezone.utc)
    return (now.astimezone(_dt.timezone.utc) + _dt.timedelta(minutes=FUTURE_SLACK_MINUTES)).strftime(STAMP_FORMAT)


def future_problem(value: str, now: _dt.datetime | None = None) -> str | None:
    """올바른 빌드 번호가 지금 시각 + 여유보다 크면 이유, 아니면 None."""
    limit = latest_allowed(now)
    if int(value) > int(limit):
        return "빌드 번호 %s가 지금 UTC 시각 + %d분(%s)보다 미래다" % (value, FUTURE_SLACK_MINUTES, limit)
    return None


def archive_name(version: str, build: str, sha8: str | None = None) -> str:
    name = "HEJO-%s-%s%s.zip" % (version, build, "-" + sha8 if sha8 else "")
    if not ARCHIVE_NAME_RE.fullmatch(name):
        raise ValueError("archive name")
    return name


def is_archive_name(name: str) -> bool:
    return ARCHIVE_NAME_RE.fullmatch(name) is not None


# 개발실 배포 묶음(make-bundle.sh) 폴더 이름: HEJO-Studio-<버전>-<빌드 12자리>. 개발용 빌드 0은 묶지 않는다.
BUNDLE_NAME_RE = re.compile(r"HEJO-Studio-(?P<version>%s)-(?P<build>[0-9]{12})" % VERSION_PATTERN)


def bundle_name(version: str, build: str) -> str:
    name = "HEJO-Studio-%s-%s" % (version, build)
    if not BUNDLE_NAME_RE.fullmatch(name) or build_problem(build):
        raise ValueError("bundle name")
    return name


def _main(argv: list[str]) -> int:
    if len(argv) not in (2, 3) or argv[0] != "check-build" or (len(argv) == 3 and argv[2] != "--allow-dev"):
        print("사용법: release_rules.py check-build <값> [--allow-dev]", file=sys.stderr)
        return 2
    value = argv[1]
    if len(argv) == 3 and value == DEV_BUILD:
        return 0
    problem = build_problem(value)
    if problem:
        print(problem, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
