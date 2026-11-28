#!/bin/bash
# <xbar.title>Toolbox</xbar.title>
# <xbar.desc>Gear menu: headset settings via headsetcontrol, and running keymap.</xbar.desc>
# <xbar.dependencies>headsetcontrol</xbar.dependencies>
# <xbar.var>string(VAR_GHE_HOST=""): GitHub Enterprise host for the notification badge. Leave empty to disable.</xbar.var>
# <xbar.var>number(VAR_CLAUDE_CREDIT=0): Prepaid Claude credit in USD that you want to track. 0 disables the Claude row.</xbar.var>
# <xbar.var>string(VAR_HOTSPOT_SSID=""): Name of your phone hotspot network. Its password is read from the Keychain (service xbar-wifi, account = name). Empty hides the row.</xbar.var>
# <xbar.var>string(VAR_CLAUDE_CREDIT_SINCE=""): Date the credit started counting, YYYY-MM-DD. Empty means the 1st of this month.</xbar.var>

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

SIDETONE="$HOME/bin/sidetone"
KEYMAP="$HOME/bin/keymap"
COPILOT="$HOME/bin/copilot-aic"
CONFIG_DIR="$HOME/.config/xbar-toolbox"
CACHE_DIR="$CONFIG_DIR/cache"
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
CLAUDE_TTL=600       # Claude spend: 10 minutes
CLAUDE_PRICES="$CONFIG_DIR/claude-prices.json"

mkdir -p "$CACHE_DIR"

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
      osascript -e "do shell script \"pmset -a lowpowermode $2\" with administrator privileges" ;;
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
      open -a "Microsoft Teams" 2>>"$CACHE_DIR/action.log" \
        || osascript -e 'tell application id "com.microsoft.teams2" to activate' 2>>"$CACHE_DIR/action.log" ;;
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
get_copilot_data() {
  if [ -f "$COPILOT_PCT_CACHE" ] \
      && [ $(( $(date +%s) - $(stat -f%m "$COPILOT_PCT_CACHE") )) -lt $COPILOT_TTL ]; then
    return  # fresh
  fi
  # Ensure cache files exist so callers can read them while we refresh
  [ -f "$COPILOT_PCT_CACHE" ]   || printf '' > "$COPILOT_PCT_CACHE"
  [ -f "$COPILOT_STATS_CACHE" ] || printf '' > "$COPILOT_STATS_CACHE"
  (
    local output first_line percentage
    output=$("$COPILOT" --xbar 2>/dev/null)
    first_line=$(echo "$output" | head -1)
    if [[ "$first_line" == percentage=* ]]; then
      percentage="${first_line#percentage=}"
      # The toolbar donut is only drawn from COPILOT_ICON_MIN_PCT usage; the stats rows always show.
      awk -v p="$percentage" -v min="$COPILOT_ICON_MIN_PCT" 'BEGIN { exit !(p + 0 >= min) }' || percentage=""
      echo "$percentage" > "${COPILOT_PCT_CACHE}.tmp" \
        && mv "${COPILOT_PCT_CACHE}.tmp" "$COPILOT_PCT_CACHE"
      echo "$output" | tail -n +2 \
        > "${COPILOT_STATS_CACHE}.tmp" \
        && mv "${COPILOT_STATS_CACHE}.tmp" "$COPILOT_STATS_CACHE"
    else
      printf '' > "$COPILOT_PCT_CACHE"
      printf '' > "$COPILOT_STATS_CACHE"
    fi
  ) &
  disown $!
}

