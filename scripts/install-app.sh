#!/bin/zsh
# Builds the app and puts it in /Applications under the name the owner gave it in the app.
# An older copy goes to the Trash. The hook in settings.json is not touched, and it does not depend on the name.
set -euo pipefail
# Names can be Thai. In a plain C locale zsh would cut them inside a letter.
export LC_ALL=en_US.UTF-8
cd "${0:A:h}/.."
# Tests move these.
target="${HUDDLE_APPLICATIONS:-/Applications}"
support="${HUDDLE_HOME:-$HOME/Library/Application Support/AgentHuddle}"
trash="${HUDDLE_TRASH:-$HOME/.Trash}"
built="${HUDDLE_BUILT:-}"
id="com.poonlabs.agent-huddle"

[[ -n "$built" ]] || built="$(scripts/build-app.sh | tail -1)"
name="$(plutil -extract appName raw -o - "$support/config.json" 2>/dev/null || true)"
[[ -n "$name" ]] || name="Agent Huddle"
# A file name cannot hold a slash, shows a colon as one, and a leading dot would hide the app.
file="${name//[\/:]/-}"
while [[ "$file" == .* ]]; do file="${file#.}"; done
# File names end at 255 bytes, and a Thai letter with its marks can take nine.
while (( $(print -rn -- "$file" | wc -c) > 200 )); do file="${file[1,-2]}"; done
[[ -n "$file" ]] || file="Agent Huddle"
new="$target/$file.app"

older=()
ours=""
for app in "$target"/*.app(N); do
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null)" == "$id" ]] || continue
  older+=("$app")
  # The same file under another spelling, such as a change of upper and lower case, is still our own app.
  [[ "$app" -ef "$new" ]] && ours=1
done
if [[ -e "$new" && -z "$ours" ]]; then
  echo "มีแอปอื่นชื่อ $file อยู่แล้วใน $target จึงไม่ติดตั้ง เปลี่ยนชื่อในแอปก่อน" >&2
  exit 1
fi

plutil -replace CFBundleDisplayName -string "$name" "$built/Contents/Info.plist"
plutil -replace CFBundleName -string "$name" "$built/Contents/Info.plist"
codesign --force --sign - "$built" 2>/dev/null

# The new copy is complete under its final name before anything happens to the old one, so a failure up to here
# leaves the old app running and in place.
staging="$target/.huddle-new-$$"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging"
ditto "$built" "$staging/$file.app"

# A process that has ended stays in the list as "Z" until its parent takes note of it.
alive() {
  local state="$(ps -o stat= -p "$1" 2>/dev/null || true)"
  [[ -n "$state" && "$state" != Z* ]]
}

# The running app is the one that holds the lock, whatever it is called. SIGTERM is the same as Quit: open requests
# go back to Claude first.
pid="$(lsof -t -- "$support/broker.sock.lock" 2>/dev/null | head -1 || true)"
if [[ -n "$pid" && "$(ps -o ucomm= -p "$pid" | tr -d ' ')" == "AgentHuddle" ]]; then
  kill "$pid"
  for _ in {1..80}; do alive "$pid" || break; sleep 0.1; done
  if alive "$pid"; then
    echo "ปิดแอปตัวเดิมไม่ได้ ลองปิดเองแล้วรันใหม่" >&2
    exit 1
  fi
fi
for app in "${older[@]}"; do
  mv "$app" "$trash/${app:t:r} $(date +%Y-%m-%d-%H%M%S)-$RANDOM.app"
done
mv "$staging/$file.app" "$new"
[[ -n "${HUDDLE_NO_OPEN:-}" ]] || open "$new"
echo "$new"
