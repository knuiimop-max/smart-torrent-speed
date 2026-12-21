#!/usr/bin/env bash
# qb-throttle.sh (version 3)
# Slows down qBittorrent when ping increases (someone at home
# is using the internet), and gradually restores speed when ping is low again.
# When stopped, restores the qBittorrent limits that were set before startup.

# ======================= SETTINGS =======================
QB="http://localhost:8081"   # qBittorrent WebUI address
QB_USER="${QB_USER:-admin}"
# WebUI username (empty if localhost login without a password is enabled)
QB_PASS="${QB_PASS:-}"                  # WebUI password

HOST="1.1.1.1"               # Host to ping

MAX_DL_KIB=12000             # Download line speed in KiB/s (100 Mbps ~ 12000)
MAX_UL_KIB=3000              # Upload line speed in KiB/s

BASELINE_MS=""               # Idle ping in ms. Empty = measure automatically at startup
HIGH_DELTA=15                # Ping is bad if it is this many ms above idle
LOW_DELTA=8                  # Ping is good if it is less than this many ms above idle
LOSS_BAD=2                   # Losing this many packets out of 5 (or more) is also bad

MIN_PCT=10                   # Do not reduce speed below this percentage
CUT_PCT=60                   # Keep this percentage of the speed torrents are actually using
UL_WEIGHT=70                 # Limit upload more than download: upload limit = level * this number / 100
STEP_UP=5                    # Increase the limit by this many percentage points per step

HIGH_NEED=2                  # Consecutive bad measurements before reducing speed
LOW_NEED=3                   # Consecutive good measurements before increasing the limit
COOLDOWN=10                  # Wait time in seconds after reducing speed: ping does not drop immediately
MIN_ACTIVE_KIB=150           # If torrents use less than this (KiB/s), do not reduce speed
INTERVAL=4                   # Seconds between measurements
CALIB_WAIT=25                # Seconds to wait during calibration

STATE_FILE="$HOME/.qb-throttle-saved-limits"   # Save your previous limits here
# =========================================================

COOKIE=$(mktemp)
ORIG_DL=0
ORIG_UL=0
P=9999
LOSS=5

log() { echo "$(date +%T) $*"; }

# qBittorrent API request: api <path> [extra curl options]
api() {
  local path=$1; shift
  curl -s --max-time 5 -b "$COOKIE" -c "$COOKIE" -H "Referer: $QB" "$@" "$QB/api/v2/$path"
}

login() {
  [[ -z $QB_USER ]] && return 0
  curl -s --max-time 5 -c "$COOKIE" -H "Referer: $QB" \
    --data-urlencode "username=$QB_USER" --data-urlencode "password=$QB_PASS" \
    "$QB/api/v2/auth/login" > /dev/null
}

# Extract a number from JSON: json_num field_name <<< "$json"
json_num() { grep -o "\"$1\" *: *[0-9]*" | head -1 | sed 's/.*: *//'; }

# Read the current limit (bytes/s): read_limit downloadLimit
read_limit() { api "transfer/$1" | tr -dc '0-9'; }

# Send a limit to qBittorrent. Return 0 only if it responds with "200 OK".
post_limit() {
  local what=$1 value=$2 code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
    -b "$COOKIE" -c "$COOKIE" -H "Referer: $QB" \
    --data "limit=$value" "$QB/api/v2/transfer/$what")
  [[ $code == 200 ]]
}

# Set limits as percentages (100 = your previous limits)
set_limits() {
  local pct=$1 dl ul ulpct
  if (( pct >= 100 )); then
    dl=$ORIG_DL; ul=$ORIG_UL
  else
    ulpct=$(( pct * UL_WEIGHT / 100 ))
    (( ulpct < MIN_PCT )) && ulpct=$MIN_PCT
    dl=$(( BASE_DL * pct / 100 ))
    ul=$(( BASE_UL * ulpct / 100 ))
  fi
  post_limit setDownloadLimit "$dl" && post_limit setUploadLimit "$ul"
}

# Restore previous limits; return 0 on success
restore_limits() {
  post_limit setDownloadLimit "$ORIG_DL" && post_limit setUploadLimit "$ORIG_UL"
}

