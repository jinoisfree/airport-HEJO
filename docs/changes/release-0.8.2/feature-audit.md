# 0.8.2 통합 전 기능 대조

[확인] 기준판 `20e6ff9`에는 금고 기기 등록·승인 재검증, 주제 일괄 보관·삭제, 금융 총괄 대화가 모두 들어 있다. 세 갈래를 다시 합쳐야 할 기능 누락은 아래 대조 범위에서 발견하지 못했다. 격리 브라우저 인증도 기준판에 있다. 기억·학습·답 평가는 별도 갈래 `554a2f8`에서 가져오는 변경이다.

## 브랜치별 근거

| 비교 대상 | 기준판의 Git 이력 | 기준판에서 확인한 동작과 근거 |
| --- | --- | --- |
| `hejo/vault-b4bd` · `c05b166` | 공통 조상 `33941ee` 이후 원 갈래의 단독 커밋은 1개다. 기준판에는 `62aa8b3`으로 통합됐다. | `VaultDeviceSigner.swift`의 `signEnrollment`, `scripts/vault/device`의 `devices.enroll`, `plugin/hejo_app/vault_devices.py`의 등록 전 서명 확인이 남아 있다. `head/vault_requests.py`의 `consume_and_execute`는 승인 서명, 현재 권한과 기기 등록 상태를 다시 확인한다. |
| `origin/duet/topic-bulk-archive-delete` · `c35d806` | 공통 조상 `8fdf56d` 이후 6개 커밋의 해시는 기준판에 없다. 기준판에는 `4a912f6`에서 일괄 보관, `98917f4`에서 일괄 삭제, `a960667`에서 선택 단추 이동이 반영됐다. | `CenterView.swift`에서 일괄 보관과 삭제 확인창을 연다. `TerminalModel.swift`의 `archiveCheckedTopics`와 `deleteCheckedTopics`가 처리하며 삭제는 주제마다 기존 `deleteTopic(id:)`을 호출한다. |
| `finance-agent-turn` 및 `origin/finance-agent-turn` · `6754e1b` | 두 참조 모두 기준판의 조상이다. 병합 커밋은 `d364618`이다. | `FinancePanel.swift`와 `FinanceChangesView.swift`, 플러그인의 `finance_lead.py`, `finance_tool.py`, `finance_changes.py`에 총괄 대화·장부 도구·변경 기록과 되돌리기가 있다. `engine.py`는 금융 화면 맥락을 `finance_guide.line`으로 전달한다. |

### 금고의 후속 변경

`git diff --name-only c05b166^ c05b166`으로 얻은 23개 경로를 `c05b166`과 `62aa8b3` 사이에서 비교했다. 18개는 내용이 같다. 다른 5개는 인계·구현 보고 문서 2개, `plugin/tests/test_vault_requests.py`, `scripts/hermes/test_vault_compat.py`, `scripts/vault/managers/check_manager.py`다. 통합판에는 관리 범위 복구 뒤 옛 서명 거절 시험과 직원별 계정 입력 중 설정 교체 차단이 추가됐다. 기준판의 `check_manager.py`는 계정 대조를 요청하면 숨김 입력 전후의 `validated_selection` 결과를 비교한다.

원 갈래의 23개 경로 중 기준판에서 사라진 3개는 후속 변경 이력이 있다.

- `84ffcf1`에서 Hermes 카드 입력 동의와 CDP 미리보기로 전환하면서 `scripts/vault/ego/README.md`와 `scripts/vault/ego/live/check.mjs`를 제거했다.
- `64c4031`에서 백업·복원 합성 시험을 정리하면서 `scripts/vault/recovery/test_copy.py`를 제거했다. 이 커밋 본문에 범위 제외 결정이 기록돼 있다.

### 주제 삭제의 서버와 계약

`git cherry -v 20e6ff9 origin/duet/topic-bulk-archive-delete`에서 패치가 같은 커밋은 선택 단추 위치를 바꾼 `c35d806` 하나다. 나머지는 소스로 대조했다. `plugin/hejo_app/api.py`의 `DELETE /topics/{topic_id}`, `topic_delete.py`의 삭제 처리, `PluginClient.swift`의 호출과 `ContractExampleTests.swift`의 성공·사용 중·없음 예시 3개가 기준판에 있다. 통합 계약 `f1f24a2`에도 세 예시가 등재돼 있다.

## 기준판과 추가 갈래의 경계

`git merge-base 20e6ff9 554a2f8`의 결과는 `6917061`이다. 양쪽 끝의 파일 차이에는 기준판에서 독자적으로 추가한 기능도 섞이므로 공통 조상 이후 각 갈래의 변경을 따로 확인했다.

- 기준판의 `28a0142`와 `20e6ff9`에 격리 브라우저 화면 조작, 사용자 시작과 출처 확인이 있다. 앱의 `SecureScreenView.swift`와 플러그인의 `head/secure_screen_launch.py`가 해당 경로다.
- 추가 갈래의 `95a9db4`는 주제별 기억 순위·보관 검색과 활용 집계, `5732f5d`는 고용·정리 전용 프로필, `4f44a98`은 압축 뒤 안내 복원과 공개 스킬 표시, `fb664fc`는 답별 기억 연결·평가·직원 통지와 관제 화면을 추가한다. `554a2f8`은 이 작업의 문서 커밋이다.
- 추가 갈래가 `TerminalModel.swift`에서 바꾼 한 줄은 `messagesLoader`의 읽기 접근 범위다. 기준판에도 이미 `private(set)`이 적용돼 있다. 통합 계약 `f1f24a2`에는 격리 화면 예시와 스키마 4의 `answer_ratings`가 함께 있다.

[미실행] 이 대조는 위 커밋의 Git 이력과 소스에 한정했다. 최종 병합본의 빌드, 기능 시험 및 실제 기기 동작은 이 문서의 확인 범위에서 제외했다.
