#!/usr/bin/env bash
# check-private.sh: 저장소에 개인정보(홈 경로, 사설 IP, 토큰, 이메일, 로컬 개인 패턴)가 들어갔는지 검사한다.
#
#   bash scripts/check-private.sh              일반 검사(추적 파일 + 추적 전 파일, 무시 파일 제외)
#   bash scripts/check-private.sh --self-test  픽스처와 임시 git 저장소 시나리오로 이 검사기 자체를 시험
#   bash scripts/check-private.sh --history    git log --all -p 의 추가된 줄 전체를 검사
#
# 출력은 걸린 위치와 종류뿐이다(일반: 파일:줄: 종류, history: 커밋12자리:파일: 종류).
# 줄 내용과 로컬 패턴 문자열은 절대 출력하지 않는다. 종료 코드: 0 걸림 없음, 1 걸림/실패, 2 사용법 오류.
# bash 3.2(macOS 기본)에서 돈다. 연관배열·mapfile 금지. 표준 도구(grep -E, git, awk, sed)만 쓴다.

# ---------------------------------------------------------------------------
# 패턴 정의(이 한 곳만). 일반 검사, --self-test, --history가 모두 이 값을 쓴다.
# 이 소스 자신이 걸리지 않도록 정규식은 설명 문구 없이 정규식으로만 적는다.
# ---------------------------------------------------------------------------

# 홈 경로: 경로 구분자로 시작하는 홈 디렉터리 아래 이름 + 슬래시
PAT_HOME_PATH='(^|[^A-Za-z0-9_.-])/(Users|home)/[A-Za-z0-9._-]+/'

# 사설·CGNAT IP: 완전한 4옥텟 점 표기만. 앞뒤에 숫자·점·영문이 붙은 버전 문자열 등은 제외.
_OCT='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
_IP_LEFT='(^|[^0-9A-Za-z.])'
_IP_RIGHT='($|[^0-9.]|\.($|[^0-9]))'
PAT_PRIVATE_IP="${_IP_LEFT}(10\\.${_OCT}\\.${_OCT}\\.${_OCT}"
PAT_PRIVATE_IP="${PAT_PRIVATE_IP}|172\\.(1[6-9]|2[0-9]|3[01])\\.${_OCT}\\.${_OCT}"
PAT_PRIVATE_IP="${PAT_PRIVATE_IP}|192\\.168\\.${_OCT}\\.${_OCT}"
PAT_PRIVATE_IP="${PAT_PRIVATE_IP}|100\\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.${_OCT}\\.${_OCT})${_IP_RIGHT}"

# 토큰 형태: 알려진 접두 기반 + 키워드 뒤의 긴 hex. 슬래시는 문자 집합에 넣지 않는다(경로 오탐 방지).
_TK_LEFT='(^|[^A-Za-z0-9_])'
_TK_PREFIXED='(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,}'
_TK_PREFIXED="${_TK_PREFIXED}|github_pat_[A-Za-z0-9_]{22,}"
_TK_PREFIXED="${_TK_PREFIXED}|glpat-[A-Za-z0-9_-]{20,}"
_TK_PREFIXED="${_TK_PREFIXED}|sk-[A-Za-z0-9]{32,}"
_TK_PREFIXED="${_TK_PREFIXED}|sk-(proj|ant|live|test|svcacct|admin|or-v1)-[A-Za-z0-9_-]{20,}"
_TK_PREFIXED="${_TK_PREFIXED}|(sk|rk|pk)_(live|test)_[A-Za-z0-9]{16,}"
_TK_PREFIXED="${_TK_PREFIXED}|xox[abprs]-[A-Za-z0-9-]{10,}"
_TK_PREFIXED="${_TK_PREFIXED}|(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)"
_TK_PREFIXED="${_TK_PREFIXED}|AIza[0-9A-Za-z_-]{35}"
_TK_PREFIXED="${_TK_PREFIXED}|npm_[A-Za-z0-9]{36}"
_TK_PREFIXED="${_TK_PREFIXED}|eyJ[A-Za-z0-9_-]{10,}\\.eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}"
_TK_PREFIXED="${_TK_PREFIXED}|Bearer[[:space:]]+[A-Za-z0-9._~+-]{24,}"
_TK_PREFIXED="${_TK_PREFIXED}|-----BEGIN [A-Z ]*PRIVATE KEY-----"
_TK_KEYWORD='(token|TOKEN|Token|secret|SECRET|Secret|passw(or)?d|PASSW(OR)?D|Passw(or)?d|api[_-]?key|API[_-]?KEY|[Aa]pi[Kk]ey)'
_TK_KEYWORD="${_TK_KEYWORD}[A-Za-z0-9_-]*[\"']?[[:space:]]*[:=][[:space:]]*[\"']?[0-9a-fA-F]{32,}([^0-9A-Za-z]|\$)"
PAT_TOKEN="${_TK_LEFT}(${_TK_PREFIXED})|${_TK_KEYWORD}"

