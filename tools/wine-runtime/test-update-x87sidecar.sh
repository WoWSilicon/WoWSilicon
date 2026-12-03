#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/x87sidecar-test.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
destination="$fixture/Sources/WoWSiliconSwift/Resources/Patching/x87sidecar"
lock="$fixture/Packaging/X87Sidecar/x87sidecar-lock.json"
mkdir -p "$destination" "$(dirname "$lock")" "$fixture/tools/wine-runtime" "$fixture/bin" "$fixture/payload"
cp "$script_dir/update-x87sidecar.sh" "$fixture/tools/wine-runtime/"
printf 'new binary\n' > "$fixture/payload/x87sidecar"
tar -cJf "$fixture/asset.tar.xz" -C "$fixture/payload" x87sidecar
digest="$(shasum -a 256 "$fixture/asset.tar.xz" | awk '{print $1}')"
jq -n --arg digest "sha256:$digest" '{tag_name:"v-test",assets:[{name:"x87sidecar.tar.xz",browser_download_url:"https://fixture.invalid/asset",digest:$digest}]}' > "$fixture/release.json"
cat > "$fixture/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
url=""
output=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) output="$2"; shift 2 ;;
    https://*) url="$1"; shift ;;
    -*) shift ;;
    *) exit 99 ;;
  esac
done
case "$url" in
  https://api.github.com/repos/athei/x87sidecar/releases/latest)
    cat "$FIXTURE/release.json" ;;
  https://fixture.invalid/asset)
    cp "$FIXTURE/asset.tar.xz" "$output" ;;
  https://raw.githubusercontent.com/athei/x87sidecar/v-test/LICENSE)
    if [[ "${FAIL_LICENSE:-0}" == 1 ]]; then
      printf 'partial license\n' > "$output"
      exit 18
    fi
    printf 'new license\n' > "$output" ;;
  *) exit 99 ;;
esac
EOF
# The fixture is deliberately not an executable; isolate the architecture check.
cat > "$fixture/bin/file" <<'EOF'
#!/usr/bin/env bash
printf 'Mach-O 64-bit executable arm64\n'
EOF
chmod +x "$fixture/bin/curl" "$fixture/bin/file"
export FIXTURE="$fixture"
export PATH="$fixture/bin:$PATH"
printf 'old binary\n' > "$destination/x87sidecar"
printf 'old license\n' > "$destination/LICENSE"
printf 'old version\n' > "$destination/VERSION"
printf 'old lock\n' > "$lock"

if FAIL_LICENSE=1 bash "$fixture/tools/wine-runtime/update-x87sidecar.sh"; then
  echo "Expected license download failure" >&2
  exit 1
fi
for entry in 'x87sidecar:binary' 'LICENSE:license' 'VERSION:version'; do
  if ! printf 'old %s\n' "${entry#*:}" | cmp -s - "$destination/${entry%%:*}"; then
    echo "Failed download changed ${entry%%:*}" >&2
    exit 1
  fi
done
printf 'old lock\n' | cmp -s - "$lock" || exit 1

bash "$fixture/tools/wine-runtime/update-x87sidecar.sh"
cmp "$fixture/payload/x87sidecar" "$destination/x87sidecar"
printf 'new license\n' | cmp -s - "$destination/LICENSE"
printf 'v-test\n' | cmp -s - "$destination/VERSION"
[[ -x "$destination/x87sidecar" ]]
binary_digest="$(shasum -a 256 "$destination/x87sidecar" | awk '{print $1}')"
jq -e --arg asset "$digest" --arg binary "$binary_digest" '.version == "v-test" and .asset == "x87sidecar.tar.xz" and .assetSha256 == $asset and .binarySha256 == $binary' "$lock" >/dev/null
echo "x87sidecar update regression passed"
