# 개발실 Paseo 연결 복구와 개발팀장 선택 — 명세·설계·인계

## 0. 기준

- base_commit: `7165266106d2a3fc71b8f2c0cfd660f6bb9de914`(origin/main, v0.8.15 포함)
- 상태: 계획 2판(계획 검증 1회차 BLOCKED 반영). 운영 모드: 병렬개발(자체 점검)
- 요구 원문: "AI 개발팀장을 선택할 수 있는 파트가 없다. 그리고 개발파트에 연결도 안되어있느넛같다"
- 공식 원본: `docs/api-contract.md` 6절(개발 준비 상태, 개발팀장), `docs/ARCHITECTURE.md`. API 계약은 바꾸지 않는다.

## 1. 현황(확인한 사실)

1. HEJO는 `$PASEO_HOME/local-credential`만 인증 수단으로 쓴다: `plugin/hejo_app/studio/paseo/discovery.py`의 `_credential_ok`·`_check`, `connector.py`의 `_read_credential`·`_connect`.
2. 이 호스트의 Paseo 0.22.3에는 그 파일이 없고 `paseo.pid`에 `ownerEndpoint`(유닉스 소켓 절대 경로)가 있다. 소켓은 0600, 부모 폴더는 0700, 둘 다 본인 소유다.
3. 기준 커밋의 연결부로 접속하면 `auth` 오류가 난다. 같은 코드에서 소켓으로 붙고 hello에 `auth`를 뺀 임시 확인은 성공했다: `localCredentialAuth` true, 필수 기능 누락 없음, 모델 20개.
4. 팀장 안내(`StudioLeadWorkspace.swift`의 `leadSetup`)는 `readiness.isReady`일 때만 보인다. 기존 직원 지정은 담당 메뉴의 하위 메뉴에만 있다. 서버의 `lead_set` 처리에는 준비 상태 조건이 없다.

### 지원하는 Paseo 메타데이터의 출처(R4)

| 항목 | 출처 | 확인 버전 |
| --- | --- | --- |
| `paseo.pid`의 `pid`·`uid`·`listen`·`serverId`·`ownerEndpoint` | 설치된 Paseo 앱 묶음의 pid-lock, 실제 파일의 필드 이름 | 0.22.3 |
| `worker-owner-endpoint.json`의 `pid`·`supervisorPid`·`serverId`·`ownerEndpoint`·`startedAt` | 같은 묶음의 worker-owner-endpoint(주석: 0.22.0에서 추가, 0.21.6 이하 supervisor 보완용) | 0.22.3 |
| 옛 `local-credential` 인증이 호환용이라는 점 | 같은 묶음의 클라이언트 주석(ownerIpc 0.21.4에서 추가) | 0.22.3 |

공개 문서가 아니라 설치본에서 읽은 형식이다. Paseo가 형식을 바꾸면 F7·F9로 막히고 업데이트 안내가 나온다.

## 2. 요구와 수락 기준

**REQ-1 연결 복구(P1)**

- AC-1.1(정상) 전용 소켓 정보가 있고 검사를 통과하면 소켓으로만 접속한다. hello에 `auth` 키가 없다. 준비 상태가 인증 단계를 통과한다.
- AC-1.2(정상) 구버전 Paseo(3절의 판정)에서는 지금처럼 TCP와 `local-credential`로 접속한다.
- AC-1.3(실패) 전용 소켓 정보가 하나라도 있으면 그 뒤 어떤 실패에서도 `local-credential`을 읽거나 TCP로 접속하지 않는다.
- AC-1.4(실패) 소켓으로 붙어도 `server_info.localCredentialAuth`가 true가 아니면 거부하고 요청을 하나도 보내지 않는다.
- AC-1.5(보안) 준비 상태·오류 문구·로그에 소켓 경로, 홈 경로, 인증값을 싣지 않는다.

**REQ-2 개발팀장 선택(A1)**

- AC-2.1 팀장이 없으면 준비 상태와 관계없이 `개발팀장 선택` 메뉴와 `개발팀장 고용` 버튼이 보인다. `paseo_denied`에서도 같다.
- AC-2.2 메뉴에서 직원을 고르면 기존 확인 알림이 뜨고, 확인 전에는 `lead_set`을 보내지 않는다. 확인하면 1회 보내고 담당도 새 팀장으로 바뀐다. 취소하면 0회다.
- AC-2.3 담당이 팀장이면 이름 옆에 핀과 `개발팀장` 글자가 보인다.
- AC-2.4(경계) 준비 상태가 없는 이전 서버와 헤드 채팅 안의 화면(hosted)은 지금과 같다.
- AC-2.5(실패) `lead_set`이 실패하면 팀장·담당이 바뀌지 않고 오류가 보인다.

