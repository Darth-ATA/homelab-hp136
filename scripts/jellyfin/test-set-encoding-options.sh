#!/usr/bin/env bash
# Local tests for set-encoding-options.sh (no Jellyfin; systemctl is stubbed for restart tests).
# Usage: bash scripts/jellyfin/test-set-encoding-options.sh
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/set-encoding-options.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAIL=0

run() { JF_SKIP_RESTART=1 JF_ENCODING_XML="$1" bash "$SCRIPT" 2>&1; }
check() { if eval "$2"; then echo "ok   - $1"; else echo "FAIL - $1"; FAIL=1; fi; }

# Baseline as found on the homelab: HW accel off, QsvDevice missing,
# self-closing codecs list, a nil element.
cat > "$WORK/reverted.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<EncodingOptions xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <EncodingThreadCount>-1</EncodingThreadCount>
  <EnableThrottling>false</EnableThrottling>
  <HardwareAccelerationType>none</HardwareAccelerationType>
  <VaapiDevice>/dev/dri/renderD128</VaapiDevice>
  <EnableTonemapping>false</EnableTonemapping>
  <TonemappingAlgorithm xsi:nil="true" />
  <HardwareDecodingCodecs />
</EncodingOptions>
EOF
cp "$WORK/reverted.xml" "$WORK/reverted.orig"

out="$(run "$WORK/reverted.xml")"; rc=$?
check "reverted config: exit 0 and reports update" '[ $rc -eq 0 ] && [[ "$out" == *"updated"* ]]'
check "reverted config: HardwareAccelerationType=qsv" 'grep -q "<HardwareAccelerationType>qsv</HardwareAccelerationType>" "$WORK/reverted.xml"'
check "missing key appended (QsvDevice)" 'grep -q "<QsvDevice>/dev/dri/renderD128</QsvDevice>" "$WORK/reverted.xml"'
check "nil element replaced (TonemappingAlgorithm)" 'grep -q "<TonemappingAlgorithm>bt2390</TonemappingAlgorithm>" "$WORK/reverted.xml"'
check "self-closing codecs list filled" 'grep -q "<string>hevc</string>" "$WORK/reverted.xml" && ! grep -q "<HardwareDecodingCodecs />" "$WORK/reverted.xml"'
check "unrelated keys preserved" 'grep -q "<EncodingThreadCount>-1</EncodingThreadCount>" "$WORK/reverted.xml"'
check "backup holds the original" 'grep -q "<HardwareAccelerationType>none</HardwareAccelerationType>" "$WORK/reverted.xml.bak"'
check "no staging files left behind" '[ -z "$(ls "$WORK" | grep "\.new\.")" ]'
if command -v xmllint >/dev/null; then
  check "result is well-formed XML" 'xmllint --noout "$WORK/reverted.xml"'
fi

cp "$WORK/reverted.xml" "$WORK/before-second-run.xml"
out="$(run "$WORK/reverted.xml")"; rc=$?
check "second run: idempotent, reports up to date" '[ $rc -eq 0 ] && [[ "$out" == *"already up to date"* ]]'
check "second run: file byte-identical" 'cmp -s "$WORK/reverted.xml" "$WORK/before-second-run.xml"'

perl -pe 's#>qsv<#>none<#' "$WORK/before-second-run.xml" > "$WORK/target.xml"
ln -s "$WORK/target.xml" "$WORK/link.xml"
run "$WORK/link.xml" >/dev/null
check "symlinked config: link preserved" '[ -L "$WORK/link.xml" ]'
check "symlinked config: written through to target" 'grep -q ">qsv<" "$WORK/target.xml"'

printf '<?xml version="1.0"?>\n<EncodingOptions>\n  <EnableThrottling>false</EnableThrottling>\n' > "$WORK/truncated.xml"
cp "$WORK/truncated.xml" "$WORK/truncated.orig"
out="$(run "$WORK/truncated.xml")"; rc=$?
check "truncated file: fails with error" '[ $rc -ne 0 ] && [[ "$out" == *"ERROR: could not set"* ]]'
check "truncated file: left untouched" 'cmp -s "$WORK/truncated.xml" "$WORK/truncated.orig"'

out="$(run "$WORK/does-not-exist.xml")"; rc=$?
check "missing file: fails with explicit error" '[ $rc -eq 1 ] && [[ "$out" == *"not found"* ]]'

