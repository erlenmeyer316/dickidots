#!/usr/bin/env bash
#
# bar-annotated.sh - study copy of bar.sh.
#
# Same behavior as bar.sh, but:
#   * shorthand is expanded into explicit if/else, plain commands, etc.
#     Where the original used a shortcut, a "SHORTHAND:" comment shows it.
#   * every non-obvious line is explained.
#
# THE BIG PICTURE
#   lemonbar reads text lines from stdin and draws each line as the bar.
#   This script is a loop that prints ONE line per second, forever.
#   Run it as:   bar-annotated.sh | lemonbar-xft [flags]
#
#   A line looks like:   %{l} LEFT %{c} CENTER %{r} RIGHT
#   %{l} %{c} %{r} are lemonbar tags that switch alignment.
#
# BASH BASICS USED BELOW
#   var=value        assign (NO spaces around =)
#   "$var"           use a variable (always quote it; unquoted values get
#                    split on whitespace and glob-expanded)
#   $(cmd)           run cmd, substitute its stdout (command substitution)
#   $(( expr ))      integer arithmetic, result is substituted
#   (( expr ))       integer arithmetic as a condition: true if nonzero
#   [[ test ]]       conditional test (bash's improved version of [ ])
#   local x          variable visible only inside the current function
#   return           leave a function early
#   cmd &            run cmd in the background

# =====================================================================
# CONFIG - values you'd plausibly edit
# =====================================================================

LAT="39.88"             # weather location, decimal degrees
LON="-82.75"            # (west longitudes are negative)
MAX_TITLE=60            # truncate window titles to this many characters
SEP="   "               # three spaces between right-side segments
COL_WARN="#ff5555"      # color used for low battery

# Where the weather value is cached on disk.
# SHORTHAND (original): WX_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/bar-weather"
#   ${VAR:-fallback} means "use $VAR, but if it's unset or empty, use fallback".
if [[ -n "$XDG_CACHE_HOME" ]]; then
  cache_dir="$XDG_CACHE_HOME"
else
  cache_dir="$HOME/.cache"
fi
WX_CACHE="$cache_dir/bar-weather"

WX_OK=900               # seconds between weather fetches when all is well
WX_RETRY=60             # seconds between attempts when cache is missing/stale
WX_STALE=1800           # cache older than this (seconds) = "we're offline"

# =====================================================================
# GLYPHS
# =====================================================================
# $'...' is "ANSI-C quoting": backslash escapes inside get interpreted.
# \U followed by 8 hex digits means "the Unicode character with that
# codepoint". So $'\U000f00af' is the character U+F00AF.
# This needs a UTF-8 locale; in the plain C locale bash can't encode it.
# (If the bar shows literal "\U000f00af" text, that's the problem.)

G_WINS=$'\U0000eb23'    # more than one window open
G_BT=$'\U000f00af'      # bluetooth device connected
G_WIFI=$'\U000f05a9'    # wifi associated
G_CPU=$'\U0000f4bc'
G_RAM=$'\U0000efc5'
G_BAT=$'\U000f0079'     # on battery
G_AC=$'\U0000f1e6'      # on AC power
G_TEMP=$'\U000f0590'    # weather temperature
G_DATE=$'\U0000f073'

# Make sure the cache directory exists (-p: no error if it already does).
# SHORTHAND (original): mkdir -p "${WX_CACHE%/*}"
#   ${VAR%pattern} deletes the shortest match of pattern from the END.
#   Pattern "/*" matches "/bar-weather", leaving just the directory.
#   Here we ask dirname to do the same thing.
mkdir -p "$(dirname "$WX_CACHE")"

# =====================================================================
# STATE - globals that persist between loop iterations
# =====================================================================
# Functions below set these, render() reads them.

prev_total=0     # CPU: total jiffies at the last sample
prev_idle=0      # CPU: idle jiffies at the last sample
cpu_pct=0        # CPU: result, 0-100
ram_pct=0        # RAM: result, 0-100
s_bt=""          # finished bluetooth segment (empty = hidden)
s_wifi=""        # finished wifi segment
s_bat=""         # finished battery segment
s_temp=""        # finished temperature segment
pn_avg=0         # smoothed battery power draw, for the time estimate
last_wx_try=0    # unix time of the last weather fetch attempt

# =====================================================================
# FAST MODULES - run every second
# =====================================================================

