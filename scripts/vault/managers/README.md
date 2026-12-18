# 직원별 CLI 상태 확인

서버 소유자가 직원의 동의를 받은 뒤 해당 직원의 전용 실행 환경에서 한 관리자씩 확인한다. 이 도구는 Apple Silicon Mac의 기본 Homebrew 설치 경로를 사용한다. 먼저 공식 배포본과 설치 경로를 확인한다.

직원 전용 환경이 이미 아래 조건을 만족할 때만 실행한다. 검사를 통과하려고 새 빈 설정 폴더를 만들거나 공용 계정 설정을 복사하지 않는다.

- 실제 직원의 `HERMES_HOME` 끝 두 경로가 `profiles/직원명`이어야 한다.
- 해당 직원이 사용하는 `OP_CONFIG_DIR`은 `$HERMES_HOME/onepassword`, `BITWARDENCLI_APPDATA_DIR`은 `$HERMES_HOME/bitwarden`의 실제 절대 경로여야 한다. 선택한 관리자만 검사한다. 직원 폴더와 설정 폴더는 실행 사용자 소유이며 다른 사용자 권한이 없어야 한다. 다른 직원 설정과 공유하거나 링크하지 않는다.

예시에서 atlas를 해당 직원명으로 바꾼다.

    python3 -I scripts/vault/managers/check_manager.py atlas onepassword
    python3 -I scripts/vault/managers/check_manager.py atlas bitwarden

1. 인증 전에 선택한 직원과 관리자에 해당하는 명령을 한 번 실행한다.
2. 인증이 필요하면 소유자가 공식 화면에서 직접 인증하고 같은 직원 환경에서 같은 명령을 다시 실행한다. 잠금 또는 만료 이후에는 마지막 결과만 사용한다.
3. HEJO에서 직원명을 대조하고 해당 관리자의 ‘인증 후 잠금 상태 확인’을 누른다. 앱은 계정 정보를 받지 않는다. 직원의 이전 목록을 비우고 두 관리자의 Hermes 상태를 다시 읽는다. CLI 상태와 다르면 직원 설정과 세션부터 점검한다.
4. 보관함에서 별도 동의 후 목록을 다시 조회한다. 실패하거나 항목이 없으면 계정 연결을 확인할 수 없다.

| 출력 | 의미와 조치 |
| --- | --- |
| invalid_selection | 직원·전용 설정 경로·권한 확인 필요. CLI 호출 없음 |
| missing | 설치 경로와 실행 환경 확인 필요 |
| unknown | 오류·시간 초과·예상 밖 응답. 인증 여부 확인 불가 |
| no_account | 1Password CLI에서 계정을 찾지 못함 |
| unauthenticated | Bitwarden CLI가 미인증을 보고함 |
| locked / unlocked | Bitwarden CLI가 보고한 잠금 상태 |
| cli_identity | 1Password CLI가 현재 사용자 계정 정보를 반환함 |

종료 코드 0은 상태 판독 성공을 뜻한다. `op whoami` 또는 `bw status` 한 번만 호출하며 CLI가 설정 파일을 초기화할 수 있다. 공용 데스크톱 연동과 셸의 세션 토큰을 전달하지 않으므로 기존 세션과 결과가 다를 수 있다. 직원의 Hermes 연결과 실제 항목 접근 권한은 별개다. 인증이 필요하면 사용자가 해당 관리자의 공식 화면에서 직접 인증한다. 계정 정보와 비밀값은 도구나 채팅에 입력하지 않는다. HEJO에서 해당 직원의 ‘출처 다시 확인’ 후 목록 조회에 별도 동의한다.