# 이메일: 후보 정규식 + 허용 목록(전체 일치, 소문자로 비교). 도메인 첫 글자는 영문(파일명 같은 이름 뒤 숫자 배율 표기 제외).
PAT_EMAIL='[A-Za-z0-9._%+-]+@[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
EMAIL_ALLOW_1='^[^@]+@([a-z0-9-]+\.)*example\.(com|org|net|test)$'  # RFC 2606 예약 도메인(가상 값)
EMAIL_ALLOW_2='^[^@]+@users\.noreply\.github\.com$'
EMAIL_ALLOW_3='^noreply@(github|anthropic)\.com$'
EMAIL_ALLOW_4='^git@github\.com$'

# ---------------------------------------------------------------------------
# 상수
# ---------------------------------------------------------------------------
FIXTURE_REL='scripts/fixtures/private-samples.txt'           # 일반 검사에서 빼는 픽스처 한 경로
ALLOW_FILE_REL='scripts/private-allow.txt'                   # 경로 단위 허용 목록 파일
ALLOW_PATH='apps/macos/HejoApp/Sources/HejoApp/Resources/Pet/LICENSE'   # 허용 가능한 유일한 경로
KINDS='home-path private-ip token email'                     # self-test 대상 종류(local-pattern 제외)
FRAG_JOIN='<>'                                               # 픽스처 조각 표기. self-test가 읽을 때 지운다

SCRIPT_PATH="${BASH_SOURCE[0]}"
ROOT=$(cd "$(dirname "$SCRIPT_PATH")/.." && pwd -P) || exit 1
SCRIPT_PATH="$ROOT/scripts/$(basename "$SCRIPT_PATH")"

usage() {
  echo "사용법: bash scripts/check-private.sh [--self-test | --history]" >&2
}

MODE=general
case $# in
  0) ;;
  1)
    case "$1" in
      --self-test) MODE=selftest ;;
      --history) MODE=history ;;
      *) usage; exit 2 ;;
    esac
    ;;
  *) usage; exit 2 ;;
esac

cd "$ROOT" || exit 1

TMP=$(mktemp -d "${TMPDIR:-/tmp}/hejo-private.XXXXXX") || exit 1
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

LOCAL_PAT_FILE=""     # 로컬 개인 패턴(주석·빈 줄 제거본). 비면 없음.
ALLOW_ACTIVE=0        # 허용 목록 파일이 유효하게 허용 경로를 적고 있으면 1

