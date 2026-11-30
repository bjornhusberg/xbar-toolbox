#!/bin/bash
# <xbar.title>Toolbox</xbar.title>
# <xbar.desc>Gear menu: headset settings via headsetcontrol, and running keymap.</xbar.desc>
# <xbar.dependencies>headsetcontrol</xbar.dependencies>
# <xbar.var>string(VAR_GHE_HOST=""): GitHub Enterprise host for the notification badge. Leave empty to disable.</xbar.var>
# <xbar.var>number(VAR_CLAUDE_TOTAL=0): Claude total in codeburn cost terms: balance you read on the billing page + codeburn month cost at that moment. 0 disables the row.</xbar.var>
# <xbar.var>string(VAR_HOTSPOT_SSID=""): Name of your phone hotspot network. Its password is read from the Keychain (service xbar-wifi, account = name). Empty hides the row.</xbar.var>

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SIDETONE="$HOME/bin/sidetone"
KEYMAP="$HOME/bin/keymap"
COPILOT="$HOME/bin/copilot-aic"
CONFIG_DIR="$HOME/.config/xbar-toolbox"
CACHE_DIR="$CONFIG_DIR/cache"
LOGS_DIR="$CONFIG_DIR/logs"
HIDE_FLAG="$CONFIG_DIR/.hide-all"  # present = toolbar shows only the battery
CACHE_TTL=900        # composite icon: 15 minutes
COPILOT_TTL=600      # copilot data: 10 minutes
COPILOT_ICON_MIN_PCT=25  # show the toolbar donut from this daily usage percentage
AUDIO_DEVICE_TTL=30  # audio device name: 30 seconds
COPILOT_PCT_CACHE="$CACHE_DIR/copilot_pct"
COPILOT_STATS_CACHE="$CACHE_DIR/copilot_stats.txt"
AUDIO_DEVICE_CACHE="$CACHE_DIR/audio_device"
NOTIF_CACHE="$CACHE_DIR/notifications.tsv"
NOTIF_TTL=60         # unread GHE notifications: 1 minute
NOTIF_HOST="${VAR_GHE_HOST:-}"
CLAUDE_TTL=600       # Claude cost from codeburn: 10 minutes

mkdir -p "$CACHE_DIR"
mkdir -p "$LOGS_DIR"

# Actions are run by xbar as: toolbox.sh run <args...>
if [ "$1" = "run" ]; then
  shift
  case "$1" in
    sidetone) "$SIDETONE" "$2" ;;
    keymap) "$KEYMAP" ;;
    wifi)
      networksetup -setairportnetwork en0 "$2" "$(security find-generic-password -s xbar-wifi -a "$2" -w)" ;;
    wifi-disconnect)
      swift - <<'SWIFT'
import CoreWLAN
CWWiFiClient.shared().interface()?.disassociate()
SWIFT
      ;;
    lock)
      # Private login.framework call
      swift - <<'SWIFT'
import Foundation
guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
      let symbol = dlsym(handle, "SACLockScreenImmediate") else { exit(1) }
typealias LockScreen = @convention(c) () -> Void
unsafeBitCast(symbol, to: LockScreen.self)()
SWIFT
      ;;
    mute) osascript -e "set volume with output muted" ;;
    unmute) osascript -e "set volume without output muted" ;;
    lowpower)
      # sudoer NOPASSWD!
      osascript -e "do shell script \"sudo pmset -b lowpowermode $2\"" ;;
    awake)
      if [ "$(osascript -e 'tell application "Amphetamine" to session is active')" = "true" ]; then
        osascript -e 'tell application "Amphetamine" to end session'
      else
        osascript -e 'tell application "Amphetamine" to start new session'
      fi ;;
    ghclear)
      # Marks every notification on host $2 as read, then empties the local list so the icon goes away.
      GH_HOST="$2" gh api --method PUT notifications >/dev/null && : > "$NOTIF_CACHE" ;;
    mail) open -a Mail ;;
    outlook) open -a "Microsoft Outlook" ;;
    teams)
      # `open -a` needs no Automation permission (AppleScript does, per account); `open -b` does not raise it.
      # Failures are kept in $CACHE_DIR/action.log, since click actions otherwise discard their output.
      open -a "Microsoft Teams" 2>>"$LOGS_DIR/action.log" \
        || osascript -e 'tell application id "com.microsoft.teams2" to activate' 2>>"$LOGS_DIR/action.log" ;;
    hide)
      if [ -f "$HIDE_FLAG" ]; then rm -f "$HIDE_FLAG"; else : > "$HIDE_FLAG"; fi ;;
  esac >/dev/null 2>&1
  exit 0
