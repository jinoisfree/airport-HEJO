# 0.8.3 통합 전 원격 기능 대조

[확인] 2026-12-21에 조회한 `origin` 18개 브랜치 중 `main`(`b37db14`) 외 15개의 끝 커밋이 기준판 이력에 포함됐다. 주제 일괄 보관·삭제도 다른 커밋으로 통합됐다. 추가로 가져올 기능은 `hejo/v1`의 `09c799a` 한 건에서 확인했다.

`git ls-remote --heads origin`에서 얻은 각 해시를 `git merge-base --is-ancestor <해시> b37db14`로 검사했다. 아래 표는 종료 코드 0인 15개 브랜치의 이력과 기준판의 관련 파일을 대조한 결과다. 종료 코드 1인 두 브랜치는 아래에서 별도로 다룬다.

| 원격 브랜치 | 끝 커밋 | 기준판에 남은 기능·기록 |
| --- | --- | --- |
| `duet/connector-test` | `426a4b6` | 커넥터 연결 시험 문서 `docs/duet-connector-test.md` |
| `finance-agent-turn` | `6754e1b` | 금융 총괄 대화와 장부 변경 기록 `finance_lead.py`, `finance_changes.py` |
| `hejo/chat-photos-91be` | `9687b66` | 보낸 사진 재시도와 메모리 제한 `AttachmentPhotoStore.swift` |
| `hejo/ego-only-a9df` | `dbd392e` | 중복 웹 작업 창 정리 이력. 이후 `84ffcf1`에서 미리보기를 CDP로 전환 |
| `hejo/finance-accounts` | `6c80bdd` | 금융 담당자 대화 `FinancePanel.swift` |
| `hejo/light-9d44830e` | `515a2a6` | 전체·라이트 전환 시험 `LightModePetTests.swift` |
| `hejo/natural-control-b8cd99c3` | `9276cda` | 채팅 관리와 주제별 예약 `NaturalControl.swift`, `natural_schedule.py` |
| `hejo/screen-7a979` | `20e6ff9` | 격리 화면 `secure_screen.py`, `secure_screen_launch.py`. 이후 `b37db14`에서 작업 탭을 직접 인계 |
| `hejo/secure-bridge-56b3`, `release/0.8.0` | `774a947` | 두 참조가 같은 커밋을 가리킴. 보안 입력 중계 `secure_input_relay.py` |
| `hejo/unified-auth` | `d553a01` | 인증 카드와 펫 알림 `SecureInputCard.swift`, `PetSecureInputNoticeTests.swift` |
| `hejo/vault-576c` | `533b8c1` | 숫자판 가림 검사 기록과 직전 구현 `218bfdb` |
| `hejo/vault-b4bd` | `33941ee` | 금고 직원 요청 검증 `vault_requests.py` |
| `hejo/vault-copy-b4bd` | `4e367bf` | 직원 요청 표시와 기기 정보 복사 `VaultDeviceCopy.swift` |
| `hejo/vault-live-b4bd` | `6d5a959` | 기기 등록 서명 `VaultDeviceSigner.swift`, `vault_devices.py` |

[이전 대조](../release-0.8.2/feature-audit.md)의 금고 `c05b166`은 로컬 비교 대상이다. 이번 원격 `hejo/vault-b4bd`의 끝은 `33941ee`다. 등록 서명 통합 커밋 `62aa8b3`도 기준판에 있다.

## 주제 일괄 처리

`git cherry -v b37db14 c35d806`에서 `duet/topic-bulk-archive-delete`의 6개 중 선택 단추 위치 변경 `c35d806`만 패치가 일치했다. 나머지 5개는 기준판에서 다음 경로를 확인했다.

- `21d5e4a`와 `6d434d8`의 보관·삭제는 `4a912f6`과 `98917f4`에 반영됐다. `CenterView.swift`와 `OverlayHost.swift`에서 시작해 `TerminalModel.swift`의 `archiveCheckedTopics`와 `deleteCheckedTopics`로 이어진다.
- `b35485e`와 `0712c03`의 개별 삭제 계약과 서버 처리는 `docs/api-contract.md`의 `DELETE /topics/{topic_id}`, `api.py`의 삭제 라우트와 `topic_delete.py`에 있다. 앱은 선택한 주제마다 `deleteTopic(id:)`을 호출한다.
- `3eedb77`의 성공·사용 중·없음 예시 3개는 `ContractExampleTests.swift`에서 재생한다.

## 헤드 미리보기와 답 평가

`git merge-base b37db14 09c799a`의 결과는 `554a2f8`이다. `git rev-list --count b37db14..09c799a`는 1이다. 공통 조상 이후 `hejo/v1`의 변경 16개 파일에서 이식할 동작과 기준판에서 유지할 경로를 구분했다.

- 원본 답변에 완료 화면을 접어 표시하고 실시간 요청을 구분하는 앱 변경, 답 평가 머리줄 아이콘, 이전 답을 설명할 때 불필요한 재탐색을 피하는 헤드 안내가 이식 대상이다.
- 기준판에서 `TerminalModel.swift`, `BrowserPreviewView.swift`, `ChatView.swift`도 바뀌었다. 현재 화면의 직접 조작·숫자 입력과 완료된 답변의 읽기 전용 화면을 구분해야 한다.
- `84ffcf1`에서 옛 `browser_bridge.js`를 제거했다. 원 갈래의 EGO 전용 탭 검사와 관련 시험은 그 브리지를 전제로 한다. 기준판의 `head/browser_preview.py`는 CDP 촬영 전후에 주제·전달·프로필의 소유 관계를 다시 확인하고 격리 탭이 있는 주제는 차단한다. 인증 작업은 `head/__init__.py`의 `hejo_browser` 안내와 같은 격리 탭 인계를 유지해야 한다.

[미실행] 이 문서는 통합 전 이력과 소스 대조만 기록한다. 최종 이식본의 빌드·기능 시험과 운영 환경 동작은 이 대조에서 검증하지 않았다.
