<p align="center"><img src="docs/icon.png" width="128" alt="schwenkwerk"></p>

<p align="center"><a href="README.md">English</a> | <b>Deutsch</b> · <a href="https://tekone-dev.github.io/schwenkwerk/?lang=de">Website</a></p>

# schwenkwerk

**Mac-App für Kamerafahrten mit edelkrone Gimbal Module (DJI RS) und SliderPLUS v6** – Keyframes setzen, abspielen, im Loop fahren, Position halten und alles per Bitfocus Companion fernsteuern.

Version 2026.12.5 · Oberfläche auf Deutsch oder Englisch · macOS 14 oder neuer · Mac mit Apple-Chip (M1 oder neuer)

<img src="docs/screenshots/de/hauptfenster.jpg" alt="Hauptfenster" width="760"> <img src="docs/screenshots/de/einstellungen.jpg" alt="Einstellungen" width="300">

## Funktionen

- Gimbal (Pan/Tilt) und Slider gemeinsam per Joystick, Tastatur oder Maus steuern
- Mehrere **Kamerafahrten** mit bis zu 9 Keyframes, sortierbar, einzeln löschbar
- **Play**, **Loop** hin und zurück oder im Kreis, flüssig oder schrittweise, Tempo und Rampe einstellbar
- **Referenz über die Slider-Mitte** (Schienen bündig) und die Gimbal-Mitte: Keyframes stimmen auch nach dem Ausschalten wieder
- **Halte-Modus**: verhindert, dass das Gimbal Module den Gimbal nach 3 Minuten Stillstand selbst sperrt
- **Parken beim Beenden**, Start ohne Rückfrage (für Autostart), Menüleisten-Symbol
- Oberfläche auf **Deutsch oder Englisch**, umschaltbar in den Einstellungen
- **HTTP-Fernsteuerung** (Port 8090) mit fertiger Seite für Bitfocus Companion

## Installation

### Variante A: Fertige App (empfohlen)

