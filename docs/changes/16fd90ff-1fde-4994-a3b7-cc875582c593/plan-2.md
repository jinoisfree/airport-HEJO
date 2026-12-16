# 계획 2: 남은 과거 잔재 정리

1차(프로필 SOUL·기억 재작성, `plan.md`)를 마친 뒤 사용자가 "남는 점도 처리하자 과거 잔재들 처리"라고 요청했다. 대상은 저장소 밖 개인 칸(`$HERMES_HOME`, LaunchAgents)이다. 이 문서에는 개인값을 적지 않는다. 진행 방식은 병렬개발이다.

## 1. 사용자 결정 (2026-12-16)

| 항목 | 결정 |
| --- | --- |
| 정리 대상 | LLM Wiki 잔재, 옛 ddots 앱 잔재, 옛 조직 장치, 흑우의 소식 업무(AI 소식 요약·뉴스 감시) |
| 업무 도구 | 업무 예약은 끈다. 업무 도구(메일·노션·일정 기능)는 남기고, 스킬 속 옛 규칙은 정리한다 |
| 정리 방식 | 예약은 내리고 plist·스킬은 백업으로 옮긴다(삭제하지 않음) |
| 설정 백업 저장소 | 그대로 둔다. 매일 자동 기록이 오늘 변경을 따라간다 |
| 스킬 원본 | 원본 조각(`roles/*/skills`, `shared/secretary-skills`, `owner/skill-assembly.yaml`·`skill-policy.yaml`)을 고치고 `hermes-skill-assemble --write`로 다시 만든다 |
| 업무 예약 일시정지 | 이 작업에 한해 호스트에서 `hermes cron pause`를 실행해도 된다(7개) |
| 게이트웨이 | 설정을 고치고 바로 재시작하도록 허락받았다(아래 3.3에 따라 재시작이 필요할 때만 한다) |

변하지 않는 것: 흑우의 인스타 감시·피드·톡톡·CCTV 예약과 인스타 학습 보고, team-kit 플러그인(흑우가 사용), 흑우 설정.

## 2. 조사로 확인한 사실

- 정리 대상 LaunchAgents 10개(라벨은 개인값이라 이름 끝부분만 적는다): `wiki-daily`(위키 매일, 켜짐), `ddots.relay`(켜짐), `ddots-config-export`(켜짐), `hermes.learning-report`(꺼짐), `hermes.skill-report`(꺼짐), `hermes.conversation-digest`(켜짐), `hermes.tool-tiers`(켜짐, 표시 전용 도구 등급 측정), `black-cow.ai-digest`(꺼짐), `black-cow.news-watch`(꺼짐), `tiny-hippo.mail-signal`(켜짐, Pie 메일 신호 감시).
- 정리 대상 Hermes 예약: 작은하마 '마감 점검'·'마감 당일 재확인'·'Pie 메일 신호', 동석이형 'AI 자료 수집' 4개(08:10·12:10·16:10·20:10). 나머지는 이미 꺼져 있다.
- `team-kit` 설정의 `reply_buttons_plugin`·`common_router_plugin` 키는 어떤 코드도 읽지 않는다(team-kit·플러그인·Hermes 본체 검색 결과 0건). 죽은 설정이다.
- **`team-delegation`은 옛 조직 장치가 아니다.** 이 플러그인은 Gmail·캘린더·연락처·메모·구글 워크스페이스 같은 업무 도구를 제공한다(`plugin.yaml` `provides_tools`). 업무 도구를 남기기로 한 결정에 따라 **끄지 않는다.** 질문 때 이 플러그인을 "직원끼리 일 넘기기"로 잘못 설명했고, 결과 보고에서 이를 바로잡는다.
- 스킬은 `hermes-skill-assemble`로 만든다(138개 파일, 현재 차이 0). 조립 목록의 `sha256`은 마지막 조립 결과의 해시이고, 조립기는 이 해시와 다른 운영 스킬을 덮어쓰지 않는다. 쓰기 뒤에 해시를 갱신하지 않으므로, 쓰고 나서 조립 목록의 해시를 새 결과로 고쳐야 다음 조립이 막히지 않는다.
- 옛 규칙이 남은 원본: `roles/work/skills`(work-sources·personal-work·notion·mail·learning·files), `roles/personal/skills`(hyperframes·files·web-research·task-workflow·site-notes·proactive-review·personal-work·mail·location·learning), `shared/secretary-skills`(web-research·notes-reminders·ddots-drop), `roles/wiki/skills/wiki-operations`, `owner/skill-policy.yaml`(16줄).
- 조립되지 않는 위키 스킬: 기본·developer·moneyman·작은하마 프로필의 `skills/research/llm-wiki`. Hermes 본체가 더 이상 내장하지 않으므로, 옮겨도 다시 생기지 않는다(`.bundled_manifest`에서 사용자 삭제로 처리).

