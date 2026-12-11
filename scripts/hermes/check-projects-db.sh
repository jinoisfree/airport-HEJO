#!/usr/bin/env bash
# F4: HEJO 프로젝트의 작업 폴더가 각 멤버 프로필의 Hermes 프로젝트 DB(`hermes_cli.projects_db`)에 등록돼 있는지 읽기 전용으로 확인한다.
#   bash scripts/hermes/check-projects-db.sh              실제 호스트($HERMES_HOME)를 읽는다
#   bash scripts/hermes/check-projects-db.sh --self-test  임시 폴더의 가짜 DB로 이 검사기 자체를 시험한다
# 읽는 곳(모두 sqlite3 -readonly, 쓰기 없음):
#   플러그인 DB   $HERMES_HOME/hejo_app/hejo.db           표 projects(workspace_path), project_members(profile)
#   프로필 DB     $HERMES_HOME/projects.db(default)  또는  $HERMES_HOME/profiles/<이름>/projects.db   표 projects, project_folders
# 출력은 개수뿐이다(경로·프로젝트 이름·프로필 이름 없음). 종료 코드: 0 전부 등록됨, 1 미등록 있음, 3 플러그인 DB 없음·읽기 실패, 2 사용법.
# 한 프로젝트 × 한 멤버 프로필이 '한 쌍'이고, 그 프로필의 (보관되지 않은) 프로젝트 중 작업 폴더(primary_path 또는 folders)가 같은 것이 있으면 등록된 것으로 센다.
set -euo pipefail

ro() { sqlite3 -readonly "$@"; }   # 읽기 전용만 쓴다

trim_slash() { local p=$1; while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p=${p%/}; done; printf '%s' "$p"; }

# check_home <HERMES_HOME> : 개수를 출력하고 종료 코드를 돌려준다.
check_home() {
  local home=$1
  local plugin_db="$home/hejo_app/hejo.db"
  [ -f "$plugin_db" ] || { echo "플러그인 DB 없음(hejo_app/hejo.db)"; return 3; }
  local rows
  if ! rows=$(ro -separator "$(printf '\t')" "$plugin_db" \
      "SELECT m.profile, p.workspace_path FROM projects p JOIN project_members m ON m.project_id = p.id WHERE p.workspace_path IS NOT NULL AND p.workspace_path <> '' ORDER BY m.profile;" 2>/dev/null); then
    echo "플러그인 DB 읽기 실패"; return 3
  fi
  local projects
  projects=$(ro "$plugin_db" "SELECT count(*) FROM projects WHERE workspace_path IS NOT NULL AND workspace_path <> '';" 2>/dev/null || echo 0)

  local pairs=0 matched=0 missing=0 nodb=0
  local cur_profile="" cur_paths="" cur_ok=0
  local profile wpath
  while IFS=$'\t' read -r profile wpath; do
    [ -n "$profile" ] || continue
    if [ "$profile" != "$cur_profile" ]; then
      cur_profile=$profile; cur_ok=1; cur_paths=""
      local db
      if [ "$profile" = default ]; then db="$home/projects.db"; else db="$home/profiles/$profile/projects.db"; fi
      if [ -f "$db" ] && cur_paths=$(ro -separator "$(printf '\t')" "$db" \
          "SELECT f.path FROM project_folders f JOIN projects p ON p.id = f.project_id WHERE p.archived = 0 UNION SELECT primary_path FROM projects WHERE archived = 0 AND primary_path IS NOT NULL;" 2>/dev/null); then
        cur_ok=1
      else
        cur_ok=0; cur_paths=""
      fi
    fi
    pairs=$((pairs + 1))
    if [ "$cur_ok" -eq 0 ]; then nodb=$((nodb + 1)); missing=$((missing + 1)); continue; fi
    local want; want=$(trim_slash "$wpath")
    local found=0 line
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      if [ "$(trim_slash "$line")" = "$want" ]; then found=1; break; fi
    done <<EOF
$cur_paths
EOF
    if [ "$found" -eq 1 ]; then matched=$((matched + 1)); else missing=$((missing + 1)); fi
  done <<EOF
$rows
EOF
  echo "작업 폴더가 있는 HEJO 프로젝트: ${projects}개"
  echo "확인한 쌍(프로젝트 × 멤버 프로필): ${pairs}개"
  echo "Hermes 프로젝트 DB에 등록됨: ${matched}개"
  echo "미등록: ${missing}개 (그중 프로필 DB 없음·읽기 실패: ${nodb}개)"
  [ "$missing" -eq 0 ]
}

