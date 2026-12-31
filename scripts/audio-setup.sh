#!/bin/sh
# audio-setup: find out whether this device can actually make a sound, make sure
# a program asking for audio never hangs or errors when it cannot, and say
# plainly which of those two situations the phone is in.
#
# A phone usually has no ALSA card inside the container: the speaker belongs to
# Android. PulseAudio still has to exist and accept streams, so the desktop and
# Wine do not stall, and it must be honest that the sound is going nowhere. When
# a card is there (a mainline kernel phone, or a USB headset) the same path
# should reach it.
#
# It writes what it found to /etc/exe2arm/audio.json.

set -u

STRICT=0
QUIET=0
for arg in "$@"; do
  case "$arg" in
    --strict) STRICT=1 ;;
    --quiet) QUIET=1 ;;
    --no-tone) NOTONE=1 ;;
    -h|--help)
      cat <<'USAGE'
audio-setup [--quiet] [--strict] [--no-tone]

Reports the ALSA cards, the PulseAudio sinks and the default sink, plays a
one-second tone through the default sink, and states whether sound reaches
hardware, goes to a null sink, or has nowhere to go at all. --strict exits 1
unless the tone actually played. --no-tone skips playback.
USAGE
      exit 0 ;;
  esac
done

say() { [ "$QUIET" = "1" ] || printf '%s\n' "$*"; }

STATE_DIR=/etc/exe2arm
JSON="$STATE_DIR/audio.json"
mkdir -p "$STATE_DIR" 2>/dev/null || JSON=/tmp/audio.json

# --- 1. what ALSA can see ---------------------------------------------------
CARDS=""
if [ -r /proc/asound/cards ]; then
  CARDS=$(sed -n 's/^ *[0-9][0-9]* \[\([^]]*\)\].*/\1/p' /proc/asound/cards | tr '\n' ' ')
  CARDS=$(echo "$CARDS" | sed 's/ *$//')
fi

# --- 2. is there a sound server, and what does it offer --------------------
SERVER=""
SINKS=""
DEFAULT_SINK=""
if command -v pactl >/dev/null 2>&1; then
  if pactl info >/tmp/pactl.info 2>/dev/null; then
    SERVER=$(sed -n 's/^Server Name: *//p' /tmp/pactl.info | head -1)
    DEFAULT_SINK=$(sed -n 's/^Default Sink: *//p' /tmp/pactl.info | head -1)
    SINKS=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | tr '\n' ' ')
    SINKS=$(echo "$SINKS" | sed 's/ *$//')
  fi
fi

# --- 2b. a card with no sink gets one --------------------------------------
# PulseAudio normally finds a card through udev. Under proot there may be no
# udev at all, so a phone that does expose a card could still show no sink.
# When that happens, ask ALSA for the card directly.
if [ -n "$CARDS" ] && [ -n "$SERVER" ]; then
  case "$SINKS" in
    *alsa_output*) ;;
    *)
      pactl load-module module-alsa-sink device=hw:0,0 sink_name=card0 \
        >/tmp/pactl-card 2>&1 || true
      SINKS=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | tr '\n' ' ')
      SINKS=$(echo "$SINKS" | sed 's/ *$//')
      DEFAULT_SINK=$(pactl info 2>/dev/null | sed -n 's/^Default Sink: *//p' | head -1)
      ;;
  esac
fi

# --- 3. does a tone actually play ------------------------------------------
TONE="not tested"
if [ -z "${NOTONE:-}" ] && [ -n "$DEFAULT_SINK" ] && command -v speaker-test >/dev/null 2>&1; then
  if timeout 25 speaker-test -D pulse -t sine -f 440 -l 1 -c 2 >/tmp/tone.log 2>&1; then
    TONE="played on $DEFAULT_SINK"
  else
    TONE="failed on $DEFAULT_SINK"
  fi
fi

# --- 4. the verdict --------------------------------------------------------
VERDICT=none
WHY="no sound server is running, so a program asking for audio will fail"

case "$DEFAULT_SINK" in
  alsa_output.*)
    VERDICT=hardware
    WHY="sound goes to the card through $DEFAULT_SINK"
    ;;
  auto_null*|*.null|*null*)
    VERDICT=null
    WHY="there is no sound card, so a null sink accepts the stream and discards it; nothing reaches a speaker"
    ;;
  "")
    if [ -n "$SERVER" ]; then
      VERDICT=unproven
      WHY="the sound server is up but offers no sink"
    fi
    ;;
  *)
    VERDICT=unproven
    WHY="the default sink is $DEFAULT_SINK, which is neither a card nor a null sink"
    ;;
esac

say "alsa cards:   ${CARDS:-none}"
say "sound server: ${SERVER:-not running}"
say "sinks:        ${SINKS:-none}"
say "default sink: ${DEFAULT_SINK:-none}"
say "tone test:    $TONE"
say "verdict:      $VERDICT ($WHY)"

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
cat > "$JSON" <<JSONEOF
{
  "alsa_cards": "$(json_escape "$CARDS")",
  "sound_server": "$(json_escape "$SERVER")",
  "sinks": "$(json_escape "$SINKS")",
  "default_sink": "$(json_escape "$DEFAULT_SINK")",
  "tone": "$(json_escape "$TONE")",
  "verdict": "$VERDICT",
  "why": "$(json_escape "$WHY")"
}
JSONEOF

if [ "$STRICT" = "1" ]; then
  case "$TONE" in
    played*) ;;
    *) exit 1 ;;
  esac
fi
exit 0
