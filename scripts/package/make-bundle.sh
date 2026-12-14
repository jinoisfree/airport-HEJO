#!/usr/bin/env bash
# 개발실 표준 배포 묶음을 만든다(서명된 앱 zip + 검증된 이미지 세트 + 외부 승인 + 묶음 manifest). 사용법:
#   make-bundle.sh --app-zip <HEJO-<버전>-<빌드>.zip> --images <이미지 세트 폴더> --approval <승인 파일> \
#                  --trust <고정 신뢰 파일> [--revocations <철회 목록>] --out <출력 폴더> [--allow-adhoc]
# 앱 zip은 build-app.sh --studio-…로 만든 개발실 릴리스(make-zip.sh 결과)여야 한다. 승인·버전·빌드·manifest·구성요소 해시와
# 앱 안의 StudioImage.sha256, 앱 서명(고정 인증서, 시험용은 --allow-adhoc)을 모두 대조한 뒤에만 묶는다.
# 결과: <출력>/HEJO-Studio-<버전>-<빌드>/ 와 <출력>/HEJO-Studio-<버전>-<빌드>.bundle-manifest.sha256.
# 같은 입력이면 bundle-manifest.json은 같은 바이트다(시각을 적지 않는다). 실패하면 `refused: <사유 코드>`, 종료 1.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "make-bundle.sh: 오류: 필요한 도구가 없다: python3" >&2; exit 1; }
exec python3 -I "$SCRIPT_DIR/bundle_rules.py" make "$@"
