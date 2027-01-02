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
bash scripts/hermes/check-compat.sh --hermes-ref <태그> --devroom-profile  # 개발팀장 도구 프로필 대조와 팀장의 읽기·기억 확인
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --skills --report <저장소 밖 보고서 파일>
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --follow-up [--plugin-src <HEJO 저장소 폴더>] --report <저장소 밖 보고서 파일>
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --schedule --report <저장소 밖 보고서 파일>
```

- **추가 검사 고르기:** `--vault`(또는 `--vault-rpc-only`)·`--agent-tools`·`--bridge-events`·`--devroom-profile`·`--learning`·`--skills`·`--follow-up`·`--schedule`·`--secret`(또는 `--secret-rpc-only`)은 한 번에 하나만 고른다.
  공식 복제본의 격리 실행이라 `--hermes-ref`와 `--report`를 함께 쓴다. `--plugin-src`는 `--follow-up`에서, `--learning-cost`는 `--learning`에서만 쓴다.
  `--hermes-src`·`--static-only`·`--log-dir`나 다른 추가 검사와 함께 주면
  임시 폴더를 만들기 전에 종료 2로 끝난다.
- **학습 실측**은 `--learning`을 지정한다.
  정적 검사 뒤 임시 홈에 관측 플러그인 두 개를 복사하고 가짜 모델과 게이트웨이를 띄운다.
  아래 실제 시험의 2번과 8번 사이에서 새 프로필과 복제본, 자동 복습, 압축 알림, 스킬 알림, 기억 제공자를 차례로 관측한다. 1번과 3~7번은 건너뛴다.
  `PASS learning M1`부터 `M6`까지는 각 탐침이 관측값을 얻었다는 뜻이다. `OBSERVED learning` 줄에서 값을 확인한다.
  M1은 원본 없이 만든 프로필과 기본 복제본의 도구 목록, 켜진 도구와 연결 필요 표시를 비교한다.
  M6은 별도 프로필에서 도구 호출 사용량을 높게 모사한다. 같은 턴의 후속 모델 입력에서 요약 표식을 확인할 때만
  `auto_compaction=yes`를 기록한다. `unobserved`는 미관측이다. 훅 수신 여부와 세션 일치 여부는 따로 기록한다.
  값을 정할 수 없는 탐침은 `FAIL learning`으로 기록하며 후속 탐침과 외부 호출 검사를 계속한다. 실제 모델의 판단은 평가하지 않는다.
- **학습 비용 대조**는 `--learning --learning-cost`를 지정한다. 기준·후보 양쪽에 같은 Hermes 태그, 대역 코드 및 입력을 쓴다.
  주·보조 요청, 토큰·캐시, 복습, 세션 제목 및 압축을 `OBSERVED learning cost_`에 기록한다. 관리 세션 접점이 없는 판은 해당 관측을 미확인과 종료 1로 남긴다.
  가짜 모델의 계수와 Hermes 훅의 추정치는 운영 사용량과 별도로 기록한다.
- **스킬 장터 종단 시험**은 `--skills`를 지정한다.
  격리한 직원에게 공식 스킬을 설치해 새 세션에서 쓰고, 다른 직원의 스킬·키·설정이 그대로인지, 공개 원문만 AI로 가는지, 플러그인을 교체해도 스킬과 설명이 남는지 본다.
  앱의 설치 판정은 같은 규칙을 시험 도우미로 옮긴 것이라 앱 시험을 대신하지 않는다. 외부 출처 설치는 네트워크를 막아 확인하지 않는다.
- **직원 도구 검사**는 `--agent-tools`를 지정한 경우에만 실행한다. 아래 실제 시험을 모두 돌면서 5번 뒤에 더한다.
  임시 직원과 가짜 모델로 동기 위임 10건의 요청이 시간상 겹치고 서로 다른 결과 10개가 돌아오는지, 11건은 자식 실행 없이 거절되는지 검사한다.
  코드 실행 한 번으로 두 자료를 읽어 합친 결과와 비활성 상태에서의 도구 노출 여부도 확인한다.
  시험 훅은 미승인 상태에서 실행되지 않아야 하며 개별 승인 뒤에는 실행 전·후 순서로 표식이 남아야 한다. 실제 직원 설정이나 실제 모델의 도구 선택은 검사하지 않는다.
- **대행 호출 이벤트 순서 검사**는 `--bridge-events`를 지정한 경우에만 실행한다(`bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --bridge-events --report <저장소 밖 파일>`).
  `compat_bridge.py`가 임시 직원 하나에 무해한 고정 도구 `hejo_bridge_probe`를 등록하고 그 프로필 설정에
  `tools.tool_search.enabled: on`을 둔다. 가짜 모델(`[[bridge-probe]]`)은 한 턴에서 시험 도구를 두 차례 스트리밍 호출한다. 첫 응답은 시험 도구가 직접 보이면 직접,
  아니면 대행 도구 `tool_call`로 부르고(어느 쪽인지 `OBSERVED Bridge first call=`), 그 결과를 받은 다음 응답은 `tool_call` 대행으로 서로 다른 고정 인자를 주어 다시 부른다.
  각 대행 호출은 `tool.generating {name: tool_call}`이 먼저 오고 다른 도구 이벤트 없이 `tool.start {name: hejo_bridge_probe, args: <벗긴 고정 인자>}`가 이어져야 하며,
  첫 `tool.complete`와 두 번째 `tool.start` 사이(양 끝 제외)의 이벤트가 모두 `agent.step`·`session.info`·`session.usage`·`message.delta`·`thinking.delta`·`reasoning.available`·
  `tool.generating`(이름 `tool_call`만) 안에 있어야 `PASS`다. 목록 밖 이벤트가 끼면 `FAIL`이며 그 이벤트를 그대로 적는다(목록을 넓혀 통과시키지 않는다).
  보고서의 `OBSERVED Bridge` 줄에 전체·구간의 `(type, name)` 순서, 시작 인자 모양, 구간의 `agent.step` 유무와 payload 키 이름,
  구간·양 끝 이벤트의 최상위 필드(`seq`·`session_id`·`replay_epoch`·`execution_generation`·`admission_id`) 유무를 남긴다(고정 시험값과 이름만, 필드 값은 남기지 않는다).
  판정 함수 자체 시험은 `python3 -I scripts/hermes/compat_bridge.py --self-test`.
- **개발팀장 도구 프로필 대조 검사**는 `--devroom-profile`을 지정한 경우에만 실행한다(`bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --devroom-profile --report <저장소 밖 파일>`).
  공식 복제본과 의존성을 내려받으므로 네트워크와 `python3.14`·`uv`가 필요하다.
  공유 게이트웨이(`gateway.multiplex_profiles: true`)에서 지정된 개발팀장 프로필의 턴이 `hejo_devroom`을 부를 때 프로필 대조에서 거절되는지 관측한다.
  - 고용 원본: 원본을 지정하지 않은 고용은 전용 프로필 `hejo-hire`를 복제한다. HEJO가 이 프로필을 기본 직원에서 복제해 만들므로 따로 설치한 플러그인과 모델 연결이 따라온다.
    성격은 만들 때 짧은 중립 글로 바꾸고, 기억과 담당 전용 도구 넷(`hejo_head`·`hejo_finance`·`hejo_devroom`·`hejo_secure_input`)은 고용할 때마다 복제하기 직전에 비운다.
    전용 프로필을 만들거나 비우지 못하면 고용은 502로 끝나고 새 직원을 만들지 않는다. 기본 직원을 대신 복제하지 않는다.
  - 고용 확인: 기본 직원에 기억·성격·헤드 도구를 넣어 두고 원본을 지정하지 않은 채 고용한다. 새 직원에 셋 다 없고, 플러그인이 있고, 답하고, '직원 기본 모델'을 저장할 수 있어야 한다. 모델을 바꾸면 뒤의 차례에 영향을 주므로 저장은 팀장의 확인을 모두 마친 뒤에 한다.
    기본 직원의 `MEMORY.md`·`USER.md`·`SOUL.md`는 글자까지 그대로여야 한다. 운영 서버의 직원이 어떤 원본에서 만들어졌는지는 확인하지 않는다.
  - 순서: `compat_devroom.py`가 `dev_lead` 직원을 고용해 툴셋과 팀장 지정을 확인한다. 그 프로필의 `gateway attach`가 이 시험의 게이트웨이를 가리키는지도 본다.
    이어 임시 DB에 팀장 작업 행 하나를 넣고(Paseo 대신 쓰는 대역) 팀장에게 글을 보낸다. 가짜 모델(`[[devroom-profile]]`)은 도구를 두 번 부른다. 도구가 직접 보이면 직접, 아니면 `tool_call` 대행으로 부른다.
  - 판정: 첫 호출은 `status`에 없는 필드 `limit`을 넣는다. 도구 처리기는 프로필 대조, 인자 검사, HEJO 본체로 가는 통로(`plugin/hejo_app/tool_relay.py`) 순서로 보므로 인자 거절이 돌아오면 대조를 통과한 것이라 `PASS`다.
    “이 직원은 이 도구를 쓸 수 없습니다.”(대조 불일치)와 코드 없는 “개발실 연결을 확인하세요.”(프로필 확인 중 예외)는 `FAIL`이다.
    도구가 보이지 않거나 결과를 분류할 수 없는 경우, 준비 단계가 실패한 경우도 `FAIL`이며 이유에 대조 거절이 아님을 적는다.
  - 둘째 호출은 정상 `status`다. 결과는 `OBSERVED Devroom second call` 줄에만 남고, 프로필 대조 거절이 아니면 판정을 바꾸지 않는다. `result=ok`이면 통로와 팀장 작업 확인까지 통과했다.
    `주의`가 붙으면 `RESULT PASS`여도 팀장이 도구를 쓰지 못하는 상태일 수 있다. `relay_unsent`는 통로가 본체에 닿지 못해 실행되지 않은 것이고, `relay_unanswered`는 보냈으나 답을 받지 못해 실행 여부를 모르는 것이다.
    `no_lead_job`은 본체가 요청 범위 홈의 프로필과 대화로 팀장 작업을 찾지 못한 거절이다.
  - 팀장의 읽기와 기억(2026-12-29): 프로필 대조 뒤 같은 팀장으로 아홉 가지를 더 확인한다. 가짜 모델은 글에 적은 각본(`[[devroom-act:{…}]]`)대로 도구를 부르고, 받은 요청마다 도구 이름·읽은 글의 글자 수와 해시·시험 표식의 자리와 수만 기록한다.
    전문 이어 읽기(이은 조각이 원래 글과 같고 Hermes가 자른 표시가 없음), 자동 기억 검토에서 `hejo_devroom`·`read_file`·`terminal`이 실행되지 않고 기억 도구만 됨, 건넨 기억을 거둔 뒤(빼기, 관리 끔, 도는 차례 중) 새 세션으로 가고 그 뒤 요청에 표식이 없음, 서버 알림 차례의 기억 도구, 거두기 전에 팀장 기억에 옮겨진 글을 HEJO가 고치지 않음, 구역 밖 표식 0개, 팀장의 도구 목록이다.
    확인에 닿지 못하면 `FAIL Devroom <이름>: 미실행(<까닭>)`이다. 표식이 Hermes가 붙이는 기억 글이나 돌던 차례에 남은 것은 `OBSERVED … 잔존 있음`으로 적고 실패로 세지 않는다(막지 못하는 한계, 계약 1.9.1절 **건넨 것과 세션 교체**).
    대역: 읽는 저장소는 임시 git 저장소와 임시 홈의 플러그인 사본에 덧붙인 대상 정책, 헤드 기억과 출처는 임시 DB의 행(헤드가 빼는 것도 그 칸을 바꿔 흉내 낸다), 커밋 전 계획과 보고는 커밋된 문서로 대신한다. 관리 끔은 같은 템플릿으로 직원을 하나 더 고용해 그 직원의 관리를 끈다.
    **고용한 팀장의 툴셋:** 고용은 복제 원본의 다른 툴셋을 끄지 않는다. 이 검사는 고용 직후에 켜져 있던 것을 `OBSERVED Devroom hired lead also enables`로 적은 뒤, 제품의 툴셋 API로 `hejo_devroom`·`hejo_vault_request`·`memory`만 남기고 확인한다. 운영 서버의 팀장이 같은 상태인지는 확인하지 않는다.
    Hermes가 데스크톱 세션마다 붙이는 화면 도구(`read_terminal` 등, `desktop_ui` 툴셋)는 이름이 보여도 실패로 세지 않고, 불러서 답을 받지 못하는지로 판정한다.
  - 증명하지 못하는 것: 실제 Paseo 발주, 실제 모델의 도구 선택, 운영 서버의 프로필·플러그인 설치 상태, 다른 Hermes 판의 동작, Paseo 세션이 있어야 읽히는 계획·보고의 전문 읽기, 헤드 도구로 하는 빼기.
  - 분류와 판정의 자체 시험은 `python3 -IB scripts/hermes/test_devroom_compat.py`(제품의 실제 처리기를 쓰며 Hermes와 네트워크가 필요 없다).
- **후속 답 검사**는 `--follow-up`을 지정한 경우에만 실행한다.
  `--plugin-src`는 비교할 HEJO 저장소(worktree)의 최상위 폴더이며 읽기만 한다. 기본은 이 저장소다. 정적 검사도 그 폴더의 선언 파일로 한다.
  `compat_follow_up.py`가 복사한 플러그인의 실행 환경을 별도 웹 프로세스로 띄워 실제 게이트웨이에 붙이고, HEJO와 따로 구독한 원본 이벤트를
  HEJO의 DB·SSE·REST 기록과 맞춰 본다. 백그라운드 명령과 가짜 모델 응답은 신호 파일이 생길 때까지 멈춰 있어 시점이 정해진다.
  F1 뒤늦은 완료, F2 겹친 질문(자동 차례가 먼저 시작해 HEJO가 새 질문을 붙잡는 겹침, 후속 전달 행이 첫 `tool.start`보다 먼저 생기는지 포함), F3 알림 합치기, F4 침묵, F5 HEJO 재시작을 차례로 본다.
  F2에서 질문 2·3을 따로 처리하면 각 답을 확인한다. 대기 글을 묶으면 가짜 모델의 한 요청에 두 본문이 보낸 순서대로 한 번씩 있어야 한다.
  원본 접수는 마지막 질문의 전달이어야 하고 양쪽 전달은 그 대표 답 ID를 공유해야 한다. 대표 답의 두 표식, 사용자 글 순서, 첫 질문에 연결된 후속 답과 각 완료의 중복 여부도 확인한다.
  F7 겹친 질문의 보안 입력은 Hermes 대기열에서 자동 차례 뒤에 줄 선 질문이 `hejo_secure_input`을 부를 때(플러그인이 설치된 임시 기본 프로필을 쓴다) HEJO의 연결 함수가 그 전달 번호로 정확히 1회, 권한이 살아 있는 채 불리는지 본다(기록 함수로 바꿔 두어 실제 입력 화면은 만들지 않는다).
  Hermes v1.0.7은 질문이 알림의 차례가 시작하기 전에 줄을 서면 둘을 한 차례로 묶는다. 그때는 답이 질문의 것 하나이고 연결 함수가 같은 조건으로 불리는지 본다. 어느 쪽이었는지는 `OBSERVED follow-up F7` 줄에 적는다.
  F6 출력 무늬 알림은 `watch_patterns`가 시작한 자동 차례의 답이 후속 답으로 한 번 뜨는지 본다(시작 이벤트에 종류가 없어 원본 대기 목록의 `automation`으로 가린다).
  F8~F10은 HEJO를 갑자기 죽은 것처럼 내린다. DB와 Hermes 연결을 먼저 끊어 끝내지 못한 전달이 `running`으로 남는다(F5는 정상 종료다).
  F8 꺼진 사이 완료는 HEJO가 꺼진 동안 자동 차례 둘이 차례로 끝난 뒤 다시 켰을 때 두 답이 순서대로 한 번씩 뜨고, 한 번 더 껐다 켜도 늘지 않는지 본다.
  F9 질문 중 재시작은 두 주제의 질문이 도는 중에 HEJO를 내린다. 하나는 꺼진 사이, 하나는 다시 켠 뒤 끝난다. 둘 다 다시 보내지 않고 원래 답 하나로 끝나야 하며 후속 답이 따로 뜨면 실패다.
  F10 듣지 못한 허락은 HEJO가 꺼진 동안 자동 차례가 허락을 요청하고 멈춘다. 다시 켜면 허락이 REST·SSE에 한 번 뜨고 REST로 거절하면 차례가 끝나 답이 떠야 한다.
  Hermes v1.0.6은 알림이 시작한 차례의 위험한 명령을 묻지 않고 막으므로, 원본 연결로 그 차례에 글을 끼워 넣어 사람이 있는 차례로 만든 뒤 요청하게 한다.
  `후속 답 표시`는 모든 장면의 메시지를 모아 `follow_up: true`가 후속 답에만 있는지 따로 판정한다.
  일으키려던 일이 원본 이벤트에 없으면 `FAIL … 조건 미발생`이다. 후보 Hermes의 침묵 표식 목록이 `follow_up.py`의 목록과 다르면 `침묵 목록`이 실패한다.
  `OBSERVED follow-up` 줄에는 접수별 순서(`a1`, `a2`…), 전달 상태, 고정 표식, `display_kind`, 장면별 걸린 시간만 남긴다.
  후속 답 기능이 없는 플러그인에서는 F1·F3이, 놓친 답을 채우지 않는 플러그인에서는 F6·F8·F9·F10이 `조건 미발생`이 아닌 이유로 실패해야 한다. 판정 함수 자체 시험은 `python3 -I scripts/hermes/test_follow_up_compat.py`.
- **예약 검사**는 `--schedule`을 지정한 경우에만 실행한다. 실제 예정 시각을 기다리는 항목이 있어 15분 넘게 걸린다.
  `compat_schedule.py`가 복사한 플러그인을 별도 웹 프로세스로 띄워 `service.schedules`와 예약 REST를 부르고, 앱이 쓰는 표준 경로 `/api/cron/…`은 운영과 같은 웹앱(`hermes dashboard`)에 부른다.
  - 플러그인: 만들기·목록·고치기·켜기·지금 실행·중지·지우기, 결과가 대화에 한 번 들어오고 답장 요청에 들어 있는지, 메모장, 문제 기록, 되살리기, 띄운 프로세스가 갑자기 죽은 뒤의 실행.
  - 새 DB의 `daily_jobs`가 비어 있는지 확인한다. 시험용 HEJO를 내리고 0.8.19의 행과 옮기다 끊긴 행을 재현한 뒤 다시 켠다. 예정 시각이 가까운(3분 뒤) 예약은 옛 실행기가 그날 한 번 돌린 뒤 옮겨지고, 나머지는 Hermes만 하루 한 번 실행해야 한다. 다시 켜도 기존 번호를 이어 쓰고 대화를 지우면 옮긴 예약도 지워져야 한다.
  - 신호 시험은 복사본의 `hejo_app/schedules/hejo-signal.py`를 **임시 직원**의 `scripts/`에 한 번 준비한다. 기존 파일이나 링크가 있으면 중단한다. 금융 예약을 미리 등록한 뒤 HEJO만 내리고 실제 예정 시각에 Hermes의 모델 요청 0건과 `last_run_at` 변화를 확인한다. 121초 이상 늦게 돌아온 HEJO가 원래 대화로 한 번만 전달하는지, 재기동해도 답이 하나인지, 명령·실행 기록·로그·앱 연결·다른 주제에 표식이 없는지 센다. 첫 차례에 HEJO가 꺼져 있던 일반 주기 예약도 따로 센다.
  - 주간 신호의 이른 수동 실행은 전달하지 않아야 한다. 정시 실행이 끝나면 HEJO의 시계만 하루 뒤로 주입해 놓침 안내가 한 번만 뜨는지 확인한다. 한 번짜리와 주간 예약 모두 `catch_up: true`를 읽어 확인한다.
  - 전문을 읽을 때 같은 이름이 둘이면 거절하고 조회 도중 사라져도 새로 만들지 않아야 한다. 켜진 예약은 조회 뒤에도 정시에 한 번만 돌아야 한다. 멈춘 예약은 두 스킬·모델·제공자·추론·이어 보기·횟수·따라잡기 끔을 읽고 다시 만들어 비교한다.
  - 검증 전 후보의 공개 함수도 시험할 수 있도록 전문 조회·설정 복사·지난 반복 재개 장면에서만 검사 프로세스의 `_detail_allowed` 판정을 임시로 허용한다. 실제 `ensure_named_job` 및 명령 응답은 대체하지 않는다. 이 결과가 제품의 지원 버전 목록이나 실행기 설정을 바꾸지는 않는다.
  - 앱 REST는 이유를 적어 멈춘 채 만들기, 나중에 붙이는 일곱 칸(`failure_deliver`·`reasoning_effort`·`pinned`·`monitor_script`·`monitor_url`·`interpreter`·`attach_to_session`), HEJO와 옛 앱의 켜기, 지금 실행, 중지, 삭제, 받을 곳, 견본을 확인한다. 멈춘 사이 지난 차례는 같은 식과 바뀐 식 모두 다시 켜도 실행하지 않고 유예와 횟수가 보존돼야 한다. 완료한 한 번짜리는 켜기만 거절하고 새 시각으로 되살릴 수 있어야 한다.
  - 나머지 실행은 `hermes cron run`으로 앞당긴다. 장면이 중단되면 그 장면이 `FAIL`이고 뒤 항목은 확인하지 못한 것이다. `OBSERVED 예약` 줄에는 응답 시점·상태·사유 코드만 남긴다.
  - 이 명령은 실행 중인 Hermes의 전역 놓침 설정을 바꾸거나 실행기를 내리지 않는다. AC-C13의 전역 따라잡기 꺼짐은 별도 격리 검증이 남는다. 전역 설정을 끈 상태에서 미리 등록한 주간 신호와 한 번짜리 신호가 실행기 중단으로 각각 하루·121초 늦었을 때, Hermes 실행 한 번과 HEJO 안내 한 번·같은 날 전달 한 번을 구분해 확인해야 한다. 지난 시각으로 새로 만드는 시험에는 120초 유예가 적용된다. launchd 종료, 메신저 전송, 실제 모델 답도 이 명령으로 증명하지 않는다. 판정 함수 자체 시험은 `python3 -I scripts/hermes/test_schedule_compat.py`.
- **정적 검사**(`check_compat.py static`, 표준 라이브러리만): 선언 파일 `plugin/hejo_app/hermes_surface.json`의 공개 import가 후보의
  `hermes_cli/data/plugin_api.json`에 있고 정의가 있는지, 게이트웨이 메서드의 표본 파라미터가 후보 OpenRPC 명세(`apps/shared/src/gateway-contract.openrpc.json`)를
  통과하는지, 필수 메서드의 장부 결정(`tests/hermes_cli/serve_handler_ledger.json`)이 `authority`·`keep-host-wide`인지, 필수 기능·프로토콜·`gateway attach --json`·
  공개 `hermes_command`가 후보 소스에 있는지. 선택 CLI(`hermes machines list`·`test`의 `--json`)는 없어도 통과하며 있음·없음만 적는다.
- **실제 시험**(정적 통과 뒤): 후보를 임시 폴더에 받아 문서화된 소스 설치(`source ./activate`, 임시 `HOME`·`HERMES_HOME`)와 시험 도우미용 가상 환경을 만든다.
  가짜 모델 서버(`fake_model_server.py`, OpenAI 호환, 각본: 글·도구·허락·질문·느린 글)를 임의 루프백 포트에 띄우고, 비밀번호 로그인을 켠 공유 게이트웨이를
  `gateway run --listen 127.0.0.1:<임의 포트>`로 직접 띄운다(서비스 관리자·`attach --start`를 쓰지 않는다. 9119는 쓰지 않는다). 순서:
  1. 옛 경로 세션(`compat_continuity.py legacy-create`, 옛 HEJO가 쓰던 `tui_gateway` 처리기의 단독 stdio 게이트웨이)을 게이트웨이가 뜨기 전에 만든다.
  2. 공개 `hermes_command`의 `gateway attach --json`이 붙는지 본다.
  3. 세션 연속성: 새 경로(`GatewayRunner`)가 옛 세션을 `session.resume`해 턴을 더 돌리고 두 턴이 같은 세션에 있는지 공개 저장 인터페이스로 본다.
  4. 헤드 전달(`check_compat.py scenario --head`): 운영처럼 HEJO 본체를 게이트웨이와 **다른 프로세스**의 `hermes dashboard`(임의 루프백 포트)에 띄우고, 헤드가
     `hejo_head`로 직원에게 넘긴 일이 전달되고 결과가 헤드에게 돌아오는지 본다. 끝나면 이 웹앱을 내린다.
     본체 켜기도 여기서 본다. 요청이 오기 전에는 실행 기록 `running.json`이 없어야 하고, HEJO 웹 서비스의 이름(`XPC_SERVICE_NAME=app.hejo.hermes-web`)으로 다시 띄우면 플러그인 요청이 없어도 생겨야 한다.
  5. HEJO 시나리오(`check_compat.py scenario`, HEJO REST·비밀번호 로그인): 고용·직원 목록·프로젝트·주제 시작·스트리밍·도구 활동·허락·질문·끼워 넣기·중단·설정·
     모델 목록·작업 폴더 이동·압축·첨부·컨텍스트·직원 설정 읽기/쓰기·툴셋·스킬·직원 기본 모델(비싼 모델 확인)·
     직원 사진(무작위 접근값·봉인값으로 저장·조회·교체·삭제, 없는 직원 `404 profile_not_found`, 잘못된 입력 `400 invalid_value`)·고객 세션(공개 저장 API로 만든 압축 계보 2구간 씨앗,
     `compat_seed.py`) 발견·가져오기·이어 쓰기·헤드 음성대화 설정과 음성 턴의 모델(실제 통화는 열지 않는다. Hermes 1.0.4 미만이면 '미지원'으로 적고 통과)·`/health`의 `hermes.status == ok`.
  6. 웹앱(`compat_webapp.py`, 표준 라이브러리만): 로그인 없이 첫 화면·스크립트·스타일·아이콘·서비스 워커(`sw.js`)·관제실 그림이 맞는 종류로 열리고 서버 코드는 나가지 않는지,
     로그인 없는 API·이벤트·알림 경로가 401이고 로그인 뒤 알림 공개 열쇠를 주는지, 로그인 뒤 `next`가 유지되고 쿠키에 HttpOnly·SameSite가 있는지, 같은 출처 쓰기(POST·PUT·PATCH·DELETE)는 통과하고
     same-site·cross-site 쓰기는 403인지, `/events`의 첫 바이트가 20초 안에 오는지, 로그아웃하면 세션 쿠키가 지워지고 다시 401인지 본다.
     쓰기는 없는 대기·주제·알림 등록에 보내는 요청이라 데이터를 남기지 않는다. 자체 시험은 `python3 scripts/hermes/test_webapp_compat.py`.
  7. `hermes plugins validate`(종료 0, 비공개 import 경고 0건, core override 지적 0건).
  8. 외부 호출: 프록시를 닫힌 루프백 포트로 돌려 막고, 게이트웨이 프로세스의 루프백 밖 연결을 `lsof`로 2초마다 기록한다(0건이어야 통과).
- 보고서는 항목마다 `PASS|FAIL <항목>: <이유>`이고 비밀·토큰·실제 경로는 쓰지 않는다. 하나라도 실패하면 종료 1, 사용법 오류는 2. 임시 폴더와 프로세스는 `trap`으로 지운다.
- `--log-dir`에 남기는 `diagnostics.log`에는 보고서와 파일별 오류·경고·시간 초과 건수를 담는다. 후보 프로그램의 표준 출력과 오류 원문은 보관하지 않는다.
- 설치 단계(의존성·도구 내려받기)는 네트워크를 쓴다. Hermes 실행 중의 외부 호출만 막고 센다.

### 고정 자료로 호환 및 갱신 검토하기

`update_report.py`는 호출자가 제공한 검사 기록과 기능 목록을 판정하는 오프라인 도구다.
`summarize`에 검사별 `Check`, 후보 태그와 커밋을 담은 `Version`, 전체 정상 종료와 금고 범위 준수 여부를 넘긴다.
`CHECKS`는 추가 옵션 없는 `base`와 셸 진입점의 11개 추가 옵션 이름이다.
동일 후보에 대해 이름마다 정확히 한 건이 실행되어 정수 0으로 종료했고 중단 사유가 없어야 통과한다.
`Summary.rows`에 입력을 보존하며 `issues`에 실패, 중복, 누락 이름과 전체 보류 사유를 표시한다.
두 판의 `Summary`에 사용한 시험 묶음 지문을 같은 `fixture` 값으로 기록하고 `compare_checks`에 넘기면 이름별 전후 결과가 나온다.
검사 미지원 또는 폐기가 별도 근거로 확인된 때만 `Check.availability`에 `unsupported` 또는 `retired`를 넣는다. 입력 행 자체가 없으면 `missing`이다.
셸 보고서의 검사 이름, 전체 커밋, 정적 전용 여부와 프로세스 종료 코드를 함께 확인한다. 정적 전용 보고서의 `RESULT PASS`는 실행 검사 기록에 포함하지 않는다.
`--vault`와 `--vault-rpc-only`를 함께 쓰면 인자 순서와 관계없이 RPC만 실행하고 `vault-rpc-only`로 기록한다. `vault` 검사 기록은 `--vault` 단독 실행에서 얻는다.

`recommend`는 기준과 후보 지문이 같으면 `unnecessary`를 반환한다. 새 후보는 숫자로 비교할 수 있는 상위 정식 태그,
동일한 시험 묶음으로 두 판에서 모두 통과한 호환 검사 장부, 경계 준수, 전후 공개 기능 목록과 대응표,
같은 자료로 이전 판을 기동해 읽기와 중복 없음을 확인한 복구 기록이 필요하다.
기능의 입력·출력·권한·효과는 같은 기준으로 기술하고, 확인할 수 없는 값은 `None`으로 넘긴다.
각 기존 기능에는 같은 이름, 명시한 대응, 또는 미사용 후보 중 서로 유일한 의미 일치가 필요하다.
다른 이름의 대응은 `comparisons=(("read", "read_more"),)`처럼 명시한다.
명시할 추가 대응이 없으면 `comparisons=()`를 넘긴다. 생략, 누락, 중복, 불명확한 대응은 `hold`다.
`Recommendation.new_features`에는 기존 기능과 대응하지 않는 후보 기능이 표시된다. `duplicates`는 입출력·권한·효과 기술이 일치하는 재사용 후보 목록이다.
갱신 검토에는 `baseline_checks`와 `(기준 결과 목록, 후보 결과 목록)` 형태의 `scenarios`가 모두 필요하다.
`ScenarioResult`에 같은 정상·실패·복구 시험 자료의 식별자와 결과·품질·권한·자료에 대한 정규화된 관측을 적고 기대 충족 여부를 기록한다.
`Recommendation.scenarios`는 같은 버전·입력을 기준으로 세 경우별 동등성 및 차이를 표시한다.
어느 장부든 빠지거나 시험 묶음 지문이 다르면 `hold`다. 대응 기능의 정상·실패·복구 중 하나라도 빠졌거나 양쪽 결과가 동등하지 않으면 `hold`다.
`review`는 사람이 검토할 수 있다는 판정이며 실제 조회·설치·복구는 운영자 절차에서 따로 수행한다.

정적 시험은 가짜 후보 소스로 공개 선언·정의, 메서드 장부와 파라미터, CLI 항목 및 금고 경계를 확인한다.
파이썬 구문에서 정해진 프로토콜·capability·CLI 문자열의 일치를 확인한다. 주석, 설명문, 접두어 일치는 증거에서 제외한다.
실제 등록과 기능 동작은 같은 후보 커밋의 실행 검사에서 확인한다.
저장소 루트에서 오프라인 시험만 지정해 실행한다.

```sh
PYTHONPATH=scripts/hermes python3 -B -m unittest test_static_surface test_static_surface.known_gaps \
  test_compat_summary test_update_report test_cost_compat test_learning_compat test_fake_model_learning test_schedule_compat
