<p align="center"><img src="docs/icon.png" width="128" alt="schwenkwerk"></p>

<p align="center"><b>English</b> | <a href="README.de.md">Deutsch</a> · <a href="https://tekone-dev.github.io/schwenkwerk/">Website</a></p>

# schwenkwerk

**Mac app for camera moves with the edelkrone Gimbal Module (DJI RS) and SliderPLUS v6** – set keyframes, play them back, loop, hold a position and control everything remotely from Bitfocus Companion.

Version 2026.12.5 · English or German interface · macOS 14 or later · Mac with Apple silicon (M1 or later)

<img src="docs/screenshots/en/main-window.jpg" alt="Main window" width="760"> <img src="docs/screenshots/en/settings.jpg" alt="Settings" width="300">

## Features

- Control the gimbal (pan/tilt) and the slider together with the on-screen joystick, keyboard or mouse
- Several **camera moves** with up to 9 keyframes each, reorderable, individually deletable
- **Play**, **loop** back and forth or in a circle, smooth or step by step, adjustable speed and ease in/out
- **Reference via the slider center** (rails flush) and the gimbal center: keyframes are exact again after switching off
- **Hold mode**: keeps the Gimbal Module from locking the gimbal by itself after 3 minutes at rest
- **Park on quit**, launch without prompts (for autostart), menu bar icon
- English or German interface, switchable in the settings
- **HTTP remote control** (port 8090) with a ready-made page for Bitfocus Companion

## Installation

### Option A: Ready-made app (recommended)

