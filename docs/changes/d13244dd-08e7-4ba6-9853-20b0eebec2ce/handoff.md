# 관제실 날파리 사냥(phone-hunt) 모션 추가 — 계획·인계

## 0. 기준
- base_commit: `7d72374a6432d3acfc5b0a53f96a25522f0c278e` (브랜치 `hejo/v1`)
- 문서 버전: v2(계획 검증 R1~R4 반영, plan-review.md) / 작성일: 2026-12-21 / 운영 모드: 병렬개발(이 대화가 계획·자원 생성·통합·점검·커밋)
- 위험도: 일반(화면 동작 의미 변경. 저장 형식·공개 계약·권한 변경 없음, 계약 문서 무관)
- 사용자 확인: 쉬기 무작위 행동으로 넣기, 배경과 펫 행동 분리, 비율(아래 표) 모두 사용자 확정

## 1. 원본 자료
- 사용자 업로드 번들 `HEJO-phone-hunt.bundle`(git bundle, 커밋 625768d). 저장소에 넣지 않는다.
- 렌더 결과(무손실 1482×1062 PNG 242컷)는 `render.sh`로 임시 폴더에서 만든다. GIF는 색이 줄어 쓰지 않는다.
- 확인 사실(무손실 PNG 기준):
  - 1번 컷 = `src/png/phone/01.png`(바이트 동일) = 앱 `phone-01` 자세. 마지막 컷도 같다.
  - 연속 동일 컷을 합치면 **213컷**, 한 바퀴 **9680ms**. 합쳐지는 곳: 원본 1–10(→1번 컷 400ms), 153–163(→144번 컷 440ms), 232–242(→213번 컷 440ms). 나머지는 모두 40ms.
  - 날파리(`fly`)와 짜증 풍선(`thought`)은 창 영역(하늘·활주로) 위를 지나간다. 현재 `OfficeScenery`는 `window-idle` 마스크로 창밖을 칠하고 하늘은 불투명 그라데이션으로 덮으므로, 그대로 넣으면 하늘에서 사라지고 밤에 창밖처럼 물든다.

## 2. 요구와 수락 기준
- REQ-1 쉬는 동안 무작위 행동에 날파리 사냥을 넣는다.
  - AC-1.1 휴대폰 구간 끝의 행동 고르기 경계(누적):
    | 조용한 시간 | 스크롤 | 날파리 | 졸기 | 놓치기 | 경계 scroll / hunt / doze |
    |---|---|---|---|---|---|
    | 60초 미만 | 0.20 | 0.10 | 0.55 | 0.15 | 0.20 / 0.30 / 0.85 |
    | 60초 이상 | 0.10 | 0.08 | 0.57 | 0.25 | 0.10 / 0.18 / 0.75 |
  - AC-1.2 날파리 구간은 phone-hunt 213컷 한 바퀴(9.68초)만 보이고, 컷은 `motion: .look, picture: .phoneHunt`(글자 '쉬는 중', 강조 테두리 없음).
  - AC-1.3 날파리가 끝난 뒤 180초 안에는 날파리를 고르지 않고 그 몫은 스크롤로 간다(스크롤 종류 고르기 수 하나를 꺼냄). 기준은 날파리 구간의 **예정 끝 시각**이며, 고르는 시각 − 끝 시각 < 180이면 금지, = 180이면 허용(놓치기 120초와 같은 비교). 놓치기 120초 규칙(그 몫은 졸기)은 그대로.
    - 180초 금지는 사용자 결정이 아니라 계획 결정(반복 줄이기)이다. 위 표의 비율은 날파리를 고를 수 있는 시점의 확률이고, 금지 중에는 실제 날파리 0, 스크롤 0.30(60초 미만)·0.18(60초 이상)이다.
  - AC-1.4 날파리 뒤 휴대폰 구간은 phone 02부터(놓치기와 같은 `skipFirstFrame`).
  - AC-1.5 무작위 수 순서: 휴대폰 바퀴 수 → 행동 고르기 → (스크롤이거나 날파리 금지로 스크롤이 되면) 음표·하트 → 다음 휴대폰 바퀴 수. 날파리·졸기·놓치기는 수를 더 꺼내지 않는다.
  - AC-1.6 허락 대기·따라보기·동작 줄이기·작업/안경 동작은 기존 규칙 그대로(날파리 컷도 허락 대기면 `motion`만 `.phone`).
