"""AX 스모크 BP1(채팅 머리 높이·메시지 목록 비율) 계산. `ax-helper frames` 출력(줄마다 `역할 x y 너비 높이`)을 파일로 받는다.

사용법: python3 -I check-layout.py <머리 AX 요소 frames> <대화 복사 버튼 frames> <AXScrollArea frames> <AXWindow frames>
- 머리: 라벨 `탑승권 HJ…, 제목, 상태` 요소(화면 소스 `Terminal/Header/BoardingPassHeader`의 안내 묶음 = 표 높이 64 전체)의 사각형.
  바깥 여백까지 합친 머리 높이 = (메시지 목록 위쪽 − 표 위쪽) − LIST_SPACING + HEADER_TOP_INSET.
  HEADER_TOP_INSET = 12(`BoardingPassMetrics.outerInsets.top`), LIST_SPACING = 10(`BoardingPassMetrics.listSpacing`, 표 아래 바깥 여백 0 뒤 목록까지 간격).
  소스 값이 바뀌면 같이 고친다(10단계 보완: 탑승권 표 64, 머리 ≤ 80, 시안 boarding-mock.html).
- 메시지 목록: 머리 가로 범위에 걸치고 머리 아래에 있는 AXScrollArea 중 가장 높은 것(입력창 안의 작은 스크롤 영역은 제외된다).
- 채팅 영역 높이 추정 = 창 아래쪽 − (머리 안쪽 줄 위쪽 − HEADER_TOP_INSET). 창 아래 여백까지 채팅 영역으로 치므로 실제 비율보다 낮게(엄격하게) 나온다.
  창 높이가 설계 원문의 '창 높이 700' 보다 작으면(최소 크기 680) 비율을 단정하지 않고 값만 알린다.
출력: `머리 <높이>pt(한도 80) 메시지목록 <높이>pt 채팅영역 <높이>pt 비율 <0.xx>` 한 줄(한도 80). 종료 코드 0 통과, 1 단정 실패(이유 출력), 3 측정 불가(요소 없음).
"""

from __future__ import annotations

import sys

HEADER_TOP_INSET = 12.0
LIST_SPACING = 10.0
TICKET_HEIGHT = 64.0
HEADER_MAX = 80.0
MIN_RATIO = 0.70
DESIGN_WINDOW_HEIGHT = 700.0


def read(path: str) -> list[tuple[str, float, float, float, float]]:
    rows = []
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            parts = line.split()
            if len(parts) == 5:
                rows.append((parts[0], *(float(value) for value in parts[1:])))
    return rows


def main() -> int:
    if len(sys.argv) != 5:
        print("사용법: check-layout.py <머리> <복사 버튼> <스크롤 영역> <창>")
        return 2
    header, button, scrolls, windows = (read(path) for path in sys.argv[1:5])
    if not header:
        print("머리 AX 요소를 찾지 못함")
        return 3
    _, hx, hy, hw, hh = header[0]
    center_x = hx + hw / 2
    problems: list[str] = []

    candidates = [s for s in scrolls if s[1] <= center_x <= s[1] + s[3] and s[2] >= hy]
    if not candidates:
        print("메시지 목록(AXScrollArea)을 찾지 못함")
        return 3
    _, sx, sy, sw, sh = max(candidates, key=lambda s: s[4])

    outer_header = (sy - hy) - LIST_SPACING + HEADER_TOP_INSET
    if outer_header > HEADER_MAX:
        problems.append(f"머리 높이 {outer_header:.0f}pt 가 한도 {HEADER_MAX:.0f}pt 를 넘음")
    if hh > TICKET_HEIGHT + 2:
        problems.append(f"탑승권 표 높이 {hh:.0f}pt 가 {TICKET_HEIGHT:.0f}pt 를 넘음")
    if button:
        _, bx, by, bw, bh = button[0]
        if not (hy - 4 <= by and by + bh <= hy + hh + 4):
            problems.append("'대화 복사' 버튼이 머리 줄 밖에 있음(머리와 같은 줄이어야 함)")
    else:
        problems.append("'대화 복사' 버튼 frame 을 읽지 못함")
    if sy < hy + hh - 1:
        problems.append("메시지 목록이 머리와 겹침(목록 위쪽이 머리 아래쪽보다 위)")

    window = next((w for w in windows if w[1] <= center_x <= w[1] + w[3] and w[2] <= hy <= w[2] + w[4]), None)
    ratio_note = "비율 미측정(창 frame 없음)"
    ratio = None
    chat_height = None
    if window:
        chat_top = hy - HEADER_TOP_INSET
        chat_height = window[2] + window[4] - chat_top
        ratio = sh / chat_height if chat_height > 0 else 0.0
        if window[4] >= DESIGN_WINDOW_HEIGHT:
            ratio_note = f"비율 {ratio:.2f}(기준 {MIN_RATIO:.2f} 이상)"
            if ratio < MIN_RATIO:
                problems.append(f"메시지 목록이 채팅 영역의 {ratio:.0%} 뿐(기준 {MIN_RATIO:.0%} 이상, 창 높이 {window[4]:.0f}pt)")
        else:
            ratio_note = f"비율 {ratio:.2f}(창 높이 {window[4]:.0f}pt < {DESIGN_WINDOW_HEIGHT:.0f}pt 라 단정 안 함)"
    summary = f"머리 {outer_header:.0f}pt(한도 {HEADER_MAX:.0f}) 메시지목록 {sh:.0f}pt 채팅영역 {chat_height if chat_height is not None else 0:.0f}pt {ratio_note}"
    print(summary)
    for problem in problems:
        print(problem)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