1. Unter [**Releases**](https://github.com/tekone-dev/schwenkwerk/releases) die neueste `schwenkwerk-<Version>.zip` herunterladen und doppelklicken.
2. `schwenkwerk.app` in den Ordner **Programme** ziehen.
3. Die App doppelklicken. macOS meldet, dass sie nicht geöffnet werden kann, weil sie nicht von Apple beglaubigt ist (die App ist nicht über ein kostenpflichtiges Apple-Entwicklerkonto signiert). Auf **Fertig** klicken.
4. **Systemeinstellungen → Datenschutz & Sicherheit** öffnen, nach unten scrollen und bei „schwenkwerk wurde blockiert …“ auf **Dennoch öffnen** klicken, mit Passwort oder Touch ID bestätigen.
5. Beim ersten Verbinden fragt macOS nach **Bluetooth**: erlauben.

Schritte 3 und 4 sind nur einmal nötig. Auf dem Ziel-Mac muss nichts weiter installiert werden – Python und das edelkrone SDK sind in der App enthalten.

### Variante B: Selbst bauen

Voraussetzungen: Mac mit Apple-Chip, macOS 14+, Apple Command Line Tools:

```bash
xcode-select --install
```

```bash
git clone https://github.com/tekone-dev/schwenkwerk.git
```

```bash
cd schwenkwerk && ./build_app.sh
```

```bash
open schwenkwerk.app
```

`build_app.sh` lädt beim ersten Mal ein eigenständiges Python 3.13 (python-build-standalone, per SHA-256 geprüft, ca. 25 MB) und installiert das edelkrone SDK 0.1.4 von PyPI. Selbst gebaute Apps blockiert macOS nicht.

**Bluetooth-Erlaubnis über Neubauten behalten (optional):** Ohne eigenes Zertifikat signiert `build_app.sh` „ad hoc“, und macOS fragt nach jedem Neubau erneut nach Bluetooth. Abhilfe: in der **Schlüsselbundverwaltung → Zertifikatsassistent → Zertifikat erstellen** ein Zertifikat mit dem Namen `GimbalControl Local Signing`, Identitätstyp „Selbst signiertes Stammzertifikat“, Zertifikattyp „Codesignatur“ anlegen. `build_app.sh` findet und nutzt es automatisch.

### Erster Start

1. Firmware von Gimbal Module und SliderPLUS vorher mit der **edelkrone App** aktualisieren, die edelkrone App danach schließen (es darf nur eine App gleichzeitig verbunden sein).
2. In schwenkwerk **„Verbinden …“ → Geräte suchen**, das Gimbal Module **„Als Head“** und den SliderPLUS **„Als Slider“** wählen. Ab dann verbindet die App bei jedem Start automatisch.
3. Den Slider so fahren, dass **beide Schienen bündig** übereinander stehen, und **„Mitte hier setzen“** klicken. Das ist der feste Bezugspunkt für alle Keyframes.
4. Optional: unter **Einstellungen** (⌘,) Sprache, Start-Verhalten, Menüleiste und Piepen einstellen; für Companion siehe [Fernsteuerung](#fernsteuerung-bitfocus-companion--http).

## Aufbau

- `App/`: SwiftUI-Oberfläche (Swift Package)
- `backend/rig_backend.py`: Python-Backend, spricht über das edelkrone SDK (≥ 0.1.4) per Bluetooth mit der Anlage
- `build_app.sh`: baut `schwenkwerk.app` inklusive eingebautem Python 3.13 und edelkrone SDK 0.1.4
- `companion/`: fertige Seite und Status-Trigger für Bitfocus Companion, plus Generator
- `scripts/make_icon.swift`: erzeugt das App-Symbol

Gimbal Module und Slider bilden **ein** Layout (`pan_tilt_and_slide`). Die App verbindet sich mit dem Gimbal Module, der Slider wird darüber gesteuert. So laufen alle Achsen synchron.

## Bedienung

1. Beim allerersten Start: „Geräte suchen“, Gimbal Module „Als Head“ und SliderPLUS „Als Slider“ wählen. Danach verbindet die App bei jedem Start automatisch und fügt den Slider nur bei Bedarf bei.
2. **Kamerafahrten** (oben über den Keyframes, oder Menü „Kamerafahrten“ mit ⌘1–⌘9): Neu, Umbenennen, Löschen. Die App merkt sich alle Fahrten. Auf dem Gerät liegt immer nur eine; beim Auswählen lädt die App sie (fährt alle Keyframes einmal an, speichert sie) und endet an Keyframe 1. Liegt sie schon auf dem Gerät, wird nur Keyframe 1 angefahren.
3. Mit Pfeiltasten/Buttons (Pan, Tilt) und A/D (Slider) zur Startposition fahren → **Aktuelle Position als Keyframe** (⌘K). Weitere Positionen anfahren und speichern (max. 9). Keyframe 1 = Anfang, letzter = Ende.
   Keyframes lassen sich mit **↑/↓** umsortieren und mit dem **Papierkorb** einzeln löschen. Danach muss die Fahrt neu aufs Gerät geladen werden (die App bietet „Laden“ an bzw. lädt beim nächsten Play) – das Gimbal Module löscht beim Löschen eines Slots alle dahinter mit. Nur das Löschen des letzten Keyframes geht ohne Neuladen.
4. **Play** (⌘↩): fährt alle Keyframes vom Anfang zum Ende ab; steht die Anlage am Ende, zurück zum Anfang. Ist die Fahrt nicht auf dem Gerät, wird sie zuerst geladen.
5. **Loop**: endlos bis STOP. Auswahl „Loop“: **Hin und zurück** (1→2→3→2→1 …, läuft auf dem Gerät, immer flüssig) oder **Im Kreis** (1→2→3, dann direkt zurück zu 1 …; von der App gesteuert, kurzer Halt an den Wendepunkten).
6. **STOP** (Leertaste/Esc) stoppt sofort alles.
7. **Tempo** (langsam … schnell, Anteil der Höchstgeschwindigkeit) und **Anfahren & Abbremsen** (ruckartig … sanft, Anteil der Fahrt zum Beschleunigen/Abbremsen). Beide Werte gehen stufenlos an das Gerät, feiner als die 1–10 am Display.

## Einstellungen und Menüleiste

**Einstellungen** (⌘, oder Menüleisten-Symbol → „Einstellungen …“):
- Sprache: Deutsch oder English (wechselt sofort)
- Piepen bei Keyframes an/aus
- Auto-Abschaltung des verbundenen Geräts (aus oder nach 30 min bis 4 h). Den Slider im Verbund erreicht die App nicht, dafür nur den Slider verbinden
- Geräte neu verbinden (Gimbal Module als Head, SliderPLUS als Slider)
- Bei der Anmeldung starten (macOS-Anmeldeobjekt)
- Beim Start: mit Fenster, minimiert oder nur in der Menüleiste
- Beim Schließen in die Menüleiste (die App läuft weiter, Fernsteuerung bleibt erreichbar)

**Menüleisten-Symbol** (kleiner Slider): schwenkwerk öffnen, Kamerafahrt direkt wählen (fährt Keyframe 1 an), Status, Einstellungen, Beenden (mit der Frage, ob geparkt werden soll).

Das Fenster hat eine feste Größe; nur das ausgeklappte Protokoll macht es nach unten größer. „Alles kopieren“ im Protokoll legt das ganze Protokoll (mit Debug-Meldungen) in die Zwischenablage. Zusätzlich schreibt die App es nach `~/Library/Logs/schwenkwerk/schwenkwerk.log`.

Für Tests gibt es versteckte Debug-Befehle über die HTTP-Schnittstelle (`defaults write local.gimbalcontrol debugApi -bool true`): `GET /debug/ui`, `GET|POST /debug/tray[/<Nr>]`, `POST /debug/window/<show|hide|close|minimize|settings|reconnect|dismiss-sheet>`, `GET|POST /debug/settings?language=de|en&startMode=…&closeToTray=…&buzzer=…&autoPowerOff=<Sekunden>&launchAtLogin=…`, `POST /debug/quit-answer/<park|quit|cancel>`, `POST /debug/reference?pan=…&slide=…`. Danach wieder ausschalten (`-bool false`).

## Referenz: Gimbal-Mitte und Slider-Mitte

Im Verbund meldet das Gimbal Module die Slider-Position ab einem eigenen Nullpunkt, der beim Bilden des Verbunds neu entsteht; die Pan-Zählung beginnt nach dem Einschalten des Gimbals neu. Absolute Werte gibt das SDK nicht heraus. Feste Bezugspunkte sind deshalb:

- **Gimbal-Mitte**: über die Zentrier-Funktion des Gimbals („Gimbal geradeaus“ im Abschnitt Gimbal).
- **Slider-Mitte**: der SliderPLUS ist ein Teleskop-Slider; in der Mitte liegen beide Schienen bündig übereinander. Das Schienen-Symbol unter „Slider“ zeigt das an (grün = Mitte). Ein Klick darauf fährt in die Mitte, **„Mitte hier setzen“** übernimmt die aktuelle Position als Mitte. **„Mitte neu messen …“** (Abschnitt Gimbal) misst beides neu – nur nötig, wenn ohne Parken ausgeschaltet oder der Schlitten von Hand verschoben wurde.

Keyframes werden relativ zu diesen Punkten gespeichert. Ohne Referenz in der aktuellen Sitzung zeigt die App einen Hinweis.

**Parken beim Beenden**: Die App fragt beim Beenden, ob sie parken soll (Gimbal-Mitte, Slider-Mitte). Dann übernimmt sie diese Position beim nächsten Start automatisch – ohne Rückfrage und ohne Bewegung (für Autostart). Wird der Schlitten dazwischen verschoben, mit „Mitte hier setzen“ korrigieren. Beim Start bewegt sich die Anlage nie von selbst.

**Halte-Modus (gegen die Auto-Sperre)**: Das Gimbal Module sperrt den Gimbal 180 s nach der letzten geplanten Fahrt (oder dem Entsperren) von selbst und dreht ihn dabei in die Lock-Position. Joystick-Eingaben zählen dafür nicht, eine laufende geplante Fahrt schon. Ist der Gimbal entsperrt und läuft 90 s keine Fahrt, hält die App die Position: Steht die Anlage auf keinem Keyframe, läuft ein unsichtbarer Loop zwischen der aktuellen Position und einer um Bruchteile eines Millimeters versetzten (Geräte-Slots 11/12). Steht sie auf einem Keyframe (dann würde ein Loop über die Kette laufen), versetzt sie alle 90 s den Slider um Bruchteile eines Millimeters und fährt per geplanter Fahrt direkt zurück. Oben steht dann „Position wird gehalten“; jede Bedienung beendet das Halten, Sperren ebenfalls. Kamerafahrten haben höchstens 9 Keyframes (Slot 10 bleibt frei, damit keine Kette zu den Halte-Slots entsteht). Wichtig: Das Gimbal Module löscht beim Löschen oder Überschreiben eines Slots alle Slots dahinter mit (an der Hardware geprüft) – reservierte Slots müssen daher hinter den Keyframes liegen.

Eine Fahrt an den Schienen-Anschlag gibt es nicht: am echten SliderPLUS drückte der Motor dort gegen das Ende.

Zeigt der Slider „not paired“, war er schon in einem Verbund, der sich aufgelöst hat: Slider einmal aus- und einschalten, dann koppelt die App ihn wieder.

**Link-Kabel empfohlen:** Fällt der Slider nach längerer Ruhe aus dem Verbund („idle, not paired“), beide Geräte ausschalten, mit einem normalen 3,5-mm-Klinkenkabel (AUX) verbinden und erst dann wieder einschalten. edelkrone empfiehlt das gegen Funkstörungen. Im Test fiel der Slider ohne Kabel nach 1 bis 2 Stunden Ruhe aus, mit Kabel lief er über 2 Stunden ohne Ausfall (ein Durchlauf).

## Fernsteuerung (Bitfocus Companion / HTTP)

schwenkwerk hat eine eingebaute HTTP-Schnittstelle, standardmäßig auf **Port 8090**, ohne Zugangsschlüssel. Ein- und ausschalten und Adresse kopieren über das Menü **„Fernsteuerung“**.

| Methode | Pfad | Wirkung |
|---|---|---|
| GET | `/status` | Zustand als JSON (siehe unten) |
| GET | `/moves` | Alle Kamerafahrten mit `index`, `name`, `selected`, `loaded`, `loading` |
| GET | `/move/<Nr>` oder `/move/<Name>` | Status einer Kamerafahrt: `loaded` (liegt auf dem Gerät), `loading` (wird gerade geladen), `selected` |
| POST | `/play` | Play der gewählten Kamerafahrt (lädt sie bei Bedarf zuerst) |
| POST | `/loop` | Loop starten (Kamerafahrt muss auf dem Gerät sein) |
| POST | `/stop` | Alles stoppen |
| POST | `/move/<Nr>` oder `/move/<Name>` | Kamerafahrt wählen, laden und Keyframe 1 anfahren |
| POST | `/goto/<Nr>` | Keyframe Nr. anfahren |
| POST | `/center` | Slider in die Mitte fahren |
| POST | `/setcenter` | Aktuelle Slider-Position als Mitte setzen |
| POST | `/park` | Parken (Gimbal-Mitte, Slider-Mitte, Gimbal sperren) |
| POST | `/lock`, `/unlock` | Gimbal sperren / entsperren |

Antworten sind JSON mit `ok`, `message` bzw. `error` und dem aktuellen `status`. Beschäftigt oder nicht möglich → HTTP 409.

Felder von `/status` (Auswahl): `connected`, `busy`, `activity`, `playing`, `looping`, `move` / `selected_index` (gewählte Fahrt), `loaded_move` / `loaded_index` (Fahrt, die auf dem Gerät liegt; leer bzw. 0 = keine), `loading` / `loading_index`, `on_device`, `referenced`, `centered`, `slide_from_center`, `pan`, `tilt`, `slide`, `gimbal_locked`, `holding` (Halte-Modus aktiv), `battery`, `error`.

**Schutz:** nur Anfragen aus dem lokalen Netz; Aktionen nur per POST und nicht aus Webbrowsern (Anfragen mit `Origin`-Header werden abgelehnt), damit keine Webseite die Anlage bewegen kann. Einen Zugangsschlüssel gibt es nicht – jeder im lokalen Netz kann die Anlage steuern.

**Companion einrichten:**
1. In Companion eine Verbindung **„Generic: HTTP Requests“** anlegen, Base URL `http://<Adresse des Macs>:8090` (Menü „Fernsteuerung“ → Adresse kopieren).
2. Taste anlegen → Aktion **POST**, URL z. B. `/play`, `/stop`, `/move/1`.
3. STOP auf eine eigene, gut erreichbare Taste legen.
4. Rückmeldung pro Kamerafahrt-Taste: regelmäßig `GET /move/<Nr>` abfragen (oder einmal `/status` bzw. `/moves`) und das JSON-Feld `loaded` (geladen) bzw. `loading` (lädt gerade) als Variable/Feedback nutzen – z. B. Taste grün bei `loaded`, gelb bei `loading`. Für Play/Loop entsprechend `playing` und `looping` aus `/status`.

### Fertige Companion-Seite

<img src="docs/screenshots/de/companion.jpg" alt="Companion-Seite" width="660">

*Live-Ansicht: Fahrt 4 ist geladen (grün), der Slider steht in der Mitte, der Gimbal ist gesperrt, STATUS zeigt Fahrt und Akku.*

Im Ordner `companion/` liegt eine fertige Companion-Seite (Companion 5.1):

- `gimbalcontrol-seite3.companionconfig` – Seite „schwenkwerk“ mit **deutscher** Tastenbeschriftung (5 × 3 Tasten)
- `gimbalcontrol-page-en.companionconfig` – dieselbe Seite mit **englischer** Beschriftung
- `gimbalcontrol-trigger-status.companionconfig` – Trigger „GimbalControl Status“ (für beide nötig)
- `make_companion_page.py` – erzeugt die Seite neu: `python3 make_companion_page.py <Gesamt-Export.json> <ausgabe.companionconfig> de|en` (Vorlage: ein vollständiger Companion-Export mit der Verbindung `gimbalcontrol`)

| | Spalte 1 | Spalte 2 | Spalte 3 | Spalte 4 |
|---|---|---|---|---|
| Zeile 1 | Fahrt 1 | Fahrt 2 | Fahrt 3 | Fahrt 4 |
| Zeile 2 | PLAY | LOOP | **STOP** | MITTE anfahren |
| Zeile 3 | MITTE setzen | PARKEN | GIMBAL sperren/entsperren | STATUS |

Spalte 0 enthält wie auf den anderen Seiten die Seitennavigation. Fahrt-Tasten zeigen den Namen aus schwenkwerk; **grün** = geladen, **gelb** = lädt, **blau** = ausgewählt. PLAY/LOOP leuchten, solange sie laufen. STATUS zeigt Fahrt und Akku, gelb während einer Aktion, rot bei „OFFLINE“ (keine Antwort seit 4 s) oder „NICHT VERBUNDEN“. Der Aktivitätstext auf STATUS folgt der in schwenkwerk eingestellten Sprache.

Einrichtung auf einem anderen Rechner:
1. Verbindung **Generic: HTTP Requests** mit dem Namen `gimbalcontrol` anlegen, Base URL `http://<Mac mit schwenkwerk>:8090`.
2. Unter **Variables → Custom Variables** die Variablen `gc_status` und `gc_moves` anlegen.
3. **Triggers → Import** `gimbalcontrol-trigger-status.companionconfig` (fragt jede Sekunde `/status` und `/moves` ab und speichert sie als JSON-Objekt in die Variablen), einschalten.
4. **Import / Export → Import** `gimbalcontrol-seite3.companionconfig` (oder die englische `gimbalcontrol-page-en.companionconfig`), als Ziel eine **neue Seite** wählen (nicht eine bestehende ersetzen) und die Verbindung mit `gimbalcontrol` verknüpfen.

Hinweis: Ausdrücke in Aktionsfeldern (z. B. die URL der GIMBAL-Taste) müssen einzeilig sein; Stil-Ausdrücke dürfen mehrzeilig sein.

Test im Terminal: `curl -X POST http://127.0.0.1:8090/play` · `curl http://127.0.0.1:8090/status`

Ist die macOS-Firewall aktiv, beim ersten Start „Eingehende Verbindungen erlauben“ für schwenkwerk bestätigen.

## Grenzen (SDK 0.1.4)

- **Roll** des DJI RS lässt sich über das SDK nicht steuern, nur Pan und Tilt.
- Die flüssige Kette erkennt Keyframes über Pan/Tilt (ca. 1°). Keyframes, die sich nur im Slider unterscheiden, sollten mindestens 2° Pan- oder Tilt-Abstand haben. Sonst „Schrittweise“ verwenden (die App warnt mit ⚠).
- Werden Gimbal Module oder Slider ausgeschaltet, löscht das Gerät die gespeicherten Posen. Mit Referenz lädt die App sie automatisch neu (Auswahl der Kamerafahrt oder Play).
- Das SDK kann keine Koordinaten direkt anfahren; Laden/Mitte anfahren arbeitet per Joystick mit Positionsrückmeldung (Genauigkeit ca. 0,3° / 0,3 cm).
- Eine geplante Fahrt läuft auf dem Gerät weiter, wenn die Bluetooth-Verbindung abreißt. Den Netzschalter in Reichweite halten.

Simulation (nur für Entwicklung, nicht in der Oberfläche): `defaults write local.gimbalcontrol simulate -bool true`, zurück mit `false`.

## Lizenz und Hinweise

- schwenkwerk steht unter der [MIT-Lizenz](LICENSE).
- schwenkwerk ist ein unabhängiges Projekt und steht in keiner Verbindung zu edelkrone oder DJI. „edelkrone“, „SliderPLUS“, „DJI“ und „RS“ sind Marken ihrer jeweiligen Inhaber.
- Das edelkrone SDK steht unter MIT-Lizenz; Python (python-build-standalone) unter der PSF-Lizenz und den Lizenzen der enthaltenen Bibliotheken.
- Benutzung auf eigene Gefahr: Motorisierte Anlagen bewegen sich – Weg frei halten, Netzschalter in Reichweite.