- REQ-2 배경과 펫 행동을 분리한다.
  - AC-2.1 날파리·풍선 등 창 영역 위의 펫 행동 픽셀은 앞 층(`phone-hunt-fx-NNN.png`, 432×309 투명)으로 따로 있고, 배경 효과(하늘 그라데이션·창밖 색·구름·비행기·해달·별) **뒤에** 그린다.
  - AC-2.2 앞 층에는 방 전체 남색(`indigo × darkness × (0.30 − 0.22 × lights)`)만 같은 양으로 입힌다(창밖 노을·밤 색은 입히지 않는다).
  - AC-2.3 밤(예: 한국 시각 22시)에 날파리가 하늘 영역에 있는 컷을 그리면 날파리 픽셀이 보인다(하늘색으로 덮이지 않는다).
    - 자원 생성 때 확인한 사실(asset.md): 날파리와 풍선의 불투명 픽셀은 하늘 마스크 밖, 창밖 땅·활주로 영역에만 있다. 그래서 시험은 창밖 영역의 고정점 F·F2로 하고, 창밖 색에 물들지 않는지를 본다.
  - AC-2.4 배경 효과는 날파리 동작과 상관없이 계속 흐른다(창 마스크는 `window-idle`).
- REQ-3 기존 모션 보존: 기존 그림·이름·컷 시간·동작 규칙은 바뀌지 않는다(비율 경계만 사용자 결정대로 변경).

## 3. 고정 인터페이스(갈래 사이 약속)
`OfficeMotion.swift`(갈래 LOGIC)가 제공:
- `case phoneHunt = "phone-hunt"`(enum 맨 끝). `statusText` = "쉬는 중".
- `durationsMilliseconds` = `[400] + 142×[40] + [440] + 68×[40] + [440]`(213개, 합 9680).
- `resourceName(frame:)`: 번호 자리 수 = `frameCount >= 100 ? 3 : 2`(기존 이름 그대로, phone-hunt는 `phone-hunt-001`…`phone-hunt-213`).
- `var hasForeground: Bool`(phoneHunt만 참).
- `func foregroundResourceName(frame:) -> String` = `rawValue + "-fx-" + 같은 번호`(예 `phone-hunt-fx-001`). 컷 번호는 컷 수로 나눈 나머지.
- `OfficeIdle.Activity.hunt`, `OfficeIdle.huntCooldown = 180`, `ChoiceEdges`에 `hunt` 경계 추가(scroll < hunt < doze).

`OfficeAtlas.swift`·`OfficeDaylight.swift`·`ControlRoomBox.swift`(갈래 RENDER)가 제공:
- `OfficeAtlas`가 `hasForeground` 동작의 앞 층 PNG(번들 `Pet/Office/<name>.png`, 432×309, 알파 있음)를 읽는다. `func foreground(_ frame: OfficeFrame) -> NSImage?`(`picture`에 앞 층이 없으면 nil). `imageCount`는 바탕 그림 수(413), `foregroundCount`는 213.
- `OfficeScenery(… foreground: NSImage? = nil)`: Canvas의 배경 효과를 모두 그린 뒤 맨 마지막에 앞 층을 그리고 AC-2.2의 남색을 앞 층 알파로 잘라 입힌다. 효과 스프라이트가 없어 효과를 못 그리는 경우에도 앞 층은 그림 위에 그린다(바탕 그림에도 날파리가 있으므로 결과가 같다).
- `ControlRoomBox`는 내부 정적 함수(예 `sceneryLayers(for frame: OfficeFrame, atlas: OfficeAtlas?) -> (image: NSImage, foreground: NSImage?)?`)로 그림과 앞 층을 고르고 뷰가 그 함수를 그대로 쓴다(T-4a). 채도·투명도·흐림은 전체에 그대로.

