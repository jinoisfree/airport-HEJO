# 직원별 CLI 상태 확인

서버 소유자가 직원의 동의를 받은 뒤 해당 직원의 전용 실행 환경에서 한 관리자씩 확인한다. 이 도구는 Apple Silicon Mac의 기본 Homebrew 설치 경로를 사용한다. 먼저 공식 배포본과 설치 경로를 확인한다.

직원 전용 환경이 이미 아래 조건을 만족할 때만 실행한다. 검사를 통과하려고 새 빈 설정 폴더를 만들거나 공용 계정 설정을 복사하지 않는다.

- 실제 직원의 `HERMES_HOME` 끝 두 경로가 `profiles/직원명`이어야 한다.
- 해당 직원이 사용하는 `OP_CONFIG_DIR`은 `$HERMES_HOME/onepassword`, `BITWARDENCLI_APPDATA_DIR`은 `$HERMES_HOME/bitwarden`의 실제 절대 경로여야 한다. 선택한 관리자만 검사한다. 직원 폴더와 설정 폴더는 실행 사용자 소유이며 다른 사용자 권한이 없어야 한다. 다른 직원 설정과 공유하거나 링크하지 않는다.

예시에서 atlas를 해당 직원명으로 바꾼다.

    python3 -I scripts/vault/managers/check_manager.py atlas onepassword
    python3 -I scripts/vault/managers/check_manager.py atlas bitwarden

1. 인증 전에 선택한 직원과 관리자에 해당하는 명령을 한 번 실행한다.
2. 인증이 필요하면 소유자가 공식 화면에서 직접 인증하고 같은 직원 환경에서 같은 명령을 다시 실행한다. 아래 사용자 ID 대조도 진행한다. 잠금 또는 만료 이후에는 처음부터 다시 확인한다.
3. HEJO에서 직원명을 대조하고 해당 관리자의 ‘인증 후 잠금 상태 확인’을 누른다. 앱은 계정 정보를 받지 않는다. 직원의 이전 목록을 비우고 두 관리자의 Hermes 상태를 다시 읽는다. CLI 상태와 다르면 직원 설정과 세션부터 점검한다.
4. 보관함에서 별도 동의 후 목록을 다시 조회한다. 실패하거나 항목이 없으면 계정 연결을 확인할 수 없다.

## 사용자 ID 대조

소유자가 서버 로컬 터미널에서 선택한 관리자 명령 하나만 실행한다.

    python3 -I scripts/vault/managers/check_manager.py atlas onepassword --verify-owner
    python3 -I scripts/vault/managers/check_manager.py atlas bitwarden --verify-owner

숨김 입력 안내가 뜨면 해당 직원에게 배정한 계정에서 미리 독립적으로 확인한 사용자 ID를 정확히 입력한다. [1Password CLI](https://developer.1password.com/docs/cli/reference/commands/whoami/)는 `user_uuid`를 사용한다. 조직의 `account_uuid`와 구분한다. [Bitwarden CLI](https://bitwarden.com/help/cli/#status)는 `userId`를 사용한다. ID를 알 수 없으면 중단한다. 현재 검사 대상에서 막 읽은 값을 그대로 넣으면 잘못된 계정을 구별할 수 없다.

명령 인자·환경 변수·채팅·앱에 ID를 넣지 않는다. 도구는 입력한 ID를 CLI에 전달하거나 출력·저장하지 않는다. 비밀번호와 세션 토큰은 입력하지 않는다. 표준 입출력과 오류 출력은 실행 사용자 소유의 같은 전경 터미널이어야 한다. SSH 환경 표시가 있으면 중단한다. 환경 표시가 제거된 원격 세션이나 터미널 녹화는 감지할 수 없으므로 직접 관리하는 로컬 터미널에서만 실행한다.

## 결과

| 출력 | 의미와 조치 |
| --- | --- |
| invalid_selection | 직원·전용 설정 경로·권한 확인 필요. CLI 호출 없음 |
| missing | 설치 경로와 실행 환경 확인 필요 |
| unknown | 오류·시간 초과·예상 밖 응답. 인증 여부 확인 불가 |
| no_account | 1Password CLI에서 계정을 찾지 못함 |
| unauthenticated | Bitwarden CLI가 미인증을 보고함 |
| locked / unlocked | Bitwarden CLI가 보고한 잠금 상태 |
| cli_identity | 1Password CLI가 현재 사용자 계정 정보를 반환함 |
| owner_match | 선택한 CLI의 사용자 ID 일치. 잠긴 Bitwarden에서도 일치할 수 있음 |
| owner_mismatch | 사용자 ID 불일치. 목록 조회를 중단하고 직원 설정과 계정 확인 필요 |
| tty_required | 로컬 터미널 조건 미충족. CLI 호출 없음 |
| input_failed | 숨김 입력 실패·취소 또는 사용자 ID 형식 오류. CLI 호출 없음 |

기본 명령에서 종료 코드 0은 상태 판독 성공을 뜻한다. `--verify-owner`에서는 `owner_match`만 종료 코드 0이다. 다른 결과라면 계정을 확인할 때까지 목록을 조회하지 않는다. ID 일치만으로 로그인 세션의 유효성이나 Hermes의 실제 항목 접근 권한을 확인할 수 없다.

실행할 때마다 `op whoami` 또는 `bw status`를 최대 한 번 호출하며 CLI가 설정 파일을 초기화할 수 있다. 공용 데스크톱 연동과 셸의 세션 토큰을 전달하지 않으므로 기존 세션과 결과가 다를 수 있다.
