# HEJO 개발실 구현 중간 보고

2026-12-13 · 병렬개발 · 고위험 · 부분 완료
기준 3796d0d0a66a23513261eee8a53a42017bb2fb9d · 계약 94cdafea2b17034b8abfdb5d3d41e31dfeb812d4

[인계서](../hejo-studio/handoff.md)와 [승인 계획 검토](plan-review.md)를 따른다. A–G 일곱 갈래를 통합했다. 동시 실행은 세 갈래로 제한됐다. 변경한 계약 경로 7개와 HTTP 예제 14개를 두 클라이언트·서버 재생 시험에 추가했다. 플러그인 기존 예제 시험 파일도 경로 수와 예제 수를 명시하므로 함께 갱신했다. 기존 직원 고용 버튼과 승인 정책은 유지했다.

## 수락 상태

|항목|확인한 동작|남은 부분|
|---|---|---|
|AC1|설정 이름, 3개 탭, 검색·이전 앵커·고용 시험, 좁은 창에서 화면 전환|승인 시안과 서버 설치 화면 비교 미실행|
|AC2|검색 선행, 검토 거부, 병렬 작업, 취소와 복구 대역 시험|실제 VM 내 Paseo, 검증 증거 생산, 모델 중계가 준비되지 않아 검색 이후 단계 차단|
|AC3|기존 도구·스킬 및 등록된 카탈로그의 기능·의존성 검색|두 원격의 실제 동기화와 미등록 항목 확인 미실행|
|AC4|임시 DB의 부여·버전 변경·복구·철회, 두 프로필 분리와 호출 중 철회 시험|운영 검증 자료·동의 공급자, 별도 게이트웨이 프로세스의 피어 확인 및 실행기 연동 전이다. 해당 변경과 호출은 거부한다.|
|AC5|계정별 보안 입력과 키체인 어댑터, 인증 전환 대역 시험|실제 EGO 전용 세션의 관측 차단을 확인하지 못해 로그인을 비활성화했다. 실제 키체인을 사용하지 않았다.|
|AC6|독립 실행 대상, 임시 번들의 ad-hoc 서명과 이미지 누락 시 거부, 게스트 입력 봉인·결과 검증 시험|[게스트 준비 조건](../../../scripts/studio/isolation/README.md)의 실환경과 실제 격리 확인 필요|
|AC7|가짜 Git·gh에서 종류, 비공개 여부, 이력, 파일 변경과 승인 누락 검사|실제 두 저장소 조회 실패. 생성·게시·푸시 승인 요청 없음|
|AC8|기존 기능 회귀 시험과 신규 계약 예제 재생|운영 환경 전체 경로와 독립 결과 검증 전|

## 서버 자체 점검

임시 HOME·HERMES_HOME을 사용하고 종료 시 정리했다. 원본 로그는 Git 내부 로컬 파일로만 남긴다.

|명령|종료 코드와 결과|로컬 로그|
|---|---|---|
|swift test --package-path apps/macos/HejoApp|0, 987개 통과|.git/studio-app-check.log|
|swift test --package-path apps/macos/HejoCore|0, 208개 통과|.git/studio-core-final.log|
|plugin에서 .venv/bin/python -m pytest -q -rs|0, 940개 통과, 실제 Hermes 스킬 조회 2개 제외|.git/studio-plugin-check.log|
|python3 -I scripts/check-examples.py 및 python3 -I scripts/studio/isolation/test_guest.py|0, 예제 232개와 게스트 시험 5개 통과|.git/studio-check.log|
|bash scripts/hermes/test-check-compat.sh 및 bash scripts/check-private.sh --self-test|0, 가짜 후보 및 개인정보 검사기 시험 통과|.git/studio-boundaries.log|
|임시 번들에서 bash scripts/package/sign-app.sh 및 헬퍼 거부 확인|검사 0, 미승인 이미지 실행 차단|.git/studio-sign-check.log|

실제 Hermes 본체, 다른 기기, 원격 저장소를 변경하지 않았다. 복구 시 실행을 중단하고 기존 앱과 플러그인을 사용한다. 신규 테이블을 삭제하거나 과거 권한을 되살리지 않는다. 다른 모델의 독립 결과 검증과 운영 단계 증거를 확보할 때까지 게시하지 않는다.

## 2026-12-14 서버 중계 추가 점검

기준 커밋 d2404bb. 판정은 부분 완료다.

- AC4에서 런타임에 StudioBridge를 연결하면 로컬 소켓으로 검증 자료를 요청하고 프로필·변경 내용·리비전에 묶인 일회성 동의를 소비한다. 등록과 읽기 때 설치 사본의 권한과 SHA256을 검사한다. 중계 대기 중에는 DB 잠금을 풀고 저장과 결과 반환 전 권한 변경을 다시 확인한다. 별도 프로세스의 PID와 소켓 통신을 시험했다. 서명·프로필 확인 정책과 동의·실행 헬퍼는 시험 대역이다. 운영 공급자가 없으면 연결을 시작하지 않는다. 개인 서비스 호출은 실행 시 재인가 중계가 필요해 차단한다.
- AC5에서 EGO 2.2.1의 제어권 전환을 확인했다. 전용 세션과 화면·입력·자동화 보호 9개 조건의 지속 여부를 확인할 수 없어 로그인을 차단했다. 실제 인증은 시도하지 않았다.
- AC2·AC6에서 게스트 준비 및 종료 검사를 추가했다. 서버에 커널·루트 이미지·매니페스트가 없고 독립 관측 프로그램과 모델 중계도 실증 전이다. Full Access와 실제 Paseo 병렬 실행은 차단한다.
- AC7에서 로그인한 GitHub 계정으로 두 저장소를 읽기 전용 조회한 결과 모두 404였다. 미생성과 조회 권한 부족을 구별할 수 없다. 로컬 복제본도 없어 게시를 차단한다.

|변경 후 시험|종료 코드와 결과|로컬 로그|
|---|---|---|
|플러그인 전체 pytest|0, 946개 통과, 실제 Hermes 조회 2개 제외|.git/studio-bridge-plugin.log|
|이후 별도 프로세스 사례를 추가한 pytest tests/studio/test_ipc.py|0, 4개 통과|.git/studio-ipc-process.log|
|Swift 개발실 및 설정 관련 선택 시험|0, 13개 통과|.git/studio-bridge-app.log|
|test_controller.py와 test_guest.py|0, 8개와 5개 통과|.git/studio-bridge-guest.log|