# Prints "spent=<USD>", "today=0|1" and "est_today=<USD>", or "error=<reason>".
# spent is billed cost since $1 (YYYY-MM-DD) for completed UTC days only. est_today prices today's tokens
# per model using $CLAUDE_PRICES. The Admin key comes from the Keychain (service xbar-claude-admin).
fetch_claude_spend() {
  python3 - "$1" "$CLAUDE_PRICES" <<'PY'
import json, os, re, subprocess, sys, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timezone
from decimal import Decimal

since, prices_path = sys.argv[1], sys.argv[2]
if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", since):
    print("error=VAR_CLAUDE_CREDIT_SINCE must be YYYY-MM-DD"); sys.exit(0)

key = os.environ.get("ANTHROPIC_ADMIN_KEY", "")
if not key:
    r = subprocess.run(["security", "find-generic-password", "-s", "xbar-claude-admin", "-a", "anthropic", "-w"],
                       capture_output=True, text=True)
    key = r.stdout.strip() if r.returncode == 0 else ""
if not key:
    print("error=no admin key in the Keychain (service xbar-claude-admin)"); sys.exit(0)

base = os.environ.get("ANTHROPIC_BASE_URL", "https://api.anthropic.com").rstrip("/")

def get(path, query):
    req = urllib.request.Request(base + path + "?" + urllib.parse.urlencode(query),
                                 headers={"x-api-key": key, "anthropic-version": "2023-06-01"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.load(resp)

try:
    spent = Decimal(0)
    if since < datetime.now(timezone.utc).strftime("%Y-%m-%d"):
        page = None
        for _ in range(60):
            query = {"starting_at": since + "T00:00:00Z", "limit": "31"}
            if page:
                query["page"] = page
            body = get("/v1/organizations/cost_report", query)
            for bucket in body.get("data", []):
                for item in bucket.get("results", []):
                    spent += Decimal(item["amount"])
            if not body.get("has_more"):
                break
            page = body.get("next_page")

    midnight = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0).astimezone(timezone.utc)
    usage = get("/v1/organizations/usage_report/messages",
                {"starting_at": midnight.strftime("%Y-%m-%dT%H:%M:%SZ"), "bucket_width": "1h", "limit": "24",
                 "group_by[]": "model"})
    per_model = {}
    for bucket in usage.get("data", []):
        for r in bucket.get("results", []):
            t = per_model.setdefault(r.get("model") or "unknown", dict.fromkeys(["in", "hit", "w5", "w1", "out"], 0))
            cc = r.get("cache_creation") or {}
            t["in"] += r.get("uncached_input_tokens", 0)
            t["hit"] += r.get("cache_read_input_tokens", 0)
            t["w5"] += cc.get("ephemeral_5m_input_tokens", 0)
            t["w1"] += cc.get("ephemeral_1h_input_tokens", 0)
            t["out"] += r.get("output_tokens", 0)
    prices = json.load(open(prices_path)).get("models", {}) if os.path.exists(prices_path) else {}
    est = Decimal(0)
    for model, t in per_model.items():
        if not any(t.values()):
            continue
        match = max((k for k in prices if model == k or model.startswith(k + "-")), key=len, default=None)
        if match is None:
            print("error=no price for " + model); sys.exit(0)
        p = {k: Decimal(str(v)) for k, v in prices[match].items()}
        est += (t["in"] * p["input"] + t["hit"] * p["hit"] + t["w5"] * p["w5"] + t["w1"] * p["w1"]
                + t["out"] * p["output"]) / 1000000
    today = 1 if any(any(t.values()) for t in per_model.values()) else 0
except urllib.error.HTTPError as e:
    print("error=admin key rejected (HTTP %d)" % e.code if e.code in (401, 403) else "error=HTTP %d" % e.code); sys.exit(0)
except Exception as e:
    print("error=" + type(e).__name__); sys.exit(0)
print("spent=%.2f" % (spent / 100))  # cost amounts are cents
print("today=%d" % today)
print("est_today=%.2f" % est)
PY
}

# Refreshes $CLAUDE_PRICES (USD per million tokens, per model) from Anthropic's pricing page at most once a day.
# A page that doesn't parse as expected leaves the previous table in place.
refresh_claude_prices() {
  [ -f "$CLAUDE_PRICES" ] && [ $(( $(date +%s) - $(stat -f%m "$CLAUDE_PRICES") )) -lt 86400 ] && return
  python3 - "$CLAUDE_PRICES" <<'PY' 2>/dev/null
import html, json, re, sys, urllib.request
from datetime import date

url = "https://platform.claude.com/docs/en/about-claude/pricing"
page = urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "xbar-toolbox"}), timeout=30)
page = page.read().decode("utf-8", "replace")
models = {}
for table in re.findall(r"<table.*?</table>", page, re.S):
    if "Prompt caching" not in table:
        continue
    for row in re.findall(r"<tr.*?</tr>", table, re.S):
        text = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", row)))
        name = re.search(r"Claude ([A-Za-z]+ \d+(?:\.\d+)?)", text)
        values = [float(v) for v in re.findall(r"\$(\d+(?:\.\d+)?)", text)]
        if not name or len(values) < 5:
            continue
        model_id = "claude-" + name.group(1).lower().replace(" ", "-").replace(".", "-")
        models.setdefault(model_id, dict(zip(["input", "output", "w5", "w1", "hit"], values[:5])))
if len(models) < 15 or not all(v > 0 for m in models.values() for v in m.values()):
    sys.exit(1)  # unexpected page: keep the existing table
tmp = sys.argv[1] + ".tmp"
json.dump({"updated": date.today().isoformat(), "source": url, "models": models}, open(tmp, "w"), indent=1)
import os; os.replace(tmp, sys.argv[1])
PY
}

