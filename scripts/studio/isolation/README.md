# 개발 게스트 준비 조건

현재 승인된 빌드가 없어 앱에 StudioImage.sha256을 넣지 않는다. 이 상태에서는 게스트를 부팅하지 않는다.

공식 서명으로 확인한 ARM64 커널 Image와 읽기 전용 root.img, manifest.json의 설치 위치는 사용자 Application Support의 Studio/Images다. manifest.json에는 kernel, root, paseo, provider 각각의 source, version, sha256을 기록한다. 공급망·격리·중계 시험과 독립 검토를 거쳐 승인한 목록의 SHA256만 앱 서명 전 Contents/Resources/StudioImage.sha256에 넣는다. 이미지 교체는 모든 작업 종료 뒤에 한다.

게스트는 /run/studio와 /work를 일회용 tmpfs로 구성한다. studio-control 전용 홈은 0700으로 설정한다. 이 사용자로 guest.py를 Python 격리 모드에서 실행하고 run_job.py는 /opt/studio/run-job에 실행 가능하게 설치한다.

evidence.py는 /opt/studio 아래 prepare-agent, seal-input, complete-agent, collect-result 네 이름으로 설치한다. /work는 처음에 studio-control 소유의 빈 0700 디렉터리여야 한다. studio-agent의 기본 그룹은 전용 그룹으로 두고 studio-control에 해당 보조 그룹을 부여한다. seal-input은 디렉터리를 0550, 검토 파일을 0440으로 설정하고 구현 작업에서만 배정된 기존 파일을 0660으로 설정한다. 따라서 해당 파일에 직접 쓸 수 있으며 새 파일 생성이나 이름 교체는 거부된다.

collect-result는 제어 사용자의 전용 홈에 원자적으로 게시한 0600 completion.json을 한 번만 소비한다. 제어 서비스는 에이전트와 하위 프로세스 종료 후 직접 관측한 id, task, phase, state(exited), writersStopped, exitCode, inputs와 outputs(각각 경로별 SHA256), output과 outputSHA256을 기록해야 한다. 시험에는 testExitCode, 검토에는 review 객체의 task, targets(입력 해시 목록), verdict(APPROVED 여부)가 추가로 필요하다. 모델 응답에서는 종료 상태나 판정을 가져오지 않는다.

## 준비와 종료 관측

prepare-agent는 게스트에서만 paseo run --help와 paseo send --help를 실행해 --thinking, --prompt-file 등 필수 옵션을 확인한다. CLI와 관측 프로그램은 읽기 전용 이미지의 root 소유 일반 실행 파일이어야 한다. 모델·추론·모드는 요청한 조합이 실제 제공자에서 확인된 경우에만 허용한다. 시험·검토·계획은 read-only로 제한한다.

관측 연결은 게스트 내부의 /run/studio/observer.sock(0600)만 사용한다. Linux SO_PEERCRED로 studio-control 사용자와 기본 그룹을 확인하고 프로세스 실행 파일을 /opt/studio/studio-observer와 대조한 뒤 요청한다. 메시지는 4바이트 빅엔디언 길이와 UTF-8 JSON으로 구성한다. 응답에는 action, request 원문과 다음 observations가 필요하다.

- probe 요청은 준비 질문 전체다. 응답은 에이전트 uid와 gid, capability 배열(모델·추론·모드 순), daemonReady, relayReady, noPrivilege, networkDenied, hostDenied, remoteWriteDenied, controllerDenied, workConfined 관측값을 담는다. 모든 검사가 통과해야 prepared.json을 쓴다.
- wait 요청은 probe, task, inputs를 담는다. 응답은 uid, state, exitCode, outputs, output을 담는다. 시험은 test에 task, targets, exitCode를, 검토는 review에 task, targets, verdict를 포함한다. complete-agent는 종료 관측값과 직접 읽은 파일·해시를 비교하고 cgroup v2의 /sys/fs/cgroup/studio-agent가 비었는지 확인한 뒤 completion.json을 생성한다.

## 미검증 조건

실제 Paseo 데몬·제공자·시험 실행기의 독립 관측을 제공하는 studio-observer 바이너리와 모델 중계는 아직 없다. CLI의 실제 응답 형식, 사용자 분리와 cgroup 배치도 실증 전이다. 이 상태에서는 준비를 거부한다. 대역 시험의 관측값을 운영에 사용하거나 이미지 배포 근거로 사용하지 않는다.
