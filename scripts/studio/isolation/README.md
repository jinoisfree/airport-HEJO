# 개발 게스트 준비 조건

현재 승인된 빌드가 없어 앱에 StudioImage.sha256을 넣지 않는다. 이 상태에서는 게스트를 부팅하지 않는다.

공식 서명으로 확인한 ARM64 커널 Image와 읽기 전용 root.img, manifest.json의 설치 위치는 사용자 Application Support의 Studio/Images다. manifest.json에는 kernel, root, paseo, provider 각각의 source, version, sha256을 기록한다. 공급망·격리·중계 시험과 독립 검토를 거쳐 승인한 목록의 SHA256만 앱 서명 전 Contents/Resources/StudioImage.sha256에 넣는다. 이미지 교체는 모든 작업 종료 뒤에 한다.

게스트는 /run/studio와 /work를 일회용 tmpfs로 구성한다. studio-control 전용 홈은 0700으로 설정한다. 이 사용자로 guest.py를 Python 격리 모드에서 실행하고 run_job.py는 /opt/studio/run-job에 실행 가능하게 설치한다.

개발 요청의 assignment는 담당 교체 시 바뀌는 불투명 UUID다. 준비 질문, 준비 응답, 작업, 결과에서 같은 값을 확인한다. 첨부가 있으면 attachments에 input-1.txt부터 순서대로 최대 20개의 UTF-8 텍스트를 Base64로 담는다. 디코딩한 크기는 각각 64 KiB, 합계 256 KiB까지 허용한다. 첨부는 제어 사용자의 임시 요청 파일에서만 전달하고 /work에 풀지 않는다. 준비 질문과 작업이 일치하지 않거나 첨부 하나라도 검사에 실패하면 에이전트를 시작하지 않는다.

evidence.py는 /opt/studio 아래 prepare-agent, seal-input, complete-agent, collect-result 네 이름으로 설치한다. /work는 처음에 studio-control 소유의 빈 0700 디렉터리여야 한다. studio-agent의 기본 그룹은 전용 그룹으로 두고 studio-control에 해당 보조 그룹을 부여한다. seal-input은 디렉터리를 0550, 검토 파일을 0440으로 설정하고 구현 작업에서만 배정된 기존 파일을 0660으로 설정한다. 따라서 해당 파일에 직접 쓸 수 있으며 새 파일 생성이나 이름 교체는 거부된다.

collect-result는 제어 사용자의 전용 홈에 원자적으로 게시한 0600 completion.json을 한 번만 소비한다. 제어 서비스는 에이전트와 하위 프로세스 종료 후 직접 관측한 id, task, phase, state(exited), writersStopped, exitCode, inputs와 outputs(각각 경로별 SHA256), output과 outputSHA256을 기록해야 한다. 시험에는 testExitCode, 검토에는 review 객체의 task, targets(입력 해시 목록), verdict(APPROVED 여부)가 추가로 필요하다. 모델 응답에서는 종료 상태나 판정을 가져오지 않는다.

## 준비와 종료 관측

prepare-agent는 게스트에서만 paseo run --help와 paseo send --help를 실행해 --thinking, --prompt-file 등 필수 옵션을 확인한다. CLI와 관측 프로그램은 읽기 전용 이미지의 root 소유 일반 실행 파일이어야 한다. 모델·추론·모드는 요청한 조합이 실제 제공자에서 확인된 경우에만 허용한다. 시험·검토·계획은 read-only로 제한한다.

관측 연결은 게스트 내부의 /run/studio/observer.sock(0600)만 사용한다. Linux SO_PEERCRED로 studio-control 사용자와 기본 그룹을 확인하고 프로세스 실행 파일을 /opt/studio/studio-observer와 대조한 뒤 요청한다. 메시지는 4바이트 빅엔디언 길이와 UTF-8 JSON으로 구성한다. 응답에는 action, request 원문과 다음 observations가 필요하다.

- probe 요청은 준비 질문 전체다. 응답은 에이전트 uid와 gid, capability 배열(모델·추론·모드 순), daemonReady, relayReady, noPrivilege, networkDenied, hostDenied, remoteWriteDenied, controllerDenied, workConfined 관측값을 담는다. 모든 검사가 통과해야 prepared.json을 쓴다.
- wait 요청은 probe, task, inputs를 담는다. 응답은 uid, state, exitCode, outputs, output을 담는다. 시험은 test에 task, targets, exitCode를, 검토는 review에 task, targets, verdict를 포함한다. complete-agent는 종료 관측값과 직접 읽은 파일·해시를 비교하고 cgroup v2의 /sys/fs/cgroup/studio-agent가 비었는지 확인한 뒤 completion.json을 생성한다.

