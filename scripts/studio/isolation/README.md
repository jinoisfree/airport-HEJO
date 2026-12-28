# 개발 게스트 이미지와 실행기 (development-v2)

개발 VM은 공식 서명으로 확인한 ARM64 커널과 읽기 전용 루트, 제한된 작업 실행기(executor), 독립 관측기(observer)만 담는다. 게스트 안에는 Paseo·제공자 CLI·모델 중계·자격 정보·호스트 데몬 접속 수단이 없다. 에이전트 세션은 호스트 쪽 단일 세션이고, 게스트는 호스트가 고정한 배정 안에서 파일 쓰기와 고정된 시험 명령만 수행한다.

|파일|역할|
|---|---|
|`image/build_image.py`|오프라인 제작기. 원료 검증 후 `Image`, `root.img`, `manifest.json` 생성. `--check-reproducible`|
|`image/apt_chain.py`|서명 apt 사슬 오프라인 검증(PRE01 검토 검사기와 같은 규칙, 구조화 결과 반환)|
|`image/verify_image.py`|이미지 폴더와 승인된 manifest 해시 대조. 앱 StudioVM과 같은 규칙 + 루트 내부 대조|
|`guest/init`|게스트 PID 1. 마운트·모듈·cgroup·장치 권한 설정 후 관측기와 실행기 시작|
|`guest/executor.py`|제어 채널 실행기(포트 4050)|
|`guest/observer.py`|독립 관측기(별도 계정·별도 채널)|
|`evidence.py`|호스트 쪽 준비 확인과 결과 증거 대조, 결과 1회 소비|
|`tool_guest.py`|도구 전용 게스트(tool-v1). 이 문서 끝 절 참고, 변경 없음|

이전 `guest.py`와 `run_job.py`는 삭제했다. 게스트 안 `paseo run/send`, CLI 도움말 검사, 모델 중계, prepare-agent 계열 명령은 모두 제거했다.

## 원료 준비와 오프라인 제작

두 단계로 나눈다. 저장소에는 원료·커널·이미지·키·내려받은 꾸러미를 넣지 않는다.

1. 준비(네트워크 사용, 제작기 밖). 운영자가 Debian 공식 저장소에서 `InRelease`, `main/binary-arm64/Packages.xz`, 필요한 `.deb`를 받고, 보관 키 지문을 서로 다른 두 경로(공식 키 게시 쪽과 키링 꾸러미)에서 대조해 고정 키만 담은 `pin.gpg`를 만든다. 고정 기준 JSON(`apt_chain.py` 머리말 형식: 지문, 아키텍처, Packages 경로, 선택적 InRelease 해시, 꾸러미 이름·버전·파일명·SHA256)은 제작에 참여하지 않는 검토자가 따로 확정한다. 꾸러미는 커널 `linux-image-*` 하나와 `busybox-static`, `python3.X-minimal`, `libpython3.X-minimal`, `libpython3.X-stdlib`, 그 공유 라이브러리다.
2. 제작(네트워크 없음). 입력 폴더에 `InRelease`, `Packages.xz`, `pin.gpg`, 고정 목록의 `.deb`만 둔다.

```
python3 -I -B scripts/studio/isolation/image/build_image.py \
  --inputs <입력 폴더> --baseline <기준.json> --check-reproducible --out <출력 폴더> --record <기록.json>
python3 -I -B scripts/studio/isolation/image/verify_image.py <출력 폴더> <manifest SHA256>
```

제작기는 표준 라이브러리만 쓰고 네트워크 코드가 없다(외부 프로그램은 `gpgv` 하나). 먼저 서명 사슬을 검증하고 하나라도 실패하면 `BUILD_REFUSED apt_chain <코드>`로 거절한다. 그다음 실제로 읽은 각 `.deb` 바이트의 해시를 다시 대조한다. 꾸러미는 디스크에 풀지 않고 메모리에서 cpio로 옮긴다.

- `Image`: 커널 꾸러미의 `boot/vmlinuz-*`에서 얻은 원시 arm64 이미지(0x38의 `ARMd`). 원시·gzip·EFI zboot(gzip)를 처리한다.
- `root.img`: gzip newc cpio. 항목은 경로순, uid/gid 0, mtime 0, gzip mtime 0. 파일 모드는 0644/0755, 디렉터리 0755로 고정하고 setuid·setgid·sticky와 그룹·기타 쓰기를 지운다. 내용은 검증된 꾸러미 파일(문서·시험·캐시 제외), 커널 꾸러미의 모듈 4개(`vsock`, `vmw_vsock_virtio_transport_common`, `vmw_vsock_virtio_transport`, `virtio-rng`; vermagic과 의존 순서 확인), 생성한 `etc/passwd`·`etc/group`, 이 폴더의 `guest/init`, `/opt/studio/executor.py`, `/opt/studio/observer.py`뿐이다.
- `manifest.json`: 키 정렬, 들여쓰기 1, 끝 줄바꿈. 세 출력은 0444.

