# R1 기기 작업 위치 선택 기준선

[확인] 기준 `cbbc7cb5c46226c850fc421589860dd5b30e3921`의 [choose_location](../../../plugin/hejo_app/device_scheduling/__init__.py)은 **자동 화면 작업에 항상 발신 기기의 실제 화면을 후보로 반환한다.** 위치 선택과 앱의 실행 승인은 별개다. [독립 환경 지원 함수](../../../plugin/hejo_app/device_isolation/__init__.py)는 현재 항상 거짓을 반환한다.

| 요청 | 현행 미지원 | 현행 지원 가능 대역 | [목표 02](handoff.md) 제안 |
|---|---|---|---|
| 기기 전용 명령·파일, 자동 또는 내 데스크톱 | `local` | `local` | 발신 기기만 사용 |
| 기기 전용 명령·파일, 독립 지정 | `None` | `None` | 거절 유지 |
| 화면 관측·클릭·입력, 자동 | `desktop` | `desktop` | 서버 게스트만 사용, 미지원 시 거절 |
| 화면 관측·클릭·입력, 독립 지정 | `None` | `isolated` | 서버 게스트만 사용, 미지원 시 거절 |
| 화면 관측·클릭·입력, 내 데스크톱 | `desktop` | `desktop` | 선택 후 새 발신과 실행 직전 설정 일치 확인, 매회 승인 |
| 서버 게스트 자원 부족 | 별도 판정 없음 | 별도 판정 없음 | 기한 내 대기, 실제 화면 전환 금지 |

일반 업무는 서버에서 처리하며 이 함수의 대상에서 제외한다. 잘못된 작업명이나 모드에 대한 `None`은 기기 실행 후보가 없다는 뜻이다. [DeviceBroker](../../../plugin/hejo_app/device/__init__.py)는 poll의 모드를 검증하고 배포 전 후보가 없으면 `unavailable`로 종료한다. 발신 시점의 선택을 이 함수에서 확인할 수 없다.

## 자체 점검과 한계

- [기존 시험](../../../plugin/tests/device_scheduling/test_location.py) 9건은 독립 미지원 시 6종 거절, 자동·내 데스크톱 매핑, 잘못된 작업과 모드 거절을 검사한다.
- [추가 시험](../../../plugin/tests/device_scheduling/test_phase2_baseline.py) 7건은 지원 가능 대역에서 작업 6종과 미등록 작업 `chat`을 세 모드 및 미등록 모드와 조합한다. 자동 화면 작업이 지원 여부와 무관하게 `desktop`으로 남는 현행 동작을 기록했다.
- [확인] 임시 HOME·HERMES_HOME·TMPDIR에서 플러그인의 `python -B -m pytest -q tests/device_scheduling` 16건 통과, 종료 0. 임시 디렉터리는 실행 종료 시 자동 정리했다. 별도 프로세스 메모리에서 독립 요청에 모두 `desktop`을 반환하도록 바꾸자 추가 시험 7건이 모두 실패했다(종료 1).
- 증거 수준 2. 실제 게스트 실행, 승인, 채널 배정과 대기 동작은 미검증이다. [인계서 11절](handoff.md)에 따라 정책 변경 시 자동 모드 기대값과 앱 안내·통합 시험을 함께 전환한다.