# ---------------------------------------------------------------------------
# 로컬 개인 패턴: 작업 폴더 최상위 → 주 저장소 최상위 순으로 첫 번째 하나만 읽는다.
# HEJO_PRIVATE_PATTERNS_DIRS(내부 환경 변수, 콜론 구분)가 설정되어 있으면 그 목록만 찾는다.
# ---------------------------------------------------------------------------
load_local_patterns() {
  local cand found="" common main_root d
  if [ "${HEJO_PRIVATE_PATTERNS_DIRS+set}" = set ]; then
    local oldifs=$IFS
    IFS=:
    for d in $HEJO_PRIVATE_PATTERNS_DIRS; do
      [ -n "$d" ] && [ -f "$d/.private-patterns" ] && { found="$d/.private-patterns"; break; }
    done
    IFS=$oldifs
  else
    if [ -f "$ROOT/.private-patterns" ]; then
      found="$ROOT/.private-patterns"
    else
      common=$(git rev-parse --git-common-dir 2>/dev/null)
      if [ -n "$common" ]; then
        main_root=$(cd "$common/.." 2>/dev/null && pwd -P)
        if [ -n "$main_root" ] && [ -f "$main_root/.private-patterns" ]; then
          found="$main_root/.private-patterns"
        fi
      fi
    fi
  fi
  if [ -z "$found" ]; then
    echo "경고: .private-patterns 없음 (로컬 개인 패턴은 적용되지 않음)" >&2
    return 0
  fi
  LC_ALL=C grep -v -e '^[[:space:]]*$' -e '^#' -- "$found" 2>/dev/null | tr -d '\r' > "$TMP/local-patterns"
  if [ -s "$TMP/local-patterns" ]; then
    printf 'x\n' | LC_ALL=C grep -Eq -f "$TMP/local-patterns" >/dev/null 2>&1
    if [ $? -eq 2 ]; then
      echo "오류: .private-patterns에 잘못된 정규식이 있다(내용은 출력하지 않음)" >&2
      return 1
    fi
    LOCAL_PAT_FILE="$TMP/local-patterns"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# 허용 목록 검증. 유효하면 ALLOW_ACTIVE를 정하고 0, 아니면 오류 줄을 찍고 1.
# ---------------------------------------------------------------------------
validate_allow() {
  local f="$ROOT/$ALLOW_FILE_REL" n=0 count=0 line trimmed bad=0
  ALLOW_ACTIVE=0
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    trimmed=${line#"${line%%[![:space:]]*}"}
    case "$trimmed" in
      ''|'#'*) continue ;;
    esac
    count=$((count + 1))
    case "$line" in
      *'*'*|*'?'*|*'['*) echo "private-allow.txt:$n: allow-invalid"; bad=1; continue ;;
    esac
    if [ "$line" != "$ALLOW_PATH" ] || [ "$count" -gt 1 ]; then
      echo "private-allow.txt:$n: allow-invalid"
      bad=1
    fi
  done < "$f"
  [ "$bad" -eq 0 ] || return 1
  [ "$count" -eq 1 ] && ALLOW_ACTIVE=1
  return 0
}

# ---------------------------------------------------------------------------
# 파일 하나 검사: "줄번호 종류" 줄을 (정렬·중복 제거해서) 출력한다. 줄 내용은 출력하지 않는다.
# ---------------------------------------------------------------------------
email_allowed() {
  local m re
  m=$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')
  for re in "$EMAIL_ALLOW_1" "$EMAIL_ALLOW_2" "$EMAIL_ALLOW_3" "$EMAIL_ALLOW_4"; do
    [[ $m =~ $re ]] && return 0
  done
  return 1
}

