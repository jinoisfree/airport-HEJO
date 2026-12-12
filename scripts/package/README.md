# HEJO 맥북 설치 안내

서버 Mac에서 돌아가는 Hermes에, 다른 Mac(맥북)의 HEJO 앱으로 Tailscale을 통해 연결하는 방법이다. 요구: macOS 14 이상.

## 1. Tailscale 로그인

맥북에서 Tailscale 앱에 로그인한다. 서버 Mac과 **같은 tailnet**이어야 한다. 서버 Mac의 tailnet 주소(Tailscale 앱의 기기 목록에서 확인)를 적어 둔다.

## 2. 앱 받기

방법 A. 만들어 둔 zip을 받는다: `HEJO-<버전>-<빌드>.zip`을 풀면 `HEJO.app`이 나온다. 같이 있는 `HEJO-<버전>-<빌드>.zip.sha256`으로 확인할 수 있다(`shasum -a 256 -c HEJO-<버전>-<빌드>.zip.sha256`). `HEJO.app`은 응용 프로그램 폴더 등 원하는 곳에 둔다.

방법 B. 저장소를 받아 직접 빌드한다(Xcode 또는 Command Line Tools 필요).

```bash
bash scripts/package/make-zip.sh        # 결과: dist/HEJO.app, dist/HEJO-<버전>-<빌드>.zip(+ .sha256)
```

앱만 필요하면 `bash scripts/package/build-app.sh`. 출력 폴더는 `--out <폴더>`로 바꾼다(기본 `dist/`, git 무시 폴더).

빌드 번호: `CFBundleShortVersionString`은 버전(`HEJO_VERSION`, 기본 `0.1.0`), `CFBundleVersion`은 소스 HEAD의 커밋 시각(UTC)을 적은 12자리 `YYYYMMDDHHMM`이다(커밋 순서대로 커지고 같은 커밋이면 같다. git 저장소가 아니면 `0`, `HEJO_BUILD`=1~12자리 숫자로 덮어씀). `HejoBuildCommit`은 짧은 git 해시(모르면 빈 값)다.

### 서버에 게시(앱 자체 갱신)

서버 Mac에서 `bash scripts/package/publish-app.sh`를 돌리면 zip을 만들고(또는 `--zip <파일>`로 받은 zip을) `$HERMES_HOME/hejo_app/app-releases/`에 현재 릴리스로 게시한다(`latest.json`을 원자적으로 바꾸고 이전 zip은 지운다). 앱은 같은 로그인으로 `/api/plugins/hejo_app/app/release`를 물어 더 큰 빌드가 있으면 받아 스스로 바꾼다. 이미 더 큰 빌드가 게시돼 있으면 거부한다(`--force`로 덮어씀). 옵션: `--home <HERMES_HOME>`(기본 `$HERMES_HOME`, 없으면 `~/.hermes`), `--out`, `--source`. 자체 시험은 `bash scripts/package/publish-app.sh --self-test`.

## 3. 첫 실행: 우클릭 → 열기

앱은 ad-hoc 서명이라 Apple의 공증을 받지 않았다. 그래서 더블클릭하면 Gatekeeper 경고가 뜰 수 있다. **첫 한 번만** `HEJO.app`을 우클릭 → **열기** → 경고창에서 **열기**를 누른다. 막히면 시스템 설정 → 개인정보 보호 및 보안에서 "그래도 열기"를 누른다. 이후에는 그냥 열린다.

(선택) Apple 개발자 계정이 있으면 공증을 받아 경고를 없앨 수 있다. 이 저장소는 공증을 하지 않는다.

## 4. 연결

앱을 열면 Dock 아이콘 없이 메뉴 막대에 비행기 아이콘이 생기고 펫이 나타난다. 메뉴 막대 아이콘으로 터미널 창을 연다. 창의 연결 화면에서:

1. **서버 주소**에 `https://<서버 Mac의 tailnet 주소>:9119` 형식으로 입력하고 **연결**을 누른다. 루프백(`127.0.0.1`, `localhost`) 외 주소는 **https만** 받는다.
2. 로그인 화면이 나오면 **Hermes 아이디·비밀번호**를 입력한다.

서버 주소는 앱 설정에 저장되고, 아이디·비밀번호 같은 인증 정보는 macOS 키체인에만 저장된다.

## 5. 키체인 접근 허용

로그인 뒤 키체인 접근 확인창이 뜨면 허용한다(항상 허용을 고르면 다시 묻지 않는다). 거부하면 다음 실행에서 다시 로그인해야 한다.

## 6. 문제 해결

| 증상 | 확인 |
| --- | --- |
| "연결 안 됨" 카드가 뜬다 | 맥북의 Tailscale이 켜져 있고 서버 Mac과 같은 tailnet인지, 주소의 호스트·포트(`9119`)가 맞는지 확인. 서버 Mac이 잠자기 중이면 깨운다. 고친 뒤 **다시 연결**. |
| "저장된 인증 정보를 Hermes가 거부했어요" | 아이디·비밀번호를 다시 입력한다. 서버 쪽 비밀번호를 바꿨다면 새 값으로 로그인한다. |
| "주소를 바꾸지 못했어요" 등 주소 오류 | `https://` 로 시작하는지, `<서버 이름>` 같은 자리표시를 그대로 두지 않았는지 확인. 루프백 외 주소에 `http://`는 받지 않는다. |
| 앱이 열리지 않는다 | 3절의 우클릭 → 열기를 다시 시도한다. |

서버 쪽 상태는 서버 Mac에서 `bash scripts/hermes/gate.sh probe`로 확인한다.