## 3. 이 대화(통합 담당)가 하는 일

### 3.1 백업

`~/Backups/hejo-profiles-2026-12-16/round2/`(700)에 아래를 원래 구조대로 복사하고 SHA-256 목록을 남긴다: 대상 plist 10개, 대상 프로필 `cron/jobs.json`(작은하마·동석이형), 프로필 `config.yaml`(jang-chen·raccoon-dude·worker01), `roles/`·`shared/secretary-skills/`·`owner/skill-assembly.yaml`·`owner/skill-policy.yaml` 전체, 옮길 스킬 폴더.

### 3.2 예약 정리 (호스트, 사용자 허락 범위만)

1. LaunchAgents 10개: 켜진 것은 `launchctl bootout gui/<uid>/<label>`로 내리고, plist 10개를 백업 폴더로 옮긴다.
2. Hermes 예약 7개: 프로필별 `HERMES_HOME`으로 `hermes cron pause <id>`만 실행한다. 삭제하지 않으므로 `resume`으로 되돌릴 수 있다.
3. ddots 앱 자체, 위키 볼트 자료(사용자 문서)는 지우지 않는다.

### 3.3 설정

- jang-chen·raccoon-dude·worker01의 `config.yaml`에서 죽은 키 `reply_buttons_plugin`·`common_router_plugin` 묶음만 지운다. 흑우 설정과 `usage_ledger`는 그대로 둔다.
- 이 키들은 읽는 코드가 없어서 게이트웨이를 재시작하지 않아도 동작이 같다. **재시작하지 않는다.** 재시작 허락은 쓰지 않으며, 그 이유를 보고한다.

### 3.4 위키·ddots 스킬 제거

- `owner/skill-assembly.yaml`에서 `research/jino1-wiki-operations/*`(기본)와 `secretary/secretary-ddots-drop/*`(작은하마·동석이형) 항목을 지운다.
- 조립된 결과 폴더, 원본 `roles/wiki/skills/wiki-operations`와 `shared/secretary-skills/secretary-ddots-drop`, 각 프로필의 `skills/research/llm-wiki`를 백업으로 옮긴다.

### 3.5 통합과 조립

1. 갈래가 끝나면 `owner/skill-policy.yaml`의 옛 규칙 문장을 정리한다(갈래 보고에서 쓰는 정책 키를 받아 같은 기준으로).
2. `hermes-skill-assemble --check --lint`가 종료 1(차이만)이어야 하고 lint 0건이어야 한다. 이어서 `--write`를 실행한다.
3. 쓴 파일마다 조립 목록의 `sha256`을 새 결과 해시로 고친다. 다시 `--check`를 돌려 종료 0, 차이 0이어야 한다.

## 4. 스킬 원본 정리 규칙 (모든 갈래 공통)

