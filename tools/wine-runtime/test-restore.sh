#!/usr/bin/env bash
set -euo pipefail

# Exercise the real restore script with a local archive and a stub validator.
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/tools/wine-runtime" "$fixture/Packaging/WineRuntime" \
  "$fixture/bin" "$fixture/input/.wine-runtime" "$fixture/downloads"
cp "$script_dir/restore.sh" "$fixture/tools/wine-runtime/"
printf 'synthetic runtime\n' > "$fixture/input/.wine-runtime/payload"
export RESTORE_TEST_ARCHIVE="$fixture/runtime.tar.xz"
tar -cJf "$RESTORE_TEST_ARCHIVE" -C "$fixture/input" .wine-runtime/
jq -n --arg sha "$(shasum -a 256 "$RESTORE_TEST_ARCHIVE" | awk '{print $1}')" \
  --argjson size "$(wc -c < "$RESTORE_TEST_ARCHIVE" | tr -d ' ')" \
  '{releaseTag:"fixture",asset:"runtime.tar.xz",sizeBytes:$size,sha256:$sha}' \
  > "$fixture/Packaging/WineRuntime/artifact-lock.json"

cat > "$fixture/bin/curl" <<'SH'
#!/usr/bin/env bash
set -eu
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -o ]]; then
    cp "$RESTORE_TEST_ARCHIVE" "$2"
    exit
  fi
  shift
done
exit 1
SH
cat > "$fixture/tools/wine-runtime/validate.sh" <<'SH'
#!/usr/bin/env bash
set -eu
[[ "$1" == --runtime ]]
[[ -f "$2/payload" ]]
[[ ! -e "$RESTORE_TEST_DESTINATION" ]]
case "$RESTORE_TEST_MODE" in
  fail) exit 1 ;;
  race-empty) mkdir "$RESTORE_TEST_DESTINATION" ;;
  race-file) mkdir "$RESTORE_TEST_DESTINATION"
    printf 'keep me\n' > "$RESTORE_TEST_DESTINATION/existing" ;;
esac
SH
export RESTORE_TEST_REAL_TAR="$(command -v tar)"
cat > "$fixture/bin/tar" <<'SH'
#!/usr/bin/env bash
set -eu
"$RESTORE_TEST_REAL_TAR" "$@"
if [[ "$1" == -xJf && "$RESTORE_TEST_MODE" == extract-fail ]]; then
  exit 1
fi
SH
chmod +x "$fixture/bin/curl" "$fixture/bin/tar" "$fixture/tools/wine-runtime/validate.sh"
export PATH="$fixture/bin:$PATH"
export TMPDIR="$fixture/downloads"
export RESTORE_TEST_DESTINATION="$fixture/output/runtime"
restore="$fixture/tools/wine-runtime/restore.sh"

assert_clean() {
  [[ -z "$(find "$fixture/output" -name '.wowsilicon-runtime-stage.*' -print)" ]]
  [[ -z "$(ls -A "$TMPDIR")" ]]
}

expect_failure() {
  if bash "$restore" --runtime "$RESTORE_TEST_DESTINATION"; then
    echo "Expected restore to fail" >&2
    exit 1
  fi
}

export RESTORE_TEST_MODE=fail
expect_failure
[[ ! -e "$RESTORE_TEST_DESTINATION" ]]
assert_clean

export RESTORE_TEST_MODE=extract-fail
expect_failure
[[ ! -e "$RESTORE_TEST_DESTINATION" ]]
assert_clean

export RESTORE_TEST_MODE=success
bash "$restore" --runtime "$RESTORE_TEST_DESTINATION"
cmp "$RESTORE_TEST_DESTINATION/payload" "$fixture/input/.wine-runtime/payload"
assert_clean
expect_failure
cmp "$RESTORE_TEST_DESTINATION/payload" "$fixture/input/.wine-runtime/payload"
rm -r "$RESTORE_TEST_DESTINATION"

mkdir "$RESTORE_TEST_DESTINATION"
expect_failure
[[ -z "$(ls -A "$RESTORE_TEST_DESTINATION")" ]]
rmdir "$RESTORE_TEST_DESTINATION"

ln -s "$fixture/missing" "$RESTORE_TEST_DESTINATION"
expect_failure
[[ -L "$RESTORE_TEST_DESTINATION" && ! -e "$fixture/missing" ]]
rm "$RESTORE_TEST_DESTINATION"

export RESTORE_TEST_MODE=race-empty
expect_failure
[[ -d "$RESTORE_TEST_DESTINATION" && -z "$(ls -A "$RESTORE_TEST_DESTINATION")" ]]
assert_clean
rmdir "$RESTORE_TEST_DESTINATION"

export RESTORE_TEST_MODE=race-file
expect_failure
[[ "$(cat "$RESTORE_TEST_DESTINATION/existing")" == "keep me" ]]
[[ "$(ls -A "$RESTORE_TEST_DESTINATION")" == "existing" ]]
assert_clean

echo "Restore staging regression checks passed."