# ---------------------------------------------------------------------
# cpu: total CPU usage across all cores, as a percentage.
#
# /proc/stat's first line looks like:
#   cpu  4705 150 1120 16250 520 0 30 0 0 0
#        user nice system idle iowait irq softirq steal guest guest_nice
# Each number is a running total of time spent in that state since boot
# (in "jiffies", usually 1/100 s). One sample alone says nothing about
# NOW, so we compare against the previous sample: the change in busy
# time divided by the change in total time is the usage over that
# interval. That's why the first call is meaningless (no previous).
# ---------------------------------------------------------------------
cpu() {
  # "local" confines these to the function. Declaring them avoids
  # clobbering any globals with the same names.
  local _ u n s i w q sq st idle total dt di

  # read -r splits one line from stdin into the named variables.
  #   -r  don't treat backslashes specially
  # The first word ("cpu") goes into "_" (a throwaway name by convention),
  # then the next 8 numbers go into u n s i w q sq st, and the trailing
  # "_" absorbs everything left over (guest, guest_nice).
  # "< /proc/stat" feeds the file to read; read only consumes line 1.
  read -r _ u n s i w q sq st _ < /proc/stat

  idle=$((i + w))                         # idle + iowait count as "not busy"
  total=$((u + n + s + i + w + q + sq + st))

  dt=$((total - prev_total))              # time elapsed since last sample
  di=$((idle - prev_idle))                # idle time since last sample

  # SHORTHAND (original): (( dt > 0 )) && cpu_pct=$(( ... ))
  #   "A && B" runs B only if A succeeded (exit status 0). (( )) succeeds
  #   when its expression is nonzero. We guard against dt == 0, which
  #   would be a divide-by-zero.
  if (( dt > 0 )); then
    # busy = dt - di. Bash only does integers, so multiply by 100 FIRST,
    # then divide; otherwise the fraction truncates to 0.
    cpu_pct=$(( 100 * (dt - di) / dt ))
  fi

  prev_total=$total                       # remember for the next call
  prev_idle=$idle
}

# ---------------------------------------------------------------------
# ram: percentage of memory in use.
#
# /proc/meminfo has lines like "MemTotal:   3912344 kB". We want
# MemTotal and MemAvailable. MemAvailable is the kernel's estimate of
# memory that could be handed out without swapping (it counts reclaimable
# cache as available), so (total - available) is "really in use".
# ---------------------------------------------------------------------
ram() {
  local key value unit total=0 avail=0

  # "while read ...; do ...; done < file" reads the file line by line.
  # Each line is split into: key, value, and everything else (unit).
  while read -r key value unit; do
    case "$key" in
      MemTotal:)
        total=$value
        ;;
      MemAvailable:)
        avail=$value
        break          # got both values; stop reading the file
        ;;
    esac
  done < /proc/meminfo

  # SHORTHAND (original): (( total > 0 )) && ram_pct=$(( ... ))
  if (( total > 0 )); then
    ram_pct=$(( 100 * (total - avail) / total ))
  fi
}

# ---------------------------------------------------------------------
# esc: prepare a window title for lemonbar.
#   1. cut it to MAX_TITLE characters (lemonbar won't clip for us)
#   2. turn every "%" into "%%", because lemonbar treats a lone "%" as
#      the start of a formatting tag; "%%" displays one literal "%".
#
# $1 is the first argument passed to the function.
#
# SHORTHAND (original): local t=${1:0:$MAX_TITLE}; printf '%s' "${t//%/%%}"
#   ${VAR:offset:length}      substring (here: offset 0, MAX_TITLE chars)
#   ${VAR//pattern/replace}   replace ALL matches (a single / would replace
#                             only the first)
# These bash substring forms are character-aware in a UTF-8 locale, which
# is why they are kept here rather than swapped for `cut -c`, which counts
# bytes and could slice a multibyte character in half.
# ---------------------------------------------------------------------
esc() {
  local title="${1:0:$MAX_TITLE}"
  printf '%s' "${title//%/%%}"
}