: > "$WORK/empty.xml"
printf '<?xml version="1.0"?>\n<EncodingOptions />\n' > "$WORK/self-closing.xml"
for fixture in empty self-closing; do
  file="$WORK/$fixture.xml"
  cp "$file" "$file.orig"
  out="$(run "$file")"; rc=$?
  check "$fixture file: fails with error" '[ $rc -ne 0 ] && [[ "$out" == *"ERROR: could not set"* ]]'
  check "$fixture file: left untouched" 'cmp -s "$file" "$file.orig" && [ ! -e "$file.bak" ]'
done

# Leave the corrected scalar values in place, but make codec insertion impossible.
perl -0pe 's{^  <HardwareDecodingCodecs>.*?</HardwareDecodingCodecs>\n}{}ms; s{^</EncodingOptions>\n}{}m' \
  "$WORK/before-second-run.xml" > "$WORK/no-codecs.xml"
cp "$WORK/no-codecs.xml" "$WORK/no-codecs.orig"
out="$(run "$WORK/no-codecs.xml")"; rc=$?
check "missing codec block and root close: fails codec verification" '[ $rc -ne 0 ] && [[ "$out" == *"ERROR: could not set hardware decoding codec"* ]]'
check "missing codec block and root close: left untouched" 'cmp -s "$WORK/no-codecs.xml" "$WORK/no-codecs.orig" && [ ! -e "$WORK/no-codecs.xml.bak" ]'

mkdir "$WORK/bin"
cat > "$WORK/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_WORK/calls"
if [ "$1" = stop ] && [ "$STUB_FAIL_STOP" = 1 ]; then
  exit 1
fi
if [ "$1" = start ] && [ "$STUB_FAIL_START_ONCE" = 1 ] && [ ! -e "$STUB_WORK/failed-start" ]; then
  : > "$STUB_WORK/failed-start"
  exit 1
fi
EOF
chmod +x "$WORK/bin/systemctl" || exit 1

run_with_restart() (
  file="$1"
  shift
  unset JF_SKIP_RESTART
  # Do not risk calling a real systemctl if the stub could not be created.
  [ -x "$WORK/bin/systemctl" ] || exit 1
  env PATH="$WORK/bin:$PATH" JF_ENCODING_XML="$file" STUB_WORK="$WORK" \
    STUB_FAIL_START_ONCE=0 STUB_FAIL_STOP=0 "$@" bash "$SCRIPT" 2>&1
)

cp "$WORK/reverted.orig" "$WORK/restart.xml"
out="$(run_with_restart "$WORK/restart.xml")"; rc=$?
check "restart: exit 0 and reports update" '[ $rc -eq 0 ] && [[ "$out" == *"updated"* ]]'
check "restart: stops and starts Jellyfin exactly once" 'cmp -s "$WORK/calls" <(printf "%s\n" "stop jellyfin" "start jellyfin")'
check "restart: installs QSV config" 'grep -q "<HardwareAccelerationType>qsv</HardwareAccelerationType>" "$WORK/restart.xml"'

: > "$WORK/calls"
out="$(run_with_restart "$WORK/restart.xml")"; rc=$?
check "no-op with restart enabled: exit 0 and reports up to date" '[ $rc -eq 0 ] && [[ "$out" == *"already up to date"* ]]'
check "no-op with restart enabled: no systemctl calls" '[ ! -s "$WORK/calls" ]'

: > "$WORK/calls"
cp "$WORK/reverted.orig" "$WORK/start-failure.xml"
out="$(run_with_restart "$WORK/start-failure.xml" STUB_FAIL_START_ONCE=1)"; rc=$?
check "failed start: exits non-zero" '[ $rc -ne 0 ]'
check "failed start: original config restored" 'cmp -s "$WORK/start-failure.xml" "$WORK/reverted.orig"'
check "failed start: retries start after rollback" 'cmp -s "$WORK/calls" <(printf "%s\n" "stop jellyfin" "start jellyfin" "start jellyfin")'

: > "$WORK/calls"
cp "$WORK/reverted.orig" "$WORK/stop-failure.xml"
out="$(run_with_restart "$WORK/stop-failure.xml" STUB_FAIL_STOP=1)"; rc=$?
check "failed stop: exits non-zero" '[ $rc -ne 0 ]'
check "failed stop: original config byte-identical" 'cmp -s "$WORK/stop-failure.xml" "$WORK/reverted.orig"'
check "failed stop: attempts to start Jellyfin again" 'cmp -s "$WORK/calls" <(printf "%s\n" "stop jellyfin" "start jellyfin")'

exit $FAIL
