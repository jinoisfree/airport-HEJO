# Conduit 받은편지함 조사 결과와 HEJO 적용 가능성

호스트 승인 범위의 첫 요청(2026-12-12 "깃허브의 conduit 이라고 hermes 플러그인의 코드 중 이 받은편지함의 기능 코드를 확인하고 어떤 용도로 사용하는지 확인해줘, HEJO에 적용가능할지도 체크해줘")에 대한 산출물이다.
- 조사 담당: 계획 담당. 방법: 공개 저장소 소스 읽기만 했고 실행은 하지 않았다.
- 사용자에게는 같은 날 대화로 보고했다. 이 문서는 그 보고를 저장소에 남긴 것이다.

## 1. 화면의 출처

- [확인] 화면의 앱은 `cogwheel0/conduit`이 아니라 `kaishi00/hermes-conduit-desktop`(커밋 `064ec7af8226873a378be76e4dfddf1ff68c0406`)이다. 화면 문구("받은편지함으로 전달되는 예약 작업이 여기에 표시되어 Bot Chat을 어지럽히지 않고 확인할 수 있습니다.")가 그 저장소 `src/shared/strings.json`에 그대로 있다.
- [확인] 짝 플러그인은 `kaishi00/hermes-conduit-notifier`(커밋 `98c32662fe351f835eaa6102226ae5708c9e0e18`, 내부 이름 `conduit_push`)다.
  - 이 플러그인의 `conduit_inbox` 도구(`inbox_store.py`·`inbox_tool.py`)는 iOS 단축어 자동화가 보낸 이벤트를 암호화해 저장하는 별개 기능이다.
  - 화면의 받은편지함과 관계없다.
- [확인] 기능의 서버 쪽은 Conduit이 아니라 **Hermes 본체**다.

## 2. 코드 위치

| 쪽 | 파일 | 하는 일 |
| --- | --- | --- |
| Hermes 본체 | `cron/inbox.py` | 예약 작업(cron)을 `deliver: inbox`로 걸면, 그 실행이 만든 세션 자체에 표식 `cron_inbox`(작업 id·이름·전달 시각·280자 미리보기)를 붙이고 안 읽음으로 만든다. 복사본을 만들지 않는다 |
| Hermes 본체 | `gateway/session_inbox.py` | RPC `inbox.list`(최대 200건, 안 읽음 수)·`inbox.read`(읽음/안 읽음). 끝난 항목에 답장하면 그 세션을 일반 대화로 한 번 전환한다. 실행 중 항목은 읽기 전용 |
| Conduit 데스크톱 | `src/renderer/src/state/inbox.ts`, `useInbox.ts` | `inbox.list`·`inbox.read` 호출, 낙관적 읽음 처리와 실패 시 되돌림, `sessions.changed` 이벤트(1.5초 묶음)와 60초 폴링 |
| Conduit 데스크톱 | `src/renderer/src/components/Inbox.tsx` | 목록, 실행 중 배지, 읽음 토글, 빈 화면 문구. 서버가 `-32601`이면 "이 Hermes에는 받은편지함이 없습니다" |

[확인] 위 두 Hermes 파일은 공식 정식 `v1.0.2`(커밋 `750c82d8c6`)에 있다. 그 버전의 메서드 장부(`tests/hermes_cli/serve_handler_ledger.json`)에서 `inbox.list`·`inbox.read`는 `authority`(공유 게이트웨이가 정식 처리)다.

## 3. 용도

예약 작업 결과를 대화(Bot Chat)에 쌓지 않고 따로 모아 본다.
- 읽음 상태는 세션의 `last_read_at`이라 Hermes 서버에 있고, Desktop·웹·Conduit이 같은 안 읽음 수를 본다.
- Desktop·웹의 일반 대화에서 만든 작업은 전달 대상을 생략하면 받은편지함으로 간다. Bot Chat에서 만든 작업은 Bot Chat으로 간다.
- 스크립트 전용 작업은 실행 세션이 없어 받은편지함을 쓸 수 없다.

## 4. HEJO 적용 가능성

- **지금(이 호스트의 jino Hermes): 불가.** [확인] 로컬 `~/.hermes/hermes-agent`(jino `6da79ce1de`)에 `cron/inbox.py`·`gateway/session_inbox.py`가 없다. Hermes 본체는 수정하지 않는다.
- **hejo-v1-5 이후: 가능하다. 단 별도 작업이다.**
  - hejo-v1-5로 HEJO 연결부가 공유 게이트웨이 클라이언트가 되면, 같은 연결로 `inbox.list`·`inbox.read`를 부를 수 있다. 둘 다 장부상 정식 경로다.
  - 호스트가 Hermes `v1.0.2` 이상으로 업데이트돼야 한다.
- **별도 작업에 필요한 것(이번 범위 밖):**
  - 계약: HEJO가 예약 작업 개념을 아직 갖지 않으므로 받은편지함 경로·리소스·이벤트를 새로 정해야 한다.
  - 화면: 확정 시안 v23에 없는 화면이라 시안 결정이 필요하다.
  - 읽음 상태: Hermes 서버의 것을 그대로 쓸지(다른 클라이언트와 공유) HEJO DB에 둘지(공유 안 됨) 정해야 한다.
- hejo-v1-5는 이 연결을 쓸 수 있는 기반을 만들 뿐 받은편지함 기능을 넣지 않는다.
