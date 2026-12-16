# 구현·통합 결과 2: 남은 과거 잔재 정리

대상은 저장소 밖 개인 칸(`$HERMES_HOME`, LaunchAgents)이다. 개인값(라벨 전체·경로·계정)은 적지 않는다. 백업은 `$HERMES_HOME` 밖 개인 백업 폴더의 `round2/`(권한 700, SHA-256 목록 1,441개)에 있다.

## 1. 한 일

| 항목 | 결과 |
| --- | --- |
| LaunchAgents 10개 | 켜진 6개를 `launchctl bootout`으로 내렸다. 10개 plist는 백업과 같음을 확인한 뒤 원래 자리에서 지웠다. 10개 모두 `launchctl print`가 실패한다(내려감) |
| Hermes 예약 7개 | `hermes cron pause`로 일시정지했다(모두 종료 0). jobs.json에서 `enabled=false`·`paused`를 확인했다. 흑우 `cctv-watch`는 `scheduled` 그대로다 |
| 위키·ddots 스킬 | 조립 목록에서 기본 프로필 위키 항목 2개와 ddots-drop 2개를 지웠다. 스킬 폴더 9곳과 원본 `roles/wiki`·`shared/secretary-skills/secretary-ddots-drop`을 백업과 같음을 확인한 뒤 백업으로 옮겼다 |
| 죽은 설정 | jang-chen·raccoon-dude·worker01 `config.yaml`에서 `reply_buttons_plugin`·`common_router_plugin` 묶음만 지웠다(백업과 diff: 4줄씩). 읽는 코드가 없어 게이트웨이를 재시작하지 않았다 |
| 스킬 원본 | SKWORK·SKPERS·SKSHARE 3갈래와 보조 하위 에이전트(`owner/skill-policy.yaml`)가 옛 규칙을 정리했다 |
| 재조립 | `hermes-skill-assemble --write`로 42개 파일을 썼다. 조립 목록의 해당 `sha256` 42개를 새 결과로 갱신했다. 다시 `--check`: 134개 파일, 차이 0 |
| 조립 밖 스킬 | 프로필에만 있는 스킬 4개(hippo-procedures, worker01-media-making, worker01-secretary-boundaries의 참고 문서 2개)의 옛 학습 도구·버튼·대리 요청·ddots 문장은 통합 담당이 직접 정리했다 |

## 2. 판단

- **team-delegation은 끄지 않았다.** 이 플러그인은 Gmail·캘린더·연락처·메모 같은 업무 도구를 제공한다. 사용자 질문 때 옛 조직 장치로 잘못 설명했으며, 업무 도구 유지 결정에 따라 유지했다.
- **게이트웨이를 재시작하지 않았다.** 바꾼 설정 키를 읽는 코드가 없어 재시작해도 동작이 같다. 재시작 허락은 쓰지 않았다.
- **lint 상태.** `--lint`의 개인값 리터럴 지적은 작업 전에도 있었다(131건). 작업 뒤 125건이다. 파일별 비교에서 새로 생긴 지적은 없고 줄어들기만 했다. 기존 지적은 이번 범위 밖이다.
- **남긴 '버튼' 낱말.** Hermes 도구 실행 때 뜨는 승인·거절 버튼과 구글 지도 화면 설명은 옛 `[[버튼]]` 문법이 아니라서 남겼다.
- **Hermes 기본 내장 스킬**(hermes-agent·obsidian·computer-use·github·imessage 등)에 있는 Slack·dispatch 같은 낱말은 일반 기술 설명이라 그대로 두었다.
- **꺼진 다른 예약.** 개인 메일 요약·닥터아이 정기회의 예약은 이미 꺼져 있었다(paused). 정책 문장에서 옛 보고방 전송 표현만 지웠다.

## 3. 점검 결과 (plan-2.md 6절)

| 항목 | 결과 |
| --- | --- |
| 1. LaunchAgents | 10개 내려감, plist는 백업에만 있음 |
| 2. 예약 | 7개 paused, 흑우 예약 유지 |
| 3. 원본 낱말 | `roles/work/skills`·`roles/personal/skills`·`shared/secretary-skills`·`owner/skill-policy.yaml`에서 지정 낱말 0건 |
| 4. 조립 | `--check` 차이 0. 작은하마·동석이형 업무 스킬의 지정 낱말 0건(기본 내장 스킬과 `.archive`는 제외) |
| 5. 위키·ddots 폴더 | 프로필·원본에 없음 |
| 6. 흑우 회귀 | `config.yaml` 동일, `plugins/` 동일(`diff -rq --no-dereference` 종료 0), 인스타 감시·피드·톡톡 LaunchAgents 켜짐, 인스타 학습 보고는 작업 전처럼 꺼짐, cctv-watch 예약 유지 |

## 4. 남는 점

- team-kit이 켜져 있어 작은하마·동석이형도 옛 조직 도구(team_project·team_learn 등)를 도구 목록에서 볼 수 있다. 프로필별 도구 묶음을 끄려면 별도 결정과 게이트웨이 재시작이 필요하다.
- 설정 백업 저장소의 매일 자동 기록이 오늘 변경(`soul/` 이동, plist 이동, 스킬 변경)을 그대로 따라간다(사용자 결정: 그대로 둠).
- ddots 앱과 위키 볼트 자료(사용자 문서)는 지우지 않았다.
- 롤백: `round2/`에서 plist·원본·조립 목록·설정을 되돌리고 `launchctl bootstrap`, `hermes cron resume <id>`, `hermes-skill-assemble --write`를 실행한다.
