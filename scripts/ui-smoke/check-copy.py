"""AX 스모크 H9(대화 복사) 클립보드 글 검사. 값(본문)은 출력하지 않고 줄 번호와 종류만 출력한다.

사용법: python3 -I check-copy.py <manifest.json> <클립보드 글 파일> <편명> <프로젝트 이름> <주제 제목>
  manifest: seed.py 가 쓴 시드 메시지 목록([{seq, kind, state, text, created_at}...]).
출력(표준 출력): 통과하면 `OK <메시지 줄 수>`, 아니면 실패 종류를 한 줄씩 낸 뒤 종료 코드 1.
확인하는 것(설계 원문 H9): 첫 줄 `HJ… <프로젝트> → <제목>`, 둘째 줄 빈 줄, 그다음 시드한 메시지 수만큼 `[YYYY-MM-DD HH:mm] 이름: 본문`이
시간순(seq 순)으로 있다. 이름은 사용자 '나', 직원은 한 가지로 일관된 다른 이름. 실패 답 `(실패)`·중지된 답 `(중지됨)`이 본문 뒤에 붙는다.
시각은 기기 시간대의 `YYYY-MM-DD HH:mm`(앱의 `ConversationExport`와 같다).
"""

from __future__ import annotations

import json
import re
import sys
from datetime import datetime, timezone

LINE = re.compile(r"^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2})\] (.+?): (.*)$")
MARKS = {"failed": " (실패)", "cancelled": " (중지됨)"}


def main() -> int:
    if len(sys.argv) != 6:
        print("사용법: check-copy.py <manifest> <클립보드 글 파일> <편명> <프로젝트> <제목>")
        return 2
    manifest_path, clip_path, code, project, title = sys.argv[1:6]
    with open(manifest_path, encoding="utf-8") as handle:
        manifest = json.load(handle)
    with open(clip_path, encoding="utf-8", errors="replace") as handle:
        text = handle.read()
    if text.endswith("\n"):
        text = text[:-1]
    lines = text.split("\n")
    problems: list[str] = []

    if not re.fullmatch(r"HJ\d+", code):
        problems.append("인자 오류: 편명 형식")
    if not lines or lines[0] != f"{code} {project} → {title}":
        problems.append("첫 줄이 'HJ… <프로젝트> → <제목>' 형식(편명·프로젝트·제목 일치)이 아님")
    if len(lines) < 2 or lines[1] != "":
        problems.append("둘째 줄이 빈 줄이 아님")
    body_lines = lines[2:]
    if len(body_lines) != len(manifest):
        problems.append(f"메시지 줄 수 {len(body_lines)}개, 시드한 메시지는 {len(manifest)}개")
    agent_names: set[str] = set()
    bad_format = bad_time = bad_name = bad_body = 0
    for index, (line, item) in enumerate(zip(body_lines, manifest), start=1):
        found = LINE.match(line)
        if not found:
            bad_format += 1
            if bad_format <= 3:
                problems.append(f"메시지 줄 {index}: '[YYYY-MM-DD HH:mm] 이름: 본문' 형식이 아님")
            continue
        when, name, body = found.groups()
        # 시각은 UTC 로 저장돼 있다. 기기 시간대로 바꿔 비교한다.
        expected_when = (
            datetime.strptime(item["created_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M")
        )
        if when != expected_when:
            bad_time += 1
            if bad_time <= 3:
                problems.append(f"메시지 줄 {index}: 시각이 시드한 값(기기 시간대)과 다름")
        if item["kind"] == "user":
            if name != "나":
                bad_name += 1
                if bad_name <= 3:
                    problems.append(f"메시지 줄 {index}: 사용자 이름이 '나'가 아님")
        else:
            agent_names.add(name)
            if name == "나":
                bad_name += 1
                if bad_name <= 3:
                    problems.append(f"메시지 줄 {index}: 직원 답의 이름이 '나'")
        expected_body = item["text"] + MARKS.get(item["state"], "")
        if body != expected_body:
            bad_body += 1
            if bad_body <= 3:
                problems.append(f"메시지 줄 {index}: 본문이 시드와 다름(순서가 바뀌었거나 실패·중지 표시 누락)")
    if len(agent_names) > 1:
        problems.append("직원 이름이 한 가지로 일관되지 않음")
    if problems:
        for problem in problems:
            print(problem)
        return 1
    print(f"OK {len(body_lines)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
