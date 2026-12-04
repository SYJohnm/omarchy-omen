#!/usr/bin/env bash
# Every check this plugin has. Run it before committing.
#
# qmlformat parses Panel.qml but does not resolve names, so a call to a
# function that no longer exists only shows up at runtime, in a log nobody
# reads: setFanOverride went missing for five commits that way, and clicking
# the fan buttons did nothing the whole time.
set -euo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
BASE=/usr/share/omarchy/shell/Ui/Panel.qml

api() { # functions and properties declared in a QML file
  grep -oP '^\s*function \K\w+' "$1"
  grep -oP '^\s*(readonly\s+)?property\s+\S+\s+\K\w+' "$1"
}

qmlformat Panel.qml >/dev/null || { echo "Panel.qml does not parse"; fail=1; }
node Model.js || fail=1
bash -n install.sh && bash -n setup-root.sh

if [[ -r $BASE ]]; then
  known=$(api Panel.qml; api "$BASE")
  for name in $(grep -oP 'root\.\K\w+(?=\s*\()' Panel.qml | sort -u); do
    grep -qxF "$name" <<<"$known" ||
      { echo "Panel.qml calls root.$name(), which neither it nor $BASE defines"; fail=1; }
  done
else
  echo "note: $BASE is missing, skipping the root.* check"
fi

# "Model.js" in a comment is not a member reference.
exports=$(sed -n '/module.exports = {/,/^  }/p' Model.js | grep -oP '\b\K\w+(?=\s*:)')
for name in $(grep -oP 'Model\.\K\w+' Panel.qml | grep -vx js | sort -u); do
  grep -qxF "$name" <<<"$exports" ||
    { echo "Panel.qml uses Model.$name, which Model.js does not export"; fail=1; }
done

(( fail )) && { echo "FAILED"; exit 1; }
echo "all checks pass"
