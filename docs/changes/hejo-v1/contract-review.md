# HEJO. v1 계약 검토 관문 기록 (1단계 → 2단계)

- 대상 커밋: `bb722e88152927416f649df9092e7b9977c775c0` (브랜치 `role-workflow/4-5a6223cb`, 기준 `69b5cac25a9b83a72af3869fcf4489d1b3d4e5ff`)
- 검토: 계획 담당 · 2026-12-11 · 기준: [handoff.md](handoff.md) 9절 K1–K7
- 판정: **통과** → 2단계(B·C·D·E) plan

## 계획 담당 재실행 (대상 커밋을 HEAD로, `git status --porcelain` 0줄)

| 검사 | 명령 | 종료 코드 | 요약 |
| --- | --- | --- | --- |
| C5 | `bash scripts/check-private.sh --self-test` | 0 | 픽스처 기대 종류·clean 구역·시나리오 (a)–(d) ok |
| C5 | `bash scripts/check-private.sh` | 0 | 파일 139개 통과, `.private-patterns` 없음 경고 |
| C7 | `python3 -I scripts/check-examples.py` | 0 | `checked 119 examples` |
| C8 | `bash scripts/check-private.sh --history` | 0 | git 기록 검사 통과, `.private-patterns` 없음 경고 |

구현 담당의 커밋 뒤 로그(`../hejo-logs/stage1/post-commit/C5·C7·C8.log`)는 첫 줄 해시가 대상 커밋과 같다. 추가로 `git log --all -p`의 추가 줄에서 계정 이름을 찾아봤고 0건이었다(작성자 머리줄에만 있음).

## K1–K7

| 기준 | 판정 | 근거 |
| --- | --- | --- |
| K1 C5·C7 종료 0 | 충족 | 위 재실행, 구현 담당 커밋 뒤 로그 |
| K2 A-2 경로 전부 + 예시 연결 | 충족 | 계약 4절 경로 표 26행: projects(목록·생성·조회·수정·삭제), members, lead, topics(페이지·생성·조회·보관), messages(페이지·전송), pending(목록·응답), settings(GET·PUT), models, context, hire(templates·hire), summary, events, health. 행마다 성공·오류 예시가 있고 C7이 14절 목록과 양방향으로 대조한다. `GET /health` 추가는 수용한다(마운트·계약 버전 확인, 3단계 설치 확인에 쓴다) |
| K3 이벤트 9종 data·순서·since | 충족 | 11.1(`<epoch>-<seq>` id, since는 그 뒤만, delta 재생 안 함, 410/400), 11.2 표, 11.3 data 구조, 11.4 발생 순서 보장 (a)–(e) |
| K4 페이지·상태·받는 직원·저장 관계·편명 | 충족 | 3절 상수 표, 7절(정렬 키·커서·`cursor_expired` 410 조건), 8절 상태 판정, 9.1(last_responder = completed 중 completed_at 최대, failed·cancelled 제외, 멘션·no_recipient 422 무저장), 10절 topic_sessions·messages·deliveries, `messages-send-ok.json`의 `deliveries[]` 2개, 9.2 편명 |
| K5 `[미확인]`마다 unverified·대역 | 충족 | 13절 U1–U3, 예시 4개 `unverified: true`가 목록 칸과 일치(C7) |
| K6 수정본 전용 표시 | 충족 | 0.1 표시 규칙, 1.7(clarify 대기 상한) |
| K7 `--history` 종료 0 | 충족 | 대상 커밋에서 재실행 0 |

## 소스 표본 대조 (`~/.hermes/hermes-agent/` 읽기만)

- 플러그인 마운트 `/api/plugins/{name}`(web_server_dashboard.py), `client.capabilities`·`server_requests`(tui_gateway), `session.create`의 `profile` 파라미터, `X-Hermes-Session-Token`: 계약과 맞다.
- **보정 필요(비차단, N1):** `session.create`의 `idempotency_key`는 프로세스 메모리에만 있고 TTL이 300초다(`tui_gateway/server.py`의 `_IDEMPOTENCY_KEY_TTL`). 계약 1.5의 "같은 key로 다시 만들면 같은 세션"은 재시도 창 안에서만 맞다. (주제, 직원) 세션을 영구로 고정하는 근거는 `topic_sessions.hermes_session_id`와 `session.resume`이다. 2단계 첫 `contract:` 커밋으로 이 한 문장을 보정한다.

## 비차단 메모

| ID | 내용 | 처리 |
| --- | --- | --- |
| N1 | 위 idempotency TTL | 2단계 시작 `contract:` 커밋(사용자 위임 승인) |
| N2 | C7은 경로 표에서 행 하나만 지운 경우를 못 잡는다(다른 원본 없음) | 수용. B의 계약 시험이 라우터의 실제 경로 집합과 경로 표를 양방향 대조하게 해 보완한다 |
| N3 | 이메일 허용 상수 3·4(`noreply@github.com`·`noreply@anthropic.com`·`git@github.com`) 추가 | 수용(공용 주소) |
| N4 | `.private-patterns`가 작업 폴더·주 저장소 모두에 없다 → 로컬 개인 패턴 미적용 | 공개 푸시 전 사용자가 파일을 두고 C8을 다시 실행한다(최종 대기 목록) |
| N5 | `AGENTS.md`의 "기존 플러그인 수정 금지"가 사용자 결정(2026-12-11, 기존 플러그인 수정 허용)과 다르다 | 3단계에서 문구 갱신 |
| N6 | U3(실제 세션 연결 방식)는 3단계 실측 전까지 가장 큰 위험 | 3단계 첫 항목으로 확인 |
