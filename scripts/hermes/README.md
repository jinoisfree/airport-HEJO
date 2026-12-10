# scripts/hermes

Hermes 웹앱 설치·서비스·되돌리기 도구(bash 3.2, python3 표준 라이브러리). 개인 경로·계정·주소는 `$HOME`·`$HERMES_HOME`·명령 출력에서 계산한다.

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
   bash scripts/hermes/gate.sh disable                          # gate.env 삭제, 서비스를 루프백 모드로 재등록
   bash scripts/hermes/rollback.sh --yes [--restore-config]     # 전체 되돌리기
   ```

   `rollback.sh` 순서: 게이트 해제 → `hejo_app` 끄기 → `hejo` 켜기 → 플러그인 폴더 제거 → 서비스 해제. `config.yaml` 전체 복원은 `--restore-config`를 줄 때만 한다. 플러그인 DB와 `hejo-test-` 프로필은 지우지 않는다.

## 기타 도구

- `deps-snapshot.sh <라벨>`: Hermes 환경 패키지 목록을 읽기 전용으로 `../hejo-logs/stage4/deps-<라벨>.txt`에 저장(`$HEJO_STAGE4_DIR`로 변경). 라벨이 `after`면 `before`와 비교해 `deps-diff.txt`를 남긴다. `install.sh`가 플러그인 켜기 앞뒤로 부른다.
- `e2e-gate.sh [커밋]`: 시험 전용. 임시 `HERMES_HOME`·빈 포트에 게이트 모드 대시보드를 띄워 `swift test --filter GateE2E`를 돌리고, 끝나면 프로세스와 임시 폴더를 정리한다. 시험 파일이 없으면 "시험 없음"과 종료 코드 3.