# Measure ping using 5 packets. Results are stored in variables:
#   P    = median latency in ms (9999 = no packets returned)
#   LOSS = number of lost packets out of 5
measure_ping() {
  local out times n
  out=$(ping -c 5 -i 0.2 -W 1 "$HOST" 2>/dev/null)
  times=$(grep -o 'time=[0-9.]*' <<< "$out" | cut -d= -f2 | sort -n)
  if [[ -z $times ]]; then
    P=9999; LOSS=5; return
  fi
  n=$(wc -l <<< "$times")
  LOSS=$(( 5 - n ))
  P=$(sed -n "$(( (n + 1) / 2 ))p" <<< "$times" | awk '{printf "%d", $1 + 0.5}')
}

cleanup() {
  echo
  log "Stopping: restoring previous qBittorrent limits."
  if restore_limits; then
    rm -f "$STATE_FILE"
  else
    log "Could not restore limits (is qBittorrent responding?). Previous values are saved in $STATE_FILE and will be restored on the next run."
  fi
  rm -f "$COOKIE"
  exit 0
}

# ---------- Startup checks ----------
login
ver=$(api app/version)
if [[ -z $ver ]]; then
  log "Could not connect to qBittorrent at $QB. Check that WebUI is enabled and the port is correct."
  rm -f "$COOKIE"; exit 1
fi
if [[ $ver == *Forbidden* ]]; then
  log "qBittorrent denied access. Enable passwordless localhost login or set QB_USER and QB_PASS."
  rm -f "$COOKIE"; exit 1
fi
if [[ $(api transfer/speedLimitsMode) == "1" ]]; then
  log "WARNING: alternative limits (turtle icon) are enabled. Disable them in qBittorrent."
fi
log "Connected to qBittorrent $ver."

# ---------- Save previous limits ----------
# If the file already exists, the previous run ended unexpectedly and the current limits may
# have been reduced by the script. Use the values saved in the file instead.
if [[ -f $STATE_FILE ]]; then
  read -r ORIG_DL ORIG_UL < "$STATE_FILE"
  log "Found saved limits from the previous run (it ended unexpectedly). I will restore those."
else
  ORIG_DL=$(read_limit downloadLimit)
  ORIG_UL=$(read_limit uploadLimit)
  if [[ ! $ORIG_DL =~ ^[0-9]+$ || ! $ORIG_UL =~ ^[0-9]+$ ]]; then
    log "Could not read current qBittorrent limits. Stopping to avoid changing them."
    rm -f "$COOKIE"; exit 1
  fi
  echo "$ORIG_DL $ORIG_UL" > "$STATE_FILE"
fi
if [[ ! $ORIG_DL =~ ^[0-9]+$ || ! $ORIG_UL =~ ^[0-9]+$ ]]; then
  ORIG_DL=0; ORIG_UL=0
fi
if (( ORIG_DL > 0 || ORIG_UL > 0 )); then
  log "Previous limits: download $(( ORIG_DL / 1024 )) KiB/s, upload $(( ORIG_UL / 1024 )) KiB/s (0 = unlimited)."
fi

# Use line speed as 100%, or the previous limit if it was lower.
BASE_DL=$(( MAX_DL_KIB * 1024 ))
BASE_UL=$(( MAX_UL_KIB * 1024 ))
(( ORIG_DL > 0 && ORIG_DL < BASE_DL )) && BASE_DL=$ORIG_DL
(( ORIG_UL > 0 && ORIG_UL < BASE_UL )) && BASE_UL=$ORIG_UL

trap cleanup INT TERM

# ---------- Idle ping ----------
auto=0
if [[ -z $BASELINE_MS ]]; then
  auto=1
  log "Calibration: setting minimum speed for ${CALIB_WAIT} seconds and measuring idle ping."
  log "(Best to start when nobody at home is using the internet.)"
  set_limits "$MIN_PCT" || log "Could not set the limit: is qBittorrent responding?"
  sleep "$CALIB_WAIT"
  baseline=9999
  for _ in 1 2 3 4 5; do
    measure_ping
    (( P < baseline )) && baseline=$P
    sleep 1
  done
  if (( baseline == 9999 )); then
    log "Ping to $HOST failed. Check your internet connection."
    restore_limits && rm -f "$STATE_FILE"
    rm -f "$COOKIE"; exit 1
  fi