fi

# --- State detection --------------------------------------------------------

is_amphetamine_active() {
  if pgrep -x -u "$(id -u)" Amphetamine >/dev/null 2>/dev/null; then
    [ "$(osascript -e 'tell application "Amphetamine" to session is active' 2>/dev/null)" = "true" ]
    return $?
  fi
  return 1
}

# Returns "battery-{level}" or "none"
get_battery_state() {
  pmout=$(pmset -g batt 2>/dev/null)
  battery_percent=$(echo "$pmout" | grep -Eo '[0-9]+%' | head -1 | tr -d '%')
  if [ -z "$battery_percent" ]; then
    echo "none"  # no battery (desktop Mac)
    return
  fi
  level=$(( (battery_percent + 5) / 10 * 10 ))
  # Plugged in counts as charging, including when full or holding at a limit.
  if echo "$pmout" | grep -q "'AC Power'"; then
    echo "charging-$level"
  else
    echo "battery-$level"
  fi
}

# Returns "hotspot", "disconnected", or "connected"
get_wifi_state() {
  if [ "$(route -n get default 2>/dev/null | awk '/gateway:/ {print $2}')" = "172.20.10.1" ]; then
    echo "hotspot"
  elif ipconfig getsummary en0 2>/dev/null | grep -q "SSID :"; then
    echo "connected"
  else
    echo "disconnected"
  fi
}

# Prints the current audio output device class: speaker | headphones
detect_audio_device() {
  local device
  device=$(swift - <<'SWIFT' 2>/dev/null
import CoreAudio
var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
var id: AudioDeviceID = 0; var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &sz, &id)
addr.mSelector = kAudioObjectPropertyName; sz = UInt32(MemoryLayout<CFString>.size)
var ref: Unmanaged<CFString>? = nil
AudioObjectGetPropertyData(id, &addr, 0, nil, &sz, &ref)
print(ref?.takeRetainedValue() as String? ?? "")
SWIFT
)
  case "$device" in
    *MacBook*|*Built*in*|*Speaker*|"") echo "speaker" ;;
    *) echo "headphones" ;;
  esac
}

# Returns "none" (muted), "speaker" or "headphones".
# Muted check is always live. Device name uses stale-while-revalidate (TTL 30s).
get_audio_state() {
  if [ "$(osascript -e 'output muted of (get volume settings)' 2>/dev/null)" = "true" ]; then
    echo "none"; return
  fi
  local age
  if [ -f "$AUDIO_DEVICE_CACHE" ]; then
    age=$(( $(date +%s) - $(stat -f%m "$AUDIO_DEVICE_CACHE") ))
    if [ "$age" -lt "$AUDIO_DEVICE_TTL" ]; then
      cat "$AUDIO_DEVICE_CACHE"; return  # fresh
    fi
    # Stale: serve immediately, refresh in background
    cat "$AUDIO_DEVICE_CACHE"
    (detect_audio_device > "${AUDIO_DEVICE_CACHE}.tmp" \
      && mv "${AUDIO_DEVICE_CACHE}.tmp" "$AUDIO_DEVICE_CACHE") &
    disown $!
  else
    # First run: block
    detect_audio_device | tee "$AUDIO_DEVICE_CACHE"
  fi
}