`--check-reproducible`은 두 번 제작해 세 파일이 바이트 단위로 같지 않으면 실패한다. 기록 JSON에는 입력 해시, 커널 형식, 모듈 해시, 서명 키, 두 제작의 해시가 남는다. 실제 부팅 결과는 별도 실행 기록으로 남긴다.

## manifest 규격 (StudioVM과 동일)

```
{"purpose": "development-v2",
 "kernel":   {"source": "<커널 .deb 파일명>", "version": "<커널 릴리스>", "sha256": "<Image>"},
 "root":     {"source": "debian-apt:<InRelease SHA256>", "version": "<배포 버전>+studio-root.2", "sha256": "<root.img>"},
 "executor": {"source": "guest/executor.py", "version": "<VERSION>", "sha256": "<파일>"},
 "observer": {"source": "guest/observer.py", "version": "<VERSION>", "sha256": "<파일>"}}
```

`verify_image.py` 검사 순서와 거절 코드:

1. 폴더는 링크가 아니고 항목이 정확히 `Image`, `manifest.json`, `root.img`(`entries`). 각 파일은 링크가 아닌 단일 링크 일반 파일(`not_regular`)이고 쓰기 권한 비트가 없다(`writable`).
2. manifest 16384바이트 이하(`manifest_size`), 원본 바이트 SHA256이 승인 값과 같음(`manifest_hash`), 중복 키 없는 JSON 객체(`manifest_json`).
3. `purpose`가 없거나 `paseo`·`provider` 키가 있으면 구형·혼합 형식(`legacy_format`). `tool-v1`은 `tool_manifest`, 그 밖의 값은 `purpose`. 최상위 키는 정확히 다섯(`keys`).
4. 구성요소마다 키는 정확히 `source`, `version`, `sha256`(`component_keys`). 값은 문자열이고 source `[A-Za-z0-9][A-Za-z0-9._+~:/-]{0,255}`, version `[A-Za-z0-9][A-Za-z0-9._+~:-]{0,127}`, sha256 소문자 64자리 16진수(`component_value`).
5. `Image` 64바이트~256 MiB(`kernel_size`), 0x38에 `ARMd`(`kernel_magic`), 해시(`kernel_hash`). `root.img` 32바이트~512 MiB(`root_size`), gzip 머리(`root_magic`), 해시(`root_hash`).
6. 깊은 검사(기본, `--shallow`로 끔): cpio 항목 중복·절대경로·`..` 없음, 전부 root 소유, 특수 권한·그룹/기타 쓰기 없음, 실행 가능한 `init`, `/opt/studio/executor.py`·`observer.py` 해시가 manifest와 같음.

앱(StudioVM)은 1–5를 같은 순서로 적용하고, 개발 이미지에서 `paseo`·`provider` 경로를 없앤다. 깊은 검사는 제작·배포 검사에서 쓴다. tool-v1의 이미지·승인·포트(4051)는 바뀌지 않는다.

## 승인

제작기는 manifest SHA256을 출력할 뿐 승인하지 못한다. 공급망 검증, 재현 빌드 두 해시, 실제 부팅·격리 시험 결과를 구현에 참여하지 않은 검토자가 대조한 뒤, 별도 릴리스 승인자만 검증된 manifest 원본 해시와 버전에 서명한다. 승인 키는 저장소·제작기·앱·에이전트에 두지 않는다. 앱 서명 전 `Contents/Resources/StudioImage.sha256`에는 외부 승인 서명으로 확인한 해시만 넣는다. 승인 전에는 앱에 이 파일을 넣지 않고 게스트를 부팅하지 않는다.

## 게스트 구성