범위 밖: 개발 대상 정책, Paseo 설정 변경, API 계약, 서버의 팀장 처리, 웹앱 화면.

## 3. 설계(P1)

### 구버전 판정(R1)

구버전은 **`paseo.pid`에 `ownerEndpoint` 키가 없고 `worker-owner-endpoint.json`도 존재하지 않을 때(lstat이 ENOENT)만**이다. 키가 있거나 파일이 있으면 내용이 틀려도 "새 방식"이며 구형 인증으로 가지 않는다.

판정 순서:

1. `HEJO_PASEO_HOME`·`HEJO_PASEO_ENDPOINT`가 둘 다 있으면 기존 동작 그대로다(TCP만). 운영자가 직접 고른 값이며 자동 전환이 아니다.
2. `paseo.pid`를 읽고 기존 pid·uid 검사를 한다. `listen`이 비어 있지 않은 문자열이 아니면 데몬 준비 전으로 보고 `daemon_stopped`다.
3. `ownerEndpoint` 키가 있으면 그 값만 쓴다(절대 경로 또는 `unix://` 절대 경로). 이때 `listen`은 루프백이 아니어도 된다.
4. 키가 없고 작업자 기록 파일이 있으면 그 기록만 쓴다.
5. 둘 다 없을 때만 루프백 `listen`과 `local-credential`을 쓴다.

### 실패별 결과

모든 행에서 구형 인증 파일 읽기 0회, TCP 접속 0회다.

| ID | 상황 | 오류 code | 준비 상태 |
| --- | --- | --- | --- |
| F1 | 소켓 없음 | unavailable | daemon_stopped |
| F2 | 소켓은 있으나 연결 거부 / 응답 없음 | unavailable / timeout | daemon_stopped |
| F3 | 소켓이 그룹·타인에게 열림(`mode & 0o077`) | auth | paseo_denied |
| F4 | 소켓 소유자가 본인이 아님 | auth | paseo_denied |
| F5 | 부모 폴더가 본인 소유가 아니거나 그룹·타인이 쓸 수 있음 | auth | paseo_denied |
| F6 | 소켓이 아닌 파일이거나 심볼릭 링크 | auth | paseo_denied |
| F7 | `ownerEndpoint`가 null·빈 값·문자열 아님·상대 경로·`pipe://` 등 모르는 형식 | unsupported | paseo_unsupported |
| F8 | 작업자 기록의 `supervisorPid`·`serverId` 불일치, 작업자 종료 | unavailable | daemon_stopped |
| F9 | 작업자 기록이 깨진 JSON·필드 누락·크기 초과 | unsupported | paseo_unsupported |
| F10 | 작업자 기록 읽기 실패, 심볼릭 링크, 일반 파일 아님, 소유자 불일치, 그룹·타인 쓰기 가능 | auth | paseo_denied |
| F11 | hello 거절, `localCredentialAuth`가 true 아님 | auth | paseo_denied |

- F1~F10은 데몬에 요청을 보내기 전이므로 오류의 `phase`를 `connect`로 둔다. 발주 재시도 판단(`jobs.py`)이 이 값을 쓴다.
- 알려진 한계: 새 Paseo가 비정상 종료해 작업자 기록이 남은 채 0.21.4 전 버전으로 되돌리면 F8로 막힌다. 안전한 쪽으로 막으며, 사용자가 새 버전 Paseo를 다시 켜면 풀린다.

### 책임

- `discovery.py`: 위치와 방식 판정(위 1~5). `Location(home, endpoint)`와 `connect(home, endpoint)`의 모양은 유지하고 endpoint에 `unix://` 주소도 담는다. `_credential_ok`는 TCP일 때만 본다. 새 방식의 실패는 `PaseoUnavailable`의 code로 올리고 기존 `_BY_CODE`가 준비 상태로 바꾼다.
- `connector.py`: 유닉스 주소면 접속 직전에 F1·F3~F6을 검사하고 hello에서 `auth` 키를 뺀다. TCP면 지금과 같다.
- `ws.py`: 유닉스 주소를 이미 지원하므로 필요할 때만 고친다.