# Fetches Copilot AIC data into cache files. Non-blocking: triggers background
# refresh on cache miss and returns immediately using whatever is cached.
fetch_copilot_now() {
  local json
  json=$("$COPILOT" --json 2>/dev/null)
  COPILOT_JSON="$json" python3 - "$COPILOT_PCT_CACHE.tmp" "$COPILOT_STATS_CACHE.tmp" "$COPILOT_ICON_MIN_PCT" <<'PYEOF'
import json, os, sys
pct_path, stats_path, min_pct = sys.argv[1], sys.argv[2], float(sys.argv[3])

def amount(v):
    return "over budget by %s AIC" % format(-v, ",.0f") if round(v) < 0 else format(v, ",.0f") + " AIC"

try:
    d = json.loads(os.environ.get("COPILOT_JSON", ""))
except ValueError:
    d = {}
if not d or d.get("used_today", 0) <= 0:
    open(pct_path, "w").close(); open(stats_path, "w").close()
    sys.exit(0)
pct = d["used_today_pct"]
# The toolbar donut is only drawn from min_pct usage; the stats rows always show.
open(pct_path, "w").write("%.6f\n" % pct if pct >= min_pct else "")
lines = [
    "Copilot (%d%% used)" % (d["used_today_pct"]),
    "-- %s · working day %d of %d | refresh=true" % (d["month"], d["worked_days"], d["days_total"]),
    "-- --- | refresh=true",
    "-- Monthly budget: %s AIC | refresh=true" % format(d["monthly_budget"], ","),
    "-- Used this month: %s AIC (%.0f%%) | refresh=true" % (format(d["used_month"], ",.0f"), d["used_month_pct"]),
    "-- Remaining: " + amount(d["remaining_month"]) + " | refresh=true",
    "-- --- | refresh=true",
    "-- Baseline per working day: %s AIC | refresh=true" % format(d["ideal_daily"], ",.0f"),
    "-- Today's budget: %s AIC | refresh=true" % format(d["todays_budget"], ",.0f"),
    "-- Used today: %s AIC (%.0f%%) | refresh=true" % (format(d["used_today"], ",.0f"), pct),
    "-- Remaining: " + amount(d["remaining_today"]) + " | refresh=true",
]
open(stats_path, "w").write("\n".join(lines) + "\n")
PYEOF
  if [ -f "$COPILOT_PCT_CACHE.tmp" ] && [ -f "$COPILOT_STATS_CACHE.tmp" ]; then
    mv "$COPILOT_PCT_CACHE.tmp" "$COPILOT_PCT_CACHE"; mv "$COPILOT_STATS_CACHE.tmp" "$COPILOT_STATS_CACHE"
  fi
}

# Non-blocking: refreshes the Copilot cache in the background when it is stale.
get_copilot_data() {
  if [ -f "$COPILOT_PCT_CACHE" ] \
      && [ $(( $(date +%s) - $(stat -f%m "$COPILOT_PCT_CACHE") )) -lt $COPILOT_TTL ]; then
    return  # fresh
  fi
  [ -f "$COPILOT_PCT_CACHE" ]   || printf '' > "$COPILOT_PCT_CACHE"
  [ -f "$COPILOT_STATS_CACHE" ] || printf '' > "$COPILOT_STATS_CACHE"
  (fetch_copilot_now) &
  disown $!
}

# Month-to-date and today's Claude cost from codeburn, cached as "month=<USD>" and "today=<USD>".
fetch_claude_now() {
  local out
  out=$(codeburn status --format json 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print("month=%.2f" % d["month"]["cost"])
    print("today=%.2f" % d["today"]["cost"])
except Exception:
    pass')
  [ -n "$out" ] && echo "$out" > "${CLAUDE_CACHE}.tmp" && mv "${CLAUDE_CACHE}.tmp" "$CLAUDE_CACHE"
}

get_claude_spend() {
  $claude_enabled || return
  if [ -f "$CLAUDE_CACHE" ] \
      && [ $(( $(date +%s) - $(stat -f%m "$CLAUDE_CACHE") )) -lt $CLAUDE_TTL ]; then
    return  # fresh
  fi
  [ -f "$CLAUDE_CACHE" ] || : > "$CLAUDE_CACHE"
  (fetch_claude_now) &
  disown $!
}

# Unread count from the Dock badge of an app in this login session; 0 when not running or not badged.
badge_count() {
  local asn label
  asn=$(lsappinfo find bundleid="$1" 2>/dev/null)
  [ -n "$asn" ] || { echo 0; return; }
  label=$(lsappinfo info -only StatusLabel -app "$asn" 2>/dev/null | sed -nE 's/.*"label"="([^"]*)".*/\1/p')
  case "$label" in
    ""|0) echo 0 ;;
    *[!0-9]*) echo 1 ;;  # a badge without a number (e.g. a dot)
    *) echo "$label" ;;
  esac
}