# Refreshes the cached Claude figures in the background; shows whatever is cached meanwhile.
get_claude_spend() {
  $claude_enabled || return
  if [ -f "$CLAUDE_CACHE" ] \
      && [ $(( $(date +%s) - $(stat -f%m "$CLAUDE_CACHE") )) -lt $CLAUDE_TTL ]; then
    return  # fresh
  fi
  [ -f "$CLAUDE_CACHE" ] || : > "$CLAUDE_CACHE"
  (
    refresh_claude_prices
    out=$(fetch_claude_spend "$claude_since" 2>/dev/null)
    [ -n "$out" ] && echo "$out" > "${CLAUDE_CACHE}.tmp" && mv "${CLAUDE_CACHE}.tmp" "$CLAUDE_CACHE"
  ) &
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
  local logged last
  [ $(( $(date +%s) - $(stat -f%m "$log") )) -lt 600 ] || return
  last=$(tail -n 1 "$log" | cut -c1-19)
  logged=$(date -j -f "%Y-%m-%dT%H:%M:%S" "${line:0:19}" +%s 2>/dev/null) || return
  last=$(date -j -f "%Y-%m-%dT%H:%M:%S" "$last" +%s 2>/dev/null) || return
  [ $(( last - logged )) -lt 600 ] || return
  local state
  state=$(echo "$line" | sed -nE 's/^[^{]*\{ availability: ([^P][A-Za-z]+), unread notification count: ([0-9]+) \}.*/\1\t\2/p')
  echo "$state"
}

# Returns composite icon as base64. Uses stale-while-revalidate (TTL 15 min).
get_icon() {
  local amph_active="$1" battery_state="$2" wifi_state="$3" \
        audio_state="$4" copilot_pct="$5" notif_active="$6" teams_badge="$7" claude_pct="$8" mail_count="$9" outlook_count="${10}"
  local cache_key="bar"

  [ "$teams_badge"  != "none"         ] && cache_key="${cache_key}-teams-${teams_badge}"
  [ "$notif_active"  = "true"         ] && cache_key="${cache_key}-notif"
  [ "$amph_active"   = "true"         ] && cache_key="${cache_key}-coffee"
  [ "$wifi_state"    = "disconnected" ] && cache_key="${cache_key}-wifi"
  [ "$wifi_state"    = "hotspot"      ] && cache_key="${cache_key}-hotspot"
  [ "$audio_state"  != "none"         ] && cache_key="${cache_key}-${audio_state}"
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
        "$audio_state" "${copilot_pct:-0}" "$notif_active" "$teams_badge" "${claude_pct:-none}" "${mail_count:-0}" "${outlook_count:-0}" \
      > "${cache_file}.tmp" && mv "${cache_file}.tmp" "$cache_file") &
    disown $!
  else
    # First run: block until generated
    local icon_b64
    icon_b64=$("$CONFIG_DIR/render-icon" "$amph_active" "$battery_state" \
                 "$wifi_state" "$audio_state" "${copilot_pct:-0}" "$notif_active" "$teams_badge" "${claude_pct:-none}" "${mail_count:-0}" "${outlook_count:-0}")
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

battery_state=$(get_battery_state)
wifi_state=$(get_wifi_state)
audio_state=$(get_audio_state)
get_copilot_data
copilot_pct=$(tr -d '[:space:]' < "$COPILOT_PCT_CACHE" 2>/dev/null)
copilot_stats_active=false
[ -s "$COPILOT_STATS_CACHE" ] && copilot_stats_active=true

# xbar passes its settings as environment variables, but only for the settings it knew when it loaded
# the plugin, so fall back to its saved settings file.
claude_var() {
  local v="${!1:-}"
  [ -n "$v" ] || v=$(sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",}]*\).*/\1/p" "$0.vars.json" 2>/dev/null | head -1)
  printf '%s' "$v"
}
VAR_CLAUDE_CREDIT=$(claude_var VAR_CLAUDE_CREDIT)
VAR_CLAUDE_CREDIT_SINCE=$(claude_var VAR_CLAUDE_CREDIT_SINCE)

claude_enabled=false
case "${VAR_CLAUDE_CREDIT:-}" in ""|0|0.0|0.00|*[!0-9.]*) ;; *) claude_enabled=true ;; esac
if $claude_enabled; then
  claude_since="${VAR_CLAUDE_CREDIT_SINCE:-$(date +%Y-%m-01)}"
  CLAUDE_CACHE="$CACHE_DIR/claude_spend_${claude_since}.txt"  # per start date, so changing it refetches
  get_claude_spend
fi