self_test() {
  command -v sqlite3 >/dev/null 2>&1 || { echo "sqlite3 가 필요하다" >&2; exit 2; }
  t=$(mktemp -d "${TMPDIR:-/tmp}/hejo-check-projects.XXXXXX")
  trap 'rm -rf "$t"' EXIT
  mkdir -p "$t/hejo_app" "$t/profiles/alpha" "$t/profiles/beta" "$t/profiles/gamma"
  sqlite3 "$t/hejo_app/hejo.db" "CREATE TABLE projects (id TEXT, workspace_path TEXT); CREATE TABLE project_members (project_id TEXT, profile TEXT);
    INSERT INTO projects VALUES ('p1','/srv/example/one'),('p2','/srv/example/two/'),('p3',NULL);
    INSERT INTO project_members VALUES ('p1','alpha'),('p1','default'),('p2','alpha'),('p2','beta'),('p3','alpha');"
  local schema="CREATE TABLE projects (id TEXT PRIMARY KEY, primary_path TEXT, archived INTEGER NOT NULL DEFAULT 0); CREATE TABLE project_folders (project_id TEXT, path TEXT, is_primary INTEGER);"
  # alpha: p1·p2 둘 다 등록(p2 는 끝 슬래시 차이), default: p1 등록, beta: p2 는 보관된 프로젝트에만 있음(미등록), gamma 는 멤버 아님
  sqlite3 "$t/profiles/alpha/projects.db" "$schema INSERT INTO projects VALUES ('a1','/srv/example/one',0),('a2','/srv/example/two',0); INSERT INTO project_folders VALUES ('a1','/srv/example/one',1),('a2','/srv/example/two',1);"
  sqlite3 "$t/projects.db" "$schema INSERT INTO projects VALUES ('d1','/srv/example/one',0); INSERT INTO project_folders VALUES ('d1','/srv/example/one',1);"
  sqlite3 "$t/profiles/beta/projects.db" "$schema INSERT INTO projects VALUES ('b1','/srv/example/two',1); INSERT INTO project_folders VALUES ('b1','/srv/example/two',1);"
  local out rc=0 fails=0
  out=$(check_home "$t") || rc=$?
  expect() { if printf '%s\n' "$out" | grep -qF "$1"; then echo "통과: $1"; else echo "실패: '$1' 없음" >&2; fails=$((fails + 1)); fi; }
  [ "$rc" -eq 1 ] && echo "통과: 미등록이 있으면 종료 코드 1" || { echo "실패: 종료 코드 $rc (기대 1)" >&2; fails=$((fails + 1)); }
  expect "작업 폴더가 있는 HEJO 프로젝트: 2개"
  expect "확인한 쌍(프로젝트 × 멤버 프로필): 4개"
  expect "Hermes 프로젝트 DB에 등록됨: 3개"
  expect "미등록: 1개 (그중 프로필 DB 없음·읽기 실패: 0개)"
  if printf '%s' "$out" | grep -q 'example'; then echo "실패: 출력에 경로가 있다" >&2; fails=$((fails + 1)); else echo "통과: 출력에 경로·이름 없음"; fi
  # 전부 등록되면 0
  sqlite3 "$t/profiles/beta/projects.db" "UPDATE projects SET archived = 0;"
  rc=0; out=$(check_home "$t") || rc=$?
  [ "$rc" -eq 0 ] && echo "통과: 전부 등록되면 종료 코드 0" || { echo "실패: 종료 코드 $rc (기대 0)" >&2; fails=$((fails + 1)); }
  # 프로필 DB 가 없으면 미등록으로 센다
  rm -f "$t/profiles/beta/projects.db"
  rc=0; out=$(check_home "$t") || rc=$?
  expect "미등록: 1개 (그중 프로필 DB 없음·읽기 실패: 1개)"
  # 읽기 전용: 시험 DB 가 바뀌지 않았다(해시 비교)
  local h1 h2; h1=$(shasum -a 256 "$t/hejo_app/hejo.db" | cut -c1-64); check_home "$t" >/dev/null || true; h2=$(shasum -a 256 "$t/hejo_app/hejo.db" | cut -c1-64)
  [ "$h1" = "$h2" ] && echo "통과: 읽기 전용(플러그인 DB 불변)" || { echo "실패: DB 가 바뀜" >&2; fails=$((fails + 1)); }
  # 플러그인 DB 없음 -> 3
  rm -f "$t/hejo_app/hejo.db"; rc=0; out=$(check_home "$t") || rc=$?
  [ "$rc" -eq 3 ] && echo "통과: 플러그인 DB 없음은 종료 코드 3" || { echo "실패: 종료 코드 $rc (기대 3)" >&2; fails=$((fails + 1)); }
  [ "$fails" -eq 0 ] && { echo "check-projects-db 자체 시험 통과"; exit 0; } || { echo "check-projects-db 자체 시험 실패: $fails건" >&2; exit 1; }
}

case "${1:-}" in
  --self-test) self_test ;;
  "")
    . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
    need sqlite3
    check_home "$HERMES_HOME" && rc=0 || rc=$?
    exit "$rc" ;;
  *) echo "사용법: check-projects-db.sh [--self-test]" >&2; exit 2 ;;
esac
