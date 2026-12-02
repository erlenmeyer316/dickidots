#!/usr/bin/env bash
# bar.sh - feeds lemonbar-xft. Usage:  bar.sh | lemonbar-xft -d ...
# Needs: bash 4.2+, xdotool, xprop, curl, bluetoothctl (optional), UTF-8 locale.

# ---------- config ----------
LAT="39.88"            # hardcoded weather location (Open-Meteo)
LON="-82.75"
MAX_TITLE=60
SEP="   "
COL_WARN="#ff5555"

WX_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/bar-weather"
WX_OK=900              # refetch interval when healthy (s)
WX_RETRY=60            # refetch interval when stale/missing (s)
WX_STALE=1800          # cache older than this = offline

# ---------- glyphs ----------
G_WINS=$'\U0000eb23'
G_BT=$'\U000f00af'
G_WIFI=$'\U000f05a9'
G_CPU=$'\U0000f4bc'
G_RAM=$'\U0000efc5'
G_BAT=$'\U000f0079'
G_AC=$'\U0000f1e6'
G_TEMP=$'\U000f0590'
G_DATE=$'\U0000f073'

mkdir -p "${WX_CACHE%/*}"

# ---------- state ----------
prev_total=0 prev_idle=0 cpu_pct=0 ram_pct=0
s_bt="" s_wifi="" s_bat=""
pn_avg=0
last_wx_try=0

# ---------- fast modules (every tick) ----------
cpu() {
  local _ u n s i w q sq st idle total dt di
  read -r _ u n s i w q sq st _ < /proc/stat
  idle=$((i + w)); total=$((u + n + s + i + w + q + sq + st))
  dt=$((total - prev_total)); di=$((idle - prev_idle))
  (( dt > 0 )) && cpu_pct=$(( 100 * (dt - di) / dt ))
  prev_total=$total; prev_idle=$idle
}

ram() {
  local k v _ total=0 avail=0
  while read -r k v _; do
    case $k in
      MemTotal:)     total=$v ;;
      MemAvailable:) avail=$v; break ;;
    esac
  done < /proc/meminfo
  (( total > 0 )) && ram_pct=$(( 100 * (total - avail) / total ))
}

esc() { local t=${1:0:$MAX_TITLE}; printf '%s' "${t//%/%%}"; }

win_count() {
  local ids id n=0
  ids=$(xprop -root _NET_CLIENT_LIST 2>/dev/null) || return
  ids=${ids#*# }
  [[ $ids == *"not found"* || -z $ids ]] && { echo 0; return; }
  for id in ${ids//,/ }; do
    xprop -id "$id" _NET_WM_WINDOW_TYPE 2>/dev/null | grep -q _DOCK || ((n++))
  done
  echo "$n"
}

focused_title() {
  local id
  id=$(xdotool getactivewindow 2>/dev/null) || return
  [[ -n $id ]] && xdotool getwindowname "$id" 2>/dev/null
}

# ---------- slow modules (every ~10s) ----------
bt() {
  if bluetoothctl devices Connected 2>/dev/null | grep -q .; then
    s_bt=$G_BT
  else
    s_bt=""
  fi
}

wifi() {
  local f
  s_wifi=""
  for f in /sys/class/net/wl*/operstate; do
    [[ -r $f && $(<"$f") == up ]] && { s_wifi=$G_WIFI; return; }
  done
}

battery() {
  local b="" d status cap pn en mins h m
  for d in /sys/class/power_supply/BAT*; do [[ -d $d ]] && { b=$d; break; }; done
  [[ -z $b ]] && { s_bat=""; return; }
  status=$(<"$b/status"); cap=$(<"$b/capacity")

  if [[ $status == Discharging ]]; then
    if [[ -r $b/power_now ]]; then
      pn=$(<"$b/power_now"); en=$(<"$b/energy_now")
    elif [[ -r $b/current_now ]]; then
      local cur volt
      cur=$(<"$b/current_now"); volt=$(<"$b/voltage_now")
      pn=$(( cur * volt / 1000000 ))
      en=$(( $(<"$b/charge_now") * volt / 1000000 ))
    fi
    if [[ -n $pn ]] && (( pn > 0 )); then
      # light smoothing so the estimate doesn't jitter with load
      if (( pn_avg == 0 )); then pn_avg=$pn; else pn_avg=$(( (pn_avg * 3 + pn) / 4 )); fi
      mins=$(( en * 60 / pn_avg )); h=$((mins / 60)); m=$((mins % 60))
      s_bat="$G_BAT $cap%% ${h}h$(printf '%02d' "$m")m"
    else
      s_bat="$G_BAT $cap%%"
    fi
    if (( cap <= 15 )); then s_bat="%{F$COL_WARN}$s_bat%{F-}"; fi
  else
    pn_avg=0
    s_bat="$G_AC $cap%%"
  fi
}

# ---------- weather (background, cache-only reads) ----------
weather_fetch() {
  local url t
  url="https://api.open-meteo.com/v1/forecast?latitude=$LAT&longitude=$LON&current=temperature_2m&temperature_unit=fahrenheit"
  t=$(curl -fs --max-time 10 "$url" | grep -o '"temperature_2m":[-0-9.]\+' | tail -1 | cut -d: -f2)
  [[ -n $t ]] && printf '%.0f' "$t" > "$WX_CACHE"
}

weather_tick() {
  local now age interval
  printf -v now '%(%s)T' -1
  if [[ -r $WX_CACHE ]]; then
    age=$(( now - $(stat -c %Y "$WX_CACHE") )); interval=$WX_OK
  else
    age=999999; interval=$WX_RETRY
  fi
  (( age > WX_STALE )) && interval=$WX_RETRY
  if (( now - last_wx_try >= interval )); then
    last_wx_try=$now
    weather_fetch &
  fi
  # report
  s_temp=""
  [[ -r $WX_CACHE ]] && (( age < WX_STALE )) && s_temp="$G_TEMP $(<"$WX_CACHE")°F"
}

# ---------- assemble ----------
join() { # join non-empty args with $SEP
  local out="" s
  for s in "$@"; do [[ -n $s ]] && out+="${out:+$SEP}$s"; done
  printf '%s' "$out"
}

render() {
  local wins title left center right clock date_s
  wins=$(win_count); title=$(focused_title)
  left=""
  (( ${wins:-0} >= 2 )) && left="$G_WINS "
  left+=$(esc "$title")

  printf -v center '%(%A %I:%M %p)T' -1
  printf -v date_s '%(%m/%d/%Y)T' -1

  right=$(join "$s_bt" "$s_wifi" \
               "$G_CPU $cpu_pct%%" "$G_RAM $ram_pct%%" \
               "$s_bat" "$s_temp" "$G_DATE $date_s")

  printf '%%{l} %s%%{c}%s%%{r}%s \n' "$left" "$center" "$right"
}

# ---------- main ----------
cpu; sleep 1   # prime the cpu delta so the first real tick is meaningful
tick=0
while :; do
  (( tick % 10 == 0 )) && { bt; wifi; battery; }
  cpu; ram; weather_tick
  render
  ((tick++))
  sleep 1
done
