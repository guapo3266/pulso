#!/bin/sh
# Screenshots of the app with made-up data (-demo): every screen in light and dark, the main ones with large text.
#   sh Tools/capturas.sh Pulso.app output-folder
set -e
APP="$1"
OUT="$2"
ID=io.github.guapo3266.pulso
mkdir -p "$OUT"

# 390 x 844 points, the iPhone 12's screen, with the iOS the app needs: a Mac may have older ones too
xcrun simctl list devices available | sed -n '/^-- iOS 2[6-9]/,/^-- [^i]/p' > devices.txt
DEVICE=$(grep -E "iPhone (16e|17e|14|13) \(" devices.txt | head -n 1 | grep -oE "[0-9A-F-]{36}" || true)
if [ -z "$DEVICE" ]; then DEVICE=$(grep "iPhone" devices.txt | head -n 1 | grep -oE "[0-9A-F-]{36}" || true); fi
if [ -z "$DEVICE" ]; then
  RUNTIME=$(xcrun simctl list runtimes available | grep -oE "com.apple.CoreSimulator.SimRuntime.iOS-2[6-9][0-9-]*" | tail -n 1)
  DEVICE=$(xcrun simctl create Capturas com.apple.CoreSimulator.SimDeviceType.iPhone-14 "$RUNTIME")
fi
xcrun simctl boot "$DEVICE" || true
xcrun simctl bootstatus "$DEVICE" -b > /dev/null
xcrun simctl status_bar "$DEVICE" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl install "$DEVICE" "$APP"
for SERVICE in bluetooth-peripheral location; do xcrun simctl privacy "$DEVICE" grant $SERVICE "$ID" 2>/dev/null || true; done

shot() { # name, screen
  xcrun simctl launch --terminate-running-process "$DEVICE" "$ID" -demo -pantalla "$2" -AppleLanguages "(es)" -AppleLocale es_ES > /dev/null
  sleep 3
  xcrun simctl io "$DEVICE" screenshot "$OUT/$1.png" > /dev/null 2>&1
}

# PANTALLAS: only these, to look at a change
SCREENS="${PANTALLAS:-hoy hoy-abajo sueno sueno-abajo pulsera pulsera-abajo pulsera-sonando pulsera-liberada ajustes ajustes-nuevos alarmas alarmas-vacia alarma caratulas caratula-foto caratula-instalando entrenamientos entrenamiento emparejar emparejar-cuenta emparejar-fallo registro pasos pasos-mes pulso pulso-semana en-vivo oxigeno hrv estres vacio error}"
for SCREEN in $SCREENS; do shot "$SCREEN-claro" "$SCREEN"; done
xcrun simctl ui "$DEVICE" appearance dark
for SCREEN in $SCREENS; do shot "$SCREEN-oscuro" "$SCREEN"; done
xcrun simctl ui "$DEVICE" appearance light
xcrun simctl ui "$DEVICE" content_size accessibility-large
for SCREEN in hoy sueno pulsera pulsera-abajo ajustes alarmas alarma caratulas caratula-foto entrenamientos entrenamiento pasos emparejar-cuenta en-vivo; do
  case " $SCREENS " in *" $SCREEN "*) shot "$SCREEN-grande" "$SCREEN" ;; esac
done
ls "$OUT" | wc -l
