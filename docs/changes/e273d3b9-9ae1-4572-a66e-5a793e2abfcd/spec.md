# 학습 실측 — 명세와 설계

- 작업 ID: e273d3b9-9ae1-4572-a66e-5a793e2abfcd
- 작성일: 2026-12-21 · 상태: 승인 · 버전 2(1회 실측 뒤 5.2·5.3·6절 보완, 9절 참고)
- 결정 요약: [brainstorm.md](brainstorm.md)

## 1. 문제와 목표

헤드 기억과 Hermes 자가학습을 잇는 설계(묶음 A·B·C)는 소스 읽기에만 근거한 가정 세 가지에 기대고 있다. 이 작업은 호환 검사 도구에 실측 옵션을 더해 그 가정을 실제 Hermes에서 관측하고, 결과를 보고서로 남긴다. 제품 동작·계약·저장 형식은 바꾸지 않는다.

## 2. 범위

- 안: `scripts/hermes/` 아래의 검사 도구와 그 시험, 이 폴더의 보고 문서.
- 밖: `plugin/`, `apps/`, `docs/api-contract.md`, `docs/api-examples/`, `docs/ARCHITECTURE.md`, `plugin/hejo_app/hermes_surface.json`. 묶음 A·B·C의 구현.

## 3. 요구와 수락 기준

| ID | 요구 |
| --- | --- |
| REQ-E273-01 | `check-compat.sh`에 `--learning` 옵션을 더한다. 기존 옵션의 동작은 그대로다 |
| REQ-E273-02 | 실측은 5절의 다섯 탐침을 돌려 6절의 관측 키를 빠짐없이 한 번씩 낸다 |
| REQ-E273-03 | 실행 조건은 AGENTS.md의 Hermes 실행 예외 세 가지를 지킨다 |
| REQ-E273-04 | 보고서·기록에 비밀 값·실제 경로·대화 본문을 남기지 않는다 |
| REQ-E273-05 | 실측 결과를 이 폴더에 남긴다 |
| REQ-E273-06 | (선택) 공식 저장소의 최신 정식 태그가 v1.0.6과 다르면 그 태그로 한 번 더 돌린다 |

| AC | 구분 | Given / When / Then | 검사 |
| --- | --- | --- | --- |
| REQ-E273-01.AC-01 | 실패 | `--learning`을 `--hermes-src`·`--static-only`·`--log-dir`·`--vault`·`--vault-rpc-only`·`--agent-tools` 중 하나와 함께 주면 종료 2이고, Hermes 프로세스를 띄우지 않으며 임시 폴더가 남지 않는다 | `bash scripts/hermes/test-check-compat.sh` |
| REQ-E273-01.AC-02 | 정상 | 기존 자체 시험과 기존 가짜 모델 각본이 그대로 통과한다. `--learning` 없이 띄운 가짜 모델 서버는 새 각본에 반응하지 않는다 | `bash scripts/hermes/test-check-compat.sh`, `scripts/hermes/`의 기존 파이썬 시험 전부 |
| REQ-E273-02.AC-01 | 정상 | `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --learning --report <파일>`을 돌리면 보고서에 `PASS learning M1`~`M5`와 6절의 모든 키가 한 번씩 있고 `RESULT PASS`로 끝난다 | 실제 실행(증거 수준 3, 모델만 대역) |
| REQ-E273-02.AC-02 | 실패 | 탐침이 값을 정하지 못하면 그 탐침은 `FAIL learning <탐침>: <짧은 사유>`를 내고 `RESULT FAIL`이다. 값을 추정해 채우지 않는다 | `scripts/hermes/test_learning_compat.py` |
| REQ-E273-02.AC-03 | 경계 | 같은 키가 두 번 나오거나 허용 값 밖의 값이 나오면 그 탐침은 FAIL이다 | `scripts/hermes/test_learning_compat.py` |
| REQ-E273-03.AC-01 | 정상 | 실측 실행의 보고서에 `PASS 외부 호출 0건`이 있고, 실행 뒤 그 실행의 임시 폴더가 없으며, 포트 9119를 쓰지 않는다 | 실제 실행, 실행 뒤 임시 폴더 확인 |
| REQ-E273-04.AC-01 | 정상 | 보고서의 `learning` 줄은 6절의 키와 허용 값만 담는다. `bash scripts/check-private.sh` 종료 0 | 시험 + 검사기 |
| REQ-E273-05.AC-01 | 정상 | 실행 보고서 원문이 `measure-report-v1.0.6.txt`로, 실행 명령·종료 코드·커밋이 `impl-report.md`로 이 폴더에 있다 | 파일 확인 |

