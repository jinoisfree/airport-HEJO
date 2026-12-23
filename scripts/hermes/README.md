# scripts/hermes

## 금고 호환 검사

공식 태그에 대해 `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --vault`를 실행한다. 새 버전을 제품에 연결하기 전에는 `--vault-rpc-only`로 공개 RPC만 확인한다. 이 검사만으로 지원 버전을 자동으로 늘리지 않는다.

`Vault guard`는 별도 임시 프로필 두 개에 합성 목록 도구를 등록한다. 한 곳에만 `pre_tool_call` 훅을 둔다. 가짜 모델이 받은 결과와 훅·처리기 진입 횟수를 함께 검사한다. 동시 호출은 같은 직원의 서로 다른 두 세션에서 같은 인자와 서로 다른 호출 ID를 쓰며 두 훅이 동시에 진행 중이어야 통과한다. 시간 초과는 지연된 콜백의 종료까지 확인한다. 실제 금고나 직원 권한 설정은 바꾸지 않는다.

전체 검사는 임시 HEJO 플러그인 사본에서 직원 도구가 받은 문맥과 게이트웨이 이벤트를 구분한다. `handler`의 각 값은 등록 프로필, 현재 프로필, 등록 시점과 호출 시점의 홈, 세션, 등록 프로세스, 같은 사본의 활성 런타임이 시험 조건과 일치하는지를 나타낸다. 세션 원문과 도구 인자는 출력하지 않는다. 이벤트가 일치해도 요청을 다른 프로세스로 보낼 권한은 생기지 않는다. `BLOCKED` 표시는 해당 동작을 제품에서 차단한 상태다.

Hermes 웹앱 설치·서비스·되돌리기 도구(bash 3.2, python3 표준 라이브러리). 개인 경로·계정·주소는 `$HOME`·`$HERMES_HOME`·명령 출력에서 계산한다.

## 직원 대화에서 작업 위임과 코드 실행 사용하기

HEJO 설정의 **직원**에서 대상 에이전트를 선택하고 **공유 라이브러리 → 툴셋**에서 필요한 항목만 켠다. ‘연결 필요’가 보이면 해당 직원의 Hermes 연결 설정을 먼저 확인한다. 사용을 마치면 같은 곳에서 끈다.

| 툴셋 | 기존 대화에 보낼 요청 예시 | 활동 표시 |
| --- | --- | --- |
| `delegation` | “문서 10개를 하나씩 맡겨서 `delegate_task` 한 번으로 병렬 검토해 줘. 모두 끝나면 문서별 요점을 모아 줘.” | 작업 위임 |
| `code_execution` | “`execute_code` 한 번으로 허용된 읽기 도구를 두 번 써서 두 표의 합계를 구해 줘. 파일은 바꾸지 마.” | 코드 실행 |

도구 선택은 모델이 하며 직원의 권한과 Hermes 승인 정책이 적용된다. 위임의 기본 한도가 10인 버전에서는 한 번에 11개를 보내면 전체 요청이 거절된다. 이때는 10개 이하로 나눠 요청한다. 코드에서 호출할 읽기 도구도 해당 직원이 사용할 수 있어야 한다.

### 도구 전후에 개인 스크립트 실행하기

1. 해당 직원의 Hermes 프로필에 있는 `config.yaml`의 `hooks`에 아래 항목을 병합한다. 예시는 `execute_code`에만 적용된다. 위임에 적용하려면 두 `matcher`를 `^delegate_task$`로 바꾼다. 각 `command`는 직접 검토한 실행 파일의 절대 경로로 교체한다.

   ```yaml
   hooks:
     pre_tool_call:
       - matcher: "^execute_code$"
         command: "<실행 전 스크립트 절대 경로>"
     post_tool_call:
       - matcher: "^execute_code$"
         command: "<실행 후 스크립트 절대 경로>"
   ```

