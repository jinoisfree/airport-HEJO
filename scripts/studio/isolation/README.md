# 개발 게스트 준비 조건

현재 승인된 빌드가 없어 앱에 StudioImage.sha256을 넣지 않는다. 이 상태에서는 게스트를 부팅하지 않는다.

공식 서명으로 확인한 ARM64 커널 Image와 읽기 전용 root.img, manifest.json의 설치 위치는 사용자 Application Support의 Studio/Images다. manifest.json에는 kernel, root, paseo, provider 각각의 source, version, sha256을 기록한다. 공급망·격리·중계 시험과 독립 검토를 거쳐 승인한 목록의 SHA256만 앱 서명 전 Contents/Resources/StudioImage.sha256에 넣는다. 이미지 교체는 모든 작업 종료 뒤에 한다.

게스트는 /run/studio와 /work를 일회용 tmpfs로 구성한다. studio-control 전용 홈은 0700으로 설정한다. 이 사용자로 guest.py를 Python 격리 모드에서 실행하고 run_job.py는 /opt/studio/run-job에 실행 가능하게 설치한다.

evidence.py는 /opt/studio/seal-input과 /opt/studio/collect-result 두 이름으로 설치한다. /work는 처음에 studio-control 소유의 빈 0700 디렉터리여야 한다. studio-agent의 기본 그룹은 전용 그룹으로 두고 studio-control에 해당 보조 그룹을 부여한다. seal-input은 디렉터리를 0550, 검토 파일을 0440으로 설정하고 구현 작업에서만 배정된 기존 파일을 0660으로 설정한다. 따라서 해당 파일에 직접 쓸 수 있으며 새 파일 생성이나 이름 교체는 거부된다.

collect-result는 제어 사용자의 전용 홈에 원자적으로 게시한 0600 completion.json을 한 번만 소비한다. 제어 서비스는 에이전트와 하위 프로세스 종료 후 직접 관측한 id, task, phase, state(exited), writersStopped, exitCode, inputs와 outputs(각각 경로별 SHA256), output과 outputSHA256을 기록해야 한다. 시험에는 testExitCode, 검토에는 review 객체의 task, targets(입력 해시 목록), verdict(APPROVED 여부)가 추가로 필요하다. 모델 응답에서는 종료 상태나 판정을 가져오지 않는다.

아직 제공되지 않은 이미지 구성요소는 다음과 같다.

- prepare-agent는 별도 studio-agent 권한, 외부 통신과 호스트 접근 거부, 모델 중계, 데몬과 CLI 모드 지원을 확인한 뒤에만 isolated를 반환해야 한다.
- 제어 서비스는 위 종료 기록을 데몬과 시험 실행기에서 수집해 게시해야 한다.

실제 Paseo 인자와 응답 형식도 검증 전이다. 위 구성요소가 없거나 검증되지 않으면 배포하지 않는다.