# Unread GitHub Enterprise notifications, cached as "title<TAB>repo<TAB>web url".
# Non-blocking: refreshes in the background when the cache is stale.
get_notifications() {
  [ -n "$NOTIF_HOST" ] || return
  if [ -f "$NOTIF_CACHE" ] \
      && [ $(( $(date +%s) - $(stat -f%m "$NOTIF_CACHE") )) -lt $NOTIF_TTL ]; then
    return  # fresh
  fi
  [ -f "$NOTIF_CACHE" ] || printf '' > "$NOTIF_CACHE"
  (
    local out
    if out=$(GH_HOST="$NOTIF_HOST" gh api notifications --jq \
        '.[] | [.subject.title, .repository.full_name, (.subject.url // "")] | @tsv' 2>/dev/null); then
      echo "$out" | sed -E 's#https://[^/]+/(api/v3/)?repos/([^/]+/[^/]+)/pulls/#https://'"$NOTIF_HOST"'/\2/pull/#; s#https://[^/]+/(api/v3/)?repos/([^/]+/[^/]+)/issues/#https://'"$NOTIF_HOST"'/\2/issues/#' \
        | sed '/^$/d' > "${NOTIF_CACHE}.tmp" \
        && mv "${NOTIF_CACHE}.tmp" "$NOTIF_CACHE"
    else
      touch "$NOTIF_CACHE"  # keep the old list, retry after the TTL
    fi
  ) &
  disown $!
}

# Prints "<availability><TAB><unread count>" for the signed-in Teams account, or nothing.
# Read from the latest Teams log, where the first account entry is the main one.
# Teams reports PresenceUnknown that should be ignored ([^P])
get_teams_state() {
  pgrep -x -u "$(id -u)" MSTeams >/dev/null 2>&1 || return
  local logdir="$HOME/Library/Group Containers/UBF8T346G9.com.microsoft.teams/Library/Application Support/Logs"
  local log line
  while IFS= read -r log; do
    line=$(tail -c 300000 "$log" 2>/dev/null | grep -a "BroadcastGlobalState.*availability: [^P].*unread notification count" | tail -1)
    [ -n "$line" ] && break
  done < <(ls -t "$logdir"/MSTeams_*.log 2>/dev/null | head -2)
  [ -n "$line" ] || return
  # Teams logs the state at least every 5 minutes, so anything older is stale. Its log timestamps do not
  # match the system clock, so compare the state line with the last line of the same file, and use the
  # file's mtime to see that Teams is still writing.
  local logged last state
  [ $(( $(date +%s) - $(stat -f%m "$log") )) -lt 600 ] || return
  last=$(tail -n 1 "$log" | cut -c1-19)
  logged=$(date -j -f "%Y-%m-%dT%H:%M:%S" "${line:0:19}" +%s 2>/dev/null) || return
  last=$(date -j -f "%Y-%m-%dT%H:%M:%S" "$last" +%s 2>/dev/null) || return
  [ $(( last - logged )) -lt 600 ] || return
  local incall=$(pmset -g assertions | grep -i "Microsoft Teams.*Call in progress")
  if [ -n "$incall" ]; then
    echo "$line" | sed -nE 's/^[^{]*\{ availability: ([^P][A-Za-z]+), unread notification count: ([0-9]+) \}.*/InACall\t\2/p'
  else
    echo "$line" | sed -nE 's/^[^{]*\{ availability: ([^P][A-Za-z]+), unread notification count: ([0-9]+) \}.*/\1\t\2/p'
  fi
}

