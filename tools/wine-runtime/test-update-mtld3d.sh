#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/mtld3d-test.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
manifest="$fixture/Packaging/WineRuntime/runtime-lock.json"
runtime="$fixture/.wine-runtime"
embedded="$runtime/share/wowsilicon/runtime-lock.json"
mkdir -p "$(dirname "$manifest")" "$(dirname "$embedded")" "$runtime/lib" "$fixture/tools/wine-runtime" "$fixture/bin" "$fixture/payload"
cp "$script_dir/update-mtld3d.sh" "$fixture/tools/wine-runtime/"
printf 'new first\n' > "$fixture/payload/first"
printf 'new second\n' > "$fixture/payload/second"
printf 'old first\n' > "$runtime/lib/first"
printf 'old second\n' > "$runtime/lib/second"
first_old="$(shasum -a 256 "$runtime/lib/first" | awk '{print $1}')"
second_old="$(shasum -a 256 "$runtime/lib/second" | awk '{print $1}')"
jq -n --arg first "$first_old" --arg second "$second_old" '{mtld3d:{version:"v-old"},overlays:{mtld3d:[{source:"first",destination:"lib/first",sha256:$first},{source:"second",destination:"lib/second",sha256:$second}]}}' > "$manifest"
cp "$manifest" "$fixture/old-lock.json"
cp "$manifest" "$embedded"
tar -cJf "$fixture/asset.tar.xz" -C "$fixture/payload" first second
digest="$(shasum -a 256 "$fixture/asset.tar.xz" | awk '{print $1}')"
jq -n --arg digest "sha256:$digest" '{tag_name:"v-new",html_url:"https://fixture.invalid/release",assets:[{name:"mtld3d.tar.xz",browser_download_url:"https://fixture.invalid/asset",digest:$digest}]}' > "$fixture/release.json"
cat > "$fixture/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
case "${!#}" in
  https://api.github.com/repos/athei/mtld3d/releases/latest) cat "$FIXTURE/release.json" ;;
  https://fixture.invalid/asset) /bin/cp "$FIXTURE/asset.tar.xz" "$4" ;;
  *) exit 99 ;;
esac
EOF
cat > "$fixture/bin/cp" <<'EOF'
#!/usr/bin/env bash
set -eu
if [[ "${FAIL_COPY:-0}" == 1 && "$1" == -pX && "$2" == */extracted/second ]]; then
  echo "Simulated overlay copy failure" >&2
  exit 1
fi
exec /bin/cp "$@"
EOF
chmod +x "$fixture/bin/curl" "$fixture/bin/cp"
export FIXTURE="$fixture"
export PATH="$fixture/bin:$PATH"

update() { bash "$fixture/tools/wine-runtime/update-mtld3d.sh" "$@"; }
if FAIL_COPY=1 update; then
  echo "Expected overlay copy failure" >&2
  exit 1
fi
cmp "$fixture/old-lock.json" "$manifest" || { echo "Failed copy changed source lock" >&2; exit 1; }
cmp "$fixture/old-lock.json" "$embedded"
printf 'old first\n' | cmp -s - "$runtime/lib/first"
printf 'old second\n' | cmp -s - "$runtime/lib/second"

update
cmp "$fixture/payload/first" "$runtime/lib/first"
cmp "$fixture/payload/second" "$runtime/lib/second"
cmp "$manifest" "$embedded"
first_new="$(shasum -a 256 "$runtime/lib/first" | awk '{print $1}')"
second_new="$(shasum -a 256 "$runtime/lib/second" | awk '{print $1}')"
jq -e --arg first "$first_new" --arg second "$second_new" '.mtld3d.version == "v-new" and .overlays.mtld3d[0].sha256 == $first and .overlays.mtld3d[1].sha256 == $second' "$manifest" >/dev/null
echo "MTLd3D update regression passed"
