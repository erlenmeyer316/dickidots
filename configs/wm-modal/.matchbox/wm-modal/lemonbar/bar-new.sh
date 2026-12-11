#!/usr/bin/env bash

window_count() {
  wmctrl -l 2>/dev/null | wc -l | tr -d ' '
}

window_title() {
  xdotool getactivewindow getwindowname 2>/dev/null | tr '\n' ' '
}

date_time() {
  date '+%a %b %d · %H:%M'
}

wifi_state() {
  local wifi state

  wifi=$(nmcli -t -f WIFI general 2>/dev/null) || {
    printf 'unavailable'
    return
  }

  [ "$wifi" = enabled ] || {
    printf 'off'
    return
  }

  state=$(nmcli -t -f TYPE,STATE device status 2>/dev/null |
    awk -F: '$1 == "wifi" { print $2; exit }')

  if [ "$state" = connected ]; then
    printf 'connected'
  elif nmcli -t -f SSID device wifi list 2>/dev/null |
    grep -q '[^[:space:]]'; then
    printf 'available'
  else
    printf 'disconnected'
  fi
}

bluetooth_state() {
  local powered

  powered=$(bluetoothctl show 2>/dev/null |
    awk '/Powered:/ { print $2; exit }')

  if [ "$powered" != yes ]; then
    printf 'off'
  elif bluetoothctl devices Connected 2>/dev/null |
    grep -q '^Device '; then
    printf 'connected'
  else
    printf 'on-idle'
  fi
}

audio_output() {
  local sink port

  sink=$(pactl get-default-sink 2>/dev/null) || {
    printf 'unknown'
    return
  }

  port=$(pactl list sinks 2>/dev/null |
    awk -v sink="$sink" '
            $1 == "Name:" { in_sink = ($2 == sink) }
            in_sink && $1 == "Active" && $2 == "Port:" {
                print $3
                exit
            }')

  case "$sink $port" in
    *bluez* | *bluetooth*) printf 'bluetooth' ;;
    *headphone* | *headset*) printf 'headphones' ;;
    *) printf 'speakers' ;;
  esac
}

volume() {
  if command -v wpctl >/dev/null 2>&1; then
    wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null |
      awk '{
                if ($3 == "[MUTED]") print "muted"
                else printf "%d%%", ($2 * 100 + 0.5)
            }'
  elif command -v pactl >/dev/null 2>&1; then
    pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null |
      sed -n 's/.*\/ *\([0-9][0-9]*%\).*/\1/p' | head -n 1
  else
    printf 'unavailable'
  fi
}

power_status() {
  local battery info pct remaining on_battery

  battery=$(upower -e 2>/dev/null | grep -m1 '/battery_' || true)
  [ -n "$battery" ] || {
    printf 'unavailable'
    return
  }

  info=$(upower -i "$battery" 2>/dev/null)
  pct=$(printf '%s\n' "$info" |
    awk -F': *' '/percentage:/ { print $2; exit }')
  remaining=$(printf '%s\n' "$info" |
    awk -F': *' '/time to empty:/ { print $2; exit }')
  power_state=$(upower -i "$(upower -e | grep battery_)" | grep -i "state" 2>/dev/null |
    awk -F': *' '/state:/ { print $2; exit }')

  if [ "$power_state" != "charging" ]; then
    printf 'battery %s' "${pct:-?}"
    [ -n "$remaining" ] && printf ' · %s' "$remaining"
  else
    printf 'AC %s' "${pct:-?}"
  fi
}

weather() {
  WEATHER_LOCATION="Canal%20Winchester%20Ohio"
  [ -n "${WEATHER_LOCATION:-}" ] || {
    printf 'unavailable'
    return
  }

  curl -fsS --max-time 5 --get \
    --data-urlencode 'format=%C %t' \
    "https://wttr.in/${WEATHER_LOCATION}" 2>/dev/null ||
    printf 'unavailable'
}

echo "Weather: "
weather
echo ""
echo "Power: "
power_status
echo ""
echo "Audio Output: "
audio_output
echo ""
echo "Volume: "
volume
echo ""
echo "Wifi State: "
wifi_state
echo ""
echo "Bluetooth State: "
bluetooth_state
echo ""
echo "Date Time: "
date_time
echo ""
echo "Window Title: "
window_title
echo ""
echo "Window Count: "
window_count