2. 스크립트는 사용자 권한으로 실행되고 표준 입력으로 JSON을 받는다. 작동 확인에는 이벤트 이름만 기록하고 코드·인수·결과 원문을 남기지 않는다. 스크립트와 설정은 저장소 밖에 둔다.
3. 같은 프로필에서 대화형 `hermes chat`을 열어 이벤트와 명령을 하나씩 확인하고 승인한다. `hermes hooks list`로 승인 상태를 확인한다. 게이트웨이는 확인 창을 띄우지 않으며 미승인 훅은 건너뛴다.
4. 해제하려면 같은 프로필에서 `hermes hooks revoke "<등록한 명령 전체>"`로 해당 명령의 모든 승인을 취소하고 설정에서 해당 항목을 뺀다. 명령이 같으면 스크립트 내용이 바뀌어도 승인이 유지된다. 수정 전에 승인을 취소하고 게이트웨이에 반영된 뒤 수정·검토하고 다시 승인한다. [Hermes v1.0.6 셸 훅 안내](https://github.com/NousResearch/hermes-agent/blob/v1.0.6/apps/docs/content/en/user-guide/features/hooks.md#shell-hooks)에 따르면 반영까지 약 30초가 걸릴 수 있다.

## Hermes 업데이트 전 호환 검사 — `check-compat.sh`

```
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2 --report <저장소 밖 보고서 파일> [--log-dir <저장소 밖 폴더>]
bash scripts/hermes/check-compat.sh --hermes-ref <태그> --static-only      # 정적 검사만(Hermes를 실행하지 않는다)
bash scripts/hermes/check-compat.sh --hermes-ref <태그> --agent-tools      # 직원 도구 추가 검사
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --learning --report <저장소 밖 보고서 파일>
bash scripts/hermes/check-compat.sh --hermes-ref <태그> --devroom-profile  # 개발팀장 도구 프로필 대조만 관측
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --skills --report <저장소 밖 보고서 파일>
```

- **학습 실측**은 `--learning`과 `--hermes-ref`를 함께 지정한다. 선택 인자는 `--report`만 지원한다.
  정적 검사 뒤 임시 홈에 관측 플러그인 두 개를 복사하고 가짜 모델과 게이트웨이를 띄운다.
  아래 실제 시험의 2번과 6번 사이에서 새 프로필과 복제본, 자동 복습, 압축 알림, 스킬 알림, 기억 제공자를 차례로 관측한다. 1번과 3~5번은 건너뛴다.
  `PASS learning M1`부터 `M6`까지는 각 탐침이 관측값을 얻었다는 뜻이다. `OBSERVED learning` 줄에서 값을 확인한다.
  M1은 원본 없이 만든 프로필과 기본 복제본의 도구 목록, 켜진 도구와 연결 필요 표시를 비교한다.
  M6은 별도 프로필에서 도구 호출 사용량을 높게 모사한다. 같은 턴의 후속 모델 입력에서 요약 표식을 확인할 때만
  `auto_compaction=yes`를 기록한다. `unobserved`는 미관측이다. 훅 수신 여부와 세션 일치 여부는 따로 기록한다.
  값을 정할 수 없는 탐침은 `FAIL learning`으로 기록하며 후속 탐침과 외부 호출 검사를 계속한다. 실제 모델의 판단은 평가하지 않는다.
- **스킬 장터 종단 시험**은 `--skills`와 `--hermes-ref`를 함께 지정한다. 선택 인자는 `--report`만 지원한다.
  격리한 직원에게 공식 스킬을 설치해 새 세션에서 쓰고, 다른 직원의 스킬·키·설정이 그대로인지, 공개 원문만 AI로 가는지, 플러그인을 교체해도 스킬과 설명이 남는지 본다.
  앱의 설치 판정은 같은 규칙을 시험 도우미로 옮긴 것이라 앱 시험을 대신하지 않는다. 외부 출처 설치는 네트워크를 막아 확인하지 않는다.
- **직원 도구 검사**는 `--agent-tools`를 지정한 경우에만 실행한다. 공식 복제본을 받는 `--hermes-ref`가 필요하며 `--hermes-src`, `--static-only`, `--vault`, `--log-dir`와 함께 쓸 수 없다.
  임시 직원과 가짜 모델로 동기 위임 10건의 요청이 시간상 겹치고 서로 다른 결과 10개가 돌아오는지, 11건은 자식 실행 없이 거절되는지 검사한다.
  코드 실행 한 번으로 두 자료를 읽어 합친 결과와 비활성 상태에서의 도구 노출 여부도 확인한다.
  시험 훅은 미승인 상태에서 실행되지 않아야 하며 개별 승인 뒤에는 실행 전·후 순서로 표식이 남아야 한다. 실제 직원 설정이나 실제 모델의 도구 선택은 검사하지 않는다.
- **대행 호출 이벤트 순서 검사**는 `--bridge-events`를 지정한 경우에만 실행한다(`bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --bridge-events --report <저장소 밖 파일>`).
  `--hermes-ref`만 함께 쓸 수 있다. `compat_bridge.py`가 임시 직원 하나에 무해한 고정 도구 `hejo_bridge_probe`를 등록하고 그 프로필 설정에
  `tools.tool_search.enabled: on`을 둔다. 가짜 모델(`[[bridge-probe]]`)은 한 턴에서 시험 도구를 두 차례 스트리밍 호출한다. 첫 응답은 시험 도구가 직접 보이면 직접,
  아니면 대행 도구 `tool_call`로 부르고(어느 쪽인지 `OBSERVED Bridge first call=`), 그 결과를 받은 다음 응답은 `tool_call` 대행으로 서로 다른 고정 인자를 주어 다시 부른다.
  각 대행 호출은 `tool.generating {name: tool_call}`이 먼저 오고 다른 도구 이벤트 없이 `tool.start {name: hejo_bridge_probe, args: <벗긴 고정 인자>}`가 이어져야 하며,
  첫 `tool.complete`와 두 번째 `tool.start` 사이(양 끝 제외)의 이벤트가 모두 `agent.step`·`session.info`·`session.usage`·`message.delta`·`thinking.delta`·`reasoning.available`·
  `tool.generating`(이름 `tool_call`만) 안에 있어야 `PASS`다. 목록 밖 이벤트가 끼면 `FAIL`이며 그 이벤트를 그대로 적는다(목록을 넓혀 통과시키지 않는다).
  보고서의 `OBSERVED Bridge` 줄에 전체·구간의 `(type, name)` 순서, 시작 인자 모양, 구간의 `agent.step` 유무와 payload 키 이름,
  구간·양 끝 이벤트의 최상위 필드(`seq`·`session_id`·`replay_epoch`·`execution_generation`·`admission_id`) 유무를 남긴다(고정 시험값과 이름만, 필드 값은 남기지 않는다).
  판정 함수 자체 시험은 `python3 -I scripts/hermes/compat_bridge.py --self-test`.
- **개발팀장 도구 프로필 대조 검사**는 `--devroom-profile`을 지정한 경우에만 실행한다(`bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --devroom-profile --report <저장소 밖 파일>`).
  `--hermes-ref`가 필요하고 `--report`만 더할 수 있다. 공식 복제본과 의존성을 내려받으므로 네트워크와 `python3.14`·`uv`가 필요하다.
  공유 게이트웨이(`gateway.multiplex_profiles: true`)에서 지정된 개발팀장 프로필의 턴이 `hejo_devroom`을 부를 때 프로필 대조에서 거절되는지 관측한다.
  - 고용 원본: 원본을 지정하지 않은 고용은 플러그인이 없는 `hejo-hire`를 복제하므로 새 팀장에게 `hejo_devroom` 툴셋이 없다.
    그래서 `PUT /hire-template`으로 플러그인이 설치된 기본 프로필을 원본에 지정한 뒤 고용한다. 프로필 설정이나 파일은 직접 쓰지 않는다. 운영 서버가 같은 방법으로 팀장을 준비했는지는 확인하지 않는다.
    `OBSERVED Devroom hired lead toolset=`은 이 고용의 결과, `hire without source`는 원본을 지정하지 않은 고용의 결과다.
  - 순서: `compat_devroom.py`가 `dev_lead` 직원을 고용해 툴셋과 팀장 지정을 확인한다. 그 프로필의 `gateway attach`가 이 시험의 게이트웨이를 가리키는지도 본다.
    이어 임시 DB에 팀장 작업 행 하나를 넣고(Paseo 대신 쓰는 대역) 팀장에게 글을 보낸다. 가짜 모델(`[[devroom-profile]]`)은 도구를 두 번 부른다. 도구가 직접 보이면 직접, 아니면 `tool_call` 대행으로 부른다.
  - 판정: 첫 호출은 `status`에 없는 필드 `limit`을 넣는다. 도구 처리기는 프로필 대조, 인자 검사, 중계 순서로 보므로 인자 거절이 돌아오면 대조를 통과한 것이라 `PASS`다.
    “이 직원은 이 도구를 쓸 수 없습니다.”(대조 불일치)와 코드 없는 “개발실 연결을 확인하세요.”(프로필 확인 중 예외)는 `FAIL`이다.
    도구가 보이지 않거나 결과를 분류할 수 없는 경우, 준비 단계가 실패한 경우도 `FAIL`이며 이유에 대조 거절이 아님을 적는다.
  - 둘째 호출은 정상 `status`다. 결과는 `OBSERVED Devroom second call` 줄에만 남고, 프로필 대조 거절이 아니면 판정을 바꾸지 않는다. `result=ok`이면 중계와 팀장 작업 확인까지 통과했다.
    `주의`가 붙으면 `RESULT PASS`여도 팀장이 도구를 쓰지 못하는 상태일 수 있다. 특히 `unavailable`은 프로필에 복제된 플러그인 사본이 루트 설치본의 런타임을 받지 않는 중계 거절일 수 있다.
  - 증명하지 못하는 것: 실제 Paseo 발주, 실제 모델의 도구 선택, 운영 서버의 프로필·플러그인 설치 상태, 다른 Hermes 판의 동작.
  - 분류와 판정의 자체 시험은 `python3 -IB scripts/hermes/test_devroom_compat.py`(제품의 실제 처리기를 쓰며 Hermes와 네트워크가 필요 없다).
- **정적 검사**(`check_compat.py static`, 표준 라이브러리만): 선언 파일 `plugin/hejo_app/hermes_surface.json`의 공개 import가 후보의
  `hermes_cli/data/plugin_api.json`에 있고 정의가 있는지, 게이트웨이 메서드의 표본 파라미터가 후보 OpenRPC 명세(`apps/shared/src/gateway-contract.openrpc.json`)를
  통과하는지, 필수 메서드의 장부 결정(`tests/hermes_cli/serve_handler_ledger.json`)이 `authority`·`keep-host-wide`인지, 필수 기능·프로토콜·`gateway attach --json`·
  공개 `hermes_command`가 후보 소스에 있는지.
- **실제 시험**(정적 통과 뒤): 후보를 임시 폴더에 받아 문서화된 소스 설치(`source ./activate`, 임시 `HOME`·`HERMES_HOME`)와 시험 도우미용 가상 환경을 만든다.
  가짜 모델 서버(`fake_model_server.py`, OpenAI 호환, 각본: 글·도구·허락·질문·느린 글)를 임의 루프백 포트에 띄우고, 비밀번호 로그인을 켠 공유 게이트웨이를
  `gateway run --listen 127.0.0.1:<임의 포트>`로 직접 띄운다(서비스 관리자·`attach --start`를 쓰지 않는다. 9119는 쓰지 않는다). 순서:
  1. 옛 경로 세션(`compat_continuity.py legacy-create`, 옛 HEJO가 쓰던 `tui_gateway` 처리기의 단독 stdio 게이트웨이)을 게이트웨이가 뜨기 전에 만든다.
  2. 공개 `hermes_command`의 `gateway attach --json`이 붙는지 본다.
  3. 세션 연속성: 새 경로(`GatewayRunner`)가 옛 세션을 `session.resume`해 턴을 더 돌리고 두 턴이 같은 세션에 있는지 공개 저장 인터페이스로 본다.
  4. HEJO 시나리오(`check_compat.py scenario`, HEJO REST·비밀번호 로그인): 고용·직원 목록·프로젝트·주제 시작·스트리밍·도구 활동·허락·질문·끼워 넣기·중단·설정·
     모델 목록·작업 폴더 이동·압축·첨부·컨텍스트·직원 설정 읽기/쓰기·툴셋·스킬·직원 기본 모델(비싼 모델 확인)·
     직원 사진(무작위 접근값·봉인값으로 저장·조회·교체·삭제, 없는 직원 `404 profile_not_found`, 잘못된 입력 `400 invalid_value`)·고객 세션(공개 저장 API로 만든 압축 계보 2구간 씨앗,
     `compat_seed.py`) 발견·가져오기·이어 쓰기·`/health`의 `hermes.status == ok`.
  5. `hermes plugins validate`(종료 0, 비공개 import 경고 0건, core override 지적 0건).
  6. 외부 호출: 프록시를 닫힌 루프백 포트로 돌려 막고, 게이트웨이 프로세스의 루프백 밖 연결을 `lsof`로 2초마다 기록한다(0건이어야 통과).
- 보고서는 항목마다 `PASS|FAIL <항목>: <이유>`이고 비밀·토큰·실제 경로는 쓰지 않는다. 하나라도 실패하면 종료 1, 사용법 오류는 2. 임시 폴더와 프로세스는 `trap`으로 지운다.
- `--log-dir`에 남기는 `diagnostics.log`에는 보고서와 파일별 오류·경고·시간 초과 건수를 담는다. 후보 프로그램의 표준 출력과 오류 원문은 보관하지 않는다.
- 설치 단계(의존성·도구 내려받기)는 네트워크를 쓴다. Hermes 실행 중의 외부 호출만 막고 센다.

### Hermes 업데이트 절차(운영자)

1. **검사:** 후보 정식 태그로 `check-compat.sh --hermes-ref <태그>`를 돌려 `RESULT PASS`를 확인한다. 실패하면 올리지 않는다.
2. **백업:** `bash scripts/hermes/backup.sh`로 플러그인 DB(`$HERMES_HOME/hejo_app/`)와 설정을 백업한다.
3. **업데이트:** Hermes 공식 절차로 그 태그로 올린다.
4. **설치:** `plugin/` 폴더를 `$HERMES_HOME/plugins/hejo_app/`로 교체하고 `plugins.enabled`에 `hejo_app`이 있는지 본다(`install.sh`).
   설치 뒤에는 서비스를 다시 시작한다(`service.sh restart`). 플러그인은 올라올 때 자기 커밋을 실행 기록(`$HERMES_HOME/hejo_app/running.json`)에 적고,
   앱 게시(`scripts/package/publish-app.sh`)는 설치 기록과 실행 기록이 앱과 같은 커밋일 때만 된다(다르면 종료 6).
5. **상태 확인:** `bash scripts/hermes/health.sh --username <이름> --password-file <권한 600 파일>`(비밀번호 로그인)과 앱 설정 창의 연결 탭('Hermes 호환')에서
   `hermes.status`가 `ok`이고 `missing`이 비었는지 본다(`health.sh`는 `incompatible`이면 종료 9).
6. **되돌리기:** 문제가 있으면 Hermes를 이전 버전으로 되돌리고 `bash scripts/hermes/rollback.sh`로 플러그인을 되돌린다(플러그인 DB는 지우지 않는다).

### v1.0.2 설치 및 서비스 준비

- `install.sh`는 기본 프로필에 `hejo_app`을 설치하고 기본 및 각 프로필에서 활성화된 옛 `hejo`만 비활성화한다. 플러그인 목록 조회나 비활성화가 실패하면 원인을 해결한 뒤 다시 실행한다. 옛 플러그인 파일은 지우지 않는다(이 호스트의 옛 `hejo`는 2026-12-15 사용자가 직접 지웠다).
- 직원 세션에는 실행 중인 공식 공유 게이트웨이가 필요하다. `hermes gateway status`로 먼저 확인한다. HEJO의 `service.sh`가 관리하는 범위는 비밀번호 로그인을 적용한 별도 웹 UI다.
- 웹 서비스에는 빌드된 UI가 필요하다. 배포본에 포함되어 있으면 다시 빌드할 필요가 없다. 없으면 해당 버전의 Hermes 소스에서 `pnpm install --frozen-lockfile --filter web...`과 `pnpm --dir web run build`를 실행한다. `HERMES_WEB_DIST`에 `index.html`이 있는 절대 경로를 지정한다. 기본값은 `$HERMES_HOME/hermes-agent/hermes_cli/web_dist`다.
- API만 쓰는 격리 게이트 시험에는 브라우저 UI 번들이 필요 없다. `bash scripts/hermes/test-install.sh`와 `bash scripts/hermes/test-service-race.sh`는 명령 대역으로 설치 및 기동 조건을 확인한다.

## 게이트 모드 켜기(다른 Mac에서 Tailscale HTTPS로 접속)

전제: `tailscale serve`에 HTTPS 9119 → `127.0.0.1:9119` 매핑이 이미 있고 그 포트에 Funnel(인터넷 공개)이 없다. 도구는 serve·Funnel 설정을 바꾸지 않고 어긋나면 안내만 하고 멈춘다.

1. 해시를 만든다. 비밀번호는 터미널에서 직접 입력한다(화면·인자·로그에 남지 않음).

   ```
   bash scripts/hermes/gate.sh hash
   # HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=scrypt$16384$8$1$<salt>$<dk>   (예시 모양)
   ```

2. 자격 파일을 권한 600으로 직접 만든다(저장소 밖). 평문 비밀번호 변수는 거부된다.

   ```
   HERMES_DASHBOARD_BASIC_AUTH_USERNAME=example-user
   HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=scrypt$16384$8$1$<salt>$<dk>
   ```

   `chmod 600 <파일>`

3. 켠다. 서명 비밀은 없으면 자동 생성되어 `$HERMES_HOME/hejo_app/gate.env`(권한 600)에만 저장된다. 서비스가 게이트 모드로 다시 등록되고, `/api/status`의 `auth_required: true`를 30초 안에 확인한다. 실패하면 자동으로 되돌린다.

   ```
   bash scripts/hermes/gate.sh enable --credentials-file <파일>
   ```

4. 다른 Mac에서 보는 것과 같게 확인한다(비인증 `/api/plugins/hejo_app/health` 401, `/login` 200).

   ```
   bash scripts/hermes/gate.sh probe
   bash scripts/hermes/gate.sh status     # 값 없이 존재·권한·모드만 출력
   ```

5. 되돌리기

   ```
   bash scripts/hermes/service.sh uninstall                     # 웹앱 노출 중단(서비스 해제)
   bash scripts/hermes/rollback.sh --yes [--restore-config]     # 전체 되돌리기
   ```

   **`gate.sh disable`은 거부한다(종료 2, 아무것도 바꾸지 않는다).** HEJO는 비밀번호 로그인(게이트 모드)만 지원하고(계약 1.2절) 앱은 게이트가 꺼진 Hermes에 접속하지 않으므로,
   게이트만 끄면 인증 없는 웹앱이 남을 뿐 쓸모가 없다. 하위 명령을 지우지 않고 거부로 둔 이유는 손에 익은 명령이 조용히 사라지는 대신 무엇을 대신 쓸지 안내하기 위해서다.
   `service.sh install`도 `gate.env`가 없으면 서비스를 만들지 않는다. `gate.sh enable`이 실패하면 이전 `gate.env`로 되돌려 다시 등록하고, 이전 설정이 없었으면 서비스를 내린다.

   `rollback.sh` 순서: `gate.env` 삭제 → `hejo_app` 끄기 → `hejo` 켜기 → 플러그인 폴더 제거 → 서비스 해제. `config.yaml` 전체 복원은 `--restore-config`를 줄 때만 한다. 플러그인 DB와 `hejo-test-` 프로필은 지우지 않는다.

## 기타 도구

- `deps-snapshot.sh <라벨>`: Hermes 환경 패키지 목록을 읽기 전용으로 `../hejo-logs/stage4/deps-<라벨>.txt`에 저장(`$HEJO_STAGE4_DIR`로 변경). 라벨이 `after`면 `before`와 비교해 `deps-diff.txt`를 남긴다. `install.sh`가 플러그인 켜기 앞뒤로 부른다.
- `gate-read.sh [--username <이름>] [--password-file <권한 600 파일>] <경로>`: 게이트 모드(`auth_required: true`)용 읽기 전용 도구. `POST /auth/password-login`으로 로그인한 뒤 허용된 GET 하나(`/api/status`, 플러그인 `/health`·`/projects`·`/projects/<id>`·`/summary`)만 읽어 JSON을 출력한다. 고객 채널 상태는 `GET /projects/<id>` 응답의 `customer_channel`로 읽는다(`/projects/<id>/customer-channel`에는 PUT·DELETE만 있고 GET이 없어 허용하지 않는다). 그 밖의 경로·메서드는 요청 전에 거절한다. 비밀번호는 권한 600 파일 또는 숨김 입력으로만 받고, 쿠키는 권한 700 임시 폴더에만 두었다가 끝날 때 지운다. 대상은 `127.0.0.1`·`localhost`만. 종료 코드: 2 거절·입력 오류, 3 게이트 꺼짐, 4 로그인 401, 5 로그인 429, 6 연결 실패, 7 대상이 200이 아님, 8 세션 거부(재시도 없음). `--self-test`는 `fake_hermes_server.py`의 게이트 흉내(`gatemode*`)로 `127.0.0.1` 임시 포트에서 시험한다(Hermes 대시보드를 띄우지 않는다). 실제 대시보드와의 호환은 미검증.
- `e2e-gate.sh [커밋]`: 시험 전용. 임시 `HERMES_HOME`·빈 포트에 게이트 모드 대시보드를 띄워 `swift test --filter GateE2E`를 돌리고, 끝나면 프로세스와 임시 폴더를 정리한다. 시험 파일이 없으면 "시험 없음"과 종료 코드 3.
- `health.sh [--wait 초] [--base-url URL] [--username 이름] [--password-file 파일]`: `/api/status`가 응답할 때까지 기다린 뒤(게이트가 꺼져 있으면 종료 3)
  `gate-read.sh`로 로그인해 플러그인 `/health`를 읽고 `hermes.status`·`version`·`missing`을 출력한다(비밀번호·쿠키 값은 출력하지 않는다). `--self-test`는 가짜 게이트 서버로
  정상·호환 실패(종료 9)·게이트 꺼짐·서버 없음을 시험한다.
- `service.sh install|restart|uninstall|status`: 사용자 LaunchAgent(`app.hejo.hermes-web`) 등록·해제. 게이트 모드만 등록한다(`gate.env`가 없으면 `install` 거부). `install`·`restart`는 `bootout` 뒤 서비스가 `launchctl print`에서 사라지고 포트가 풀릴 때까지(최대 30초, `HEJO_BOOTOUT_WAIT_SECONDS`) 기다린 뒤 `bootstrap`하고, `bootstrap`이 실패하면 2초씩(`HEJO_BOOTSTRAP_RETRY_DELAY`) 쉬며 최대 3회(`HEJO_BOOTSTRAP_RETRIES`, 처음 시도 뒤 재시도 3번이라 총 4번까지) 다시 시도한다. `restart`도 같은 경로(`kickstart`를 쓰지 않는다)이고 등록돼 있지 않으면 거부한다.
- `test-service-race.sh`: 위 경합과 게이트 전용 규칙(`gate.env` 없으면 `install` 거부, `gate.sh disable` 거부)을 가짜 `launchctl`·`lsof`(임시 `PATH` 맨 앞, 임시 `HOME`)로 시험한다. 실제 `launchctl`은 부르지 않는다. 종료 코드 0 통과.

## Hermes 프로젝트 DB 등록 확인 (F4) — `check-projects-db.sh`

```
bash scripts/hermes/check-projects-db.sh              # 실제 $HERMES_HOME 읽기 전용
bash scripts/hermes/check-projects-db.sh --self-test  # 임시 폴더의 가짜 DB로 검사기 자체 시험
```

플러그인 DB(`$HERMES_HOME/hejo_app/hejo.db`)의 프로젝트 작업 폴더가 각 멤버 프로필의 Hermes 프로젝트 DB(`default`는 `$HERMES_HOME/projects.db`, 그 밖은 `$HERMES_HOME/profiles/<이름>/projects.db`)에 (보관되지 않은 프로젝트로) 등록돼 있는지 `sqlite3 -readonly`로만 확인한다. 출력은 개수뿐이다(경로·프로젝트 이름·프로필 이름 없음): 작업 폴더가 있는 프로젝트 수, 확인한 쌍(프로젝트 × 멤버 프로필) 수, 등록됨, 미등록, 그리고 미등록의 사유별 개수 네 줄.

- 미등록 사유(네 개를 더하면 미등록 개수): 프로필 DB 파일 없음 / 프로필 DB 읽기 실패(손상·표 없음) / 프로필 DB는 있으나 해당 폴더 없음 / 해당 폴더가 보관(archived)된 프로젝트에만 있음.
- 9단계에서 플러그인이 시작·이행 때 등록을 보충하므로, 실제 호스트에서는 보충 전후에 한 번씩 실행해 개수를 비교한다(구현 담당이 수행).
- 프로필 `config.yaml` 해시 전후 비교는 이 도구가 하지 않는다. 다른 프로필·전역 `config.yaml`의 sha256을 실행 전후에 계산해 라벨과 앞 12자리만 기록하는 방식으로 수동·구현 담당이 한다.
- 읽기 폴백: DB는 먼저 `sqlite3 -readonly`로 읽고, 실패하면 `file:<경로>?mode=ro&immutable=1`(경로는 퍼센트 인코딩)로 한 번 더 읽는다(플러그인 DB·프로필 DB 모두, 둘 다 쓰기 없음). 마지막 연결이 닫힌 WAL 모드 DB는 `-wal`/`-shm` 파일이 없어 `-readonly` 읽기가 `unable to open database file (14)`로 실패하지만 immutable 읽기는 되기 때문이며, 둘 다 실패해야 '읽기 실패'로 센다.
- 종료 코드: 0 전부 등록됨, 1 미등록 있음, 2 사용법, 3 플러그인 DB 없음·읽기 실패.
- `--self-test`는 WAL 모드 프로필 DB(-wal/-shm 없음, 폴더 쓰기 불가)가 '등록됨'으로 세어지는지와 손상 파일이 폴백 뒤에도 '읽기 실패'인지도 단정하고, 그 밖에 보관 전용·폴더 없음·DB 없음·손상 파일·사유 혼합·플러그인 DB 없음/손상·읽기 전용(해시 불변)·출력에 이름 없음을 단정한다.

## 고객 채널(10단계 G) — `customer-channel.sh`

흑우의 고객 DM(인스타그램·네이버 톡톡)이 HEJO 프로젝트의 고객 주제로 들어오게 하는 **Conduit 전환**의 운영 도구다. **실제 호스트에서는 `status`만 쓴다.** 실제 전환(`enable`에 해당하는 일)은 이 도구가 하지 않으며 계획 담당이 사용자 승인 뒤 별도 절차로 한다(이 도구의 `enable`·`disable`은 실제 호스트 홈이면 우회 옵션 없이 거부한다).

**키 위치(team-kit 소스 `conduit_chat.destination`·`project_settings`로 확인, 파일 종류·키 이름만).** 둘 다 프로필 폴더가 아니라 **루트 홈(`$HERMES_HOME`)** 아래라 흑우 프로필만이 아니라 같은 루트 홈을 쓰는 모든 프로필에 적용된다(team-kit이 프로필 홈에서 불러도 두 단계 위 루트 홈을 쓴다).

| 무엇 | 파일(YAML, JSON도 읽힘) | 키 |
| --- | --- | --- |
| 흑우 전환 값 | `$HERMES_HOME/owner/policy.yaml`(소유자 결정 정책) | 최상위 `customer_chat:` 아래 `delivery` — `conduit`이면 Conduit 방식, `hejo`·없음은 기존 방식. 허용 값은 `hejo`·`conduit` |
| 소유자 설정의 고객 채널 | `$HERMES_HOME/owner/vault.yaml`(소유자 금고) | 최상위 `customer_chat:` 아래 `project`(HEJO·Hermes 프로젝트 이름 문자열)·`folder`(고객 세션 `cwd`가 되는 절대 경로, Hermes 홈 밖) |

고객 세션은 흑우 프로필의 `$HERMES_HOME/profiles/<프로필>/state.db`(`sessions.source`가 `instagram`·`naver_talk`)에 있다.

```
bash scripts/hermes/customer-channel.sh status [--home <HERMES_HOME>] [--profile <이름>]          # 읽기 전용
bash scripts/hermes/customer-channel.sh enable  --home <임시 HERMES_HOME> --project <이름> --folder <절대 경로> [--profile <이름>]
bash scripts/hermes/customer-channel.sh disable --home <임시 HERMES_HOME> [--profile <이름>]
bash scripts/hermes/customer-channel.sh --self-test
```

- **`status`**(환경 변수 `HERMES_HOME`·`HEJO_CUSTOMER_PROFILE`(기본 `black-cow`) 또는 `--home`·`--profile`): 출력은 예/아니오/키 없음/있음/없음/읽기 실패와 숫자뿐이다. 전환 값이 `conduit`인가(예·아니오·키 없음), 소유자 설정에 프로젝트·폴더 키가 있는가(**존재 여부만**), 그 프로필 `state.db`의 고객 세션 수(전체·뿌리·출처별). 값·고객 이름·경로·세션 id는 출력하지 않는다. 아무 파일에도 쓰지 않는다: `state.db`는 `mode=ro`로 읽고, WAL 모드인데 `-wal`·`-shm`이 없으면(읽기 전용 연결도 `-shm`을 만들 수 있다) 처음부터 `mode=ro&immutable=1`로 읽는다(`check-projects-db.sh`와 같은 폴백).
- **`enable`**(임시 홈 전용): `--home`을 명시하지 않으면 거부(환경 변수 `HERMES_HOME`은 쓰지 않는다). `$HOME/.hermes`와 그 안·밖(윗 폴더·그곳을 가리키는 링크)이면 무조건 거부(종료 코드 4, `--i-know-this-is-real` 같은 우회 옵션 없음). 통과하면 백업(임시 홈 안 `.customer-channel-backup/`, 폴더 700·파일 600, 원래 파일이 없었다는 사실과 sha256 포함) → 두 설정 쓰기(`customer_chat.delivery=conduit`, 소유자 금고의 `project`·`folder`; 다른 키·주석·파일 권한은 그대로) → 다시 읽어 단정 → 값 없이 성공 출력. 단정이 틀리면 백업으로 되돌린다. 고칠 수 없는 파일 모양이면 아무것도 쓰지 않고 거부한다. 백업이 이미 있으면 두 번째 `enable`을 거부한다.
- **`disable`**(같은 거부 규칙): 백업으로 두 파일을 복원하고 복원 해시가 같음(원래 없던 파일은 다시 없음)을 단정한 뒤 백업을 지운다. 해시는 앞 12자리만 출력한다.
- **`--self-test`**: 임시 홈의 가짜 정책·금고·`state.db`(일반·WAL)로 `status` 출력(값 없음·파일 불변·새 파일 없음), `enable`→`status`→`disable` 왕복(복원 sha256 일치·권한), 원래 없던 파일·JSON 모양 파일, 실제 호스트 거부(HOME을 임시 폴더로 바꿔 그 안의 `.hermes`를 '실제 홈'으로 보는 방식 — 실제 `~/.hermes`는 열지 않는다)를 단정한다.
  - 한계: 사용자 행(`role=user`)은 임시 `state.db`에 쓰지 않는다(Hermes `SessionDB`가 user 행을 읽으면 에이전트 모듈 부트스트랩이 따라와 이 별개 프로세스에서 실제 홈을 열려 한다 — 가드가 막는다). 그래서 사용자 턴은 가짜 게이트웨이가 받은 `prompt.submit` 글·세션으로 단정한다. 어댑터의 프로필·모델 목록처럼 Hermes 웹앱(fastapi)을 거치는 읽기는 가짜 관리자가 한다.

## 안전 규칙(F4·고객 채널·호환 검사 공통)

- 실제 호스트에서 쓰는 도구는 `customer-channel.sh status`(읽기 전용)와 `check-projects-db.sh`(읽기 전용)뿐이다. 가짜 서버·가짜 `launchctl` 시험과 호환 검사기는
  실제 `~/.hermes`·키체인·서비스를 쓰지 않는다.
- 플러그인은 직원 설정 저장에 `model` 키를 넣지 않는다. 대상 주소는 루프백(`127.0.0.1`)만 허용한다.