# Returns composite icon as base64. Uses stale-while-revalidate (TTL 15 min).
get_icon() {
  local amph_active="$1" battery_state="$2" wifi_state="$3" \
        audio_state="$4" copilot_pct="$5" notif_active="$6" \
        teams_badge="$7" mail_count="$8" outlook_count="$9" \
        claude_pct="${10}" lowpower_active="${11}"
  local cache_key="bar"

  [ "$teams_badge"  != "none"         ] && cache_key="${cache_key}-teams-${teams_badge}"
  [ "$notif_active"  = "true"         ] && cache_key="${cache_key}-notif"
  [ "$amph_active"   = "true"         ] && cache_key="${cache_key}-coffee"
  [ "$wifi_state"    = "disconnected" ] && cache_key="${cache_key}-wifi"
  [ "$wifi_state"    = "hotspot"      ] && cache_key="${cache_key}-hotspot"
  [ "$audio_state"  != "none"         ] && cache_key="${cache_key}-${audio_state}"
  [ "$lowpower_active" = "true"         ] && cache_key="${cache_key}-lowpower"
  if [ -n "$copilot_pct" ]; then
    cache_key="${cache_key}-copilot-$(printf "%.0f" "$copilot_pct")"
  fi
  [ -n "$claude_pct" ] && cache_key="${cache_key}-claude-$(printf "%.0f" "$claude_pct")"
  [ "${mail_count:-0}${outlook_count:-0}" != 00 ] && cache_key="${cache_key}-mail-${mail_count:-0}-${outlook_count:-0}"
  [ "$battery_state" != "none" ] && cache_key="${cache_key}-${battery_state}"

  local cache_file="$CACHE_DIR/${cache_key}.b64"
  local age

  if [ -f "$cache_file" ]; then
    age=$(( $(date +%s) - $(stat -f%m "$cache_file") ))
    if [ "$age" -lt "$CACHE_TTL" ]; then
      cat "$cache_file"; return  # fresh
    fi
    # Stale: serve immediately, regenerate in background
    cat "$cache_file"
    ("$CONFIG_DIR/render-icon" "$amph_active" "$battery_state" "$wifi_state" \
        "$audio_state" "${copilot_pct:-0}" "$notif_active" \
        "$teams_badge" "${mail_count:-0}" "${outlook_count:-0}" \
        "${claude_pct:-none}" "${lowpower_active:false}"\
      > "${cache_file}.tmp" && mv "${cache_file}.tmp" "$cache_file") &
    disown $!
  else
    # First run: block until generated
    local icon_b64
    icon_b64=$("$CONFIG_DIR/render-icon" "$amph_active" "$battery_state" \
                 "$wifi_state" "$audio_state" "${copilot_pct:-0}" "$notif_active" \
                 "$teams_badge" "${mail_count:-0}" "${outlook_count:-0}" \
                 "${claude_pct:-none}" "${lowpower_active:false}")
    if [ -n "$icon_b64" ]; then
      echo "$icon_b64" > "$cache_file"
      echo "$icon_b64"
    fi
  fi
}

# --- Main -------------------------------------------------------------------

amph_running=false
amph_active=false
if pgrep -x -u "$(id -u)" Amphetamine >/dev/null; then
  amph_running=true
  is_amphetamine_active && amph_active=true
fi

foreground_app=$(lsappinfo info -only name "$(lsappinfo front)")
battery_state=$(get_battery_state)
wifi_state=$(get_wifi_state)
audio_state=$(get_audio_state)
get_copilot_data
copilot_pct=$(tr -d '[:space:]' < "$COPILOT_PCT_CACHE" 2>/dev/null)
copilot_stats_active=false
[ -s "$COPILOT_STATS_CACHE" ] && copilot_stats_active=true
pmout=$(pmset -g batt 2>/dev/null)
battery_percent=$(echo "$pmout" | grep -Eo '[0-9]+%' | head -1 | tr -d '%')
battery_remaining=$(echo "$pmout" | grep -Eo '[0-9]+:[0-9]+ remaining' | head -1)
battery_discharging=$(echo "$pmout" | grep "'Battery Power'")
lowpower_active=false
lowpower_available=false
if [ -n "$battery_discharging" ]; then
  lowpower_available=true
  if pmset -g | grep -Eq 'lowpowermode[[:space:]]+1'; then
    lowpower_active=true
  fi
fi

# xbar passes its settings as environment variables, but only for the settings it knew when it loaded
# the plugin, so fall back to its saved settings file.
setting_var() {
  local v="${!1:-}"
  [ -n "$v" ] || v=$(sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",}]*\).*/\1/p" "$0.vars.json" 2>/dev/null | head -1)
  printf '%s' "$v"
}

if [ "$1" = "stats" ]; then
  fetch_copilot_now
  CLAUDE_CACHE="$CACHE_DIR/claude_codeburn.txt"
  case "$(setting_var VAR_CLAUDE_TOTAL)" in ""|0|0.0|0.00|*[!0-9.]*) ;; *) fetch_claude_now ;; esac
  exit 0
fi

