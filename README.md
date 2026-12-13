# HEJO.

HEJO.(헤조)는 이미 설치된 Hermes Agent에 연결해, 사용자가 프로젝트에 배치한 직원(에이전트)에게 지시하고 답을 받는 macOS 앱이다. 화면은 공항 터미널에 빗댄다: 프로젝트는 게이트, 주제(대화 하나)는 출발편, 직원의 일이 끝나면 비행기가 이륙한다.

**v1 범위**

- 터미널 UI 앱(Swift, macOS): 프로젝트(직원 1~다수) → 주제 → 채팅을 첫 화면 하나에 보여 준다.
- Hermes 플러그인 `hejo_app`(Python): 프로젝트·주제·메시지 저장, 받는 직원 결정, 허락·질문 대기, 이벤트 스트림, 직원 고용을 맡는다.
- 펫: 화면 구석의 캐릭터. 허락·질문·답장을 말풍선으로 알리고, 누르면 터미널 창 전체가 펼쳐진다.

v1에서 하지 않는 것: iOS, 앱스토어 서명·공증, 음성, AI 라우팅. 실제 Hermes 실행은 업데이트 전 호환 검사기만 내려받은 복제본·임시 홈에서 한다.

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