- **지운다:** 옛 조직 장치(team_project·team_work·team_learn·team_learn_review·team_recall·dispatch·대리 요청·jino-world·멘션 절차), 옛 버튼 문법(`[[버튼: …]]`와 버튼 안내 줄), 세로 막대·보고 배치 서식, Slack·iMessage 채널 규칙, ddots, LLM Wiki·위키, 아침·정기 학습 보고 검토, 예약 보고방으로 보내는 절차.
- **남긴다:** 메일·노션·일정·메모·파일 같은 실제 업무 도구 사용법, 안전·승인 경계, 사용자 선호, `{{…}}` 자리표시자(글자 그대로).
- 학습이 필요하면 "사용자가 알려 준 지속 규칙은 기억에 짧게 남긴다"처럼 도구 이름 없이 쓴다.
- 문장을 지운 뒤 앞뒤가 이어지도록만 다듬고, 새 업무 규칙을 지어내지 않는다.
- `roles/`·`shared/`에는 개인값(이름·메일·경로)을 새로 넣지 않는다(lint 대상).
- 갈래 보고: 파일별로 지운 문장 요약, 남은 금지 낱말 0건 확인, 참조하는 `{{policy.…}}` 키 목록.

## 5. 갈래

모든 하위 에이전트 공통 지시: **담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다(perl·python·sed·cp·mv·리다이렉션·git checkout/restore 포함). 커밋·푸시하지 않는다.** 조립된 프로필 스킬, `owner/`, `config.yaml`, `.env`, `state.db`, 로그는 열거나 고치지 않는다(원본만 고친다).

| 갈래 | 파일($HERMES_HOME 기준) | 할 일 |
| --- | --- | --- |
| SKWORK | `roles/work/skills` | 작은하마(업무) 스킬 원본의 옛 규칙 정리 |
| SKPERS | `roles/personal/skills` | 동석이형(개인) 스킬 원본의 옛 규칙 정리 |
| SKSHARE | `shared/secretary-skills`(ddots-drop 제외) | 두 비서 공통 스킬 원본의 옛 규칙 정리 |

ddots-drop·wiki-operations는 옮기기만 하므로 이 대화가 처리한다(3.4).

## 6. 점검 기준

1. LaunchAgents 10개가 내려가 있고(`launchctl print` 실패), plist는 백업에 있다.
2. 예약 7개가 일시정지 상태다(`hermes cron list` 또는 jobs.json 읽기로 확인). 흑우 예약은 그대로다.
3. 원본 낱말 검사: `roles/work/skills`·`roles/personal/skills`·`shared/secretary-skills`·`owner/skill-policy.yaml`에서 `team_project`, `team_work`, `team_learn`, `team_recall`, `dispatch`, `[[버튼`, `jino-world`, `ddots`, `Slack`, `슬랙`, `iMessage`, `Wiki`, `위키`, `세로 막대`가 0건이다.
4. 조립: `--check --lint` 종료 0, 차이 0, lint 0건이다. 조립된 작은하마·동석이형 스킬에서도 위 낱말이 0건이다(`.archive` 제외).
5. 위키·ddots 스킬 폴더가 프로필에 없다.
6. 흑우 회귀: 흑우 SOUL·기억·`config.yaml`·`plugins/`·LaunchAgents(instagram-watch·instagram-feed·naver-talk·learning-report)·예약(cctv-watch)이 백업과 같다.
7. `bash scripts/check-private.sh` 종료 0 뒤 작업 문서만 커밋한다.

## 7. 남는 점(이번 범위 밖)

- team-kit이 계속 켜져 있어, 작은하마·동석이형도 team_project·team_learn 같은 옛 조직 도구를 도구 목록에서 볼 수 있다. 프로필별로 도구 묶음을 끄는 일은 별도 결정이 필요하다.
- `.archive` 아래 보관된 옛 스킬은 그대로 둔다(불러오지 않음).
- 롤백: round2 백업에서 plist·원본·조립 목록을 되돌리고 `launchctl bootstrap`, `hermes cron resume`, `hermes-skill-assemble --write`.
