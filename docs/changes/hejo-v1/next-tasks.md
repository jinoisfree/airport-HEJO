# HEJO 다음 작업 후보 (2026-12-11 정리)

기준: 공개 저장소 `airport-HEJO` `main` = `013ef61fb9f74b21d045b2c876a6780cf5caac60`. 구현 이력은 [handoff.md](handoff.md) 9절, 판정은 [verdict.md](verdict.md), 버튼 목록은 [controls.md](controls.md)에 있다.

## 지금 상태

- 서버 Mac:
  - `hejo_app` 플러그인(스키마 3)과 웹 서비스 `app.hejo.hermes-web`이 돈다.
  - **게이트(원격 로그인)가 켜져 있다.** 자격 파일은 저장소 밖에 권한 600으로 있다. 끄려면 `scripts/hermes/gate.sh disable`.
  - `/Applications/HEJO.app`은 `013ef61` 빌드 하나뿐이다.
- 맥북: zip 설치 방식, 공증 없음. Tailscale `https://<서버 tailnet 이름>:9119`로 로그인한다.
- Tailscale:
  - 443 Funnel은 흑우 네이버 톡톡 브리지 것이라 **유지**한다.
  - 9119는 tailnet 전용이다.
- HEJO 프로젝트 `flowave`: 작업 폴더 `~/flowave`, 멤버·담당 `black-cow`(흑우). **고객 채널은 아직 연결하지 않았다.**
- 흑우는 아직 **기존 hejo**로 고객 DM을 보낸다.
  - 기존 hejo 서비스 hub·admin은 그대로 돈다. 기존 hejo 앱은 삭제했다.
  - 흑우 쪽에는 고객 세션이 24개 있다. 연결 시각(`connected_at`) 이후 행만 가져오므로, 이 세션들은 주제로 들어오지 않는다.

## 후보 (권장 순서)

### 1. 흑우 전환과 flowave 고객 채널 연결 (사용자 승인 받음, 실행 보류 중)

목표: 고객 DM(인스타·톡톡)이 HEJO `flowave`에 고객별 주제로 들어오게 한다.

순서:
1. 백업: 루트 Hermes 홈의 `owner/policy.yaml`·`owner/vault.yaml`을 권한 600으로 복사한다. 값은 출력하지 않는다.
2. 소유자 설정의 `customer_chat.project == flowave`인지, `customer_chat.folder`의 실경로가 `~/flowave`인지 **일치 여부만** 확인한다. 다르면 사용자에게 묻는다.
3. `owner/policy.yaml`의 `customer_chat.delivery`를 `conduit`으로 바꾼다. 같은 루트 홈을 쓰는 모든 프로필에 적용된다.
4. HEJO에서 `PUT /projects/<flowave id>/customer-channel {profile: black-cow, sources: [instagram, naver_talk]}`를 보낸다. 앱의 프로젝트 머리 칩으로 해도 된다.
5. `scripts/hermes/customer-channel.sh status`로 확인한다.
6. 사용자는 실제 첫 DM에서 주제·카드·버튼(승인·거절·의견·종결) 동작을 확인한다.

주의:
- 시험 DM은 보내지 않는다.
- 되돌리기는 백업 복원과 `DELETE …/customer-channel`이다.
- 게이트가 켜져 있으므로 API 호출에는 로그인이 필요하다(아래 5번).
- 전환 뒤 기존 hejo 서비스(hub·admin)를 끌지는 사용자에게 묻는다.

### 2. 직원마다 공용 서식 스킬 보이게 하기 (사용자 승인 받음)

- 플러그인 스킬 `hejo_app:format`은 **그 프로필에서 `hejo_app`이 활성일 때만** 보인다.
- 프로필마다 `hermes plugins enable hejo_app`을 실행한다(default, black-cow, dark-jarvis, jang-chen, raccoon-dude, tiny-hippo).
- 프로필 설정 파일을 바꾸는 작업이다. 그 전에 백업과 sha256 기록을 남긴다.
- 확인: 각 프로필 세션의 `skill_view('hejo_app:format')`.