## 4. 자원 생성(이 대화, sharedFiles)
임시 폴더(저장소 밖)에서:
1. 번들 복제본에서 `render.sh` → 무손실 242컷.
2. 연속 동일 컷 합치기 → 213컷(시간은 3절 값과 일치해야 한다. 다르면 멈추고 계획을 고친다).
3. 바탕: 각 컷을 432×309로 줄여 HEIC(`sips`, 기존 장당 약 35KB 수준) `phone-hunt-NNN.heic`.
4. 앞 층: 원본 해상도에서 `window-idle` 마스크(알파>0.5, 1482×1062로 확대) ∧ (컷 ≠ phone 01) ∧ (컷 ≠ background.png)인 픽셀만 남긴 RGBA → 432×309로 줄여(알파 곱 기준) PNG `phone-hunt-fx-NNN.png`. phone 01과 같은 픽셀을 빼므로 1·213번 앞 층은 비고, 기존 phone 컷과 밤 색이 튀지 않는다.
5. 점검: 장수 213+213, 크기, 1번 바탕이 기존 `phone-01.heic`와 거의 같음(평균 차 작음), 앞 층 알파 합이 날파리 구간에서 0보다 큼.
6. 절차는 이 폴더 `asset.md`에 남긴다(값·경로는 공용 칸 규칙 준수).

## 5. 기존 경로 판정
- `OfficeIdle` 행동 고르기: 유지(행동 하나와 경계 하나 추가).
- `OfficeScenery` 그리기: 유지(앞 층 단계 추가, 기본값 nil이라 기존 호출 동작 보존).
- `OfficeAtlas` 읽기: 유지(앞 층 사전 추가).
- 공존·철거 대상 없음.

## 6. 수락 시험
| ID | 경로 | 내용 |
|---|---|---|
| T-1 | `Tests/HejoAppTests/Pet/OfficeMotionTests.swift` | 컷 수 합 413, phoneHunt 213컷·9680ms·첫/끝 400/440·144번 440, 이름 `phone-hunt-001`/`-213`/214→001, fx 이름, 상태 글 |
| T-2 | 같은 파일 | 경계값 AC-1.1(59.9초·60초), 경계 경우의 고르기(0.199/0.20/0.299/0.30/0.849/0.85 등), 날파리 컷 motion/picture, 끝난 뒤 phone 02, 무작위 수 순서, 여러 씨앗 장기 실행(180초 안 재등장 없음, 졸기 연속 없음) |
| T-2a | 같은 파일 | AC-1.3 경계: 날파리 끝 E 뒤 `restart(at:)`와 1바퀴 수(0.0)로 고르는 시각을 정확히 E+179.99와 E+180에 맞추고 같은 고르기 수(0.25)를 준다(두 경우 모두 `quietSince`를 고르는 시각 직전으로 두어 조용한 시간 60초 미만 경계 0.20/0.30을 쓴다) → 앞은 스크롤(종류 수 1개 더 꺼냄), 뒤는 날파리. 두 번째 날파리 뒤 새 E'로 다시 금지(영구 금지·시작 시각 기준 계산을 거른다) |
| T-2b | 같은 파일 | AC-1.6 `OfficePlayback`에서 무작위 수로 날파리를 강제 선택한 뒤: ① 날파리 중 허락 대기로 바뀌면 같은 시각의 `picture`·`index`가 쉬기와 같고 `motion`만 `.phone`, 다시 쉬기로 돌아와도 날파리 진행이 이어진다 ② 칸 근처 포인터 움직임 → look 방향 컷, 2.5초 뒤·범위 이탈 시 날파리가 흐른 시간 기준 컷으로 이어진다 ③ 동작 줄이기 → `picture: .phone`, index 0 ④ 작업·안경으로 바뀌면 그 동작 컷, 쉬기로 돌아오면 phone 01부터(날파리 중단) |
| T-3 | `Tests/HejoAppTests/Pet/OfficeAtlasTests.swift` | 바탕 413장·앞 층 213장 432×309, 이름 규칙(빠짐·남음 없음, `.png`도), 앞 층 알파 있음, `foreground` nil/비nil 규칙 |
| T-4 | `Tests/HejoAppTests/Pet/OfficeDaylightTests.swift` | AC-2.1~2.4 색 대조(아래 6.1) |
| T-4a | `Tests/HejoAppTests/Pet/OfficeDaylightTests.swift` 또는 ControlRoom 시험 | 실제 경로: `ControlRoomBox`가 그림과 앞 층을 고르는 내부 정적 함수(예 `sceneryLayers(for:)`, 뷰가 같은 함수를 씀)가 날파리 컷이면 그 컷의 앞 층, 다른 그림이면 nil을 돌려준다 |
| T-6 | 수동(이 대화) | 앱 실행 화면에서 관제실 칸이 깨지지 않고 쉬기 동작이 돈다(날파리 강제 표시는 하지 않음, T-4a가 경로를 대신 묶는다) |
| T-5 | 전체 | `swift test`(apps/macos/HejoApp), `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py` |

