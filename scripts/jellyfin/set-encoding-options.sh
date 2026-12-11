#!/usr/bin/env bash
# Enforce Jellyfin hardware transcoding settings (Intel QSV on the N100 iGPU).
#
# Runs INSIDE LXC 105. Applied by Terraform (null_resource.jellyfin_hw_transcoding)
# by piping this file through `pct exec 105 -- bash -s`.
#
# Idempotent: only values listed below are touched; the rest of encoding.xml is kept.
# Jellyfin is restarted only when the file actually changes.
# Rationale and verification: docs/troubleshooting.md §5.
#
# Env overrides (for local testing only):
#   JF_ENCODING_XML  path to encoding.xml (default /etc/jellyfin/encoding.xml)
#   JF_SKIP_RESTART  set to 1 to skip the jellyfin stop/start
set -euo pipefail

F="${JF_ENCODING_XML:-/etc/jellyfin/encoding.xml}"

SETTINGS=(
  "HardwareAccelerationType=qsv"
  "QsvDevice=/dev/dri/renderD128"
  "VaapiDevice=/dev/dri/renderD128"
  "EnableHardwareEncoding=true"
  "PreferSystemNativeHwDecoder=false"
  "EnableIntelLowPowerH264HwEncoder=false"
  "EnableIntelLowPowerHevcHwEncoder=false"
  "AllowHevcEncoding=false"
  "AllowAv1Encoding=false"
  "EnableDecodingColorDepth10Hevc=true"
  "EnableDecodingColorDepth10Vp9=true"
  "EnableDecodingColorDepth10HevcRext=true"
  "EnableDecodingColorDepth12HevcRext=true"
  "EnableTonemapping=true"
  "EnableVppTonemapping=true"
  "TonemappingAlgorithm=bt2390"
  "EnableThrottling=true"
  "EnableSegmentDeletion=true"
)
HW_DECODING_CODECS="h264 vc1 hevc mpeg2video vp8 vp9 av1"

if [ ! -f "$F" ]; then
  echo "ERROR: $F not found. Start Jellyfin once so it creates its config, then re-apply." >&2
  exit 1
fi

# Edit a scratch copy; the final write goes through the original in place
# (keeps inode, symlink, owner, mode and ACLs).
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
cat "$F" > "$TMP"

for kv in "${SETTINGS[@]}"; do
  key="${kv%%=*}" value="${kv#*=}"
  KEY="$key" VALUE="$value" perl -0pi -e '
    my ($k, $v) = ($ENV{KEY}, $ENV{VALUE});
    # Replace <Key>..</Key> or a self-closing/nil <Key ... />; otherwise append before the root close tag.
    s{<\Q$k\E(?:\s[^>]*)?(?:/>|>[^<]*</\Q$k\E>)}{<$k>$v</$k>}
      or s{</EncodingOptions>}{  <$k>$v</$k>\n</EncodingOptions>};
  ' "$TMP"
done

CODECS="$HW_DECODING_CODECS" perl -0pi -e '
  my $list = join("", map { "    <string>$_</string>\n" } split(" ", $ENV{CODECS}));
  my $block = "<HardwareDecodingCodecs>\n$list  </HardwareDecodingCodecs>";
  s{<HardwareDecodingCodecs\s*/>|<HardwareDecodingCodecs>.*?</HardwareDecodingCodecs>}{$block}s
    or s{</EncodingOptions>}{  $block\n</EncodingOptions>};
' "$TMP"

# Verify every value really landed (a malformed file could make the substitutions no-op).
for kv in "${SETTINGS[@]}"; do
  key="${kv%%=*}" value="${kv#*=}"
  if ! grep -qF "<$key>$value</$key>" "$TMP"; then
    echo "ERROR: could not set $key=$value in $F; file left untouched." >&2
    exit 1
  fi
done
for codec in $HW_DECODING_CODECS; do
  if ! C="$codec" perl -0ne 'exit(m{<HardwareDecodingCodecs>(?:(?!</HardwareDecodingCodecs>).)*<string>\Q$ENV{C}\E</string>}s ? 0 : 1)' "$TMP"; then
    echo "ERROR: could not set hardware decoding codec $codec in $F; file left untouched." >&2
    exit 1
  fi
done

restart() { [ "${JF_SKIP_RESTART:-0}" = "1" ] || systemctl "$1" jellyfin; }

if cmp -s "$F" "$TMP"; then
  echo "jellyfin encoding.xml already up to date"
  exit 0
fi

# Back up before touching the service; on any failure from here on, restore the
# original content and bring Jellyfin back (also covers a failed start on the new config).
cat "$F" > "$F.bak"
trap 'rc=$?; rm -f "$TMP"; if [ $rc -ne 0 ]; then cat "$F.bak" > "$F"; restart start || true; fi' EXIT
restart stop
cat "$TMP" > "$F"
restart start
trap - EXIT
rm -f "$TMP"
echo "jellyfin encoding.xml updated (backup: $F.bak)"