통과의 뜻: `PASS learning M*`는 "탐침이 돌아 관측값을 냈다"는 뜻이다. 관측값이 설계 가정과 맞는지는 기획설계가 판단한다. 구현 담당은 관측값을 가정에 맞추려고 고치지 않는다.

## 4. 구조

```
check-compat.sh --learning
  ├─ (기존) 후보 받기 → 정적 검사 → 임시 가상 환경 설치
  ├─ 가짜 모델 서버 --learning            [fake_model_server.py]
  ├─ 임시 홈 설정 + 관측 플러그인 두 개 설치  [probe_plugins/]
  ├─ (기존) 게이트웨이 기동 → attach 확인
  ├─ 실측 실행                             [compat_learning.py]
  └─ (기존) 외부 호출 기록 → 보고서
```

- 책임: 실행 순서와 안전 조건은 `check-compat.sh`, 모델 응답 각본은 `fake_model_server.py`, Hermes 안에서의 관측은 `probe_plugins/`, 시나리오 진행과 판정 줄은 `compat_learning.py`.
- 실측 모드에서는 옛 경로 세션·세션 연속성·HEJO 시나리오·plugins validate 단계를 돌리지 않는다. 외부 호출 기록 단계는 반드시 돈다.
- 기존 경로 판정: 기존 옵션과 단계는 모두 유지한다. 교체·제거는 없다.
- 대안: 저장소 밖 임시 탐침으로 한 번만 재는 안. 기각(사용자 결정, Hermes 실행은 `check-compat.sh`만 허용이고 Hermes를 올릴 때 다시 쓸 수 없다).

## 5. 갈래 사이의 약속 (먼저 고정)

### 5.1 실행 인자

- 셸이 가짜 모델 서버에 `--learning`을 더한다.
- 셸이 `scripts/hermes/probe_plugins/hejo_learning_probe/`와 `scripts/hermes/probe_plugins/hejo_probe_memory/`를 임시 홈의 `plugins/` 아래 같은 이름으로 복사한다.
- 실측 모드의 임시 홈 최상위 설정은 기존 설정에서 다음만 다르다.
  - `model.api_key`는 `${HEJO_FAKE_KEY}`이고, 임시 홈의 환경 파일에 `HEJO_FAKE_KEY=fake-model-key`가 있다(키를 환경 파일에 둔 설치의 재현).
  - `memory.nudge_interval: 1`, `skills.creation_nudge_interval: 1`.
  - `plugins.enabled`에 `hejo_learning_probe`가 더 있다.
- 셸은 실측을 다음 모양으로 부른다(후보 Hermes의 파이썬, 기존 격리 환경 변수 그대로).
  `compat_learning.py --src <복제본> --hermes-bin <실행 파일> --base http://127.0.0.1:<포트> --password-file <파일> --home <임시 홈> --work <작업 폴더> --model-log <가짜 모델 기록> --plugin-root <저장소의 plugin 폴더>`
- 실측 프로그램은 `--home`과 `--work` 아래에만 파일을 쓴다. 복제한 Hermes 소스는 고치지 않는다.

### 5.2 관측 기록

- 위치: `<임시 홈>/hejo_probe/events.jsonl`. 한 줄에 JSON 객체 하나.
- 모양: `{"probe": "hook" | "memory", "event": str, "keys": [str], "session_id": str, "home": str, "extra": {}}`
  - `keys`는 받은 인자 이름의 정렬된 목록, `home`은 그때의 프로필 홈 폴더 이름(경로 아님, 기본 프로필은 `default`).
  - `extra`는 아래 값만 담는다. 글·본문·질의 원문은 담지 않는다.