- 부팅: `VZLinuxBootLoader`에 `Image`, `initialRamdiskURL`에 `root.img`(읽기 전용 initramfs, 저장 장치 없음). 명령줄 `console=hvc1 rdinit=/init quiet loglevel=4 panic=-1`. 네트워크·저장 장치·공유 폴더 0, 가상 소켓 장치 1, 가상 콘솔 포트 2(0번 관측기, 1번 커널 기록), 엔트로피 장치 1.
- 계정: control 100, agent 200, observer 300. 각각 같은 번호의 전용 그룹, 보조 그룹 없음.
- 마운트: 루트는 init이 읽기 전용으로 다시 마운트하고 쓰기 시도로 확인한다. `/work` tmpfs 2755 control:agent(새 항목은 agent 그룹), `/run` tmpfs 0755, `/tmp` tmpfs 1777, 모두 nosuid·nodev·noexec. 인터페이스는 `lo`만 있어야 하고 저장 장치가 있으면 부팅을 멈춘다.
- cgroup v2: `/studio/control`(실행기), `/studio/agent`(pids 256, memory 512 MiB). 실행기는 `studio`, `control`, `agent`의 `cgroup.procs`와 `agent/cgroup.kill`에만 쓸 수 있다.
- 채널: 실행기는 가상 소켓 포트 4050에서 호스트(CID 2) 연결 하나만 받는다. 관측기는 가상 콘솔 0번(`/dev/hvc0`, observer 소유 0600)을 쓴다. 관측 채널을 콘솔로 둔 이유는 장치 파일 권한으로 관측기만 열 수 있고, 관측기가 죽어도 다른 계정이 같은 채널을 대신 열 수 없기 때문이다(가상 소켓 포트는 빈 포트를 누구나 열 수 있다). 제어 채널은 앱이 이미 쓰는 4050 연결 방식을 유지한다. 두 채널 중 하나가 커널 콘솔이면 init이 부팅을 멈춘다. 오프라인 시험용 실행기는 명령줄 `hejo.control=console`로 제어를 `/dev/hvc0`, 관측을 `/dev/hvc1`에 둘 수 있다(PRE01 실행기 배치).
- init은 실행기나 관측기 중 하나라도 끝나면 agent cgroup을 비우고 전원을 끈다.

## 실행기 (guest/executor.py)

root로 시작해 즉시 control cgroup에 들어가고 하위 회수자로 설정한 뒤 securebits(NOROOT·NO_CAP_AMBIENT_RAISE와 각 잠금)를 걸고, 경계 집합에서 CAP_SETUID·CAP_SETGID 외 전부를 버리고, uid/gid 100으로 바꾼 다음 no_new_privs를 켠다. `/proc/self/status`·cgroup·securebits로 결과를 확인하고 하나라도 다르면 시작하지 않는다(전원 꺼짐). 파일 쓰기와 시험 실행은 매번 자식 프로세스가 agent cgroup에 들어가 `/proc/self/cgroup`을 확인하고, uid/gid 200·능력 0으로 바꾼 뒤 다시 확인한다. 어느 단계든 실패하면 아무것도 실행하지 않고 `isolation_failed`로 거절한다.

요청과 응답은 한 줄 JSON(최대 2 MiB)이다. 연결 직후 실행기가 `{"event":"ready","executor":"<VERSION>","identity":{uid,gid,cap_eff,cap_bnd,no_new_privs,securebits,cgroup}}`을 보낸다. 모든 요청은 정확히 다음 키를 가진다.

- 공통: `id`(요청 ID, `[A-Za-z0-9_-]{1,64}`, 재사용 불가), `cmd`, `executor`(manifest의 실행기 버전), `input`(이 필드를 뺀 요청의 정규 JSON SHA256. 키 정렬, 공백 없는 구분자, UTF-8, 비ASCII 그대로).
- `configure`: `assignments` = {배정 ID: {"step", "files": [경로…]}}. 한 번만. 배정 ID는 `[A-Za-z0-9_-]{1,64}`, step은 plan·plan-review·implement·test·result-review. 경로는 `/`로 나눈 일반 이름(숨김·빈·`.`·`..`·역슬래시 불가, 8단 이하)이며 대소문자 무시 중복과 파일·디렉터리 겹침(`a`와 `a/b`)을 거절한다. 실행기가 빈 `/work`에 배정 파일만 빈 파일로 미리 만들고 봉인한다(디렉터리 0755 control, 쓰기 단계 파일 0664 control:agent, 그 밖 0444).
- `write`(assignment, step, path, content ≤ 512 KiB UTF-8; implement·test 단계만), `read`(path), `list`, `run`(test), `export`, `revoke`: 모두 `assignment`, `step` 필수.
- `status`, `shutdown`(agent cgroup 종료 뒤 실행기 종료, 전원 꺼짐).

