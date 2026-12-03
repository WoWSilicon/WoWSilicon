#!/usr/bin/env bash
# Exercise publication using a synthetic runtime and a controlled validator.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/wowsilicon-package-test.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT

mkdir -p "$fixture/tools/wine-runtime" "$fixture/Packaging/WineRuntime" \
  "$fixture/runtime" "$fixture/output"
cp "$script_dir/package.sh" "$fixture/tools/wine-runtime/"
cat > "$fixture/tools/wine-runtime/validate.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ "$1" == --runtime && -f "$2/payload" ]]
if [[ "${FAIL_VERIFY:-0}" == 1 && "$2" == */verify/.wine-runtime ]]; then
  exit 1
fi
EOF
chmod +x "$fixture/tools/wine-runtime/validate.sh"
printf 'synthetic runtime\n' > "$fixture/runtime/payload"
printf '{"runtimeRevision":1}\n' > "$fixture/Packaging/WineRuntime/runtime-lock.json"
lock="$fixture/Packaging/WineRuntime/artifact-lock.json"
archive="$fixture/output/WoWSilicon-WineRuntime-r1.tar.xz"
checksum="$archive.sha256"
printf 'old archive\n' > "$archive"
printf 'old checksum\n' > "$checksum"
printf 'old lock\n' > "$lock"

package() {
  bash "$fixture/tools/wine-runtime/package.sh" \
    --runtime "$fixture/runtime" --output-dir "$fixture/output"
}

if FAIL_VERIFY=1 package; then
  echo "Expected extracted-runtime validation to fail" >&2
  exit 1
fi
for pair in archive checksum lock; do
  if ! printf 'old %s\n' "$pair" | cmp -s - "${!pair}"; then
    echo "Failed verification changed the published $pair" >&2
    exit 1
  fi
done

package
actual="$(shasum -a 256 "$archive" | awk '{print $1}')"
[[ "$(jq -r '.sha256' "$lock")" == "$actual" ]] || exit 1
[[ "$(jq -r '.sizeBytes' "$lock")" == "$(wc -c < "$archive" | tr -d ' ')" ]] || exit 1
[[ "$(jq -r '.asset' "$lock")" == "$(basename "$archive")" ]] || exit 1
(cd "$fixture/output" && shasum -a 256 -c "$(basename "$checksum")") || exit 1
echo "Packaging publication regression passed"