# ---------------------------------------------------------------------
# win_count: how many "real" windows are open (docks like the bar itself
# are excluded). Prints the number.
#
# The window manager keeps a list of managed windows on the root window:
#   $ xprop -root _NET_CLIENT_LIST
#   _NET_CLIENT_LIST(WINDOW): window id # 0x400003, 0x600003
# We parse out the ids, then ask each one whether its type is DOCK.
# ---------------------------------------------------------------------
win_count() {
  local ids id
  local n=0

  # SHORTHAND (original): ids=$(xprop ...) || return
  #   "A || B" runs B only if A FAILED. Here: if xprop fails, leave the
  #   function without printing anything.
  # "2>/dev/null" throws away stderr (file descriptor 2) so errors don't
  # leak into the bar's output.
  if ! ids=$(xprop -root _NET_CLIENT_LIST 2>/dev/null); then
    return
  fi

  # Strip everything up to and including "# ", leaving "0x400003, 0x600003".
  # SHORTHAND (original): ids=${ids#*# }
  #   ${VAR#pattern} deletes the shortest match from the START.
  ids=$(echo "$ids" | sed 's/.*# //')

  # If there are no windows xprop says "... not found." instead of ids.
  # SHORTHAND (original): [[ ... ]] && { echo 0; return; }
  #   { list; } groups commands without making a subshell.
  if [[ "$ids" == *"not found"* || -z "$ids" ]]; then
    echo 0
    return
  fi

  # Replace the commas with spaces so the shell can split into words.
  # SHORTHAND (original): ${ids//,/ }
  # $ids is deliberately UNQUOTED below: we WANT word splitting here.
  ids=$(echo "$ids" | tr ',' ' ')
  for id in $ids; do
    # Ask this window for its type; grep -q is silent, exit status only.
    # A dock has _NET_WM_WINDOW_TYPE_DOCK in the output.
    # SHORTHAND (original): ... | grep -q _DOCK || ((n++))
    #   i.e. "if grep did NOT find DOCK, count the window".
    if ! xprop -id "$id" _NET_WM_WINDOW_TYPE 2>/dev/null | grep -q _DOCK; then
      # SHORTHAND (original): ((n++))
      n=$((n + 1))
    fi
  done

  echo "$n"
}

# ---------------------------------------------------------------------
# focused_title: print the focused window's title, or nothing.
# xdotool getactivewindow fails if nothing is focused, hence the checks.
# ---------------------------------------------------------------------
focused_title() {
  local id

  # SHORTHAND (original): id=$(...) || return
  if ! id=$(xdotool getactivewindow 2>/dev/null); then
    return
  fi

  # SHORTHAND (original): [[ -n $id ]] && xdotool getwindowname ...
  #   -n means "string is non-empty".
  if [[ -n "$id" ]]; then
    xdotool getwindowname "$id" 2>/dev/null
  fi
}

# =====================================================================
# SLOW MODULES - run every 10 seconds
# =====================================================================

# bt: show the glyph only if some bluetooth device is connected.
# "bluetoothctl devices Connected" lists connected devices, one per line.
# grep -q . succeeds if there is at least one character of output.
# (Older BlueZ versions don't accept the "Connected" filter.)
bt() {
  if bluetoothctl devices Connected 2>/dev/null | grep -q .; then
    s_bt="$G_BT"
  else
    s_bt=""
  fi
}

# wifi: show the glyph if any wireless interface reports "up".
# The kernel exposes each network interface under /sys/class/net/.
# Wireless ones are conventionally named wl* (wlan0, wlp2s0, ...).
# operstate is "up" when the link is associated.
wifi() {
  local path state
  s_wifi=""

  # The glob wl* expands to every matching path. If nothing matches, the
  # loop gets the literal pattern, which is why we test readability.
  for path in /sys/class/net/wl*/operstate; do
    if [[ -r "$path" ]]; then
      # SHORTHAND (original): $(<"$path")
      #   "$(< file)" reads a file with no external process; it equals
      #   $(cat file) but without forking cat.
      state=$(cat "$path")
      if [[ "$state" == "up" ]]; then
        s_wifi="$G_WIFI"
        return
      fi
    fi
  done
}

