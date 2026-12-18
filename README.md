# HEJO.

HEJO.(헤조)는 이미 설치된 Hermes Agent에 연결해, 사용자가 프로젝트에 배치한 직원(에이전트)에게 지시하고 답을 받는 macOS 앱이다. 화면은 공항 터미널에 빗댄다: 프로젝트는 게이트, 주제(대화 하나)는 출발편, 직원의 일이 끝나면 비행기가 이륙한다.

**v1 범위**

- 터미널 UI 앱(Swift, macOS): 프로젝트(직원 1~다수) → 주제 → 채팅을 첫 화면 하나에 보여 준다.
- Hermes 플러그인 `hejo_app`(Python): 프로젝트·주제·메시지 저장, 받는 직원 결정, 허락·질문 대기, 이벤트 스트림, 직원 고용을 맡는다.
- 펫: 화면 구석의 캐릭터. 허락·질문·답장을 말풍선으로 알리고, 누르면 터미널 창 전체가 펼쳐진다.

v1에서 하지 않는 것: iOS, 앱스토어 서명·공증, 음성, AI 라우팅. 실제 Hermes 실행은 업데이트 전 호환 검사기만 내려받은 복제본·임시 홈에서 한다.

## HEJO Vault

로그인 후 메뉴 막대의 **HEJO Vault…** 또는 헤드 대화의 **HEJO Vault 열기**에서 직원을 선택한다. 각 직원의 **목록 조회**를 확인하면 그 직원의 활성 출처를 읽는다. 이때 Hermes가 Chrome·Brave의 실제 프로필을 실행하거나 다른 출처 플러그인을 호출할 수 있다. **전체 보기**에는 이 창에서 직접 조회한 직원만 나온다. 즐겨찾기는 창을 닫으면 사라진다.

- 로그인·카드·주소를 로컬 금고에 추가하거나 수정·삭제할 수 있다. 저장 결과는 다시 조회해 확인한다. 비밀번호는 채팅에 입력하지 않는다.
- **보안과 복구**에서 1Password·Bitwarden의 설치 및 잠금 상태를 확인한다. 외부 항목은 읽기 전용이다. 잠금을 풀면 해당 직원 프로필의 다른 세션도 접근할 수 있다. 창을 닫기 전에 필요하면 **잠그기**를 누른다.
- 설정이나 잠금을 변경하면 앱이 관리자 상태를 다시 조회한다. 결과가 다르거나 응답이 끊기면 **출처 다시 확인**으로 현재 상태를 확인한다. 사용을 꺼도 잠금이 풀려 있을 수 있다. 출처 확인만으로 금고 항목을 다시 읽거나 키 복구 여부를 판정하지 않는다.
- 화면이나 Mac이 잠자기에 들거나 사용자 세션이 비활성화되면 금고 창을 닫고 표시 정보를 지운다. 창을 닫아도 이미 시작된 서버 작업은 계속될 수 있고 외부 관리자의 잠금 상태는 그대로다.
- HEJO의 직접 작업만 지원한다. 헤드 대리 승인과 Ego Lite 자동 입력은 차단돼 있다. Hermes 자체 도구는 HEJO 승인 없이 로그인 정보를 조회하거나 입력할 수 있다. HEJO는 잃어버린 키를 재생성하거나 삭제한 항목을 복원하지 않는다.

Hermes v1.0.2와 v1.0.6에서 지원한다. HEJO 앱과 플러그인을 함께 업데이트한다. Hermes를 업데이트할 때는 금고 창을 닫고 모든 직원 게이트웨이와 웹앱을 같은 버전으로 재시작한 뒤 다시 조회한다. 서로 다른 버전이 섞인 환경은 지원하지 않는다. v1.0.6에서 조회 후 다른 곳에서 수정한 항목은 덮어쓰지 않는다. 충돌 안내가 나오면 목록을 다시 조회하고 변경 내용을 확인한 뒤 편집한다. 삭제와 v1.0.2 수정에는 충돌 보호가 없다. HTTPS 또는 직접 루프백 연결에서만 사용한다. 실제 관리자 계정 검증은 별도다. 격리 시험은 macOS에서 `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --vault`로 실행한다.

## 요구 사항

- Hermes Agent 공식 정식 릴리스 **`v1.0.2` 이상**(수정본에 기대지 않는다). 플러그인은 Hermes의 문서화된 공개 표면만 쓴다(목록 원본 `plugin/hejo_app/hermes_surface.json`, 계약 [1.7절](docs/api-contract.md)).
- Hermes에서 비밀번호 로그인(게이트 모드)을 켠다. 앱은 그 방식으로만 접속한다.
- Hermes를 올리기 전에는 후보 버전으로 `bash scripts/hermes/check-compat.sh --hermes-ref <정식 태그>`를 돌려 통과를 확인한다(절차는 [scripts/hermes/README.md](scripts/hermes/README.md)). 설치 뒤에는 플러그인 `GET /health`의 `hermes.status`가 `ok`인지 본다.

## 구조 개요

```
apps/macos/HejoCore/   앱 모델·Hermes 감지·인증·HTTP·SSE·페이지 로더 (UI 없음)
apps/macos/HejoApp/    터미널 화면·창·펫 (SwiftUI·AppKit)
plugin/                Hermes 플러그인 hejo_app (Python, uv + pytest)
scripts/               개인정보 검사, 계약 예시 정합 검사, Hermes 업데이트 전 호환 검사(scripts/hermes/)
docs/                  구조·계약 문서와 계약 예시
design-drafts/         확정 시안(hejo-mockup-v23.html)
```

## 문서

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): 전역 구조, 공용/개인 칸 경계, 설치·갱신·제거 때 보존 책임.
- [docs/api-contract.md](docs/api-contract.md): Hermes 공개 표면 사용 범위와 `hejo_app` HTTP·이벤트·페이지 계약. 원본은 이 문서 하나다.
- [docs/api-examples/](docs/api-examples/): 계약의 요청·응답·오류·이벤트 예시. 플러그인과 앱 시험이 같은 파일을 읽는다.
- [AGENTS.md](AGENTS.md): 이 저장소에서 작업하는 에이전트와 기여자를 위한 규칙.

## 개인정보

이 저장소는 공개된다. 개인 경로, 계정, 키, 사설 주소를 코드·문서·기록에 두지 않는다. 검사는 `bash scripts/check-private.sh`로 한다(자세한 방법은 ARCHITECTURE의 경계 절).

## 라이선스

All rights reserved. 이 저장소의 코드·문서·그림은 공개되어 있지만 저작권자의 허락 없이 사용·복제·수정·배포할 수 없다. 펫 그림은 `Resources/Pet/LICENSE`를 따른다.