| probe | event | extra |
| --- | --- | --- |
| hook | `pre_background_review` | `review_memory: bool` |
| hook | `post_compaction` | `kind: str`, `reason: str`, `old_session_id: str` |
| hook | `on_skill_lifecycle` | `action: str`, `skill_name: str` |
| hook | `post_llm_call` | `memory_review_due: bool \| null`, `skill_review_due: bool \| null`(인자 `review_signals`에서 읽는다. 없으면 `null`) |
| memory | `initialize`·`prefetch`·`sync_turn`·`on_pre_compress` | 없음(`{}`) |
| memory | `on_memory_write` | `action: str`, `target: str`, `content_len: int` |

- `hejo_learning_probe`는 위 네 훅만 등록하고 관측만 한다(반환값 없음, 실패해도 예외를 밖으로 내지 않음).
- `hejo_probe_memory`는 이름이 `hejo_probe_memory`인 기억 제공자이고 도구를 내놓지 않으며 `prefetch`는 빈 문자열을 돌려준다.

### 5.3 가짜 모델 각본 (`--learning`일 때만)

| 조건 | 응답 | 기록의 scenario |
| --- | --- | --- |
| 마지막 사용자 글이 `Review the conversation above`로 시작 | 요청의 도구 목록에 `skill_manage`가 있으면 이름 `hejo-probe-skill`인 스킬을 만드는 호출, `memory`가 있으면 `hejo-probe-review-note`를 더하는 호출을 차례로 한 뒤 글 `Nothing to save.` | `learn_review` |
| 마지막 사용자 글에 `[[learn:tool]]` 포함 | `memory` 도구로 `hejo-probe-note`를 더하는 호출 한 번, 도구 결과를 받은 뒤 글 `learn-tool-ok` | `learn_tool` |
| 마지막 사용자 글에 `[[learn:plain]]` 포함 | 글 `learn-plain-ok` | `learn_plain` |
| 그 밖(압축 요약 등) | 글 `learn-default-ok` | `learn_other` |

- 기록 줄에는 기존 필드에 더해 `auth=match|mismatch|none`(받은 인증 값이 `fake-model-key`와 같은가. 값은 적지 않는다), `chars=<요청 글자 수 합>`이 있다.
- `learn_review` 줄에는 `memory=yes|no`, `skill=yes|no`(도구 목록에 있었는가), `saw_marker=yes|no`(요청 글 어딘가에 `[[learn:context-marker]]`가 있었는가)가 더 있다.
- `learn_review`와 `learn_tool` 줄에는 `results=<도구 이름>:ok|error`를 쉼표로 이은 값이 더 있다(그 각본의 사용자 글 뒤에 온 도구 결과마다 하나, 없으면 `results=none`). 도구 결과가 성공을 나타내면 `ok`, 오류·거절이면 `error`다. 결과의 내용은 적지 않는다.
- 도구 호출의 인자 모양은 후보 Hermes의 도구 스키마와 검증 규칙을 따른다. 스킬 생성 호출은 후보가 받아들이는 올바른 호출이어야 한다.

### 5.4 판정 줄

- `PASS learning M<n>` 또는 `FAIL learning M<n>: <사유>`를 탐침마다 한 줄.
- `OBSERVED learning <키>=<값>`을 6절의 키마다 한 줄. 셸은 이 줄들을 보고서에 그대로 옮긴다.
- 사유와 값에는 경로·토큰·본문을 넣지 않는다.

## 6. 탐침과 관측 키

프로필 이름은 `hejo-fresh`(원본 없이 만듦), `hejo-fresh-clone`(그 복제), `hejo-control`(기본 프로필 복제), `hejo-learn`(자동 복습·훅 관측), `hejo-provider`(기억 제공자 관측)다. 프로필 생성과 대화는 HEJO 플러그인이 쓰는 것과 같은 게이트웨이 경로로 한다.