기대값 출처: 사용자 결정(비율), 계획 결정(180초), 원본 렌더의 실측(컷 수·시간, 아래 고정점).

### 6.1 T-4 색 대조(R1)
- 고정점(자원 생성 때 이 대화가 원본 1482×1062 렌더에서 구현과 별개로 뽑아 `asset.md`에 적고 RENDER에 넘긴다):
  - F: 날파리가 하늘 마스크 안에 있는 컷 번호와, 그 컷의 앞 층에서 알파 255이고 주변 3×3도 알파 255인 날파리 몸통 픽셀 좌표(432×309 기준)와 RGB.
  - B: 같은 컷에서 앞 층 알파 0이고 하늘 마스크 안이며 F에서 20px 이상 떨어진 배경 전용 픽셀 좌표.
  - 풍선이 창 영역에 있는 컷도 같은 방식으로 한 점(F2).
- 렌더: `OfficeScenery`를 432×309, 배율 1로 그린다(구름·비행기 위치가 F·B에 오지 않는 `date` 초를 고르고 시험에 근거 주석).
- 시각: 한국 12시(어둠 0), 18시(노을, 창밖 주황·어둠 0.5), 22시(어둠 1, 불 켜짐).
- 기대값: F의 색 = 앞 층 RGB × (1−a) + indigo × a, a = darkness × (0.30 − 0.22 × lights)를 `OfficeDaylight` 공개 값(darkness·lights)으로 계산하고 indigo는 `NSColor(Color.indigo)`를 sRGB로 바꾼 값. 창밖 주황·밤 남색·하늘 그라데이션이 섞이면 이 값에서 벗어난다. 허용 오차는 채널당 4/255(8비트 반올림과 색 공간 변환 1~2단계 근거).
- 배경 전용: B는 앞 층을 넘긴 렌더와 넘기지 않은 렌더에서 정확히 같다(채널 차 0). B의 색은 12시와 22시에서 다르다(배경이 시간에 따라 계속 변함, 차 합 > 30/255).
- 대조: 앞 층 없이 22시 렌더하면 F 위치는 기대값에서 오차 밖이다(시험이 실제로 앞 층을 보고 있음을 확인).

