#!/bin/bash
# Build the optional server-side window executable, without editing a running service.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
package="$root/apps/macos/HejoWorkspace"
swift build --package-path "$package" -c release --product WorkspaceWindow
bin="$(swift build --package-path "$package" -c release --show-bin-path)"
printf 'HEJO_WINDOW_EXECUTABLE=%q\n' "$(cd "$bin" && pwd -P)/WorkspaceWindow"