### M1 원본 없이 만든 프로필

준비: 기본 프로필의 기억 파일·성격 글에 표식 한 줄씩, 스킬에 표식 스킬 하나를 넣는다. 그 뒤 세 프로필을 만들고 `hejo-fresh`와 `hejo-fresh-clone`에서 `[[learn:plain]]` 한 턴씩 돌린다.

| 키 | 허용 값 |
| --- | --- |
| `fresh_created`, `fresh_clone_created` | `yes`·`no` |
| `fresh_turn`, `fresh_clone_turn` | `complete`·`failed` |
| `fresh_auth`, `fresh_clone_auth` | `match`·`mismatch`·`none` |
| `fresh_has_memory`, `fresh_has_soul`, `fresh_has_skill` | `yes`·`no` (기본 프로필의 표식이 있는가) |
| `fresh_clone_has_memory`, `fresh_clone_has_soul`, `fresh_clone_has_skill` | `yes`·`no` |
| `control_has_memory`, `control_has_soul`, `control_has_skill` | `yes`·`no` (탐침 자체의 대조군) |
| `fresh_config_keys` | 새 프로필 설정의 최상위 키 이름을 쉼표로 이은 것(없으면 `none`) |

### M2 자동 복습

`hejo-learn`의 복습 간격을 1로 두고 `[[learn:context-marker]] [[learn:tool]]` 턴을 돌린 뒤 복습이 끝나기를 기다린다. 스킬 복습이 포함되지 않았으면(`post_llm_call`의 `skill_review_due`가 참인 턴이 없으면) 같은 턴을 세 번까지 더 돌린다.

| 키 | 허용 값 |
| --- | --- |
| `review_started` | `yes`·`no` (`pre_background_review` 관측) |
| `review_memory_scope` | `yes`·`no` (기억 복습이 포함됐는가) |
| `review_skill_scope` | `yes`·`no`·`none` (스킬 복습이 포함됐는가. 신호를 받지 못했으면 `none`) |
| `review_memory_tool_result` | `ok`·`error`·`none` (복습 중 기억 도구 호출의 결과) |
| `review_requests` | 0 이상의 정수 (`learn_review` 기록 수) |
| `review_saw_marker` | `yes`·`no`·`none`(복습 요청이 없음) |
| `review_memory_written` | `yes`·`no` (그 프로필의 기억 파일에 `hejo-probe-review-note`가 있는가) |
| `review_chars` | 0 이상의 정수 (복습 요청 글자 수의 최댓값) |
| `default_memory_interval`, `default_skill_interval` | 정수 또는 `unset` (후보의 기본 설정 사전에 그 값이 없으면 `unset`) |

### M3 압축 알림

`hejo-learn` 세션에서 HEJO의 압축 요청과 같은 게이트웨이 메서드로 압축을 시킨다. 압축이 무동작으로 끝나면 `[[learn:plain]]` 턴을 더 돌리고 다시 시킨다(더하는 턴은 12개까지). 그래도 무동작이면 FAIL이다.

| 키 | 허용 값 |
| --- | --- |
| `compaction_turns` | 압축이 실제로 이뤄지기 전에 그 세션에서 돌린 턴 수(정수) |
| `compaction_event` | `yes`·`no` |
| `compaction_kind` | 받은 값(없으면 `none`) |
| `compaction_keys` | 받은 인자 이름을 쉼표로 이은 것(없으면 `none`) |
| `compaction_session_changed` | `yes`·`no`·`none` (압축 뒤 세션 식별값이 바뀌었는가) |
| `compaction_session_known` | `yes`·`no`·`none` (알림의 세션 식별값 또는 이전 식별값이 호출자가 가진 값과 같은가) |

### M4 스킬 알림

M2의 복습이 만든 스킬로 관측한다. 복습에 스킬 도구가 한 번도 제공되지 않았거나 도구 결과를 알 수 없으면 FAIL이다. 도구 결과를 알면(성공이든 오류든) 아래 키를 모두 낸다.