VAR_CLAUDE_TOTAL=$(setting_var VAR_CLAUDE_TOTAL)
claude_enabled=false
case "${VAR_CLAUDE_TOTAL:-}" in ""|0|0.0|0.00|*[!0-9.]*) ;; *) claude_enabled=true ;; esac
CLAUDE_CACHE="$CACHE_DIR/claude_codeburn.txt"
claude_pct=""
if $claude_enabled; then
  get_claude_spend
  if [ -s "$CLAUDE_CACHE" ]; then
    # Donut: today's cost as a share of the budget at the start of today (total - month before today).
    claude_pct=$(awk -F= -v t="$VAR_CLAUDE_TOTAL" '
      /^month=/ { m = $2 } /^today=/ { d = $2 }
      END { if (d + 0 <= 0) print ""; else { s = t - m + d; if (s <= 0) print 100; else { p = d / s * 100; if (p > 100) p = 100; printf "%.1f", p } } }' "$CLAUDE_CACHE")
  fi
fi

mail_foreground=$(echo "$foreground_app" | grep "\"Mail\"")
if [ -z "$mail_foreground" ]; then
  mail_count=$(badge_count com.apple.mail)
fi

outlook_foreground=$(echo "$foreground_app" | grep "\"Microsoft Outlook\"")
if [ -z "$outlook_foreground" ]; then
  outlook_count=$(badge_count com.microsoft.Outlook)
fi

get_notifications
notif_active=false
[ -n "$NOTIF_HOST" ] && [ -s "$NOTIF_CACHE" ] && notif_active=true

teams_foreground=$(echo "$foreground_app" | grep "\"Microsoft Teams\"")
if [ -z "$teams_foreground" ]; then
  teams_state=$(get_teams_state)
  IFS=$'\t' read -r teams_availability teams_unread <<< "$teams_state"
  # Teams icon state: none | away (amber badge) | unread (bubble icon) | awayunread (both).
  teams_badge=none
  case "$teams_availability" in
    ""|Available|AvailableIdle|InACall) ;;
    *) teams_badge=away ;;
  esac
  if [ "${teams_unread:-0}" -gt 0 ]; then
    if [ "$teams_badge" = away ]; then teams_badge=awayunread; else teams_badge=unread; fi
  fi
fi

hide_all=false
[ -f "$HIDE_FLAG" ] && hide_all=true
if $hide_all; then
  # Only the battery survives (render-icon shows it regardless when nothing else is showing).
  icon_b64=$(get_icon false "$battery_state" connected none "" false none)
else
  icon_b64=$(get_icon "$amph_active" "$battery_state" "$wifi_state" "$audio_state" "$copilot_pct" "$notif_active" "$teams_badge" "$mail_count" "$outlook_count" "$claude_pct" "$lowpower_active")
fi
echo "| image=$icon_b64"

echo "---"

# Battery status
if [ -n "battery_discharging" ]; then
  if [ -n "$battery_remaining" ]; then
    echo "Battery: $battery_percent% ($battery_remaining) | refresh=true"
  else
    echo "Battery: $battery_percent% | refresh=true"
  fi
else
  echo "Battery: $battery_percent% (charging) | refresh=true"
fi

echo "---"