# ---------------------------------------------------------------------
# battery: build the battery segment.
#
# Files under /sys/class/power_supply/BAT*/ :
#   status      Charging / Discharging / Full / ...
#   capacity    0-100
# For time remaining we need energy left and the rate it's draining:
#   energy_now (µWh) and power_now (µW)       -> hours = energy / power
# Some batteries report charge/current instead:
#   charge_now (µAh), current_now (µA), voltage_now (µV)
#   power ~= current * voltage, energy ~= charge * voltage
# ---------------------------------------------------------------------
battery() {
  local bat="" dir status cap pn en cur volt mins hours rem

  # Find the first battery directory.
  # SHORTHAND (original): [[ -d $d ]] && { b=$d; break; }
  for dir in /sys/class/power_supply/BAT*; do
    if [[ -d "$dir" ]]; then
      bat="$dir"
      break          # leave the for loop
    fi
  done

  # No battery (desktop?): show nothing.
  if [[ -z "$bat" ]]; then
    s_bat=""
    return
  fi

  status=$(cat "$bat/status")
  cap=$(cat "$bat/capacity")

  if [[ "$status" == "Discharging" ]]; then
    # ---- read power and energy, whichever form this battery offers ----
    if [[ -r "$bat/power_now" ]]; then
      pn=$(cat "$bat/power_now")
      en=$(cat "$bat/energy_now")
    elif [[ -r "$bat/current_now" ]]; then
      cur=$(cat "$bat/current_now")
      volt=$(cat "$bat/voltage_now")
      # µA * µV = 1e-12 W; divide by 1e6 to land in µW.
      pn=$(( cur * volt / 1000000 ))
      en=$(( $(cat "$bat/charge_now") * volt / 1000000 ))
    fi

    # -n tests "non-empty". pn may be unset if neither file form existed.
    if [[ -n "$pn" ]] && (( pn > 0 )); then
      # Smooth the power draw so the estimate doesn't jump around.
      # This is an exponential moving average: new = (3*old + sample) / 4.
      # Example: old 10, sample 18 -> (30 + 18) / 4 = 12 (moves 1/4 of the way).
      if (( pn_avg == 0 )); then
        pn_avg=$pn                         # first sample: just adopt it
      else
        pn_avg=$(( (pn_avg * 3 + pn) / 4 ))
      fi

      mins=$(( en * 60 / pn_avg ))         # (energy / power) hours -> minutes
      hours=$(( mins / 60 ))
      rem=$(( mins % 60 ))                 # % is modulo: leftover minutes

      # printf '%02d' zero-pads to two digits (5 -> 05).
      # "%%" because this string goes through lemonbar: it becomes "%".
      s_bat="$G_BAT $cap%% ${hours}h$(printf '%02d' "$rem")m"
    else
      s_bat="$G_BAT $cap%%"                # no usable draw figure
    fi

    # Low battery: wrap in lemonbar color tags.
    #   %{F#rrggbb} sets the foreground, %{F-} resets it.
    if (( cap <= 15 )); then
      s_bat="%{F$COL_WARN}$s_bat%{F-}"
    fi
  else
    # Charging or Full: plug glyph plus percentage.
    pn_avg=0                               # forget the smoothing history
    s_bat="$G_AC $cap%%"
  fi
}

# =====================================================================
# WEATHER - network work happens in the background, never in the loop
# =====================================================================

# weather_fetch: ask Open-Meteo for the current temperature, write it to
# the cache file on success. Runs as a background job (see weather_tick),
# so a slow or dead network can't freeze the bar.
weather_fetch() {
  local url temp
  url="https://api.open-meteo.com/v1/forecast?latitude=$LAT&longitude=$LON&current=temperature_2m&temperature_unit=fahrenheit"

  # curl flags:  -f  fail on HTTP errors (so we don't parse an error page)
  #              -s  silent (no progress meter)
  #              --max-time 10   give up after 10 seconds
  # The response is JSON containing  "temperature_2m":52.3
  # Rather than require jq, grep -o prints only the matching text:
  #   '"temperature_2m":[-0-9.]\+'  = the key, then one or more of
  #   - digits . characters. (The earlier "current_units" entry has a
  #   string value, so it doesn't match; the + requires digits.)
  # tail -1 keeps the last match; cut -d: -f2 takes the part after the colon.
  temp=$(curl -fs --max-time 10 "$url" \
         | grep -o '"temperature_2m":[-0-9.]\+' \
         | tail -1 \
         | cut -d: -f2)

  # Only touch the cache on success, so an old good value survives a
  # failed fetch (it simply ages out via WX_STALE).
  if [[ -n "$temp" ]]; then
    # %.0f rounds to a whole number.
    printf '%.0f' "$temp" > "$WX_CACHE"
  fi
}

