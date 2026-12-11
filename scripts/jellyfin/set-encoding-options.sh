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

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
cp "$F" "$TMP"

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

if cmp -s "$F" "$TMP"; then
  echo "jellyfin encoding.xml already up to date"
  exit 0
fi

if [ "${JF_SKIP_RESTART:-0}" != "1" ]; then systemctl stop jellyfin; fi
cp "$F" "$F.bak"
cat "$TMP" > "$F"   # keep original owner/permissions
if [ "${JF_SKIP_RESTART:-0}" != "1" ]; then systemctl start jellyfin; fi
echo "jellyfin encoding.xml updated (backup: $F.bak)"
