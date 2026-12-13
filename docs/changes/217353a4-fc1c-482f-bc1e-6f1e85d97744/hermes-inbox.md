# Hermes 예약 작업함과 HEJO 연결 조건

[확인] [이전 조사](../hejo-v1-5/conduit-inbox.md) 당시 로컬 본체 `6da79ce1de`에는 아래 두 파일이 없었다. 현재 소스 HEAD는 Hermes v1.0.2 `750c82d8c6`이며 두 파일이 모두 있다.
[미확정] 실행 중인 서버 버전과 HEJO 연결에 부여된 권한은 확인하지 않았다. [미실행] Hermes 실행과 실제 세션 조회.

## 누가 만들고 어디에 보관하는가

- [확인] Hermes의 [cron/inbox.py · file_run](https://github.com/NousResearch/hermes-agent/blob/750c82d8c6ea29fe0d431cd71d4baef86692eb64/cron/inbox.py#L98-L114)은 예약 작업 결과를 해당 프로필의 실행 세션에 보관한다. 최신 세션에 `cron_inbox` 표식과 미리보기를 붙이고 안 읽음으로 설정한다. 실행 세션이 없으면 등록할 수 없다.
- [확인] Conduit 데스크톱의 [inbox.ts · decodeInboxList, rollbackOptimisticInboxRead](https://github.com/kaishi00/hermes-conduit-desktop/blob/064ec7af8226873a378be76e4dfddf1ff68c0406/src/renderer/src/state/inbox.ts#L82-L205)는 이 목록을 표시하고 읽음 변경 실패 시 화면을 복원한다. 단축어 이벤트는 [별도 플러그인 저장소](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/inbox_store.py)에서 관리한다.

## 조회와 변경의 권한 차이

- [확인] [gateway/session_inbox.py · list_items, mark_read](https://github.com/NousResearch/hermes-agent/blob/750c82d8c6ea29fe0d431cd71d4baef86692eb64/gateway/session_inbox.py#L76-L110)에서 `inbox.list`는 `session:read`가 필요하다. 기본 50건이며 안 읽음 수도 최근 최대 200건 범위에서 센다.
- [확인] `inbox.read`는 `session:control`로 읽음 상태를 바꾼다. 같은 프로필의 다른 클라이언트에도 반영된다.
- [확인] [continuing_surface, continue_if_inbox](https://github.com/NousResearch/hermes-agent/blob/750c82d8c6ea29fe0d431cd71d4baef86692eb64/gateway/session_inbox.py#L155-L177)는 게이트웨이가 `gui`로 판정한 연결에서만 종료된 작업을 첫 답장 때 일반 대화로 전환한다. 실행 중에는 답장할 수 없다.

## HEJO 적용 판단

- [확인] [GatewayAdapter._rpc](../../../plugin/hejo_app/adapter.py#L203-L226)는 프로세스 안에서 `tui_gateway.server.dispatch`를 호출한다. [본체 메서드 장부](https://github.com/NousResearch/hermes-agent/blob/750c82d8c6ea29fe0d431cd71d4baef86692eb64/tests/hermes_cli/serve_handler_ledger.json#L513-L514)는 두 RPC를 공유 게이트웨이 전용으로 분류한다. 독립 실행에서는 둘 다 미지원이며 [HEJO 계약 1.5·2·4절](../../api-contract.md)에도 호출 경로가 없다.
- [제안] 카드 알림은 별도 수신 경로에서 처리한다. 예약 보고서를 볼 때만 공유 게이트웨이 연결과 프로필별 조회 권한을 먼저 검증하고 계약 승인을 거쳐 목록 조회부터 도입한다. 현행 세션 읽기 전용 범위에서는 읽음 변경과 답장을 제외한다.
