#!/bin/zsh
# Baut schwenkwerk.app (SwiftUI-Oberfläche + Python-Backend + eingebautes Python).
# Interne Kennung bleibt local.gimbalcontrol (Einstellungen, Bluetooth-Erlaubnis).
set -euo pipefail
ROOT="${0:A:h}"
APP="$ROOT/schwenkwerk.app"
APP_VERSION="2026.12.4"
BUILD_DIR="${TMPDIR:-/tmp}/gimbalcontrol-build"
VENDOR="$ROOT/vendor"

# Eigenständiges Python (python-build-standalone von Astral), fest auf eine
# geprüfte Version gepinnt, plus das edelkrone SDK in der getesteten Version.
PY_TAG="20261026"
PY_FILE="cpython-3.13.18+${PY_TAG}-aarch64-apple-darwin-install_only.tar.gz"
PY_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${PY_TAG}/${PY_FILE//+/%2B}"
PY_SHA256="e5af2fde6a937a0e0c795a0c595c4efb70578d57463a2657c819992b9b9acbac"
EDELKRONE_VERSION="0.1.4"

if pgrep -x schwenkwerk >/dev/null || pgrep -x GimbalControl >/dev/null; then
    echo "schwenkwerk läuft noch: bitte zuerst beenden (⌘Q), dann erneut bauen." >&2
    exit 1
fi

# --- Python einmalig vorbereiten ---
if [[ ! -x "$VENDOR/python/bin/python3" ]]; then
    mkdir -p "$VENDOR/download"
    if ! echo "$PY_SHA256  $VENDOR/download/$PY_FILE" | shasum -a 256 -c - >/dev/null 2>&1; then
        echo "Lade Python ($PY_FILE) …"
        curl -fL --retry 3 -o "$VENDOR/download/$PY_FILE" "$PY_URL"
    fi
    echo "$PY_SHA256  $VENDOR/download/$PY_FILE" | shasum -a 256 -c -
    rm -rf "$VENDOR/python"
    tar -xzf "$VENDOR/download/$PY_FILE" -C "$VENDOR"
fi
if ! "$VENDOR/python/bin/python3" -I -c "import edelkrone, sys; sys.exit(edelkrone.__version__ != '$EDELKRONE_VERSION')" 2>/dev/null; then
    echo "Installiere edelkrone $EDELKRONE_VERSION ins eingebaute Python …"
    "$VENDOR/python/bin/python3" -I -m pip install --quiet --disable-pip-version-check "edelkrone==$EDELKRONE_VERSION"
fi

# --- Swift-Oberfläche ---
cd "$ROOT/App"
SWIFT_FLAGS=(-c release --scratch-path "$BUILD_DIR" -Xswiftc -file-compilation-dir -Xswiftc /GimbalControl -Xswiftc -gnone)
swift build "${SWIFT_FLAGS[@]}"
BIN="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)/GimbalControl"

# --- App-Symbol (einmalig aus scripts/make_icon.swift erzeugen) ---
ICNS="$ROOT/App/AppIcon.icns"
if [[ ! -f "$ICNS" ]]; then
    ICONSET="$BUILD_DIR/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
    swift "$ROOT/scripts/make_icon.swift" "$BUILD_DIR/icon1024.png"
    for s in 16 32 128 256 512; do
        sips -z $s $s "$BUILD_DIR/icon1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
        sips -z $((s*2)) $((s*2)) "$BUILD_DIR/icon1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$ICNS"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN" "$APP/Contents/MacOS/schwenkwerk"
strip -x "$APP/Contents/MacOS/schwenkwerk"
cp "$ROOT/backend/rig_backend.py" "$APP/Contents/Resources/rig_backend.py"
# Bytecode vorab erzeugen: zur Laufzeit schreibt Python nichts ins Bundle
# (sonst wird die Signatur ungültig). Unnötige Teile weglassen.
# -s/-p: den lokalen Build-Pfad (mit Benutzername) nicht in die .pyc-Dateien schreiben
find "$VENDOR/python/lib" -name "__pycache__" -type d -prune -exec rm -rf {} + 2>/dev/null || true
PYTHONDONTWRITEBYTECODE=1 "$VENDOR/python/bin/python3" -I -m compileall -f -q -j 0 -s "$VENDOR/python" -p "/GimbalControl/python" "$VENDOR/python/lib" >/dev/null || true
rsync -a \
    --exclude "/lib/python3.13/test/" --exclude "/lib/python3.13/idlelib/" \
    --exclude "/lib/python3.13/tkinter/" --exclude "/lib/python3.13/turtledemo/" \
    --exclude "/lib/python3.13/ensurepip/" --exclude "/lib/tcl*" --exclude "/lib/tk*" \
    --exclude "/lib/itcl*" --exclude "/lib/thread*" --exclude "/include/" --exclude "/share/" \
    "$VENDOR/python/" "$APP/Contents/Resources/python/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>schwenkwerk</string>
    <key>CFBundleDisplayName</key><string>schwenkwerk</string>
    <key>CFBundleIdentifier</key><string>local.gimbalcontrol</string>
    <key>CFBundleExecutable</key><string>schwenkwerk</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
    <key>CFBundleVersion</key><string>${APP_VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>schwenkwerk steuert Gimbal Module und SliderPLUS über Bluetooth.</string>
</dict>
</plist>
PLIST

# Signieren: mit dem lokalen Zertifikat "GimbalControl Local Signing", falls im
# Schlüsselbund vorhanden. Dann bleibt die Bluetooth-Erlaubnis über Neubauten
# erhalten (macOS erkennt die App an Zertifikat + Bundle-ID statt an der
# Prüfsumme). Sonst ad hoc ("-").
SIGN_ID="-"
CERT_HASH="$(security find-identity -p codesigning 2>/dev/null | awk '/"GimbalControl Local Signing"/ {print $2; exit}')"
if [[ -n "$CERT_HASH" ]]; then
    SIGN_ID="$CERT_HASH"
    echo "Signiere mit \"GimbalControl Local Signing\""
else
    echo "Kein lokales Zertifikat gefunden – signiere ad hoc (macOS fragt nach jedem Build erneut nach Bluetooth)"
fi
# Alle Mach-O-Dateien des eingebauten Python signieren, dann die App.
find "$APP/Contents/Resources/python" -type f \( -name "*.so" -o -name "*.dylib" -o -path "*/bin/*" \) -print0 |
    while IFS= read -r -d '' f; do
        if file -b "$f" | grep -q "Mach-O"; then codesign --force --sign "$SIGN_ID" "$f" 2>/dev/null; fi
    done
codesign --force --sign "$SIGN_ID" --identifier local.gimbalcontrol "$APP"
if grep -rlaq "$HOME" "$APP"; then
    echo "WARNUNG: Das App-Bundle enthält noch den Pfad $HOME:" >&2
    grep -rla "$HOME" "$APP" | head -5 >&2
fi
echo "Fertig: $APP"