## 미검증 조건

실제 Paseo 데몬·제공자·시험 실행기의 독립 관측을 제공하는 studio-observer 바이너리와 모델 중계는 아직 없다. CLI의 실제 응답 형식, 사용자 분리와 cgroup 배치도 실증 전이다. 이 상태에서는 준비를 거부한다. 대역 시험의 관측값을 운영에 사용하거나 이미지 배포 근거로 사용하지 않는다.

## 도구 전용 게스트

개발 VM은 포트 4050에서 단계와 모델을 협상한다. 도구 VM은 별도의 읽기 전용 이미지와 포트 4051을 사용한다. 도구 이미지에는 Paseo·제공자 CLI·모델 중계를 넣지 않는다. 도구에 계정이나 의존성이 필요하면 호출을 거부한다.

관리자가 공급할 위치는 /private/var/db/hejo-studio/ToolImages다. 상위 디렉터리까지 루트 소유로 제한하고 그룹과 기타 사용자의 쓰기를 금지한다. Image, root.img, manifest.json은 루트 소유의 쓰기 금지 단일 링크 일반 파일이다. 목록에는 purpose 값 tool-v1과 kernel, root, observer의 출처·버전·SHA256을 기록한다. 승인한 목록의 SHA256만 서명 전 앱의 Contents/Resources/StudioToolImage.sha256에 넣는다. 관측기와 도구 게스트 처리기는 검증된 루트 이미지에 포함해야 한다.

각 프레임은 4바이트 빅엔디언 길이와 키 정렬·공백 없는 UTF-8 JSON으로 구성한다. tool-probe와 tool-ready에서는 작업 UUID, 커밋, 설치본 SHA256만 대조한다. 이후 tool-v1 요청에 파일 묶음과 입력을 추가한다. 요청은 2 MiB, 파일 묶음은 1 MiB, 입력은 8192자로 제한한다. 응답은 512 KiB, 출력은 UTF-8 65536바이트까지 허용한다. 종료 코드 0, 쓰기 프로세스 종료, 작업 식별값과 출력 해시를 대조한 뒤 VM 정지에 성공해야 결과를 반환한다.

tool_guest.serve는 신뢰 관측기가 격리를 확인해야 준비 응답을 보낸다. 실제 관측기는 전용 계정과 임시 작업 공간, 네트워크·호스트 접근 금지, 실행 대상과 자원 제한을 확인하고 하위 프로세스까지 종료를 직접 관측해야 한다. 현재 운영 관측기와 인증된 실행 전송은 공급되지 않았다. 개발용 헬퍼 표준 입력으로 도구를 실행할 수 없다.

## 도구 실행 중계

서버 시작 주체가 Python과 도구 헬퍼의 감사 토큰·코드 해시를 각각 고정하고, 양쪽에 같은 실행 세션 디렉터리와 신뢰 유지 검사를 제공해야 한다. 동의용 trust.v1은 도구 헬퍼 신원을 포함하지 않는다. 운영 시작 경로가 도구 헬퍼를 자동 등록하거나 실행하지 않는다.

Swift의 StudioToolRelay.serveOnce는 전용 IPC/tool.sock에서 연결 한 건만 받는다. 세션과 IPC 디렉터리는 사용자 소유 0700, 소켓은 0600이다. Python의 tool_packages는 연결한 상대가 지정된 헬퍼인지 확인한다. Swift는 상대가 지정된 Python인지 확인한 뒤 HEJOTO01을 보낸다. Python은 준비 신호와 상대 신원을 확인한 뒤에만 길이와 요청을 보낸다. 준비 제한은 3초, Python의 결과 수신 제한은 100초다.

헬퍼는 VM 시작 전, 게스트 준비 확인 후 파일 전송 직전, 결과 반환 전에 신뢰 기준과 연결 상대를 다시 확인한다. Python은 응답을 수신한 뒤 열린 소켓 상대를 재검증하고 수신 확인 바이트 1을 보낸다. 수신 확인은 실행 성공이나 사용자 승인을 뜻하지 않는다. 최종 결과는 패키지 검증과 프로필 권한 재확인을 통과해야 한다. 연결이 끊기면 재시도하지 않는다.