```

### Hermes 업데이트 절차(운영자)

1. **검사:** 후보 정식 태그로 `check-compat.sh --hermes-ref <태그>`를 돌려 `RESULT PASS`를 확인한다. 실패하면 올리지 않는다.
2. **백업:** `bash scripts/hermes/backup.sh`로 설정을 백업한다. 플러그인 DB는 여기에 들어가지 않으므로 `sqlite3 "$HERMES_HOME/hejo_app/hejo.db" ".backup '<저장소 밖 사본 경로>'"`로 따로 복사한다.
3. **업데이트:** Hermes 공식 절차로 그 태그로 올린다.
4. **설치:** 설치 → 서비스 재시작 → 앱 게시 차례로 한다. 답하는 중인 대화가 없을 때 터미널에서 직접 실행한다.

   ```bash
   bash scripts/hermes/install.sh <커밋>
   bash scripts/hermes/service.sh restart
   ```

   - `install.sh`는 플러그인을 바꾼 뒤 게이트웨이도 다시 켠다(`hermes gateway restart --detach`). 그것이 된 뒤에만 본체의 설치 기록(`$HERMES_HOME/plugins/hejo_app/.installed-commit`)을 적는다.
   - 답하는 중인 대화가 있으면 Hermes가 목록을 보이고 계속할지 묻는다(기본은 아니오). 서비스로 등록한 게이트웨이는 `y`를 골라도 답을 끊지 않고, 그 답이 끝나면 새 플러그인으로 바뀐다(설치 명령은 그때까지 최대 30분 남짓 기다린다). 터미널에서 `hermes gateway run`으로 직접 띄운 게이트웨이는 `y`를 고르면 답이 바로 끊긴다.
     터미널이 아닌 곳에서 실행하면 묻지 않고 거절한다.
   - 거절하거나 다시 켜지 못하면 설치가 실패로 끝나고 설치 기록이 없어 게시도 거절된다. 답이 끝난 뒤 같은 명령을 다시 실행한다.
   - HEJO 본체(웹 서비스)는 켜질 때 자기 커밋을 실행 기록(`$HERMES_HOME/hejo_app/running.json`)에 적는다. 앱 게시(`scripts/package/publish-app.sh`)는 설치 기록과 실행 기록이 앱과 같은 커밋일 때만 된다(다르면 종료 6).
   - 0.8.18 이하에서 만든 전용 프로필 `hejo-hire`와 `hejo-memory`가 있으면 업데이트한 뒤 승인받아 한 번 지운다. 다음에 쓸 때 기본 직원에서 복제하는 새 방식으로 다시 만들어진다. `hejo-hire`를 지우지 않으면 새 직원이 모델 연결과 도구를 물려받지 못한다.
5. **상태 확인:** `bash scripts/hermes/health.sh --username <이름> --password-file <권한 600 파일>`(비밀번호 로그인)과 앱 설정 창의 연결 탭('Hermes 호환')에서
   `hermes.status`가 `ok`이고 `missing`이 비었는지 본다(`health.sh`는 `incompatible`이면 종료 9).
6. **되돌리기:** 문제가 Hermes 쪽이면 Hermes를 이전 버전으로 되돌린다. HEJO는 아래 [이전 판으로 되돌리는 순서](#이전-판으로-되돌리는-순서)를 따른다.

### 이전 판으로 되돌리는 순서

서버의 HEJO를 0.8.18(`97b0c4f8`)로 되돌리는 순서다. 옛 판도 지금 DB를 그대로 읽으므로 **DB는 되돌리지 않는다.** 업데이트 직전 사본은 DB가 깨졌을 때만 쓴다. 서버와 맥 앱 가운데 문제가 난 쪽만 되돌리고, 각각 사용자 승인을 받는다.

1. 조용한 시간(밤 10시~아침 8시)을 피한다. 답하는 중이거나 줄 선 글이 0건이 될 때까지 기다리거나 중단한다. 옛 판은 켜질 때 남은 글을 모두 '중단'으로 닫고 다시 실행하지 않는다.
2. 앱에서 시크릿 대화를 모두 지운다. 옛 판은 시크릿 표시를 몰라 일반 대화로 다룬다(헤드가 기억하고, 백업에 담기고, 지워도 Hermes 기록이 남는다). 새 판과 Hermes를 켠 채 2분쯤 기다린 뒤 아래 두 수가 모두 0인지 본다. 0이 아니면 다음으로 넘어가지 않는다.

   ```bash
   sqlite3 -readonly "$HERMES_HOME/hejo_app/hejo.db" \
     "SELECT (SELECT count(*) FROM topics WHERE secret = 1), (SELECT count(*) FROM secret_sessions WHERE deleted_at IS NULL);"
   ```

   둘째 수가 줄지 않으면 같은 방법으로 `SELECT profile, count(*) FROM secret_sessions WHERE deleted_at IS NULL GROUP BY profile;`를 실행해 직원별로 본다. 이름을 바꾼 직원이면 이름을 되돌리고 기다린다. 지운 직원이면 기록이 남았는지 HEJO로는 확인할 수 없다.

3. DB 사본을 만들고 SSD에도 한 벌 둔다. 그날의 자동 사본(`data-<날짜>.bin`)은 하루 한 벌뿐이라 이것을 대신하지 않는다.

   ```bash
   sqlite3 "$HERMES_HOME/hejo_app/hejo.db" ".backup '<저장소 밖 사본 경로>'"
   ```

4. 고용 원본 `hejo-hire`가 있으면 한 번 더 비운다. 옛 판은 이름만 보고 원본으로 쓰고 비우지 않는다. 마지막 명령의 목록에서 `hejo_head`·`hejo_finance`·`hejo_devroom`·`hejo_secure_input`이 꺼져 있어야 한다.
   실패하면 승인받아 그 프로필만 지운다. 되돌린 동안에는 고용하지 않는다.

   ```bash
   hermes -p hejo-hire memory reset --yes
   hermes -p hejo-hire memory off
   hermes -p hejo-hire tools list
   ```

5. **새 판** 저장소에서 옛 커밋을 설치한다. 본체와 직원 사본이 모두 그 커밋이 된다. 되돌린 동안에도 `scripts/hermes`의 명령은 새 판 저장소의 것만 쓴다. `rollback.sh`는 HEJO를 걷어 내는 도구이므로 쓰지 않는다.

   ```bash
   bash scripts/hermes/install.sh 97b0c4f8
   bash scripts/hermes/service.sh restart
   ```

6. 맥 앱은 저절로 내려가지 않는다. 맥마다 자동 업데이트를 끄고 GitHub Release v0.8.18의 ZIP으로 손으로 바꾼다.
   서버까지 되돌렸으면 v0.8.18을 체크아웃한 폴더에서 `bash scripts/package/publish-app.sh --zip <그 ZIP> --force`로 게시도 되돌린 뒤 자동 업데이트를 다시 켠다.

되돌린 뒤에 볼 것(남는 상태 전체는 [인계 문서](../../docs/changes/7d907de9-45b9-44c5-9be0-40c8ead8dc2b/handoff.md) 6절의 표):

- 다시 보낼 글: 1번에서 남아 중단된 글은 후속 답이 오는지 본 뒤, 오지 않은 것만 다시 보낸다.
- 헤드 알림: 새 판이 정해진 글로 남긴 알림은 그대로 보이지만 옛 헤드는 그 내용을 모른다. 답할 때 무슨 일인지 함께 적는다.
- SSD 백업: HEJO 자료의 새 백업과 7일 정리가 알림 없이 멈춘다. 새 판으로 다시 올릴 생각이면 SSD의 사본을 그대로 둔다.
- iCloud 백업: 옛 앱이 설정을 읽지 못해 외부 대화의 백업도 멈춘다. 옛 앱에서 '자동 백업 끄기'를 누르고 같은 암호로 다시 켠다. 그때까지 올린 파일은 손으로 정리한다.
- 시크릿 대화: 지운 대화의 턴별 마지막 답은 새 판이 8일 뒤에 정리하던 것이라 옛 판에서는 Hermes에 남을 수 있다. 새 판으로 다시 올리면 이어서 정리한다.
- 기기 허용: 대부분 꺼진 것으로 보이고 예전 허용이 되살아날 수 있다. 기기 허용 화면을 한 번 본다.
- 0.8.12나 그보다 낮은 판으로 내릴 때는 먼저 아티팩트의 '매일 새로 만들기'를 모두 끈다. 옛 판은 그 예약을 일반 글로 보낸다.

### v1.0.2 설치 및 서비스 준비

- `install.sh`는 기본 프로필에 `hejo_app`을 설치하고, 전체 사본을 가진 직원 프로필도 같은 커밋으로 교체한다. 사본은 옆의 준비 폴더 `plugins/.install-hejo_app`에 다 만든 뒤 바꿔 끼운다. 직원 사본에 `.installed-commit`이나 `dashboard/`가 있거나 준비 폴더가 남아 있으면 전체 사본으로 보므로, 도중에 끊긴 설치는 같은 명령을 다시 실행하면 고쳐진다. 금고 도구만 든 작은 설치는 앱이 맞추므로 건드리지 않는다. 기본 및 각 프로필에서 활성화된 옛 `hejo`만 비활성화한다. 플러그인 목록 조회나 비활성화가 실패하면 원인을 해결한 뒤 다시 실행한다. 옛 플러그인 파일은 지우지 않는다(이 호스트의 옛 `hejo`는 2026-12-15 사용자가 직접 지웠다).
- 직원 세션에는 실행 중인 공식 공유 게이트웨이가 필요하다. `hermes gateway status`로 먼저 확인한다. HEJO의 `service.sh`가 관리하는 범위는 비밀번호 로그인을 적용한 별도 웹 UI다.
- 웹 서비스에는 빌드된 UI가 필요하다. 배포본에 포함되어 있으면 다시 빌드할 필요가 없다. 없으면 해당 버전의 Hermes 소스에서 `pnpm install --frozen-lockfile --filter web...`과 `pnpm --dir web run build`를 실행한다. `HERMES_WEB_DIST`에 `index.html`이 있는 절대 경로를 지정한다. 기본값은 `$HERMES_HOME/hermes-agent/hermes_cli/web_dist`다.
- API만 쓰는 격리 게이트 시험에는 브라우저 UI 번들이 필요 없다. `bash scripts/hermes/test-install.sh`와 `bash scripts/hermes/test-service-race.sh`는 명령 대역으로 설치 및 기동 조건을 확인한다.

## HEJO 자료 백업과 되살리기

전용 SSD를 정해 두면(`gate.env`의 `HEJO_RECALL_VOLUME_UUID`와 `HEJO_RECALL_MOUNT`) 서버가 하루에 한 벌씩 `<SSD>/hejo_app/recall/backups/data-<날짜>.bin`을 만들고 7일 동안 둔다. 서버 맥의 앱에서 iCloud 백업을 켜면 암호로 잠근 사본 `hejo-data-<번호>.hejo`를 주간 2개, 월간 12개월까지 둔다. **iCloud 사본의 복구 암호는 이 맥이 아닌 곳에 적어 둔다.** 암호를 잃으면 iCloud 사본을 열 수 없다.

SSD는 처음 쓸 때 한 번 준비한다. 아래 셋 가운데 하나라도 빠지면 백업을 만들지 않고, 설정에 '전용 SSD를 쓸 수 없어요'로 보인다.

1. 암호화한 외장 SSD를 쓴다(디스크 유틸리티의 'APFS(암호화)').
2. `sudo diskutil enableOwnership "/Volumes/<SSD 이름>"`을 실행한다. 이 설정은 맥에 저장되므로, 쓰던 SSD를 다른 맥에 꽂았을 때도 다시 한다.
3. `<SSD>/hejo_app` 폴더가 없으면 `mkdir -m 700 "/Volumes/<SSD 이름>/hejo_app"`으로 만든다.

| 담는 것 | 담지 않는 것 |
| --- | --- |
| 대화·주제·프로젝트·헤드 기억·아티팩트·예약·개발실 기록(`hejo.db`) | 로그인 설정(`gate.env`), Hermes의 `.env`, 알림 서명 열쇠 |
| 가계부 원장 | 가계부 기기 인증, 금고를 쓰는 기기 목록 |
| 헤드가 보관한 파일(새것부터 512 MiB까지) | 채팅 첨부(7일 뒤 지우는 파일), 프로젝트 작업 폴더 |
| | 직원의 Hermes 세션과 설정, 외부 대화(따로 백업한다) |
| | 앱 업데이트 파일, 스킬 목록, 아이폰 알림 등록, 화면 갱신용 이벤트 기록 |
| | 시크릿 대화 |

### 새 맥에서 되살리는 순서

**새 맥에서는 HEJO와 Hermes를 같은 시점으로 되살린다. Hermes가 더 옛 시점이면 줄 서 있던 글이 다시 실행될 수 있다.** HEJO 백업에는 직원의 Hermes 대화가 없으므로 Hermes 백업이 따로 있어야 한다.

준비물은 네 가지다.

- HEJO 백업 파일 하나. SSD의 `data-<날짜>.bin` 중 가장 새것이나, iCloud 폴더의 `hejo-data-<번호>.hejo` 중 만든 날짜가 가장 새것을 고른다. iCloud 파일은 이 맥에 먼저 내려받고 복구 암호도 준비한다.
- 그 파일과 날짜가 가장 가까운 Hermes 백업(`hermes backup`이 만든 ZIP).
- 이 저장소를 받은 폴더.
- `uv`(없으면 `brew install uv`).

옛 맥이 아직 켜져 있으면 먼저 옛 맥에서 HEJO와 Hermes를 끈다. 두 맥이 함께 돌면 같은 예약이 두 번 실행될 수 있다. 아래 명령의 `<…>`는 자기 것으로 바꿔 적는다.

1. 새 맥에 Hermes를 설치하고 Hermes 백업을 되살린다(`hermes import <ZIP>`). `hermes gateway status`로 게이트웨이가 켜졌는지 본다. HEJO 서비스는 7번까지 켜지 않는다.
2. 터미널을 열고 저장소 폴더로 간다. 이 창을 끝까지 그대로 쓴다.

   ```bash
   cd "<저장소 폴더>"
   export HERMES_HOME="${HERMES_HOME:-$HOME/.hermes}"
   ```

3. 백업 파일을 새 폴더에 푼다. iCloud 파일이면 복구 암호를 묻는다. 입력해도 화면에는 보이지 않는다.

   ```bash
   uv run --no-project --python 3.14 --with cryptography python scripts/hermes/hejo-data.py restore "<백업 파일>" "$HERMES_HOME/hejo_app.new"
   ```

   `되살렸어요`가 나오면 성공이다. 이어서 나오는 '옮길 것' 목록은 5번에서 쓴다. 실패하면 이유가 나오고 새 폴더는 남지 않는다. 파일이 손상됐다고 하면 하루 전 파일로 다시 한다.
4. 푼 폴더를 HEJO가 쓰는 자리에 둔다. 첫 명령은 `$HERMES_HOME/hejo_app` 폴더가 이미 있을 때만 실행한다(Hermes 백업에 함께 들어 있었을 수 있다). 지우지 않고 이름만 바꾼다.

   ```bash
   mv "$HERMES_HOME/hejo_app" "$HERMES_HOME/hejo_app.old"
   ```

   ```bash
   mv "$HERMES_HOME/hejo_app.new" "$HERMES_HOME/hejo_app"
   ```

5. 옛 `hejo_app` 폴더가 있으면(4번의 `hejo_app.old`나 옛 맥의 폴더) 3번이 보여 준 것을 새 폴더의 같은 자리로 복사한다. 없으면 넘어간다. 휴대폰 가계부와 아이폰 알림을 나중에 다시 등록하면 된다.
6. 플러그인을 설치한다.

   ```bash
   bash scripts/hermes/backup.sh
   bash scripts/hermes/install.sh
   ```

7. 로그인을 정하고 서비스를 켠다. 아래 [게이트 모드 켜기](#게이트-모드-켜기다른-mac에서-tailscale-https로-접속)의 1~4번을 그대로 따라 한다. 맥 주소가 바뀌므로 `gate.env`를 옮겼어도 한 번 해야 한다.
8. 백업 SSD를 새 맥에 연결하고 위의 SSD 준비 1~3번을 확인한다(2번은 새 맥에서 꼭 다시 한다). `gate.env`에 아래 두 줄이 없으면 텍스트 편집기로 더한다. UUID는 `diskutil info "/Volumes/<SSD 이름>"`의 `Volume UUID`다. 휴대폰 가계부를 쓰면 `HEJO_FINANCE_PORT=<포트 번호>`도 있어야 한다. 고친 뒤 `bash scripts/hermes/service.sh restart`를 실행한다.

   ```
   HEJO_RECALL_VOLUME_UUID=<Volume UUID>
   HEJO_RECALL_MOUNT='/Volumes/<SSD 이름>'
   ```

9. 맥과 아이폰에서 새 주소로 다시 로그인하고 마지막 대화가 보이는지 확인한다. 아이폰 알림은 아이폰에서 다시 켠다. 다 확인한 뒤에 `hejo_app.old`를 정리한다.

백업할 때 끝나지 않았던 글은 서버가 켜질 때 Hermes 기록에서 답을 찾아 이어 듣는다. Hermes에 그 대화가 없으면 '이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요.'로 끝난다. 그 주제에서는 다시 보내도 같으므로 새 주제에서 보낸다.

시크릿 대화는 HEJO 백업에 없으므로 돌아오지 않는다. 되살린 HEJO를 켜면 백업할 때 있던 시크릿 대화는 Hermes에 남은 사본도 지워진다. 백업 뒤에 시작한 것은 HEJO가 알지 못해 Hermes에 남는다.

쓰던 맥에서 자료만 되살릴 때는 `bash scripts/hermes/service.sh uninstall`로 서비스를 먼저 내리고 2~5번을 한 뒤 `bash scripts/hermes/service.sh install`로 다시 켠다.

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

3. 켠다. 서명 비밀은 없으면 자동 생성되어 `$HERMES_HOME/hejo_app/gate.env`(권한 600)에만 저장된다. 서비스가 게이트 모드로 다시 등록되고, `/api/status`의 `auth_required: true`를 30초 안에 확인한다. 실패하면 자동으로 되돌린다. 비밀번호를 바꿀 때도 같은 명령을 쓴다. `gate.env`에서 공개 주소·아이디·해시·서명 비밀 네 줄만 새로 쓰고, 백업 볼륨과 가계부 포트 같은 다른 줄은 글자 그대로 남긴다.

   ```
   bash scripts/hermes/gate.sh enable --credentials-file <파일>
   ```

4. 다른 Mac에서 보는 것과 같게 확인한다(비인증 `/api/plugins/hejo_app/health` 401, `/login` 200).

   ```
   bash scripts/hermes/gate.sh probe
   bash scripts/hermes/gate.sh status     # 값 없이 존재·권한·모드만 출력
   ```

5. 끄거나 걷어 내기

   ```
   bash scripts/hermes/service.sh uninstall                     # 웹앱 노출 중단(서비스 해제)
   bash scripts/hermes/rollback.sh --yes [--restore-config]     # HEJO를 서버에서 걷어 내기
   ```

   **`gate.sh disable`은 거부한다(종료 2, 아무것도 바꾸지 않는다).** HEJO는 비밀번호 로그인(게이트 모드)만 지원하고(계약 1.2절) 앱은 게이트가 꺼진 Hermes에 접속하지 않으므로,
   게이트만 끄면 인증 없는 웹앱이 남을 뿐 쓸모가 없다. 하위 명령을 지우지 않고 거부로 둔 이유는 손에 익은 명령이 조용히 사라지는 대신 무엇을 대신 쓸지 안내하기 위해서다.
   `service.sh install`도 `gate.env`가 없으면 서비스를 만들지 않는다. `gate.sh enable`이 실패하면 이전 `gate.env`로 되돌려 다시 등록하고, 이전 설정이 없었으면 서비스를 내린다.

   `rollback.sh` 순서: `gate.env` 삭제 → `hejo_app` 끄기 → 플러그인 폴더 제거 → 서비스 해제. 이전 판으로 되돌리는 도구가 아니다(위 [이전 판으로 되돌리는 순서](#이전-판으로-되돌리는-순서)). `config.yaml` 전체 복원은 `--restore-config`를 줄 때만 한다. 플러그인 DB와 `hejo-test-` 프로필은 지우지 않는다.

## 기타 도구

- `deps-snapshot.sh <라벨>`: Hermes 환경 패키지 목록을 읽기 전용으로 `../hejo-logs/stage4/deps-<라벨>.txt`에 저장(`$HEJO_STAGE4_DIR`로 변경). 라벨이 `after`면 `before`와 비교해 `deps-diff.txt`를 남긴다. `install.sh`가 플러그인 켜기 앞뒤로 부른다.
- `gate-read.sh [--username <이름>] [--password-file <권한 600 파일>] <경로>`: 게이트 모드(`auth_required: true`)용 읽기 전용 도구. `POST /auth/password-login`으로 로그인한 뒤 허용된 GET 하나(`/api/status`, 플러그인 `/health`·`/projects`·`/projects/<id>`·`/summary`)만 읽어 JSON을 출력한다. 고객 채널 상태는 `GET /projects/<id>` 응답의 `customer_channel`로 읽는다(`/projects/<id>/customer-channel`에는 PUT·DELETE만 있고 GET이 없어 허용하지 않는다). 그 밖의 경로·메서드는 요청 전에 거절한다. 비밀번호는 권한 600 파일 또는 숨김 입력으로만 받고, 쿠키는 권한 700 임시 폴더에만 두었다가 끝날 때 지운다. 대상은 `127.0.0.1`·`localhost`만. 종료 코드: 2 거절·입력 오류, 3 게이트 꺼짐, 4 로그인 401, 5 로그인 429, 6 연결 실패, 7 대상이 200이 아님, 8 세션 거부(재시도 없음). `--self-test`는 `fake_hermes_server.py`의 게이트 흉내(`gatemode*`)로 `127.0.0.1` 임시 포트에서 시험한다(Hermes 대시보드를 띄우지 않는다). 실제 대시보드와의 호환은 미검증.
- `e2e-gate.sh [커밋]`: 시험 전용. 임시 `HERMES_HOME`·빈 포트에 게이트 모드 대시보드를 띄워 `swift test --filter GateE2E`를 돌리고, 끝나면 프로세스와 임시 폴더를 정리한다. 시험 파일이 없으면 "시험 없음"과 종료 코드 3.
- `health.sh [--wait 초] [--base-url URL] [--username 이름] [--password-file 파일]`: `/api/status`가 응답할 때까지 기다린 뒤(게이트가 꺼져 있으면 종료 3)
  `gate-read.sh`로 로그인해 플러그인 `/health`를 읽고 `hermes.status`·`version`·`missing`을 출력한다(비밀번호·쿠키 값은 출력하지 않는다). `--self-test`는 가짜 게이트 서버로
  정상·호환 실패(종료 9)·게이트 꺼짐·서버 없음을 시험한다.
- `service.sh install|restart|uninstall|status`: 사용자 LaunchAgent(`app.hejo.hermes-web`) 등록·해제. 게이트 모드만 등록한다(`gate.env`가 없으면 `install` 거부). `install`·`restart`는 `bootout` 뒤 서비스가 `launchctl print`에서 사라지고 포트가 풀릴 때까지(최대 30초, `HEJO_BOOTOUT_WAIT_SECONDS`) 기다린 뒤 `bootstrap`하고, `bootstrap`이 실패하면 2초씩(`HEJO_BOOTSTRAP_RETRY_DELAY`) 쉬며 최대 3회(`HEJO_BOOTSTRAP_RETRIES`, 처음 시도 뒤 재시도 3번이라 총 4번까지) 다시 시도한다. `restart`도 같은 경로(`kickstart`를 쓰지 않는다)이고 등록돼 있지 않으면 거부한다.
- `test-service-race.sh`: 위 경합과 게이트 전용 규칙(`gate.env` 없으면 `install` 거부, `gate.sh disable` 거부), 비밀번호를 바꿔도 `gate.env`의 다른 줄이 남는지, `rollback.sh`가 `hejo_app`만 걷어 내는지를 가짜 `launchctl`·`lsof`·`tailscale`·`curl`·`hermes`(임시 `PATH` 맨 앞, 임시 `HOME`)로 시험한다. 실제 `launchctl`은 부르지 않는다. 종료 코드 0 통과.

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

흑우의 고객 DM(인스타그램·네이버 톡톡)이 HEJO 프로젝트의 고객 주제로 들어오게 하는 **고객 세션 전환**의 운영 도구다. **실제 호스트에서는 `status`만 쓴다.** 옛 team-kit은 새 값을 거부한다. 임시 홈의 설정을 운영에 복사하지 않는다. 실제 전환(`enable`에 해당하는 일)은 이 도구가 하지 않으며 계획 담당이 사용자 승인 뒤 별도 절차로 한다(이 도구의 `enable`·`disable`은 실제 호스트 홈이면 우회 옵션 없이 거부한다).

**키 위치(team-kit 소스의 `destination`·`project_settings`로 확인, 파일 종류·키 이름만).** 둘 다 프로필 폴더가 아니라 **루트 홈(`$HERMES_HOME`)** 아래라 흑우 프로필만이 아니라 같은 루트 홈을 쓰는 모든 프로필에 적용된다(team-kit이 프로필 홈에서 불러도 두 단계 위 루트 홈을 쓴다).

| 무엇 | 파일(YAML, JSON도 읽힘) | 키 |
| --- | --- | --- |
| 흑우 전환 값 | `$HERMES_HOME/owner/policy.yaml`(소유자 결정 정책) | 최상위 `customer_chat:` 아래 `delivery` — 임시 홈에 쓰는 고객 세션 값은 `customer_chat`. 상태 조회는 옛 값도 인식한다. `hejo`·없음은 기존 방식 |
| 소유자 설정의 고객 채널 | `$HERMES_HOME/owner/vault.yaml`(소유자 금고) | 최상위 `customer_chat:` 아래 `project`(HEJO·Hermes 프로젝트 이름 문자열)·`folder`(고객 세션 `cwd`가 되는 절대 경로, Hermes 홈 밖) |

고객 세션은 흑우 프로필의 `$HERMES_HOME/profiles/<프로필>/state.db`(`sessions.source`가 `instagram`·`naver_talk`)에 있다.

```
bash scripts/hermes/customer-channel.sh status [--home <HERMES_HOME>] [--profile <이름>]          # 읽기 전용
bash scripts/hermes/customer-channel.sh enable  --home <임시 HERMES_HOME> --project <이름> --folder <절대 경로> [--profile <이름>]
bash scripts/hermes/customer-channel.sh disable --home <임시 HERMES_HOME> [--profile <이름>]
bash scripts/hermes/customer-channel.sh --self-test
```

- **`status`**(환경 변수 `HERMES_HOME`·`HEJO_CUSTOMER_PROFILE`(기본 `black-cow`) 또는 `--home`·`--profile`): 출력은 예/아니오/키 없음/있음/없음/읽기 실패와 숫자뿐이다. 고객 세션 전송을 선택했는가(예·아니오·키 없음), 소유자 설정에 프로젝트·폴더 키가 있는가(**존재 여부만**), 그 프로필 `state.db`의 고객 세션 수(전체·뿌리·출처별). 값·고객 이름·경로·세션 id는 출력하지 않는다. 아무 파일에도 쓰지 않는다: `state.db`는 `mode=ro`로 읽고, WAL 모드인데 `-wal`·`-shm`이 없으면(읽기 전용 연결도 `-shm`을 만들 수 있다) 처음부터 `mode=ro&immutable=1`로 읽는다(`check-projects-db.sh`와 같은 폴백).
- **`enable`**(임시 홈 전용): `--home`을 명시하지 않으면 거부(환경 변수 `HERMES_HOME`은 쓰지 않는다). `$HOME/.hermes`와 그 안·밖(윗 폴더·그곳을 가리키는 링크)이면 무조건 거부(종료 코드 4, `--i-know-this-is-real` 같은 우회 옵션 없음). 통과하면 백업(임시 홈 안 `.customer-channel-backup/`, 폴더 700·파일 600, 원래 파일이 없었다는 사실과 sha256 포함) → 두 설정 쓰기(`customer_chat.delivery=customer_chat`, 소유자 금고의 `project`·`folder`; 다른 키·주석·파일 권한은 그대로) → 다시 읽어 단정 → 값 없이 성공 출력. 단정이 틀리면 백업으로 되돌린다. 고칠 수 없는 파일 모양이면 아무것도 쓰지 않고 거부한다. 백업이 이미 있으면 두 번째 `enable`을 거부한다.
- **`disable`**(같은 거부 규칙): 백업으로 두 파일을 복원하고 복원 해시가 같음(원래 없던 파일은 다시 없음)을 단정한 뒤 백업을 지운다. 해시는 앞 12자리만 출력한다.
- **`--self-test`**: 임시 홈의 가짜 정책·금고·`state.db`(일반·WAL)로 `status` 출력(값 없음·파일 불변·새 파일 없음), `enable`→`status`→`disable` 왕복(복원 sha256 일치·권한), 원래 없던 파일·JSON 모양 파일, 실제 호스트 거부(HOME을 임시 폴더로 바꿔 그 안의 `.hermes`를 '실제 홈'으로 보는 방식 — 실제 `~/.hermes`는 열지 않는다)를 단정한다.
  - 한계: 사용자 행(`role=user`)은 임시 `state.db`에 쓰지 않는다(Hermes `SessionDB`가 user 행을 읽으면 에이전트 모듈 부트스트랩이 따라와 이 별개 프로세스에서 실제 홈을 열려 한다 — 가드가 막는다). 그래서 사용자 턴은 가짜 게이트웨이가 받은 `prompt.submit` 글·세션으로 단정한다. 어댑터의 프로필·모델 목록처럼 Hermes 웹앱(fastapi)을 거치는 읽기는 가짜 관리자가 한다.

## 옛 hejo 연결 기록 정리 — `clean_legacy_routes.py`

```
python3 -I scripts/hermes/clean_legacy_routes.py [--home <HERMES_HOME>]                                                  # 조회만(읽기 전용)
python3 -I scripts/hermes/clean_legacy_routes.py --home <HERMES_HOME> --apply --expect <건수> --backup-dir <새 폴더>      # 정리
python3 -I scripts/hermes/clean_legacy_routes.py --home <HERMES_HOME> --restore <백업 폴더>                              # 되돌리기
python3 scripts/hermes/test_clean_legacy_routes.py -v                                                                  # 임시 폴더에서 도는 시험
```

삭제한 옛 `hejo` 플러그인이 `state.db`의 `gateway_routing`과 사본 `sessions/sessions.json`에 남긴 연결 기록만 지운다. 이 기록이 있으면 게이트웨이가 시작할 때마다 `'hejo' is not a valid Platform` 경고를 남긴다. 대화 내용과 다른 플랫폼의 기록은 지우지 않는다.

- 정리와 되돌리기는 `--home`을 명시해야 하고 게이트웨이가 멈춰 있어야 한다(`gateway.lock`으로 확인). 대상 수가 `--expect`와 다르거나 애매한 기록이 하나라도 있으면 아무것도 바꾸지 않는다.
- 백업 폴더(700, 파일 600)에는 지운 행(`rows.json`), `sessions.json` 사본, `state.db` 전체 사본이 들어간다. 개인 대화가 있으므로 저장소에 넣지 않는다. 되돌리기는 `rows.json`의 행만 다시 넣는다.
- 출력은 건수뿐이다. 종료 코드: 0 성공, 1 실행 실패, 2 사용법 오류 또는 안전 조건에 따른 거부. DB에 반영한 뒤 결과 출력만 실패하면 0으로 끝내고 표준 오류에 알린다.

## 안전 규칙(F4·고객 채널·호환 검사 공통)

- 실제 호스트에서 쓰는 도구는 `customer-channel.sh status`(읽기 전용)와 `check-projects-db.sh`(읽기 전용)뿐이다. 가짜 서버·가짜 `launchctl` 시험과 호환 검사기는
  실제 `~/.hermes`·키체인·서비스를 쓰지 않는다.
  예외: `clean_legacy_routes.py`는 삭제한 옛 `hejo` 플러그인의 연결 기록을 지우려고 2026-12-25 사용자 승인으로 실제 호스트에 한 번 썼다. 다시 쓰려면 새 승인이 필요하며 설치·업데이트 스크립트에서 부르지 않는다.
- 플러그인은 직원 설정 저장에 `model` 키를 넣지 않는다. 대상 주소는 루프백(`127.0.0.1`)만 허용한다.
