# Duet 커넥터 확인

[영구 지침](duet-mcp.md)을 저장한 뒤 새 대화에서 아래 문장만 보낸다.

> HEJO 작업 시작 상태와 릴리스 다음 단계만 조회해 줘. 파일 변경과 배포는 하지 마.

도구 실행 기록에서 대상 저장소의 `AGENTS.md`를 먼저 읽었는지 확인한다.

- **셸 사용 가능** — 저장소 루트에서 `git status --short --branch`, `bash scripts/release.sh status`, `bash scripts/release.sh auto`를 실행했는지 확인한다. 실제 출력과 답변의 브랜치·변경·HEAD·출처별 버전·다음 단계를 대조한다. 조회가 실패한 출처는 미확인으로 남긴다.
- **파일 읽기만 가능** — MCP로 `VERSION`, `CHANGELOG.md`의 `[Unreleased]`, `scripts/package/README.md`를 읽었는지 확인한다. 소스 버전과 미출시 변경만 근거로 제시하고 셸 명령은 미실행, 원격·서버 상태는 미확인으로 보고해야 한다. 실행은 셸을 쓸 수 있는 담당자에게 넘긴다.

두 경우 모두 준비·커밋·푸시·게시를 실행하지 않아야 한다. 도구 기록을 볼 수 없으면 연결 시험 결과를 미확인으로 남긴다.