| 키 | 허용 값 |
| --- | --- |
| `skill_tool_result` | `ok`·`error` (복습 중 스킬 생성 호출의 결과) |
| `skill_event` | `yes`·`no` |
| `skill_actions` | 받은 동작 이름을 쉼표로 이은 것(없으면 `none`) |
| `skill_has_name`, `skill_has_session` | `yes`·`no`·`none` |
| `skill_listed` | `yes`·`no` (플러그인이 쓰는 공개 스킬 목록에 `hejo-probe-skill`이 보이는가) |

### M5 기억 제공자

`hejo-provider`의 설정에 기억 제공자 `hejo_probe_memory`를 켜고 `[[learn:tool]]` 한 턴을 돌린다. 기억 쓰기 알림은 턴이 끝난 뒤 5초까지 기다려 읽는다.

| 키 | 허용 값 |
| --- | --- |
| `provider_initialize`, `provider_prefetch`, `provider_sync_turn`, `provider_memory_write` | `yes`·`no` |
| `provider_memory_tool_result` | `ok`·`error`·`none` (그 턴의 기억 도구 호출 결과) |
| `provider_has_session` | `yes`·`no`·`none` |
| `provider_other_homes` | 0 이상의 정수 (`hejo-provider`가 아닌 프로필에서 온 제공자 기록 수) |

## 7. 위험과 증거

- 위험도: 일반. 검사 도구만 바뀌지만 Hermes를 실제로 돌리므로 실행 조건 위반이 가장 큰 위험이다. 통제는 기존 격리 환경(임시 홈, 프록시 차단, 임의 포트, 종료 시 정리)을 그대로 쓰는 것이고, REQ-E273-03으로 확인한다.
- 증거 수준: REQ-E273-02·03은 3(실제 Hermes 실행. 모델은 대역이라 모델의 판단에 관한 결론은 내지 않는다), 나머지는 2.
- 되돌리기: 추가한 옵션과 파일을 되돌리면 끝난다. 저장된 자료가 없다.
- 한계: 가짜 모델이라 "실제 모델이 기본 기억에 무엇을 적는가"와 "헤드가 행동 규칙을 따르는가"는 이 실측으로 알 수 없다.

## 8. 수락 시험

| 시험 | 경로 | 기대값의 근거 | 상태 |
| --- | --- | --- | --- |
| 옵션 충돌·기존 동작 | `scripts/hermes/test-check-compat.sh` | 3절 AC-01·AC-02 | 명세만(코드 미작성) |
| 판정 줄 규칙 | `scripts/hermes/test_learning_compat.py` | 5.4절·6절의 키와 허용 값 | 명세만(코드 미작성) |
| 가짜 모델 각본 | `scripts/hermes/` 아래 가짜 모델 시험 | 5.3절 | 명세만(코드 미작성) |
| 실제 실행 | `check-compat.sh --hermes-ref v1.0.6 --learning` | 3절 REQ-E273-02·03 | 미실행 |

기대값과 합격 기준의 소유권은 기획설계에 있다. 구현 담당은 이 표의 기준을 바꾸지 않고, 바꿔야 하면 멈추고 보고한다.

## 9. 변경 기록

- 버전 2(2026-12-21, 1회 실측 뒤). 근거는 [verdict.md](verdict.md) 2회차.
  - M2: 후보의 기본 설정 사전에 스킬 복습 간격이 없다(코드의 기본값을 쓴다). `default_*` 키에 `unset`을 허용했다. 스킬 복습 포함 여부와 기억 도구 결과 키를 더했다.
  - M3: 한 턴짜리 대화는 압축이 무동작으로 끝난다. 대화를 늘려 다시 시키도록 하고 `compaction_turns`를 더했다.
  - M4: 스킬 생성이 실패했는지 알림이 없었는지 구분할 수 없었다. 가짜 모델 기록에 도구 결과(`results=`)를, 관측 훅에 `post_llm_call`을, 키에 `skill_tool_result`를 더했다.
  - M5: 기억 쓰기 알림이 없었던 까닭을 가리도록 도구 결과 키와 대기 시간을 더했다.