else
  baseline=$BASELINE_MS
fi
log "Idle ping: ${baseline} ms. Reducing above $(( baseline + HIGH_DELTA )) ms or with ${LOSS_BAD}+ lost packets out of 5; increasing below $(( baseline + LOW_DELTA )) ms."

# ---------- Main loop ----------
level=100
high_count=0
low_count=0
cool_until=0
api_fails=0
last_login=$(date +%s)
set_limits "$level" || log "Could not apply limits: is qBittorrent responding?"

while true; do
  now=$(date +%s)

  # The WebUI session lasts about an hour, so log in again.
  if [[ -n $QB_USER ]] && (( now - last_login > 1800 )); then
    login; last_login=$now
  fi

  measure_ping
  p=$P; loss=$LOSS
  if (( p == 9999 )); then
    # No response: the internet is probably down. There is no point in limiting torrents.
    high_count=0; low_count=0
    log "No response from $HOST, skipping (limit ${level}%)"
    sleep "$INTERVAL"
    continue
  fi
  # If ping is lower than idle, save the new, more accurate value.
  if (( auto == 1 && p < baseline )); then baseline=$p; fi
  high_th=$(( baseline + HIGH_DELTA ))
  low_th=$(( baseline + LOW_DELTA ))

  # Current actual torrent download and upload speeds (bytes/s)
  info=$(api transfer/info)
  if [[ $info != *dl_info_speed* ]]; then
    api_fails=$(( api_fails + 1 ))
    high_count=0; low_count=0
    log "qBittorrent is not responding (consecutive failures: $api_fails). Check that it is running."
    if (( api_fails >= 3 )); then login; last_login=$now; fi
    sleep "$INTERVAL"
    continue
  fi
  if (( api_fails > 0 )); then
    log "qBittorrent is responding again, reapplying the ${level}% limit."
    set_limits "$level"
    api_fails=0
  fi
  dl=$(json_num dl_info_speed <<< "$info"); dl=${dl:-0}
  ul=$(json_num up_info_speed <<< "$info"); ul=${ul:-0}
  active_kib=$(( (dl + ul) / 1024 ))

  bad=0;  (( p > high_th || loss >= LOSS_BAD )) && bad=1
  good=0; (( p < low_th && loss == 0 )) && good=1

  action=""
  if (( bad == 1 )); then
    low_count=0
    if (( active_kib < MIN_ACTIVE_KIB )); then
      high_count=0
      action="bad ping, but torrents are barely active: not reducing"
    else
      high_count=$(( high_count + 1 ))
      if (( high_count >= HIGH_NEED && now >= cool_until )); then
        # Reduce based on actual torrent usage, not the limit.
        dl_pct=$(( dl * 100 / BASE_DL ))
        ul_pct=$(( ul * 100 / BASE_UL ))
        used=$dl_pct
        (( ul_pct > used )) && used=$ul_pct
        base=$level
        (( used < base )) && base=$used
        new=$(( base * CUT_PCT / 100 ))
        (( new < MIN_PCT )) && new=$MIN_PCT
        if (( new < level )); then
          if set_limits "$new"; then
            level=$new
            action="reducing to ${level}%"
          else
            action="could not apply limit (is qBittorrent responding?)"
          fi
        fi
        cool_until=$(( now + COOLDOWN ))
        high_count=0
      fi
    fi
  elif (( good == 1 )); then
    high_count=0
    low_count=$(( low_count + 1 ))
    if (( low_count >= LOW_NEED && level < 100 )); then
      new=$(( level + STEP_UP ))
      (( new > 100 )) && new=100
      if set_limits "$new"; then
        level=$new
        action="increasing to ${level}%"
      else
        action="could not apply limit (is qBittorrent responding?)"
      fi
      low_count=0
    fi
  else
    # Gray zone: change nothing.
    high_count=0
    low_count=0
  fi

  log "ping ${p} ms, lost ${loss}/5 (idle ${baseline}; reduce >${high_th}, increase <${low_th}) | torrents down ${dl}/up ${ul} B/s | limit ${level}% ${action:+| $action}"

  sleep "$INTERVAL"
done