`run`은 배정된 `test*.py` 하나에 대해 실행기가 고정한 명령만 실행한다: `/usr/bin/python3 -I -B -m unittest discover -s /work/<폴더> -t /work/<폴더> -p <파일명>`(agent 계정, agent cgroup, 네트워크 없음, 120초, 출력 64 KiB 보관·8 MiB에서 중단). 실행 중에는 모든 배정 파일을 0444로 바꾼다. 끝나면 cgroup의 남은 프로세스를 세고(`leftover`) 모두 종료한다. 응답: pid, exit_code, signal, timed_out, output_limit, truncated, output, output_sha256, inputs, outputs(경로별 SHA256), leftover, argv, duration. `export`는 배정 파일 내용과 해시를 한 번만 돌려주고 그 배정을 닫는다. 응답은 `id`, `ok`, `cmd`, `executor`, `input`, 배정 요청이면 `assignment`, `step`을 되돌려 준다.

거절은 `{"id","ok":false,"reason"}`이며 파일을 바꾸지 않는다. 판정 순서: `bad_request`(형식, 요청 ID 재사용, 실행기 버전·입력 해시 불일치, 알 수 없는 명령) → `unknown_assignment`(미구성·위조) → 단계 불일치 `bad_request` → `revoked`(회수·반출 완료) → `path_not_assigned`(배정 밖, 절대경로, `..`, 링크) → 단계 권한 `bad_request` → `observer_lost`(write·read·run·export, configure) → 실행 중 `isolation_failed`, `io_error`. 관측 확인 시각이 1.5초보다 오래되면 `observer_lost`이고, 시험이 끝난 뒤에도 다시 확인해 그사이 관측이 끊겼으면 결과를 버린다.

## 관측기 (guest/observer.py)

root로 시작해 커널 프로세스 회계(`acct`)를 자기만 읽을 수 있는 `/run/observer/pacct`로 켠 다음 경계 집합을 비우고 uid 300·능력 0으로 바꾼다. 0.1초마다 한 줄을 쓴다: `seq`(공백 없음), `t`, `observer`, `files`(`/work` 정규 파일 해시), `unreadable`(읽지 못한 디렉터리·파일과 errno, 건너뛰지 않음), `special`(링크·FIFO 등), `agent`(agent 계정 프로세스 pid·ppid·cgroup·명령줄), `accounts`(control·agent·observer·기타 프로세스 수), `exits`(직전 줄 이후 커널 회계 기록: pid·ppid·uid·gid·종료 코드·신호·이름), `ifaces`, `root_ro`, `dev_sessions`. 호스트가 최근 20줄 안의 `ack <seq>`를 보내면 관측기만 쓸 수 있는 `/run/observer.alive`에 현재 시각을 적는다.

## 호스트 준비 확인과 증거 (evidence.py)

호스트는 부팅 전에 계획을 고정한다: manifest의 실행기·관측기 버전, 배정 ID별 단계와 허용 파일. 요청마다 요청 ID·배정 ID·단계·실행기 버전·입력 해시를 넣는다(`make_request`). 확인은 모두 닫힌 쪽으로 실패하고(`Discard`) 재시도하지 않는다.

- `check_ready`: 실행기 버전, uid/gid 100, 유효·경계 능력 0xc0, no_new_privs, 잠긴 securebits, `/studio/control`.
- `check_prepared`: configure 요청이 계획과 같고 응답이 배정 경로의 빈 파일 해시만 담으며, 관측 기록이 같은 봉인 파일과 실행 중인 agent 프로세스 0을 보일 때만 준비 완료.
- 모든 관측 줄: 순번 연속, 관측기 버전, 루트 읽기 전용, `lo`만, 개발 세션 0, 읽기 불가·특수 파일 0, 알 수 없는 계정 0, agent 프로세스는 `/studio/agent`, 배정 밖 파일 0.
- `check_run`: 고정 명령, 시간·출력 상한 미초과, 남은 프로세스 0, 출력 해시, 입력=출력 해시=관측 해시, 회계 기록의 같은 pid가 agent uid/gid이고 종료 코드가 응답과 같으며, 마지막 줄에 agent 프로세스 0.
- `check_write`, `check_export`: 내용 해시가 응답·관측과 같음.
- `Results`: 사용자 전용 0700 폴더에서 결과를 한 번 게시하고 한 번만 소비한다.

명령줄: `python3 -I evidence.py <session.json> <observer.jsonl>` → `EVIDENCE_OK n` 또는 `EVIDENCE_DISCARD <사유>`.