1. Download the latest `schwenkwerk-<version>.zip` from [**Releases**](https://github.com/tekone-dev/schwenkwerk/releases) and double-click it.
2. Drag `schwenkwerk.app` into your **Applications** folder.
3. Double-click the app. macOS reports that it cannot be opened because it is not notarized by Apple (the app is not signed with a paid Apple developer account). Click **Done**.
4. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to “schwenkwerk was blocked …”, then confirm with your password or Touch ID.
5. When connecting for the first time, macOS asks for **Bluetooth** access: allow it.

Steps 3 and 4 are needed only once. Nothing else has to be installed – Python and the edelkrone SDK are bundled with the app.

### Option B: Build it yourself

Requirements: Mac with Apple silicon, macOS 14+, Apple Command Line Tools:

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

On the first run `build_app.sh` downloads a standalone Python 3.13 (python-build-standalone, verified by SHA-256, about 25 MB) and installs edelkrone SDK 0.1.4 from PyPI. macOS does not block apps you build yourself.

**Keep the Bluetooth permission across rebuilds (optional):** without your own certificate, `build_app.sh` signs “ad hoc” and macOS asks for Bluetooth again after every rebuild. To avoid this, open **Keychain Access → Certificate Assistant → Create a Certificate**, name it `GimbalControl Local Signing`, identity type “Self-Signed Root”, certificate type “Code Signing”. `build_app.sh` finds and uses it automatically.

### First launch

1. Update the firmware of the Gimbal Module and SliderPLUS with the **edelkrone app** first, then close the edelkrone app (only one app can be connected at a time).
2. In schwenkwerk click **“Connect …” → Search devices**, choose the Gimbal Module **“As head”** and the SliderPLUS **“As slider”**. From then on the app connects automatically on every launch.
3. Move the slider until **both rails are flush** and click **“Set center here”**. This is the fixed reference point for all keyframes.
4. Optional: in **Settings** (⌘,) choose the language, launch behavior, menu bar and beep; for Companion see [Remote control](#remote-control-bitfocus-companion--http).

## Structure

- `App/`: SwiftUI interface (Swift package); `Translations.swift` holds the English texts
- `backend/rig_backend.py`: Python backend that talks to the rig over Bluetooth via the edelkrone SDK (≥ 0.1.4)
- `build_app.sh`: builds `schwenkwerk.app` including the bundled Python 3.13 and edelkrone SDK 0.1.4
- `companion/`: ready-made page and status trigger for Bitfocus Companion, plus generator
- `scripts/make_icon.swift`: generates the app icon

The Gimbal Module and the slider form **one** layout (`pan_tilt_and_slide`). The app connects to the Gimbal Module and controls the slider through it, so all axes run in sync.

## Usage

1. Very first launch: “Search devices”, choose the Gimbal Module “As head” and the SliderPLUS “As slider”. After that the app connects automatically on every launch and only adds the slider when needed.
2. **Camera moves** (above the keyframes, or menu “Camera Moves” with ⌘1–⌘9): New, Rename, Delete. The app remembers all moves. Only one is stored on the device at a time; selecting a move loads it (drives to every keyframe once and saves it) and ends at keyframe 1. If it is already on the device, only keyframe 1 is approached.
3. Use the arrow keys/buttons (pan, tilt) and A/D (slider) to reach the start position → **Current position as keyframe** (⌘K). Move to further positions and save them (max. 9). Keyframe 1 = start, last = end.
   Reorder keyframes with **↑/↓** and delete single ones with the **trash** icon. Afterwards the move has to be loaded onto the device again (the app offers “Load” or loads on the next Play) – the Gimbal Module deletes all slots behind a deleted slot. Only deleting the last keyframe works without reloading.
4. **Play** (⌘↩): runs through all keyframes from start to end; if the rig is at the end, back to the start. If the move is not on the device, it is loaded first.
5. **Loop**: endless until STOP. “Loop” option: **Back and forth** (1→2→3→2→1 …, runs on the device, always smooth) or **Circle** (1→2→3, then straight back to 1 …; controlled by the app, short stop at the turning points).
6. **STOP** (Space/Esc) stops everything immediately.
7. **Speed** (slow … fast, share of the maximum speed) and **Ease in & out** (abrupt … smooth, share of the move used to accelerate/decelerate). Both values are sent steplessly to the device, finer than the 1–10 on its display.

## Settings and menu bar

**Settings** (⌘, or menu bar icon → “Settings …”):
- Language: Deutsch or English (changes immediately)
- Beep on keyframes on/off
- Auto power off of the connected device (off, or after 30 min to 4 h). The app cannot reach the slider inside a layout, connect only the slider for that
- Reconnect devices (Gimbal Module as head, SliderPLUS as slider)
- Launch at login (macOS login item)
- On launch: with window, minimized or menu bar only
- Close to the menu bar (the app keeps running, remote control stays available)

**Menu bar icon** (small slider): open schwenkwerk, pick a camera move directly (drives to keyframe 1), status, settings, quit (asking whether to park first).

The window has a fixed size; only the expanded log makes it taller. “Copy all” in the log copies the whole log (including debug messages) to the clipboard. The app also writes it to `~/Library/Logs/schwenkwerk/schwenkwerk.log`.

For testing there are hidden debug commands on the HTTP interface (`defaults write local.gimbalcontrol debugApi -bool true`): `GET /debug/ui`, `GET|POST /debug/tray[/<no>]`, `POST /debug/window/<show|hide|close|minimize|settings|reconnect|dismiss-sheet>`, `GET|POST /debug/settings?language=de|en&startMode=…&closeToTray=…&buzzer=…&autoPowerOff=<seconds>&launchAtLogin=…`, `POST /debug/quit-answer/<park|quit|cancel>`, `POST /debug/reference?pan=…&slide=…`. Turn them off again afterwards (`-bool false`).

## Reference: gimbal center and slider center

In a layout, the Gimbal Module reports the slider position from its own zero point, which is created anew whenever the layout forms; the pan count restarts when the gimbal is switched on. The SDK does not provide absolute values. The fixed reference points are therefore:

- **Gimbal center**: via the gimbal's recenter function (“Gimbal straight” in the Gimbal section).
- **Slider center**: the SliderPLUS is a telescopic slider; in the middle both rails are flush. The rail icon under “Slider” shows this (green = centered). Clicking it drives to the center; **“Set center here”** uses the current position as the center. **“Measure center …”** (Gimbal section) measures both again – only needed if the rig was switched off without parking or the carriage was moved by hand.

Keyframes are stored relative to these points. Without a reference in the current session, the app shows a hint.

**Park on quit**: when quitting, the app asks whether to park (gimbal center, slider center). On the next launch it then uses this position as the reference automatically – without prompts and without moving (for autostart). If the carriage was moved in between, correct it with “Set center here”. The rig never moves by itself on launch.

**Hold mode (against the auto-lock)**: the Gimbal Module locks the gimbal 180 s after the last planned move (or after unlocking) and turns it to its lock position. Joystick input does not count, a running planned move does. If the gimbal is unlocked and no move has run for 90 s, the app holds the position: if the rig is not on a keyframe, an invisible loop runs between the current position and one offset by a fraction of a millimeter (device slots 11/12). If it is on a keyframe (where a loop would run along the chain), it nudges the slider by a fraction of a millimeter every 90 s and drives straight back with a planned move. The top bar then shows “Holding position”; any operation ends holding, and so does locking. Camera moves have at most 9 keyframes (slot 10 stays empty so no chain to the hold slots can form). Important: the Gimbal Module deletes all slots behind a slot that is deleted or overwritten (verified on the hardware) – reserved slots therefore have to sit behind the keyframes.

There is no move into the end stop of the rails: on the real SliderPLUS the motor pushed against the end there.

If the slider shows “not paired”, it was already part of a layout that has dissolved: switch the slider off and on once, then the app pairs it again.

**Link cable recommended:** If the slider drops out of the layout after a long rest (“idle, not paired”), switch both devices off, connect them with a regular 3.5 mm jack cable (AUX) and only then switch them on again. edelkrone recommends this against radio interference. In our test the slider dropped out after 1 to 2 hours of rest without the cable, and ran for more than 2 hours without a dropout with it (one run).

## Remote control (Bitfocus Companion / HTTP)

schwenkwerk has a built-in HTTP interface, on **port 8090** by default, without an access key. Turn it on/off and copy the address via the **“Remote Control”** menu.

| Method | Path | Action |
|---|---|---|
| GET | `/status` | State as JSON (see below) |
| GET | `/moves` | All camera moves with `index`, `name`, `selected`, `loaded`, `loading` |
| GET | `/move/<no>` or `/move/<name>` | State of one camera move: `loaded` (on the device), `loading` (being loaded), `selected` |
| POST | `/play` | Play the selected camera move (loads it first if needed) |
| POST | `/loop` | Start the loop (the move must be on the device) |
| POST | `/stop` | Stop everything |
| POST | `/move/<no>` or `/move/<name>` | Select a camera move, load it and go to keyframe 1 |
| POST | `/goto/<no>` | Go to keyframe no. |
| POST | `/center` | Move the slider to its center |
| POST | `/setcenter` | Use the current slider position as the center |
| POST | `/park` | Park (gimbal center, slider center, lock gimbal) |
| POST | `/lock`, `/unlock` | Lock / unlock the gimbal |

Responses are JSON with `ok`, `message` or `error` and the current `status`. Busy or not possible → HTTP 409. Messages follow the language selected in the app.

`/status` fields (selection): `connected`, `busy`, `activity`, `playing`, `looping`, `move` / `selected_index` (selected move), `loaded_move` / `loaded_index` (move stored on the device; empty or 0 = none), `loading` / `loading_index`, `on_device`, `referenced`, `centered`, `slide_from_center`, `pan`, `tilt`, `slide`, `gimbal_locked`, `holding` (hold mode active), `battery`, `error`.

**Protection:** only requests from the local network; actions only via POST and not from web browsers (requests with an `Origin` header are rejected), so no website can move the rig. There is no access key – anyone on the local network can control the rig.

**Setting up Companion:**
1. In Companion add a **“Generic: HTTP Requests”** connection, base URL `http://<address of the Mac>:8090` (menu “Remote Control” → copy address).
2. Create a button → action **POST**, URL e.g. `/play`, `/stop`, `/move/1`.
3. Put STOP on its own, easy-to-reach button.
4. Feedback per camera-move button: poll `GET /move/<no>` regularly (or `/status` / `/moves` once) and use the JSON field `loaded` (loaded) or `loading` (loading) as a variable/feedback – e.g. button green when `loaded`, yellow when `loading`. For Play/Loop use `playing` and `looping` from `/status`.

### Ready-made Companion page

<img src="docs/screenshots/en/companion.jpg" alt="Companion page" width="660">

*Live view: move 4 is loaded (green), the slider is centered, the gimbal is locked, STATUS shows the move and battery.*

The `companion/` folder contains a ready-made Companion page (Companion 5.1):

- `gimbalcontrol-page-en.companionconfig` – page “schwenkwerk” with **English** button labels (5 × 3 buttons)
- `gimbalcontrol-seite3.companionconfig` – the same page with **German** labels
- `gimbalcontrol-trigger-status.companionconfig` – trigger “GimbalControl Status” (needed for both)
- `make_companion_page.py` – regenerates the page: `python3 make_companion_page.py <full-export.json> <out.companionconfig> en|de` (template: a full Companion export that contains the `gimbalcontrol` connection)

| | Column 1 | Column 2 | Column 3 | Column 4 |
|---|---|---|---|---|
| Row 1 | Move 1 | Move 2 | Move 3 | Move 4 |
| Row 2 | PLAY | LOOP | **STOP** | Go to CENTER |
| Row 3 | Set CENTER | PARK | GIMBAL lock/unlock | STATUS |

Column 0 holds the page navigation, as on the other pages. Move buttons show the name from schwenkwerk; **green** = loaded, **yellow** = loading, **blue** = selected. PLAY/LOOP light up while running. STATUS shows the move and battery, yellow during an action, red for “OFFLINE” (no answer for 4 s) or “NOT CONNECTED”. The activity text on STATUS follows the language set in schwenkwerk.

Setting it up on another computer:
1. Add a **Generic: HTTP Requests** connection named `gimbalcontrol`, base URL `http://<Mac running schwenkwerk>:8090`.
2. Under **Variables → Custom Variables** create the variables `gc_status` and `gc_moves`.
3. **Triggers → Import** `gimbalcontrol-trigger-status.companionconfig` (polls `/status` and `/moves` every second and stores them as JSON objects in the variables), enable it.
4. **Import / Export → Import** `gimbalcontrol-page-en.companionconfig` (or the German `gimbalcontrol-seite3.companionconfig`), choose a **new page** as the target (do not replace an existing one) and map the connection to `gimbalcontrol`.

Note: expressions in action fields (e.g. the URL of the GIMBAL button) must be single-line; style expressions may span several lines.

Test in Terminal: `curl -X POST http://127.0.0.1:8090/play` · `curl http://127.0.0.1:8090/status`

If the macOS firewall is on, confirm “Allow incoming connections” for schwenkwerk on first launch.

## Limitations (SDK 0.1.4)

- The **roll** axis of the DJI RS cannot be controlled through the SDK, only pan and tilt.
- The smooth chain recognizes keyframes by pan/tilt (about 1°). Keyframes that differ only in the slider should be at least 2° apart in pan or tilt. Otherwise use “Step by step” (the app warns with ⚠).
- When the Gimbal Module or the slider is switched off, the device deletes the stored poses. With a reference, the app reloads them automatically (selecting the move or Play).
- The SDK cannot drive to coordinates directly; loading/going to the center uses the joystick with position feedback (accuracy about 0.3° / 0.3 cm).
- A planned move keeps running on the device if the Bluetooth connection drops. Keep the power switch within reach.

Simulation (development only, not in the interface): `defaults write local.gimbalcontrol simulate -bool true`, back with `false`.

## License and notes

- schwenkwerk is released under the [MIT License](LICENSE).
- schwenkwerk is an independent project and is not affiliated with edelkrone or DJI. “edelkrone”, “SliderPLUS”, “DJI” and “RS” are trademarks of their respective owners.
- The edelkrone SDK is MIT-licensed; Python (python-build-standalone) is under the PSF license and the licenses of the included libraries.
- Use at your own risk: motorized rigs move – keep the path clear and the power switch within reach.