# GitHub
if $notif_active; then
  echo "GitHub ($(wc -l < "$NOTIF_CACHE" | tr -d ' ') unread)"
  echo "--Inbox | href=https://$NOTIF_HOST/notifications"
  while IFS=$'\t' read -r title repo url; do
    [ -n "$title" ] || continue
    title=${title//|/¦}
    if [ -n "$url" ]; then
      echo "--${repo##*/}: ${title:0:60} | href=$url"
    else
      echo "--${repo##*/}: ${title:0:60} | href=https://$NOTIF_HOST/notifications"
    fi
  done < "$NOTIF_CACHE"
  echo "-- ---"
  echo "--Clear all | bash='$0' param1=run param2=ghclear param3=$NOTIF_HOST terminal=false refresh=true"
fi

# Teams info row
if [ -n "$teams_availability" ]; then
  status=$(echo "$teams_availability" | sed -E 's/([A-Z])/ \1/g' | sed -E 's/^ //g')
  if [ "$status" = "Available" ]; then
    if [ "$teams_unread" -gt "0" ]; then
      echo "Teams ($teams_unread unread) | bash='$0' param1=run param2=teams terminal=false refresh=true"
    fi
  else
    if [ "$teams_unread" -gt "0" ]; then
      echo "Teams ($teams_unread unread) - $status | bash='$0' param1=run param2=teams terminal=false refresh=true"
    else
      echo "Teams - $status | bash='$0' param1=run param2=teams terminal=false refresh=true"
    fi
  fi
fi

# Mail and Outlook unread rows, hidden when nothing is unread
[ "${mail_count:-0}" -gt 0 ] && echo "Mail ($mail_count unread) | bash='$0' param1=run param2=mail terminal=false refresh=true"
[ "${outlook_count:-0}" -gt 0 ] && echo "Outlook ($outlook_count unread) | bash='$0' param1=run param2=outlook terminal=false refresh=true"

# Claude: what is left of the total, and the budget at the start of today
claude_stats_shown=false
if $claude_enabled && grep -q '^month=' "$CLAUDE_CACHE" 2>/dev/null; then
  claude_stats_shown=true
  read -r claude_month claude_today < <(awk -F= '/^month=/ { m = $2 } /^today=/ { d = $2 } END { printf "%.2f %.2f\n", m + 0, d + 0 }' "$CLAUDE_CACHE")
  read -r claude_left claude_start < <(awk -v t="$VAR_CLAUDE_TOTAL" -v m="$claude_month" -v d="$claude_today" \
    'BEGIN { printf "%.2f %.2f\n", t - m, t - m + d }')
  click="| bash='$0' param1=stats terminal=false refresh=true"
  case "$claude_left" in
    -*) echo "Claude over by \$${claude_left#-} $click" ;;
    *) echo "Claude \$$claude_left left $click" ;;
  esac
  echo "--Budget at start of today \$$claude_start $click"
  echo "--Spent today \$$claude_today $click"
  echo "--Month to date \$$claude_month of \$$VAR_CLAUDE_TOTAL $click"
fi

# Copilot AIC
if $copilot_stats_active; then
  cat "$COPILOT_STATS_CACHE"
fi

if pgrep -x -u "$(id -u)" "Docker Desktop" >/dev/null 2>/dev/null; then
  echo "Docker | bash='open' param1='-a' param2='Docker Desktop'"
fi

echo "---"

# Lock screen
echo "Lock screen | bash='$0' param1=run param2=lock terminal=false"

# Sound
muted=$(osascript -e "output muted of (get volume settings)")
if [ "$muted" = "true" ]; then
  echo "Sound on | bash='$0' param1=run param2=unmute refresh=true"
else
  echo "Sound on ✓ | bash='$0' param1=run param2=mute refresh=true"
fi

# Keep awake
if $amph_running; then
  label="Keep awake"
  $amph_active && label="Keep awake ✓"
  echo "$label | bash='$0' param1=run param2=awake terminal=false refresh=true"
fi

# Mobile hotspot: disconnect when on it, otherwise connect to the configured network
if [ "$(route -n get default 2>/dev/null | awk '/gateway:/ {print $2}')" = "172.20.10.1" ]; then
  echo "Mobile hotspot ✓ | bash='$0' param1=run param2=wifi-disconnect terminal=false refresh=true"
elif [ -n "$(setting_var VAR_HOTSPOT_SSID)" ]; then
  echo "Mobile hotspot | bash='$0' param1=run param2=wifi param3=$(setting_var VAR_HOTSPOT_SSID) terminal=false refresh=true"
fi

# Low power mode
if $lowpower_available; then
  if $lowpower_active; then
    echo "Low power ✓ | bash='$0' param1=run param2=lowpower param3=0 terminal=false refresh=true"
  else
    echo "Low power | bash='$0' param1=run param2=lowpower param3=1 terminal=false refresh=true"
  fi
fi

# Hide all toolbar icons except the battery
if $hide_all; then
  echo "Zen mode ✓ | bash='$0' param1=run param2=hide terminal=false refresh=true"
else
  echo "Zen mode | bash='$0' param1=run param2=hide terminal=false refresh=true"
fi

echo "---"

# Keymap
echo "Keymap | bash='$0' param1=run param2=keymap terminal=false"

# Headset
if sidetone=$("$SIDETONE" 2>/dev/null); then
  echo "---"
  echo "Headset sidetone"
  for level in 0 16 32 48 64 80 96 112 128; do
    tick=
    (( level == sidetone )) && tick=✓
    echo "--$level $tick| bash='$0' param1=run param2=sidetone param3=$level terminal=false refresh=true"
  done
fi