## 시험

임시 HOME에서 실행한다. 실제 VM·키체인·네트워크를 쓰지 않는다. 이미지 제작 시험은 시험 안에서 만든 합성 `.deb`와 임시 GNUPGHOME의 일회용 키를 쓰며 gpg가 없으면 건너뛴다.

```
HOME=$(mktemp -d) python3 -IB -m unittest discover -s scripts/studio/isolation
```

실제 부팅 확인은 저장소 밖 임시 폴더에서 네트워크 차단 래퍼 아래 일회용 실행기로 한다. 그 실행기와 결과물은 저장소에 넣지 않는다.

## 도구 전용 게스트

개발 VM은 포트 4050 제어 채널을 쓴다. 도구 VM은 별도의 읽기 전용 이미지와 포트 4051을 사용한다. 도구 이미지에는 Paseo·제공자 CLI·모델 중계를 넣지 않는다. 도구에 계정이나 의존성이 필요하면 호출을 거부한다.

관리자가 공급할 위치는 /private/var/db/hejo-studio/ToolImages다. 상위 디렉터리까지 루트 소유로 제한하고 그룹과 기타 사용자의 쓰기를 금지한다. Image, root.img, manifest.json은 루트 소유의 쓰기 금지 단일 링크 일반 파일이다. 목록에는 purpose 값 tool-v1과 kernel, root, observer의 출처·버전·SHA256을 기록한다. 승인한 목록의 SHA256만 서명 전 앱의 Contents/Resources/StudioToolImage.sha256에 넣는다. 관측기와 도구 게스트 처리기는 검증된 루트 이미지에 포함해야 한다.

각 프레임은 4바이트 빅엔디언 길이와 키 정렬·공백 없는 UTF-8 JSON으로 구성한다. tool-probe와 tool-ready에서는 작업 UUID, 커밋, 설치본 SHA256만 대조한다. 이후 tool-v1 요청에 파일 묶음과 입력을 추가한다. 요청은 2 MiB, 파일 묶음은 1 MiB, 입력은 8192자로 제한한다. 응답은 512 KiB, 출력은 UTF-8 65536바이트까지 허용한다. 종료 코드 0, 쓰기 프로세스 종료, 작업 식별값과 출력 해시를 대조한 뒤 VM 정지에 성공해야 결과를 반환한다.

tool_guest.serve는 신뢰 관측기가 격리를 확인해야 준비 응답을 보낸다. 실제 관측기는 전용 계정과 임시 작업 공간, 네트워크·호스트 접근 금지, 실행 대상과 자원 제한을 확인하고 하위 프로세스까지 종료를 직접 관측해야 한다. 현재 운영 관측기와 인증된 실행 전송은 공급되지 않았다. 개발용 헬퍼 표준 입력으로 도구를 실행할 수 없다.

## 도구 실행 중계

서버 시작 주체가 Python과 도구 헬퍼의 감사 토큰·코드 해시를 각각 고정하고, 양쪽에 같은 실행 세션 디렉터리와 신뢰 유지 검사를 제공해야 한다. 승인 기기 등록부는 푸시와 부여의 서명 확인에만 쓰며 도구 헬퍼의 신원이 아니다. 운영 시작 경로가 도구 헬퍼를 자동 등록하거나 실행하지 않는다.

Swift의 StudioToolRelay.serveOnce는 전용 IPC/tool.sock에서 연결 한 건만 받는다. 세션과 IPC 디렉터리는 사용자 소유 0700, 소켓은 0600이다. Python의 tool_packages는 연결한 상대가 지정된 헬퍼인지 확인한다. Swift는 상대가 지정된 Python인지 확인한 뒤 HEJOTO01을 보낸다. Python은 준비 신호와 상대 신원을 확인한 뒤에만 길이와 요청을 보낸다. 준비 제한은 3초, Python의 결과 수신 제한은 100초다.

헬퍼는 VM 시작 전, 게스트 준비 확인 후 파일 전송 직전, 결과 반환 전에 신뢰 기준과 연결 상대를 다시 확인한다. Python은 응답을 수신한 뒤 열린 소켓 상대를 재검증하고 수신 확인 바이트 1을 보낸다. 수신 확인은 실행 성공이나 사용자 승인을 뜻하지 않는다. 최종 결과는 패키지 검증과 프로필 권한 재확인을 통과해야 한다. 연결이 끊기면 재시도하지 않는다.