### 소유 칸·원본·쓰기 주체·수명(R4)

| 자료 | 소유 칸·원본 | 쓰기 주체 | 수명 | HEJO |
| --- | --- | --- | --- | --- |
| `paseo.pid` | 개인 칸, Paseo | Paseo supervisor | 데몬 실행 동안 | 읽기만 |
| `worker-owner-endpoint.json` | 개인 칸, Paseo | Paseo 작업자 | 작업자 실행 동안(비정상 종료 때 남을 수 있음) | 읽기만 |
| 전용 소켓 | 개인 칸, Paseo | Paseo 작업자 | 작업자 실행 동안 | 접속만, 위치를 저장하지 않음 |
| `local-credential` | 개인 칸, 구버전 Paseo | 구버전 Paseo | 구버전 설치 동안 | 구버전일 때만 읽고 보관하지 않음 |
| 팀장 지정 `studio_leads` | 개인 칸, 플러그인 DB | 플러그인(`lead_set`, dev_lead 고용) | 다시 지정할 때까지, 서버마다 하나 | 앱은 응답을 화면 메모리에만 둠 |

### 기존 경로 판정과 대안

- 새 Paseo의 구형 인증 경로: 전용 소켓으로 **교체**. 구버전용 TCP 인증: **유지**. 권위 경로는 위 판정 순서 하나이고 한 번의 접속에서 둘을 다 시도하지 않는다. 종료 조건은 HEJO가 0.21.4 전 Paseo 지원을 끝낼 때다.
- 대안 (가) 소켓 실패 때 TCP로 재시도: 사용자 제약 위반이라 기각. (나) `paseo` 명령을 불러 접속: 출력 형식과 실행 환경에 새로 의존하고 기존 연결부와 이중 경로가 되어 기각. (다) 구버전 지원 즉시 제거: 배포 대상의 Paseo 버전을 모르므로 기각.

## 4. 설계(A1)

- `leadSetup`은 `readiness`가 nil일 때만 숨기고, 준비되지 않아도 `offer`·`elsewhere`를 보인다. 닫기 버튼은 유지한다.
- 안내 줄의 `개발팀장 선택` 메뉴(id `studio.lead.designate`, `leadBusy`면 끔)는 `workspace.requestPin(profile)`만 부른다. 확인 알림·`confirmPin`·`lead_set`은 기존 경로 하나를 같이 쓴다.
- 담당 메뉴의 `개발팀장으로 고정`과 고용 버튼은 유지한다. 안내 문구는 새 메뉴에 맞춘다.
- hosted가 아닌 머리말의 표시는 핀과 `개발팀장` 글자다. id `studio.developer.pinned`와 접근성 이름 `개발팀장 고정`은 유지한다.
- 이전 결정(지정 입구는 담당 메뉴 하나, `docs/changes/devroom-lead-pin-archive/`)은 사용자가 찾지 못한다는 이번 보고로 바꾼다. 그 결정을 확인하던 시험(notReady면 숨김, designate 없음)은 새 AC에 맞춘다.

## 5. 위험도·증거 수준·롤백(R3)

- **P1: 고위험.** 인증 수단과 권한 검사를 바꾼다(공통 4절 "보안·인증·권한"). 필요한 증거: 수준 2(가짜 데몬)와 수준 3(이 호스트의 실제 Paseo 0.22.3에 읽기 전용 접속).
- **A1: 일반.** 화면 노출만 바꾸고 기존 명령을 쓴다. 필요한 증거: 수준 2(실제 창을 띄우고 가짜 서버로 시험).
- **중단 조건:** (1) F1~F11 중 하나라도 구형 인증 읽기나 TCP 접속이 관측됨 (2) 실제 Paseo 접속이 인증을 통과하지 못함 (3) 구버전 시험이 깨짐 (4) 경로·인증값 노출. 하나라도 해당하면 커밋하지 않고 원인을 고치거나 재계획한다.
- **롤백:** 저장 형식·DB·Paseo 파일을 바꾸지 않으므로 P1 커밋을 되돌린 버전을 배포하면 된다. P1과 A1은 따로 커밋해 하나만 되돌릴 수 있게 한다. 되돌리면 새 Paseo에서는 지금처럼 "연결 권한을 확인할 수 없어"와 일반 대화로 동작한다. 복구 절차에 실행 중 구형 인증 자동 전환, 권한 완화, 인증 파일 생성은 없다.
- **판정 상한:** 병렬개발의 통합 점검은 자체 점검이다. 구현에 참여하지 않은 다른 모델의 최종 검증 증거가 없으면 P1과 이 작업 전체는 최대 **부분 완료**다. 구현 전 계획 검증은 이를 대신하지 않는다. 푸시 승인 요청 때 이 상태를 사용자에게 밝힌다.

