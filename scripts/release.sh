#!/usr/bin/env bash
# auto는 로컬 준비와 조회까지만 수행한다. publish는 운영자의 별도 확인이 필요하다.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package="$root/scripts/package"
checker=(python3 -I "$package/release_check.py")

usage() {
  echo "사용법: bash scripts/release.sh {status [--server JSON]|prepare X.Y.Z|check|package|verify --zip ZIP --server JSON}" >&2
  echo "       bash scripts/release.sh auto [--version X.Y.Z] [--server JSON] [--prepare | --resume]" >&2
  echo "       bash scripts/release.sh publish {github|server} --zip ZIP [--server JSON]" >&2
  exit 2
}

case "${1:-}" in
  auto)
    shift
    exec python3 -I "$package/release_auto.py" "$@"
    ;;
  publish)
    shift
    exec python3 -I "$package/release_remote.py" "$@"
    ;;
  status)
    shift
    if [ "$#" -ne 0 ]; then
      [ "$#" -eq 2 ] && [ "$1" = --server ] && [ -n "$2" ] || usage
    fi
    exec "${checker[@]}" status --source "$root" "$@"
    ;;
  prepare)
    [ "$#" -eq 2 ] || usage
    exec python3 -I "$package/prepare_release.py" "$2"
    ;;
  check)
    [ "$#" -eq 1 ] || usage
    exec "${checker[@]}" check --source "$root"
    ;;
  package)
    [ "$#" -eq 1 ] || usage
    changes="$(git -C "$root" status --porcelain --untracked-files=normal)"
    if [ -n "$changes" ]; then
      echo "패키지는 작업 트리와 인덱스가 깨끗한 릴리스 커밋에서만 만들 수 있습니다." >&2
      exit 1
    fi
    git -C "$root" ls-files --error-unmatch -- VERSION CHANGELOG.md >/dev/null
    version="$("${checker[@]}" check --source "$root")"
    subject="$(git -C "$root" log -1 --format=%s)"
    case "$subject" in
      "release: HEJO $version"|"release: HEJO $version "*) ;;
      *) echo "HEAD 제목이 release: HEJO $version 형식이어야 합니다." >&2; exit 1 ;;
    esac
    # 기존 앱을 재사용하거나 앞서 공개한 ZIP을 덮어쓰지 않는다.
    mkdir -p "$root/dist"
    out="$(mktemp -d "$root/dist/release-$version.XXXXXXXX")"
    exec bash "$package/make-zip.sh" --source "$root" --out "$out"
    ;;
  verify)
    [ "$#" -eq 5 ] && [ -n "$3" ] && [ -n "$5" ] || usage
    case "$2 $4" in
      "--zip --server"|"--server --zip") ;;
      *) usage ;;
    esac
    shift
    exec "${checker[@]}" verify --source "$root" "$@"
    ;;
  *) usage ;;
esac