scan_file() {
  local f=$1 rec n m
  {
    LC_ALL=C grep -nE -e "$PAT_HOME_PATH" -- "$f" 2>/dev/null | cut -d: -f1 | sed 's/$/ home-path/'
    LC_ALL=C grep -nE -e "$PAT_PRIVATE_IP" -- "$f" 2>/dev/null | cut -d: -f1 | sed 's/$/ private-ip/'
    LC_ALL=C grep -nE -e "$PAT_TOKEN" -- "$f" 2>/dev/null | cut -d: -f1 | sed 's/$/ token/'
    LC_ALL=C grep -noE -e "$PAT_EMAIL" -- "$f" 2>/dev/null | while IFS= read -r rec; do
      n=${rec%%:*}
      m=${rec#*:}
      email_allowed "$m" || echo "$n email"
    done
    if [ -n "$LOCAL_PAT_FILE" ]; then
      LC_ALL=C grep -nE -f "$LOCAL_PAT_FILE" -- "$f" 2>/dev/null | cut -d: -f1 | sed 's/$/ local-pattern/'
    fi
  } | LC_ALL=C sort -n | LC_ALL=C uniq
}

# ---------------------------------------------------------------------------
# 일반 검사
# ---------------------------------------------------------------------------
run_general() {
  local f hits n k found=0 count=0
  validate_allow || return 1
  git ls-files -z --cached --others --exclude-standard > "$TMP/filelist" 2>/dev/null || {
    echo "오류: git 저장소가 아니거나 파일 목록을 읽지 못했다" >&2
    return 1
  }
  while IFS= read -r -d '' f; do
    [ "$f" = "$FIXTURE_REL" ] && continue
    [ "$ALLOW_ACTIVE" -eq 1 ] && [ "$f" = "$ALLOW_PATH" ] && continue
    [ -f "$f" ] || continue
    [ -L "$f" ] && continue
    LC_ALL=C grep -Iq . -- "$f" 2>/dev/null || continue
    count=$((count + 1))
    hits=$(scan_file "$f")
    if [ -n "$hits" ]; then
      found=1
      while read -r n k; do
        printf '%s:%s: %s\n' "$f" "$n" "$k"
      done <<EOF
$hits
EOF
    fi
  done < "$TMP/filelist"
  if [ "$found" -ne 0 ]; then
    return 1
  fi
  echo "ok: 개인정보 검사 통과 (파일 ${count}개)"
  return 0
}

# ---------------------------------------------------------------------------
# --history: git log --all -p 의 추가된 줄을 같은 패턴으로 검사
# ---------------------------------------------------------------------------
run_history() {
  local hits n k found=0 latest
  validate_allow || return 1
  git rev-parse --git-dir >/dev/null 2>&1 || {
    echo "오류: git 저장소가 아니다" >&2
    return 1
  }
  latest=$(git rev-list --all -n 1 2>/dev/null) || {
    echo "오류: 커밋 목록을 읽지 못했다" >&2
    return 1
  }
  if [ -z "$latest" ]; then
    echo "ok: 커밋이 없어 검사할 기록이 없다"
    return 0
  fi
  local allow_skip=""
  [ "$ALLOW_ACTIVE" -eq 1 ] && allow_skip=$ALLOW_PATH
  : > "$TMP/added.txt" && : > "$TMP/meta.txt" || return 1
  git -c core.quotepath=off -c diff.noprefix=false -c diff.mnemonicPrefix=false \
    log --all -p --no-color --no-ext-diff --no-textconv --no-renames \
    --src-prefix=a/ --dst-prefix=b/ --format=$'\001%H' 2>/dev/null |
  LC_ALL=C awk -v fx="$FIXTURE_REL" -v al="$allow_skip" -v added="$TMP/added.txt" -v meta="$TMP/meta.txt" '
    BEGIN { inhdr = 0; skip = 1; commit = ""; path = "" }
    {
      c = substr($0, 1, 1)
      if (c == "\001") { commit = substr($0, 2, 12); inhdr = 0; skip = 1; path = ""; next }
      if (substr($0, 1, 11) == "diff --git ") { inhdr = 1; skip = 1; path = ""; next }
      if (inhdr) {
        if (substr($0, 1, 4) == "+++ ") {
          p = substr($0, 5)
          sub(/\t.*$/, "", p)
          if (p == "/dev/null") { path = "" }
          else {
            if (substr(p, 1, 1) == "\"") { gsub(/"/, "", p) }
            if (substr(p, 1, 2) == "b/") { p = substr(p, 3) }
            path = p
          }
          skip = (path == "" || path == fx || (al != "" && path == al))
        } else if (substr($0, 1, 2) == "@@") {
          inhdr = 0
        }
        next
      }
      if (c == "+" && !skip) {
        print substr($0, 2) > added
        print commit "\t" path > meta
      }
    }'
  if (( PIPESTATUS[0] != 0 || PIPESTATUS[1] != 0 )); then
    echo "오류: git 기록을 읽거나 정리하지 못했다" >&2
    return 1
  fi
  hits=$(scan_file "$TMP/added.txt")
  if [ -n "$hits" ]; then
    found=1
    printf '%s\n' "$hits" > "$TMP/hits.txt"
    LC_ALL=C awk -F'\t' '
      NR == FNR { id[FNR] = $1; pa[FNR] = $2; next }
      { split($0, a, " "); print id[a[1]] ":" pa[a[1]] ": " a[2] }
    ' "$TMP/meta.txt" "$TMP/hits.txt" | LC_ALL=C sort -u
  fi
  if [ "$found" -ne 0 ]; then
    return 1
  fi
  echo "ok: git 기록 검사 통과"
  return 0
}

# ---------------------------------------------------------------------------
# --self-test
# ---------------------------------------------------------------------------
ST_FAIL=0
st_result() {  # ok|FAIL 메시지
  if [ "$1" = ok ]; then echo "ok: $2"; else echo "FAIL: $2"; ST_FAIL=1; fi
}

st_git() {
  local d=$1
  shift
  git -C "$d" -c user.name=selftest -c user.email=selftest@example.com \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null -c core.autocrlf=false "$@"
}

st_mkrepo() {  # 디렉터리 [fixture]
  local d=$1
  mkdir -p "$d/scripts/fixtures"
  cp "$SCRIPT_PATH" "$d/scripts/check-private.sh"
  [ -f "$ROOT/$ALLOW_FILE_REL" ] && cp "$ROOT/$ALLOW_FILE_REL" "$d/$ALLOW_FILE_REL"
  [ "${2:-}" = fixture ] && cp "$ROOT/$FIXTURE_REL" "$d/$FIXTURE_REL"
  printf '# readme\n\nplain text only\n' > "$d/README.md"
  git init -q "$d" >/dev/null 2>&1
}

st_run() {  # 저장소 디렉터리 인자...  → ST_OUT, ST_RC
  local d=$1
  shift
  ST_OUT=$(cd "$d" && HEJO_PRIVATE_PATTERNS_DIRS= "$BASH" scripts/check-private.sh "$@" 2>/dev/null)
  ST_RC=$?
}

run_self_test() {
  local fx="$ROOT/$FIXTURE_REL" line kind sample zone=main fxn=0 n=0 t
  local home_sample="" token_sample="" nclean=0
  if [ ! -f "$fx" ]; then
    st_result FAIL "픽스처 없음: $FIXTURE_REL"
    return 1
  fi
  # git이 전역 설정·환경에 의존하지 않게 한다.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
  mkdir -p "$TMP/home"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config"

  # 0. 픽스처 원문에는 완성된 토큰 모양이 없어야 한다(토큰 샘플은 조각으로 저장한다).
  local rawtok
  rawtok=$(LC_ALL=C grep -cE -e "$PAT_TOKEN" -- "$fx" 2>/dev/null)
  if [ "${rawtok:-0}" -eq 0 ]; then
    st_result ok "픽스처 원문의 토큰 패턴 탐지 0건(토큰 샘플은 조각으로 저장됨)"
  else
    st_result FAIL "픽스처 원문에 완성된 토큰 모양 ${rawtok}줄(조각 표기 ${FRAG_JOIN} 로 나눠 적을 것)"
  fi

  # 1. 픽스처 샘플. 형식: 줄마다 "종류|샘플". "# clean" 구역의 줄은 샘플만 적고 기대 종류는 clean.
  #    샘플 안의 조각 표기(FRAG_JOIN)는 여기서 지워 조각을 이어 붙인다.
  : > "$TMP/st-samples"
  : > "$TMP/st-expect"
  : > "$TMP/st-lnum"
  while IFS= read -r line || [ -n "$line" ]; do
    fxn=$((fxn + 1))
    line=${line%$'\r'}
    t=${line//[[:space:]]/}
    case "$line" in
      '# clean'|'# clean'[[:space:]]*) zone=clean; continue ;;
      '# '*) zone=main; continue ;;
    esac
    [ -z "$t" ] && continue
    case "$line" in '#'*) continue ;; esac
    if [ "$zone" = clean ]; then
      sample=${line#clean|}
      kind=clean
      nclean=$((nclean + 1))
    else
      case "$line" in
        *'|'*) ;;
        *) st_result FAIL "픽스처 ${fxn}줄: '종류|샘플' 형식이 아님"; continue ;;
      esac
      kind=${line%%|*}
      sample=${line#*|}
      sample=${sample//"$FRAG_JOIN"/}
      case " $KINDS " in
        *" $kind "*) ;;
        *) st_result FAIL "픽스처 ${fxn}줄: 알 수 없는 종류 $kind"; continue ;;
      esac
      [ "$kind" = home-path ] && [ -z "$home_sample" ] && home_sample=$sample
      [ "$kind" = token ] && [ -z "$token_sample" ] && token_sample=$sample
    fi
    n=$((n + 1))
    printf '%s\n' "$sample" >> "$TMP/st-samples"
    printf '%s\n' "$kind" >> "$TMP/st-expect"
    printf '%s\n' "$fxn" >> "$TMP/st-lnum"
  done < "$fx"

  local k i want got fl bad=0
  for k in $KINDS; do
    if ! grep -qx "$k" "$TMP/st-expect"; then
      st_result FAIL "픽스처에 종류 $k 샘플이 없다"
      bad=1
    fi
  done
  [ "$nclean" -gt 0 ] || { st_result FAIL "픽스처에 # clean 구역 줄이 없다"; bad=1; }

  LOCAL_PAT_FILE=""   # self-test는 로컬 패턴에 의존하지 않는다
  scan_file "$TMP/st-samples" > "$TMP/st-hits"
  i=0
  while IFS= read -r want; do
    i=$((i + 1))
    got=""
    for k in $KINDS; do
      grep -qx "$i $k" "$TMP/st-hits" && got="$got $k"
    done
    got=${got# }
    [ "$want" = clean ] && want=""
    if [ "$got" != "$want" ]; then
      fl=$(sed -n "${i}p" "$TMP/st-lnum")
      st_result FAIL "픽스처 ${fl}줄: 기대 '${want:-clean}', 실제 '${got:-없음}'"
      bad=1
    fi
  done < "$TMP/st-expect"
  if [ "$bad" -eq 0 ]; then
    st_result ok "픽스처 샘플 ${n}줄 (clean ${nclean}줄)이 기대 종류대로 분류됨"
  fi
  local summary=""
  for k in $KINDS; do
    summary="$summary $k $(grep -cx "$k" "$TMP/st-expect")/$(grep -c " $k\$" "$TMP/st-hits")"
  done
  echo "info: 종류별 기대/탐지 줄 수:$summary, clean $nclean"

  # 2. 임시 git 저장소 시나리오
  local d out

  # (a) 픽스처를 지운(처음부터 없는) 사본에서 일반 검사 0
  d="$TMP/repo-a"
  st_mkrepo "$d"
  st_git "$d" add -A >/dev/null 2>&1
  st_git "$d" commit -q -m init >/dev/null 2>&1
  st_run "$d"
  out=$ST_RC
  st_run "$d" --history
  if [ "$out" -eq 0 ] && [ "$ST_RC" -eq 0 ]; then
    st_result ok "(a) 픽스처 없는 사본: 일반 검사 0, --history 0"
  else
    st_result FAIL "(a) 픽스처 없는 사본: 일반 검사 $out, --history $ST_RC (기대 0, 0)"
  fi

  # (b) 픽스처가 있는 사본은 0, 픽스처 줄을 정상 파일에 복사하면 1
  d="$TMP/repo-b"
  st_mkrepo "$d" fixture
  st_git "$d" add -A >/dev/null 2>&1
  st_git "$d" commit -q -m init >/dev/null 2>&1
  st_run "$d"
  local b1=$ST_RC
  st_run "$d" --history
  local b2=$ST_RC
  printf '%s\n' "$home_sample" >> "$d/README.md"
  st_run "$d"
  case "$ST_OUT" in
    README.md:*": home-path"*) n=1 ;;
    *) n=0 ;;
  esac
  if [ "$b1" -eq 0 ] && [ "$b2" -eq 0 ] && [ "$ST_RC" -eq 1 ] && [ "$n" -eq 1 ]; then
    st_result ok "(b) 픽스처는 제외되고(일반 0, history 0), 픽스처 줄을 README에 복사하면 일반 검사 1"
  else
    st_result FAIL "(b) 일반 $b1, history $b2, 복사 뒤 $ST_RC, 출력형식 $n (기대 0, 0, 1, 1)"
  fi

  # (c) private-allow.txt 검증
  d="$TMP/repo-c"
  st_mkrepo "$d"
  st_git "$d" add -A >/dev/null 2>&1
  st_git "$d" commit -q -m init >/dev/null 2>&1
  local cbad="" v
  local allow_file="$d/$ALLOW_FILE_REL"
  for v in 1 2 3 4 5 6 7; do
    case $v in
      1) printf 'README.md\n' > "$allow_file"; want=1 ;;
      2) printf '# c\nsome/dir/*\n' > "$allow_file"; want=1 ;;
      3) printf '%s\n%s\n' "$ALLOW_PATH" "$ALLOW_PATH" > "$allow_file"; want=1 ;;
      4) printf '%s\nREADME.md\n' "$ALLOW_PATH" > "$allow_file"; want=1 ;;
      5) printf '%s\n' "$ALLOW_PATH" > "$allow_file"; want=0 ;;
      6) printf '# only comments\n\n' > "$allow_file"; want=0 ;;
      7) printf 'README.md\n' > "$allow_file"; want=1 ;;
    esac
    if [ "$v" -eq 7 ]; then st_run "$d" --history; else st_run "$d"; fi
    [ "$ST_RC" -eq "$want" ] || cbad="$cbad $v(rc=$ST_RC)"
    if [ "$want" -eq 1 ]; then
      case "$ST_OUT" in
        *"private-allow.txt:"*": allow-invalid"*) ;;
        *) cbad="$cbad $v(출력형식)" ;;
      esac
    fi
  done
  if [ -z "$cbad" ]; then
    st_result ok "(c) 허용 목록: 다른 경로·와일드카드·둘 이상은 1(allow-invalid), 허용 경로 한 개·주석만은 0, history도 1"
  else
    st_result FAIL "(c) 허용 목록 변형 어긋남:$cbad"
  fi

  # (d) 지난 커밋에만 개인 줄이 있고 현재 트리는 깨끗하면 --history 1, 일반 0
  d="$TMP/repo-d"
  st_mkrepo "$d" fixture
  printf 'note\n%s\n' "${token_sample:-$home_sample}" > "$d/leak.txt"
  st_git "$d" add -A >/dev/null 2>&1
  st_git "$d" commit -q -m leak >/dev/null 2>&1
  st_git "$d" rm -q leak.txt >/dev/null 2>&1
  st_git "$d" commit -q -m clean >/dev/null 2>&1
  st_run "$d"
  local d1=$ST_RC
  st_run "$d" --history
  local d2=$ST_RC
  case "$ST_OUT" in
    *private-samples*) n=0 ;;
    *) if printf '%s\n' "$ST_OUT" | grep -Eq '^[0-9a-f]{12}:leak\.txt: [a-z-]+$'; then n=1; else n=0; fi ;;
  esac
  if [ "$d1" -eq 0 ] && [ "$d2" -eq 1 ] && [ "$n" -eq 1 ]; then
    st_result ok "(d) 지난 커밋에만 있는 개인 줄: 일반 0, --history 1 (커밋:파일: 종류 형식, 픽스처 제외)"
  else
    st_result FAIL "(d) 일반 $d1, history $d2, 출력형식 $n (기대 0, 1, 1)"
  fi

  # (e) git log가 패치를 만들지 못하면 빈 검사 결과로 통과시키지 않는다.
  d="$TMP/repo-a"
  st_git "$d" config diff.algorithm invalid
  st_run "$d" --history
  if [ "$ST_RC" -eq 1 ]; then
    st_result ok "(e) git 기록 읽기 실패 시 --history 1"
  else
    st_result FAIL "(e) git 기록 읽기 실패 시 --history $ST_RC (기대 1)"
  fi

  return $ST_FAIL
}

# ---------------------------------------------------------------------------
case "$MODE" in
  selftest)
    run_self_test
    rc=$?
    if [ "$rc" -eq 0 ] && [ "$ST_FAIL" -eq 0 ]; then
      echo "ok: self-test 통과"
      exit 0
    fi
    echo "FAIL: self-test 실패"
    exit 1
    ;;
  history)
    load_local_patterns || exit 1
    run_history
    exit $?
    ;;
  general)
    load_local_patterns || exit 1
    run_general
    exit $?
    ;;
esac