claude_pct=""
if $claude_enabled && [ -s "$CLAUDE_CACHE" ] && grep -q '^today=1' "$CLAUDE_CACHE"; then
  claude_pct=$(awk -F= -v b="$VAR_CLAUDE_CREDIT" '
    /^est_today=/ { e = $2 }
    END { t = b + e; if (t <= 0) { print 0 } else { p = e / t * 100; if (p > 100) p = 100; printf "%.1f", p } }' "$CLAUDE_CACHE")
fi

mail_count=$(badge_count com.apple.mail)
outlook_count=$(badge_count com.microsoft.Outlook)

get_notifications
notif_active=false
[ -n "$NOTIF_HOST" ] && [ -s "$NOTIF_CACHE" ] && notif_active=true

teams_state=$(get_teams_state)
IFS=$'\t' read -r teams_availability teams_unread <<< "$teams_state"
# Teams icon state: none | away (amber badge) | unread (bubble icon) | awayunread (both).
teams_badge=none
case "$teams_availability" in
  ""|Available|AvailableIdle) ;;
  *) teams_badge=away ;;
esac
if [ "${teams_unread:-0}" -gt 0 ]; then
  if [ "$teams_badge" = away ]; then teams_badge=awayunread; else teams_badge=unread; fi
fi

hide_all=false
[ -f "$HIDE_FLAG" ] && hide_all=true
if $hide_all; then
  # Only the battery survives (render-icon shows it regardless when nothing else is showing).
  icon_b64=$(get_icon false "$battery_state" connected none "" false none)
else
  icon_b64=$(get_icon "$amph_active" "$battery_state" "$wifi_state" "$audio_state" "$copilot_pct" "$notif_active" "$teams_badge" "$claude_pct" "$mail_count" "$outlook_count")
fi
echo "| image=$icon_b64"

echo "---"

# Battery status
pmout=$(pmset -g batt 2>/dev/null)
battery_percent=$(echo "$pmout" | grep -Eo '[0-9]+%' | head -1 | tr -d '%')
battery_remaining=$(echo "$pmout" | grep -Eo '[0-9]+:[0-9]+ remaining' | head -1)
if echo "$pmout" | grep -q "'Battery Power'"; then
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
  echo "---"
fi

# Teams info row
if [ -n "$teams_availability" ]; then
  status=$(echo "$teams_availability" | sed -E 's/([a-z])([A-Z])/\1 \2/g')
  if [ "$status" = "Available" ]; then
    if [ "$teams_unread" -gt "0" ]; then
      echo "Teams ($teams_unread unread) | bash='$0' param1=run param2=teams terminal=false"
    fi
  else
    if [ "$teams_unread" -gt "0" ]; then
      echo "Teams ($teams_unread unread) - $status | bash='$0' param1=run param2=teams terminal=false"
    else
      echo "Teams - $status | bash='$0' param1=run param2=teams terminal=false"
    fi
  fi
fi

# Mail and Outlook unread rows, hidden when nothing is unread
[ "${mail_count:-0}" -gt 0 ] && echo "Mail ($mail_count unread) | bash='$0' param1=run param2=mail terminal=false refresh=true"
[ "${outlook_count:-0}" -gt 0 ] && echo "Outlook ($outlook_count unread) | bash='$0' param1=run param2=outlook terminal=false refresh=true"

# Copilot AIC
if $copilot_stats_active; then
  cat "$COPILOT_STATS_CACHE"
fi

# Claude: the credit setting is the remaining balance; the budget at the start of today is that plus today's estimated spend
if $claude_enabled && [ -s "$CLAUDE_CACHE" ]; then
  claude_line=$(head -1 "$CLAUDE_CACHE")
  case "$claude_line" in
    spent=*)
      claude_est=$(awk -F= '/^est_today=/ { print $2 }' "$CLAUDE_CACHE")
      claude_est=${claude_est:-0.00}
      claude_budget=$(awk -v b="$VAR_CLAUDE_CREDIT" -v e="$claude_est" 'BEGIN { printf "%.2f", b + e }')
      echo "Claude \$$VAR_CLAUDE_CREDIT left"
      echo "--Budget at start of today \$$claude_budget"
      echo "--Spent today ~\$$claude_est (estimate)"
      ;;
    error=*) echo "Claude: ${claude_line#error=}" ;;
  esac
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
elif [ -n "$(claude_var VAR_HOTSPOT_SSID)" ]; then
  echo "Mobile hotspot | bash='$0' param1=run param2=wifi param3=$(claude_var VAR_HOTSPOT_SSID) terminal=false refresh=true"
fi

# Low power mode
if pmset -g | grep -Eq 'lowpowermode[[:space:]]+1'; then
  echo "Low power mode ✓ | bash='$0' param1=run param2=lowpower param3=0 terminal=false refresh=true"
else
  echo "Low power mode | bash='$0' param1=run param2=lowpower param3=1 terminal=false refresh=true"
fi

# Hide all toolbar icons except the battery
if $hide_all; then
  echo "No icons ✓ | bash='$0' param1=run param2=hide terminal=false refresh=true"
else
  echo "No icons | bash='$0' param1=run param2=hide terminal=false refresh=true"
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