## 6. 수락 시험

기대값의 근거는 2·3절의 AC와 실패표다. 상태: 모두 명세(코드 미작성).

구형 경로 함정(T-1·T-3·T-4 공통): **정상 동작하는 TCP 가짜 데몬과 올바른 `local-credential`을 함께 둔다.** TCP 데몬이 받은 연결 수, 그리고 `local-credential`에 대한 파일 열기·상태 조회 수를 센다. 같은 준비에서 새 방식 정보만 빼면 TCP 1회 이상으로 `ready`가 되는 대조 시험을 두어, 함정이 살아 있음을 보인다.

| ID | AC | 내용과 합격 기준 |
| --- | --- | --- |
| T-1 | 1.1 | 소켓 데몬 접속: `ready`, 받은 hello 원문에 `auth` 키 없음, TCP 0회, 인증 파일 0회. `listen`이 루프백이 아닌 경우도 포함 |
| T-2 | 1.2 | 구버전: 기존 연결·탐지 시험 전부 통과, 위 대조 시험 통과 |
| T-3 | 1.3 | F1~F10을 각각 실행: 표의 code·준비 상태·`phase`와 일치, TCP 0회, 인증 파일 0회. F4·F5의 소유자 불일치는 상태 조회 결과를 바꿔 만들고, F7은 형식마다, F8은 pid·serverId·종료를 따로 시험 |
| T-4 | 1.3, 1.4 | F11: hello 거절, `localCredentialAuth` false, 필드 없음 각각 `paseo_denied`, 데몬이 받은 요청 0건, TCP 0회, 인증 파일 0회 |
| T-5 | 1.1 | 올바른 작업자 기록만 있을 때 소켓으로 `ready`, TCP 0회 |
| T-6 | 1.5 | T-3·T-4의 응답·예외 문자열·로그에 경로와 인증값 없음 |
| T-7 | 1.1 | 실제 Paseo 읽기 전용 접속(접속 인사와 모델 목록만). 기록은 준비 상태, Paseo 버전, 모델 수만. 개인 경로·인증값·서버 식별자는 적지 않음 |
| T-8 | 2.1, 2.2, 2.5 | `paseo_denied`와 `ready` 각각: 메뉴 표시, 선택 뒤 확인 전 `lead_set` 0회, 확인 뒤 1회와 담당 이동, 취소 0회, 실패 때 변경 없음 |
| T-9 | 2.3 | 팀장 담당일 때만 `개발팀장` 글자와 고정 표시 |
| T-10 | 2.4 | 이전 서버와 hosted 화면은 안내 없음 |

통합 점검: 플러그인 전체 시험, HejoApp의 Studio 시험, `check-private.sh`, `check-examples.py`. 앱 전체 시험은 사용자 지시에 따라 릴리스 뒤에 한다.

## 7. 작업 분할

- 병렬 갈래: 있음(P1·A1 동시 시작, 선행 없음, 파일 겹침 없음). P1은 판정·접속·시험이 같은 실패표를 함께 쓰므로 더 나누지 않는다.
- P1: `plugin/hejo_app/studio/paseo`, `plugin/tests/studio/paseo` — REQ-1, T-1~T-6
- A1: `apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workspace` — REQ-2, T-8~T-10
- 통합 담당(이 대화): `CHANGELOG.md`, 이 문서 폴더, T-7, 통합 점검, 커밋
- 금지: 담당 밖 파일, API 계약, `~/.hermes` 접근, Paseo 파일 쓰기, 커밋·푸시(하위 에이전트)

## 8. 미확정(착수를 막지 않음)

- 서버에 팀장이 실제로 지정돼 있는지, 연결 복구 뒤 개발 대상 정책이 정상인지, 사용자가 설치한 HEJO 버전. 설치 뒤 실제 화면에서 확인한다.
