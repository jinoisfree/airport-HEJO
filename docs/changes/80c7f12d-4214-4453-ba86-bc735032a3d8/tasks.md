# 수락 시험 및 작업 v2
모든 시험은 격리된 임시 HOME·HERMES_HOME과 합성 데이터로 수행하고 종료 시 trap으로 정리한다. 실제 키체인·트랙패드·호스트 Hermes를 시험에 쓰지 않는다. 로그는 민감값을 제거하고 후보별 명령, 종료 코드, 커밋 또는 트리와 함께 기록한다. 현재 모두 미실행이다.
- R1/AC1/T1 통합 담당이 각 후보에서 git merge-base --is-ancestor, git rev-list --no-merges, git diff --check와 충돌 표식 검사를 수행한다. 설치 기준 원본 집합 13/17건 포함, 공개 사진 이력 0건을 확인한다. 검사기 자체 시험과 커밋 전 bash scripts/check-private.sh 및 공개 승인 전 --history가 모두 0이어야 한다.
- T1에서 PUBLIC과 LOCAL을 각 후보의 전체 해시로 고정한다. `git rev-list --no-merges 2817836..321fa4c 9276cda`의 13건 각각은 두 후보에서 조상 검사 종료 0이어야 한다. `for c in e158ddc f2bd300 f4c8e68 0d95d77; do git merge-base --is-ancestor "$c" "$PUBLIC" && exit 1 || test "$?" -eq 1 || exit 1; git merge-base --is-ancestor "$c" "$LOCAL" || exit 1; done`을 별도 셸에서 실행한다. 공개 후보에 사진 라우트·예시와 개인 파일이 섞이지 않았는지 변경 내용도 대조한다.
- R2/AC2/T2 APP, CORE, PLUGIN이 각 병합 단계에서 동시에 담당 영역을 해결한다. 아래 명령은 양쪽 후보에서 개별 실행하고 하나라도 실패하거나 필수 검사가 빠지면 전부 통과로 기록하지 않는다.

```sh
swift test --package-path apps/macos/HejoCore
swift test --package-path apps/macos/HejoApp
(cd plugin && uv run --frozen pytest)
python3 -I scripts/check-examples.py
python3 -I scripts/finance/test-shortcuts.py
python3 -I -m unittest discover -s scripts/studio/isolation -p 'test_*.py'
bash scripts/check-private.sh --self-test
bash scripts/package/publish-app.sh --self-test
bash scripts/package/make-signing-identity.sh --self-test
bash scripts/hermes/test-install.sh
bash scripts/hermes/test-service-race.sh
bash scripts/hermes/test-check-compat.sh
bash scripts/hermes/check-projects-db.sh --self-test
bash scripts/hermes/customer-channel.sh --self-test
bash scripts/hermes/gate-read.sh --self-test
bash scripts/hermes/health.sh --self-test
bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2 --report "$HOME/compat-report.txt"
bash scripts/ui-smoke/run.sh --list
```

- 호환 검사는 공식 임시 복제본·가상 환경·가짜 모델과 임의 루프백 포트만 사용하고 외부 호출을 기록한다. UI의 `bash scripts/ui-smoke/run.sh --strict`는 run.sh의 start_dashboard가 Hermes를 직접 실행하므로 현 시험 규칙상 미실행으로 명시한다. --list는 항목 확인용이며 Swift UI 시험과 실제 AX 관측을 구분한다. 운영 배포 예외는 회귀시험 권한으로 확대하지 않는다.
- T2 기대값은 포함된 계약과 원본 시험이다. 동일 거래 재입력 시 중복 기장 없음, 금융 분석 로컬 제한, 채팅 변경과 예약 중복 실행 방지, 첨부·모델 선택·키보드 회귀 없음, 로컬 사진 성공·404·버전 갱신을 확인한다. 기본 Swift 시험 실패는 직렬·개별 재현과 기준본 비교로 조사하며 재시도만으로 통과 처리하지 않는다.
- R3/AC3/T3-A 통합 담당이 17개 LOCAL에서 scripts/package/make-zip.sh로 고정 서명 ZIP을 만든다. 운영 서명은 시험과 분리한다. codesign --verify --deep --strict, 기존 서명자와 일치, HejoBuildCommit과 LOCAL 일치, 설치본 202612140247 및 직전 설치·게시 번호보다 큰지 확인한다. 격리 환경에서 bash scripts/package/publish-app.sh --home "$HERMES_HOME" --zip "$ZIP"으로 예행하고 ZIP SHA-256과 latest.json을 대조한다.
- T3-B 설계의 백업 후 git archive "$LOCAL" plugin 결과를 준비해 운영 plugins/hejo_app을 교체한다. 파일과 .installed-commit을 대조하고 bash scripts/hermes/service.sh restart 후 서비스 상태, 인증 유지, 허용된 인증 수단으로 /api/plugins/hejo_app/health의 hermes.status가 ok인지 확인한다. 비밀값을 기록하지 않는다. 실패하면 설계의 복구 절차를 따른다.
- T3-C 동일 ZIP의 앱을 이 Mac에 교체하고 서명·빌드·커밋을 다시 대조한다. 승인된 운영 홈을 명시해 bash scripts/package/publish-app.sh --home "$HERMES_HOME" --zip "$ZIP"을 실행한다. 강제 옵션은 금지한다. 게시된 메타데이터·ZIP 해시와 인증된 /api/plugins/hejo_app/app/release 응답을 대조한다.
- T3-D 배포 전 두 후보에서 swift test --package-path apps/macos/HejoApp --filter AppUpdaterTests로 낮은 빌드의 수동 확인·다운로드·설치, 준비본 재확인·교체, 동률과 구버전 거절, 미전송 작업 보호를 검증한다. 설정의 업데이트 확인 후 지금 업데이트 순서를 안내한다. 대역 시험과 실제 서버 응답을 구분하고 다른 Mac의 실설치를 추정하지 않는다.
