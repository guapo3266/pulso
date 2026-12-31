#!/bin/sh
# Screenshots of the app with made-up data (-demo): every screen in light (claro) and dark (oscuro), the main ones with
# large text (grande). Without the last word, all three. In Spanish, or in the languages of IDIOMAS: a folder for each.
#   sh Tools/capturas.sh Pulso.app output-folder [claro|oscuro|grande]
set -e
APP="$1"
OUT="$2"
LOOKS="${3:-claro oscuro grande}"
ID=io.github.guapo3266.pulso
mkdir -p "$OUT"

# An iPhone 12, with the iOS the app needs: a Mac may have older ones too. The newer models announce Apple Intelligence
# on top of whatever is on the screen.
RUNTIME=$(xcrun simctl list runtimes available | grep -oE "com.apple.CoreSimulator.SimRuntime.iOS-2[6-9][0-9-]*" | tail -n 1)
DEVICE=$(xcrun simctl create Capturas com.apple.CoreSimulator.SimDeviceType.iPhone-12 "$RUNTIME" || true)
if [ -z "$DEVICE" ]; then
  # The same screen, or at least one
  xcrun simctl list devices available | sed -n '/^-- iOS 2[6-9]/,/^-- [^i]/p' > devices.txt
  DEVICE=$( (grep -E "iPhone (14|13|16e|17e) \(" devices.txt; grep "iPhone" devices.txt) | head -n 1 | grep -oE "[0-9A-F-]{36}")
fi
echo "$DEVICE"
xcrun simctl boot "$DEVICE" || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null
xcrun simctl status_bar "$DEVICE" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl install "$DEVICE" "$APP"
for SERVICE in bluetooth-peripheral location; do xcrun simctl privacy "$DEVICE" grant $SERVICE "$ID" 2>/dev/null || true; done

# Now and then the simulator cannot take one: that is for whoever asks to handle
picture() { xcrun simctl io "$DEVICE" screenshot "$1" > /dev/null 2>&1; }

# The middle of a picture, small enough to compare
middle() { # picture, result
  sips -c 1600 1000 "$1" --out middle.png > /dev/null 2>&1 && sips -z 160 100 -s format bmp middle.png --out "$2" > /dev/null 2>&1
}

colors() { od -An -v -tx4 -j 200 "$1" | tr -s ' ' '\n' | sort -u | wc -l; }

# The left edge of every screen of the app is plain; the home screen has its wallpaper there (18 colors at most against
# 289). Comparing with a picture of the home screen is not enough: a slow Mac draws it bit by bit.
plain() { # picture
  sips -c 1600 8 --cropOffset 466 1 "$1" --out edge.png > /dev/null 2>&1 && sips -s format bmp edge.png --out edge.bmp > /dev/null 2>&1 &&
    [ "$(colors edge.bmp)" -lt 100 ]
}

# Whether it is the app and has drawn something. Before that there is the home screen, and then one flat color.
drawn() { # picture
  plain "$1" && middle "$1" middle.bmp && [ "$(colors middle.bmp)" -gt 8 ]
}

# With the ways of writing hours and numbers of a country that speaks it
region() { # language
  case $1 in
    en) echo en_US ;; pt-BR) echo pt_BR ;; zh-Hans) echo zh_CN ;; ja) echo ja_JP ;; ko) echo ko_KR ;;
    *) echo "$1_$(echo "$1" | tr a-z A-Z)" ;;
  esac
}

# A slow Mac can take many seconds to open the app, so no fixed wait is long enough
BLANK=""
shot() { # name, screen, language
  xcrun simctl launch --terminate-running-process "$DEVICE" "$ID" -demo -pantalla "$2" -AppleLanguages "($3)" -AppleLocale "$(region "$3")" > /dev/null
  # Good twice in a row: the first may still be the screen of before, and things move on their way in
  TRY=0
  GOOD=0
  while [ $GOOD -lt 2 ]; do
    if [ $TRY -ge 40 ]; then BLANK="$BLANK $1"; return 0; fi
    TRY=$((TRY + 1))
    sleep $((GOOD + 1))
    if picture "$OUT/$1.png" && drawn "$OUT/$1.png"; then GOOD=$((GOOD + 1)); else GOOD=0; fi
  done
  echo "$1: $TRY"
}

# PANTALLAS: only these, to look at a change
SCREENS="${PANTALLAS:-hoy hoy-abajo sueno sueno-abajo pulsera pulsera-abajo pulsera-sonando pulsera-leyendo pulsera-liberada ajustes ajustes-nuevos alarmas alarmas-vacia alarma caratulas caratulas-redondas caratula-foto caratula-redonda caratula-instalando caratula-vista caratula-reemplazar entrenamientos entrenamiento emparejar emparejar-cuenta emparejar-mac emparejar-fallo registro pasos pasos-mes pulso pulso-semana en-vivo oxigeno hrv estres vacio error}"
LARGE="hoy sueno pulsera pulsera-abajo ajustes alarmas alarma caratulas caratula-foto caratula-reemplazar entrenamientos entrenamiento pasos emparejar-cuenta emparejar-mac en-vivo"
LANGUAGES="${IDIOMAS:-es}"
for IDIOM in $LANGUAGES; do mkdir -p "$OUT/$IDIOM"; done
for LOOK in $LOOKS; do
  case $LOOK in oscuro) MODE=dark ;; *) MODE=light ;; esac
  case $LOOK in grande) SIZE=accessibility-large ;; *) SIZE=large ;; esac
  xcrun simctl ui "$DEVICE" appearance $MODE
  xcrun simctl ui "$DEVICE" content_size $SIZE
  xcrun simctl terminate "$DEVICE" "$ID" > /dev/null 2>&1 || true
  sleep 4
  for IDIOM in $LANGUAGES; do
    for SCREEN in $SCREENS; do
      case "$LOOK $LARGE " in grande*" $SCREEN "*|claro*|oscuro*) shot "$IDIOM/$SCREEN-$LOOK" "$SCREEN" "$IDIOM" ;; esac
    done
  done
done
find "$OUT" -name "*.png" | wc -l
if [ -n "$BLANK" ]; then echo "::error::En blanco:$BLANK"; exit 1; fi