### 3. 시험용 가짜 토큰 픽스처의 GitHub 오탐 막기 (다음 푸시 전 필수)

- 이번 첫 푸시에서 `scripts/fixtures/private-samples.txt`의 Slack 토큰 모양 가짜 값이 GitHub Push Protection에 걸렸다. 사용자가 그 값 하나만 허용했다.
- 같은 파일의 `ghp_`·`gho_`·`github_pat_`·`sk-`·`AKIA`·`AIza` 샘플도 걸릴 수 있다.
- 고치는 방법: 샘플을 조각으로 저장하고 검사기 `--self-test`가 실행할 때 이어 붙인다. 이력은 다시 쓰지 않는다.
- 확인: C5 `--self-test` 통과, 저장소 파일에 완성된 토큰 모양이 0개.

### 4. 흔들리는 플러그인 시험 고치기

- `plugin/tests/test_stage6_send.py::test_interrupt_without_profiles_hits_every_running_delivery_and_leaves_queued_ones_to_start`가 부하가 걸리면 가끔 실패한다. 단독으로 3번 돌리면 1번 실패한다.
- 고정 대기를 상태 대기(조건 충족까지 짧게 폴링)로 바꿔 결정적으로 만든다. 코드 쪽 경합이 있는지도 확인한다.

### 5. 게이트가 켜진 상태에서 쓸 운영 도구

- 루프백 세션 토큰 방식 도구는 게이트 모드에서 막힐 수 있다(`customer-channel.sh status`의 API 부분, 직접 API 호출).
- 자격 파일이나 로그인 쿠키로 인증하는 읽기 전용 운영 도구를 만든다. 비밀번호는 출력하지 않는다.

### 6. 계획 문서 마무리 커밋

- 계획 폴더의 미커밋 문서를 다음 작업 커밋에 함께 넣는다.
  - verdict.md: '10단계 보완 2 판정'
  - handoff.md: 계정명 가림
  - 시안 html 2개
  - 이 파일
- 넣기 전에 C5·C8로 개인정보 검사를 한다.

### 7. 그 밖의 후속 (필요할 때)

- 어댑터를 `/api/ws` 소켓 클라이언트로 바꾸기.
- 폰 연동: Slack·Discord를 붙인다. 전용 앱은 만들지 않는다(사용자 결정).
- steer(⌥↩) 반복 실측. 지금은 `.unknown`으로 표시한다.
- 본문 글자 크기 설정. 지금은 13.5로 고정이다.
- 수동 확인 목록: 한글 입력, 알림 권한, 로그인 항목, 전역 단축키, 다크·라이트 모양.

## 지켜야 할 제약

- `.private-patterns`는 열거나 출력하지 않는다. 검사 스크립트만 읽는다.
- Hermes 본체 코드는 고치지 않는다. 플러그인은 고쳐도 된다.
- `~/.hermes` 아래 읽기는 `hermes-agent/` 소스와 사용자가 허용한 흑우 `instagram-dm` 소스, team-kit `lib/`, `bin/hermes-naver-talk`만 한다. 설정·`.env`·소유자 설정·`state.db`·로그는 열지 않는다(스크립트가 실행 중에 읽는 것은 예외).
- 프로필 설정을 쓸 때는 백업과 되돌리기 방법을 먼저 마련한다. 직원 모델은 되돌리지 않는다(B1).
- Tailscale Funnel 443은 유지한다. HEJO는 인터넷에 공개하지 않는다.
- 실제 `flowave`에 시험 주제·메시지를 만들지 않는다. 실제 흑우가 동작한다.
- 라이선스는 모든 권리 보유다. 최상위 LICENSE 파일은 만들지 않는다.
- 에이전트는 git push를 하지 않는다.
- `/Applications`는 대소문자를 구분하지 않는다. `hejo.app`과 `HEJO.app`은 같은 경로다.