## 6.2 자원·상태의 소유와 수명(R4)
| 대상 | 칸 | 쓰는 주체 | 수명·정리 |
|---|---|---|---|
| `Resources/Pet/Office/phone-hunt-NNN.heic`, `phone-hunt-fx-NNN.png`(426장) | 공용(저장소, 번들) | 이 대화만(자원 생성 단계) | 커밋으로 유지. 그림 저작권은 기존 `Resources/Pet/LICENSE`가 덮는다 |
| 번들 복제본·무손실 렌더·중간 산출물(`/tmp/phonehunt.*`) | 저장소 밖 임시 | 이 대화 | 커밋 뒤 삭제. 저장소·문서에 경로·개인 값 없음 |
| `asset.md`(생성 절차·고정점) | 공용(작업 문서) | 이 대화 | 커밋으로 유지 |
| `OfficeAtlas.shared`의 앞 층 이미지 | 앱 메모리만 | `OfficeAtlas` | 앱 실행 동안, 디스크 저장 없음 |
| `OfficeIdle`의 직전 날파리 끝 시각 | 앱 메모리만 | `OfficeIdle` | `OfficeIdle.restart`(작업·안경에서 복귀)에서는 유지되고, 앱 재실행이나 재생 상태(`OfficePlayback`)를 새로 만들 때만 초기화된다. 저장 없음 |

실패 복구: 자원 생성이나 점검이 실패하면 새 파일 `phone-hunt-*`만 지우면(git 추적 전) 기존 상태로 돌아간다. 코드 갈래가 실패하면 그 갈래 파일만 `git checkout`으로 되돌린다. 기존 그림은 건드리지 않는다.

시험 상태(v2 시점): T-1~T-6 명세 완료 / 코드 미작성 / 미실행 / 독립 검토 대기.

## 7. 작업 범위·금지
- 금지: 기존 그림 파일 수정, 시안 HTML, 계약 문서, Hermes·플러그인 코드, 기존 스크롤 음표·하트의 앞 층화(범위 밖).
- 하위 에이전트는 담당 파일을 Write/Edit로만 고친다. 셸로 파일을 고치지 않는다.

## 9. 병렬 갈래
병렬 갈래: 있음(2갈래 + 이 대화의 자원 생성).
- LOGIC(보통): `OfficeMotion.swift`, `OfficeMotionTests.swift` — 선행 없음.
- RENDER(보통): `OfficeAtlas.swift`, `OfficeDaylight.swift`, `ControlRoomBox.swift`, `OfficeAtlasTests.swift`, `OfficeDaylightTests.swift` — 선행 LOGIC(`phoneHunt`·`hasForeground`·`foregroundResourceName`를 컴파일에 씀).
- 이 대화: 자원(`Resources/Pet/Office/phone-hunt-*`)과 이 문서 폴더. LOGIC과 동시에 만든다.
- 가장 긴 선행 사슬: LOGIC → RENDER. 더 쪼개면 같은 `OfficeMotion.swift`를 나눠 고쳐야 해서 묶었다.

## 10. 미확정
없음.

## 12. 구현 결과(병렬개발 통합)
- LOGIC과 RENDER 하위 에이전트가 담당 파일만 고쳤다. 그림 426장과 asset.md는 이 대화가 만들었다.
- 대상 시험(`swift test --filter "OfficeAtlasTests|OfficeDaylightTests|OfficeMotionTests|ControlRoom"`)은 84개 모두 통과했다.
- T-4 실측(0~255): 앞 층이 있으면 F·F2가 12·18·22시 모두 기대값과 완전히 같았다. 앞 층 없이 그리면 18·22시에 오차 밖으로 벗어났다(예: F 22시 (12,18,55), 기대값 (35,22,48)). B·Bsky는 앞 층 유무에 따른 차이가 0이었다.
- 18시에도 불빛(lights) 0.48이 켜져 있어, 기대값은 공개 값 `darkness`·`lights`로 계산했다.
- 픽셀은 sRGB 8비트 판에 그려서 읽는다. `NSBitmapImageRep.colorAt`은 장치 색 공간을 거치면서 어두운 색이 밀린다.
- T-6(앱 실행 수동 점검)은 하지 않았다. 실제 경로는 T-4a(`ControlRoomBox.sceneryLayers`)가 묶는다.