# weather_tick: called every second. Decides whether to start a fetch and
# sets s_temp from the cache. Never waits on the network itself.
weather_tick() {
  local now age interval

  # Current unix time.
  # SHORTHAND (original): printf -v now '%(%s)T' -1
  #   printf -v VAR stores output in VAR instead of printing it;
  #   %(fmt)T is bash's built-in strftime (-1 = "now"), no fork of `date`.
  now=$(date +%s)

  if [[ -r "$WX_CACHE" ]]; then
    # stat -c %Y = file's last-modified time as a unix timestamp.
    age=$(( now - $(stat -c %Y "$WX_CACHE") ))
    interval=$WX_OK
  else
    age=999999                    # no cache yet: treat as ancient
    interval=$WX_RETRY
  fi

  # Cache exists but is stale: retry quickly, not every 15 minutes.
  # SHORTHAND (original): (( age > WX_STALE )) && interval=$WX_RETRY
  if (( age > WX_STALE )); then
    interval=$WX_RETRY
  fi

  # Time for another attempt?
  if (( now - last_wx_try >= interval )); then
    last_wx_try=$now
    weather_fetch &               # trailing & = run in the background
  fi

  # Show the temperature only if the cache is fresh enough.
  # This doubles as the "online" check from the spec.
  # SHORTHAND (original): [[ -r f ]] && (( age < WX_STALE )) && s_temp=...
  s_temp=""
  if [[ -r "$WX_CACHE" ]]; then
    if (( age < WX_STALE )); then
      s_temp="$G_TEMP $(cat "$WX_CACHE")°F"
    fi
  fi
}

# =====================================================================
# ASSEMBLY
# =====================================================================

# join: print all non-empty arguments separated by $SEP.
# "$@" expands to all arguments, each as its own quoted word, so empty
# ones survive as empty strings (and we then skip them).
join() {
  local out="" seg

  for seg in "$@"; do
    if [[ -n "$seg" ]]; then
      # If out already has content, add the separator first.
      # SHORTHAND (original): out+="${out:+$SEP}$seg"
      #   ${VAR:+word} yields word only if VAR is set AND non-empty
      #   (the opposite of :-). "+=" appends to a string.
      if [[ -n "$out" ]]; then
        out="$out$SEP"
      fi
      out="$out$seg"
    fi
  done

  printf '%s' "$out"
}

# render: gather everything and print ONE line for lemonbar.
render() {
  local wins title left center right date_str

  wins=$(win_count)
  title=$(focused_title)

  # LEFT: window glyph (only with 2+ windows), then the title.
  left=""
  # ${wins:-0} = use 0 if wins is empty (e.g. xprop failed), so (( ))
  # always gets a number.
  if (( ${wins:-0} >= 2 )); then
    left="$G_WINS "
  fi
  # SHORTHAND (original): left+=$(esc "$title")   (+= appends)
  left="$left$(esc "$title")"

  # CENTER and date. strftime codes:
  #   %A weekday name   %I hour 01-12   %M minute   %p AM/PM
  #   %m month   %d day   %Y 4-digit year
  # SHORTHAND (original): printf -v center '%(%A %I:%M %p)T' -1
  center=$(date '+%A %I:%M %p')
  date_str=$(date '+%m/%d/%Y')

  # RIGHT: join drops empty segments, so hidden items leave no gap.
  # The trailing backslashes continue the command onto the next line.
  # "%%" turns into a literal "%" in lemonbar.
  right=$(join "$s_bt" "$s_wifi" \
               "$G_CPU $cpu_pct%%" "$G_RAM $ram_pct%%" \
               "$s_bat" "$s_temp" "$G_DATE $date_str")

  # printf's own format also uses "%", so the lemonbar tags need doubling
  # here: "%%{l}" is printf-speak for the text "%{l}".
  # %s slots take left, center, right in order. \n ends the line;
  # lemonbar redraws on every newline.
  printf '%%{l} %s%%{c}%s%%{r}%s \n' "$left" "$center" "$right"
}

# =====================================================================
# MAIN
# =====================================================================

# Take one CPU sample and wait a second, so the first real reading has a
# previous sample to compare against.
cpu
sleep 1

tick=0
# "while :" loops forever (":" is a command that always succeeds).
# Equivalent: while true
while true; do
  # Every 10th tick (0, 10, 20, ...) refresh the slow modules.
  # % is modulo. SHORTHAND (original): (( ... )) && { bt; wifi; battery; }
  if (( tick % 10 == 0 )); then
    bt
    wifi
    battery
  fi

  cpu
  ram
  weather_tick
  render

  # SHORTHAND (original): ((tick++))
  tick=$((tick + 1))
  sleep 1
done
