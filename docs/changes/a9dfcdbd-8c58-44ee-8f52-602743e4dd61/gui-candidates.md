# G1 · 서버 Mac의 독립 화면 후보

2026-12-18 · [인계 9절](handoff.md) · [검토 P2](plan-review.md) · 문서와 소스 조사

**[제안] Apple Virtualization.framework로 macOS 게스트를 직접 관리하는 방식을 먼저 실증한다.** 가상 장치와 제어 통신을 필요한 범위로 구성할 수 있고 별도 VM 관리 도구를 배포할 필요가 없다. 두 후보 모두 게스트 안에 접근성 실행기가 필요하다. [미실행] 설치, 이미지 생성, 기동, 권한 부여, 실기기 시험을 하지 않았다. 두 후보 모두 현재 독립 GUI 지원 판정은 보류한다.

## 서버에서 준비할 것

| 항목 | A · Apple Virtualization.framework 직접 사용 | B · Tart로 macOS VM 관리 |
|---|---|---|
| 설치와 권한 | [Apple 예제](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon)의 Apple silicon Mac과 호환 IPSW, VM 번들, [가상화 권한과 지원 검사](https://developer.apple.com/documentation/virtualization/vzvirtualmachine)가 필요하다. 서버에 서명한 관리 프로그램을 별도로 준비한다. 예제의 마이크 연결은 제외한다. | [공식 시작 안내](https://tart.run/quick-start/)의 Apple silicon, macOS 13 이상, 권한 프로파일이 포함된 Tart 앱과 승인된 자체 이미지가 필요하다. 실제 버전별 요구 사항을 고정해야 한다. 공개 이미지의 계정이나 설정을 신뢰하지 않는다. |
| 전용 화면·입력 | [Apple 예제](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon)의 VM별 그래픽 디스플레이를 구성한다. 호스트의 창과 키보드 이벤트를 연결하지 않고 게스트 안에서 조작한다. [Virtio 소켓](https://developer.apple.com/documentation/virtualization/vzvirtiosocketdeviceconfiguration)으로 해당 VM에만 연결하는 안이다. 대상 macOS 게스트의 수신·인증과 창 없는 표시 동작은 미확인이다. | [실행 옵션 원본](https://github.com/openai/tart/blob/main/Sources/tart/Commands/Run.swift)의 `--no-graphics`와 `--no-clipboard`로 호스트 창과 클립보드 공유를 끈다. 기본 공유 네트워크는 별도 통제가 필요하다. 게스트 화면 유지와 외부 노출 없이 전용 실행기에 연결하는 경로는 미확인이다. VNC나 SSH 연결만으로 요소 ID를 검증할 수 없다. |
| 자원 | Apple 예제는 복원 이미지별 최소 CPU·메모리를 확인하고 디스크 예시로 128 GB를 사용한다. macOS 27용 공유 원본·쓰기 계층 예제는 이전 버전에 그대로 적용하지 않는다. | 공식 시작 안내의 25 GB는 예시 이미지 다운로드 크기다. VM별 실행 메모리, 복제본 증가량과 도구 캐시 공간은 별도로 측정해야 한다. |
| 종료와 복구 | [VM API](https://developer.apple.com/documentation/virtualization/vzvirtualmachine)의 정상 종료 요청과 강제 정지를 구분한다. 관리 프로그램 재시작 뒤 기존 객체를 다시 얻을 수 있다고 가정하지 않는다. | [정지](https://github.com/openai/tart/blob/main/Sources/tart/Commands/Stop.swift)와 [삭제](https://github.com/openai/tart/blob/main/Sources/tart/Commands/Delete.swift)는 별개다. 이름만 같은 타 VM을 회수하지 않도록 실제 저장 객체와 실행 주체의 대조가 필요하다. |
| 라이선스 | 아래 Apple 조건과 게스트 앱별 이용 조건을 확인한다. | 같은 조건에 더해 [Tart 라이선스](https://github.com/openai/tart/blob/main/LICENSE)의 FSL 1.1 경쟁 용도 제한과 버전별 Apache 2.0 전환 시점도 확인한다. |

**[확인]** [macOS Tahoe 26 약관 2.A~C](https://www.apple.com/legal/sla/docs/macOSTahoe.pdf)의 2.B(iii)는 해당 취득 조건을 충족하고 해당 OS를 실행하는 소유·관리 Apple 기기당 추가 사본 또는 인스턴스를 최대 두 개로 제한한다. 허용 목적은 개발, 개발 중 시험, macOS Server 이용, 개인 비상업적 이용으로 한정된다. 서비스 제공 관련 제한도 있다.

**[미확정]** 실제 OS 버전·취득 경로·개별 약정, 업무 자동화 목적과 대상 앱의 이용권을 확인해야 한다. 특히 기본 이미지와 두 복제본을 함께 보관하거나 기존 VM이 있는 경우, 동시 실행 개수만 세어 허용된다고 판단할 수 없다. 적용 조건을 확인할 때까지 두 게스트 시험도 보류한다.

## 두 후보에 공통인 게스트 내부 자동화

[확인] [계약 6절](../../api-contract.md)의 대상은 전면 앱 번들 ID와 접근성 요소 ID다. [기존 Mac 실행기](../../../apps/macos/HejoApp/Sources/HejoApp/Device/Screen/ScreenDeviceExecutor.swift)는 PID와 접근성 속성을 확인하고 누르기와 값 설정을 구분한다. Linux 게스트 또는 화면 좌표 입력만으로 이 대상 규칙을 유지할 근거가 없어 후보에서 제외했다.

**[제안]** 각 게스트의 로그인된 시험용 GUI 세션에 서명한 전용 실행기를 준비한다. 호스트 앱의 기존 실행기를 호출하지 않는다.

1. 전달별 제어 연결에서 소유 핸들·세대·호출 ID와 승인 유효성을 확인한다. 접근성 권한이 없는 경우 거절한다. [전면 앱](https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication)의 [번들 ID](https://developer.apple.com/documentation/appkit/nsrunningapplication/bundleidentifier)가 요청과 일치할 때만 PID로 [접근성 객체](https://developer.apple.com/documentation/applicationservices/axuielement)를 얻는다.
2. 관측은 해당 창의 허용된 요소 정보만 반환한다. 클릭과 입력은 같은 PID 아래의 유일한 `kAXIdentifierAttribute`를 찾고 실행 직전 대상·승인을 재확인한다. 클릭은 `kAXPressAction`, 입력은 쓰기 가능한 `kAXValueAttribute` 설정으로 한정한다. 중복·누락·보안 입력·포커스 변경·지원 불가 시 거절한다. 전역 키 입력이나 좌표 클릭으로 재시도하지 않는다.
3. 미리보기는 게스트에서 [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) 화면 기록 권한을 별도로 확인하고 구독 중에만 전용 가상 화면을 캡처한다. 게스트 복제 후 접근성·화면 기록 허용 상태, 재시작 필요 여부와 잠금 시 동작은 매번 확인한다. 호스트 화면·공유 폴더·클립보드는 사용하지 않는다.

## 실증 여부를 정할 때

- **A 선택** 시 전용 관리 프로그램과 게스트 실행기 개발을 승인 범위에 넣는다. **B 선택** 시 Tart 배포·업데이트와 네트워크 격리 검증을 추가한다. **보류** 시 독립 GUI를 미지원으로 남긴다. 이 조사로 현행 위치 정책을 변경하지 않는다.
- **개인 저장 위치와 복구**는 [인계 3~5절](handoff.md)에 따라 별도 승인한다. L이 발급한 소유 식별자를 보호된 호스트 측 복제본 표식과 대조하고 실행 주체와 저장 객체가 모두 확인될 때만 정지·회수한다. 재시작 후 매핑을 복원하지 못하면 입력과 재실행을 차단하고 보존한다. 별도 영구 장부가 필요하면 추가 승인을 받는다.
- **장비·권한 승인 후에도** 게스트 두 개와 호스트 업무를 함께 구동할 CPU·메모리·디스크 여유, 호출 기한 내 준비 시간, 무인 로그인 가능성, 권한 철회와 강제 종료 뒤 잔여 자원은 미측정이다. [인계 01·04·05 및 10절](handoff.md)의 전용 장비 시험에서 입력 분리, 구독 종료, 복구를 확인하기 전에는 수준 3·4 근거가 없다.
