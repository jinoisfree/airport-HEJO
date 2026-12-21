# 버전 관리 구현과 자체 점검

[계획 검토](plan-review.md) 2회차 통과와 병렬개발 시작 지시 후 구현했다. 설계 시점 d74df47에서 구현 기준 6372b230809b282cef814cfb3fbcc2171c75b7c1로 이동했다. 중간 변경에서 대상 스크립트·시험과 AppRelease 계약에는 차이가 없었다.

|기준|관측 결과|
|---|---|
|AC1|조사 시점 원격 main d60c05d는 공개 태그 v0.8.0에서 51개 커밋 앞섰다. df9b7ec과 41a730d의 0.8.2·0.8.3은 커밋 제목이다. status는 이력의 최고 번호를 태그·정식 릴리스·제공된 서버 응답과 구분한다.|
|AC2|AGENTS.md에 공통 절차를 두고 CLAUDE.md와 Duet 안내의 참조를 확인했다. 외부 계정 설정을 바꾸지 않았다.|
|AC3|임시 Git 저장소에서 숫자 순서, 태그·제목 하한, 미커밋 파일과 인덱스 보존, 교체 오류 복구를 확인했다. 두 파일 교체 사이의 강제 종료까지 원자성을 보장하지 않는다. 재시도 전 두 파일의 차이를 검토한다.|
|AC4|별도 소스의 버전 사용, 환경값 충돌과 이전 커밋 앱 거절, 기존 빌드 번호 오류 순서 유지를 확인했다.|
|AC5|원본 ZIP 필수, 조회 실패와 내용 불일치 시 기존 게시물 보존, 서버 응답 다섯 필드 대조를 확인했다.|

임시 HOME·HERMES_HOME을 사용하고 시험 종료 시 정리했다. 로컬 명령과 Git은 수준 3, GitHub·서버·Swift 빌드 연계는 수준 2다. 실제 서버 버전, 외부 MCP 설정, 고정 인증서 서명과 실배포는 확인하지 않았다.

- `plugin/.venv/bin/python -m pytest -q scripts/package --tb=short` 종료 0. 92개 시험과 하위 시험 34개 통과.
- `plugin/.venv/bin/python -m pytest -q plugin/tests/test_publish_script.py --tb=short` 종료 0. 30개 통과. 실제 키체인 사용을 피하려고 security를 제외한 시험 PATH에서 실행했다. 최초 누락된 uniq를 제공한 뒤 재실행했다. 서명 게시 자체 시험 중 키체인 도구가 필요한 부분은 건너뛰었다.
- `python3 -I scripts/check-examples.py` 종료 0. 예시 421개 확인. `bash scripts/check-private.sh --self-test` 종료 0.

운영 시 [패키징 안내](../../../scripts/package/README.md)를 따른다. 공개한 파일을 보존하고 서버 상태를 대조하기 전까지 실제 배포 완료로 판단하지 않는다.
