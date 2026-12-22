"""Backend der GimbalControl-App.

Spricht über das edelkrone Python SDK mit einem Layout aus Gimbal Module
(DJI RS) und SliderPLUS v6 und nimmt Befehle als JSON-Zeilen auf stdin
entgegen. Ereignisse (Status, Logs, Ergebnisse) gehen als JSON-Zeilen auf
stdout.

Sicherheit:
- Jeder Fahrbefehl kommt von einer Benutzeraktion in der App.
- Joystick-Werte verfallen nach JOG_WATCHDOG Sekunden ohne Auffrischung.
- `stop` wird sofort ausgeführt, an der Warteschlange vorbei.
- Endet stdin (App beendet/abgestürzt), wird gestoppt und getrennt.

Start:  python rig_backend.py            (echte Hardware)
        python rig_backend.py --simulate (ohne Hardware, nichts bewegt sich)
"""

from __future__ import annotations

import json
import math
import queue
import sys
import threading
import time
import traceback

SIMULATE = "--simulate" in sys.argv
# Kurz halten: Das Hauptfenster zeigt nur zwei Zeilen
SLIDER_SILENT = ("Slider antwortet nicht. Beide Geräte aus, möglichst per 3,5-mm-Klinkenkabel "
                 "verbinden, wieder an, neu verbinden.")

JOG_INTERVAL = 0.1        # Joystick-Befehl alle 100 ms wiederholen (SDK-Vorgabe)
JOG_WATCHDOG = 0.4        # ohne Auffrischung aus der App wird gestoppt
STATUS_INTERVAL = 0.15
MOVE_TIMEOUT = 900.0      # langsame Fahrten über viele Keyframes dauern lange
SETTLE_TIMEOUT = 60.0     # max. Wartezeit auf nachlaufende Achsen
POSE_TOL_DEG = 1.0        # Keyframe gilt als erreicht innerhalb dieser Toleranzen
POSE_TOL_CM = 0.5
POSE_WARN_CM = 2.0        # bis hierhin: Warnung, aber Play läuft weiter
RESTORE_TOL_DEG = 0.3     # Genauigkeit beim Wiederherstellen von Keyframes
RESTORE_TOL_CM = 0.3
RESTORE_MIN_SPEED = 0.03
RESTORE_TIMEOUT = 120.0   # pro Keyframe
RESTORE_FINE_SPEED = 0.06 # Joystick-Tempo der Feinimpulse
RESTORE_FINE_STEPS = 10
# Halte-Modus: Das Gimbal Module sperrt den Gimbal 180 s nach der letzten geplanten
# Fahrt (bzw. dem Entsperren) von selbst und dreht ihn dabei in die Lock-Position.
# Joystick-Eingaben zählen nicht, eine laufende geplante Fahrt schon. Im Stillstand:
#  a) Anlage steht auf keinem Keyframe: Halte-Loop zwischen HOLD_SLOT (aktuelle
#     Position) und HOLD_SLOT+1 (Slider minimal versetzt), bis zur nächsten Bedienung.
#  b) Anlage steht auf Keyframe k (Pan/Tilt < ~1°): das Gerät zählt sich auf k, ein
#     Loop würde über die Kette laufen. Stattdessen alle HOLD_INTERVAL: Slider minimal
#     versetzen, direkte geplante Fahrt zurück (das SDK hebt dabei zuerst von k ab).
#     An der Hardware geprüft: hält den Gimbal entsperrt. Ohne den Versatz steht die
#     Anlage schon auf der Pose, es wird nichts gefahren und der Zähler läuft weiter.
# Die Halte-Slots liegen hinter den Keyframes: Das Gimbal Module löscht beim Löschen
# oder Überschreiben eines Slots alle Slots dahinter mit (an der Hardware geprüft).
# Slot 9 bleibt immer frei, damit eine Kette von einem Keyframe zu den Halte-Slots
# nie zustande kommt (das SDK lehnt Fahrten über leere Slots ab).
HOLD_INTERVAL = 90.0        # s seit der letzten geplanten Fahrt
HOLD_SLOT = 10              # Halte-Slots 10 und 11; Keyframes 0–8
HOLD_SPEED = 0.02
HOLD_OFFSET_PULSE = 0.3     # s Slider-Impuls
HOLD_OFFSET_SPEED = 0.10
HOLD_MAX_SLIDE = 0.4        # cm – weiter weg vom Keyframe-Slider: kein Abheben

_out_lock = threading.Lock()


def emit(event: str, **data) -> None:
    line = json.dumps({"event": event, **data}, default=str)
    with _out_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def log(msg: str, level: str = "info") -> None:
    emit("log", level=level, msg=msg)


def num(value):
    if value is None:
        return None
    try:
        f = float(value)
    except (TypeError, ValueError):
        return None
    return f if math.isfinite(f) else None


# --------------------------------------------------------------------------
# Simulation (kein Bluetooth, nichts bewegt sich)
# --------------------------------------------------------------------------

class _SimPose:
    def __init__(self, pan=0.0, tilt=0.0, slide=30.0):
        self.pan_deg, self.tilt_deg, self.slide_cm = pan, tilt, slide
        self.focus_cm = self.jib_pan_deg = self.jib_tilt_deg = None


class _SimStatus:
    def __init__(self, dev):
        self._d = dev

    def __getattr__(self, name):
        d = self._d
        values = {
            "pose": _SimPose(*d.pos),
            "activity": type("A", (), {"value": "moving" if d.moving else "idle"})(),
            "battery_percent": 87.0,
            "gimbal_connected": True,
            "gimbal_locked": d.locked,
            "stored_pose_slots": sorted(d.slots),
            "has_focus_motor": False,
            "move_progress": d.progress,
            "is_calibrated": True,
            "modules_responding": True,
        }
        if name in values:
            return values[name]
        raise AttributeError(name)


class SimDevice:
    """Bildet die benutzten Teile von edelkrone.Device nach."""

    LIMITS = ((-180.0, 180.0), (-90.0, 90.0), (0.0, 60.0))
    MAX_SPEED = (60.0, 40.0, 12.0)  # °/s, °/s, cm/s bei voller Geschwindigkeit

    def __init__(self):
        self.pos = [0.0, 0.0, 30.0]
        self.slots: dict[int, list[float]] = {}
        self.locked = True
        self.moving = False
        self.progress = None
        self._jog = (0.0, 0.0, 0.0)
        self._jog_at = 0.0
        self._route: list[list[float]] = []
        self._speed = 0.5
        self._loop: tuple[list[float], list[float]] | None = None
        self._lock = threading.RLock()
        self._alive = True
        self.center_pan = 0.0      # wo recenter() den Pan hinfährt (Simulation)
        self.info = type("Info", (), {
            "name": "Gimbal Module V1 (Simulation)", "mac": "00:00:00:00:00:00",
            "firmware": "sim", "firmware_ok": True,
            "layout": type("L", (), {"name": "PAN_TILT_AND_SLIDE"})(),
            "modules": ["SliderPLUS V6"],
            "axes": [type("X", (), {"name": n})() for n in ("PAN", "TILT", "SLIDE")],
            "capabilities": [],
        })()
        self.status = _SimStatus(self)
        self.settings = type("Settings", (), {"buzzer": lambda _self, muted: None})()
        self.move = self
        self.poses = self
        self.gimbal = self
        threading.Thread(target=self._run, daemon=True).start()

    # Device
    def poll_position(self, every=0.25):
        pass

    def refresh(self):
        pass

    def disconnect(self):
        self._alive = False

    # gimbal
    @property
    def is_locked(self):
        return self.locked

    def unlock(self):
        self.locked = False

    def lock(self):
        self.locked = True

    def recenter(self):
        with self._lock:
            self._route = [[self.center_pan, 0.0, self.pos[2]]]
            self._speed = 0.5

    # move
    def joystick(self, pan=0, tilt=0, slide=0, **_):
        with self._lock:
            self._route, self._loop = [], None
            self._jog = (pan, tilt, slide)
            self._jog_at = time.monotonic()

    def stop(self, settle=2.0):
        with self._lock:
            self._jog, self._route, self._loop = (0.0, 0.0, 0.0), [], None
        time.sleep(settle)   # blockiert wie am Gerät

    def wait_until_idle(self, timeout=60.0):
        end = time.monotonic() + timeout
        while self.moving and time.monotonic() < end:
            time.sleep(0.05)
        return not self.moving

    # poses
    @property
    def stored(self):
        return sorted(self.slots)

    def store(self, slot):
        if slot in self.slots:
            self.clear(slot)
        self.slots[slot] = list(self.pos)
        return True

    def clear(self, slot):
        # Wie am Gerät: alle Slots dahinter werden mitgelöscht
        self.slots = {k: v for k, v in self.slots.items() if k < slot}

    def clear_all(self):
        self.slots.clear()

    def _chain(self, slot, chain, start=None):
        if not chain:
            return [self.slots[slot]]
        here = start if start is not None else self._nearest()
        if here is None:
            return [self.slots[slot]]
        step = 1 if slot >= here else -1
        return [self.slots[s] for s in range(here + step, slot + step, step)]

    def _nearest(self):
        for s, p in self.slots.items():
            if abs(p[0] - self.pos[0]) < 1 and abs(p[1] - self.pos[1]) < 1 and abs(p[2] - self.pos[2]) < 0.5:
                return s
        return None

    def start_move_to(self, slot, chain=True, style=None, start=None):
        if slot not in self.slots:
            raise ValueError(f"slot {slot} is empty")
        with self._lock:
            self._speed = style.speed if style else 0.5
            if style is not None and style.loop:
                self._loop = (self.slots[start], self.slots[slot])
                self._loop_slots = (start, slot)
                self._loop_dir = 1
                self._route = self._chain(slot, True, start)
            else:
                self._loop = None
                self._route = self._chain(slot, chain, start)

    def move_to(self, slot, chain=True, style=None, start=None, timeout=60.0, verify=True):
        t0 = time.monotonic()
        self.start_move_to(slot, chain=chain, style=style, start=start)
        time.sleep(0.15)
        ok = self.wait_until_idle(timeout=timeout)
        reached = self._nearest() == slot
        return type("Outcome", (), {
            "is_success": ok and reached, "duration": time.monotonic() - t0,
            "reason": None if reached else "stopped before the pose",
        })()

    def _run(self):
        dt = 0.05
        while self._alive:
            time.sleep(dt)
            with self._lock:
                jog_live = time.monotonic() - self._jog_at < 1.6 and any(self._jog)
                if jog_live:
                    for i in range(3):
                        self.pos[i] += self._jog[i] * self.MAX_SPEED[i] * dt
                    self.moving = True
                elif self._route:
                    target = self._route[0]
                    deltas = [target[i] - self.pos[i] for i in range(3)]
                    times = [abs(deltas[i]) / (self.MAX_SPEED[i] * self._speed) for i in range(3)]
                    t = max(times)
                    if t <= dt:
                        self.pos = list(target)
                        self._route.pop(0)
                        if not self._route and self._loop is not None:
                            a, b = self._loop_slots
                            self._loop_dir *= -1
                            self._route = self._chain(a if self._loop_dir < 0 else b, True,
                                                      b if self._loop_dir < 0 else a)
                    else:
                        for i in range(3):
                            self.pos[i] += deltas[i] * dt / t
                    self.moving = True
                else:
                    self.moving = False
                for i, (lo, hi) in enumerate(getattr(self, "limits", self.LIMITS)):
                    self.pos[i] = min(hi, max(lo, self.pos[i]))


# --------------------------------------------------------------------------
# Backend
# --------------------------------------------------------------------------

class Backend:
    def __init__(self):
        self.device = None
        self.radio = None
        self.jobs: queue.Queue = queue.Queue()
        self.stops = 0          # Zahl der STOPs bisher
        self.job_stops = 0      # dieselbe Zahl, als der laufende Auftrag eingereiht wurde
        self.job_lock = threading.Lock()
        self.jog_lock = threading.Lock()
        self.jog = {"pan": 0.0, "tilt": 0.0, "slide": 0.0}
        self.jog_at = 0.0
        self.jogging = False
        self.busy_label: str | None = None
        self.looping = False
        self.holding = False
        self.nudging = False                   # Halte-Auftrag läuft gerade
        self.slider_silent = False             # Warnung „Slider antwortet nicht“ schon gezeigt
        self.has_slide = False                 # Layout des verbundenen Geräts hat eine Slider-Achse
        self.last_planned = time.monotonic()   # letzte geplante Fahrt / Entsperren
        self.last_jog = 0.0
        self.hold_dir = 1
        self.pose_cache: dict[int, tuple] = {}   # Slot → (pan, tilt, slide), selbst gespeichert
        threading.Thread(target=self._worker, daemon=True).start()
        threading.Thread(target=self._jog_loop, daemon=True).start()
        threading.Thread(target=self._status_loop, daemon=True).start()

    # ---------------- Hilfen ----------------

    @property
    def cancelled(self):
        """Kam nach dem Einreihen des laufenden Auftrags ein STOP? Spätere Befehle ändern das nicht."""
        return self.job_stops != self.stops

    def _set_busy(self, label: str | None):
        self.busy_label = label
        emit("busy", busy=label is not None, label=label, looping=self.looping)

    def _style(self, cmd, loop=False):
        import_style = MoveStyle_cls()
        speed = min(1.0, max(0.02, float(cmd.get("speed", 0.3))))
        accel = min(1.0, max(0.0, float(cmd.get("acceleration", 0.3))))
        return import_style(speed=speed, acceleration=accel, loop=loop)

    def _poses(self, d, op, *args, **kwargs):
        """Ruft d.poses.<op> auf. Steht das Gimbal Module im Punkt-Modus (in dem es
        Punkte statt Posen hält), wird der Modus verlassen und einmal wiederholt.
        point.close() ist laut SDK jederzeit erlaubt; diese App nutzt keine Punkte."""
        fn = getattr(d.poses, op)
        occupied = set(getattr(d.status, "stored_pose_slots", None) or [])
        try:
            result = fn(*args, **kwargs)
        except Exception as e:
            if getattr(e, "reason", None) != "point_mode_open":
                raise
            log("Gimbal Module stand im Punkt-Modus – wechsle zurück zu Posen/Keyframes", "warning")
            d.point.close()
            time.sleep(0.5)
            result = fn(*args, **kwargs)
        # Gespeicherte Posen merken (für den Halte-Modus). Löschen/Überschreiben
        # nimmt auf diesem Gerät alle Slots dahinter mit.
        if op in ("store", "clear") and args:
            slot = int(args[0])
            # Das Gerät löscht nur mit, wenn der Slot belegt war (Löschen/Überschreiben)
            if op == "clear" or slot in occupied:
                for k in list(self.pose_cache):
                    if k >= slot:
                        self.pose_cache.pop(k, None)
            if op == "store" and result:
                p = d.status.pose
                self.pose_cache[slot] = (p.pan_deg, p.tilt_deg, p.slide_cm)
        elif op == "clear_all":
            self.pose_cache.clear()
        return result

    def _ensure_unlocked(self):
        d = self.device
        gimbal = getattr(d, "gimbal", None)
        if gimbal is None:
            return
        try:
            if gimbal.is_locked:
                log("Gimbal ist gesperrt, entsperre …")
                gimbal.unlock()
                end = time.monotonic() + 3.0
                while gimbal.is_locked and time.monotonic() < end:
                    time.sleep(0.1)
        except Exception as e:  # NotSupported auf Geräten ohne Gimbal Module
            if type(e).__name__ != "NotSupported":
                raise

    def _hold_aborted(self):
        """STOP, ein wartender Auftrag oder der Joystick gehen dem Halten vor."""
        return self.cancelled or not self.jobs.empty() or self._jog_values()[1]

    def _nudge(self, d):
        """Hält den Gimbal entsperrt (siehe Halte-Modus oben)."""
        self.nudging = True
        try:
            self._hold(d)
        except Exception as e:
            self.holding = False
            log(f"Halten: {getattr(e, 'message', None) or e}", "warning")
        finally:
            if self._hold_aborted():
                self.holding = False
                d.move.stop(settle=0.3)
                self.last_planned = time.monotonic() - HOLD_INTERVAL + 10   # bald neu versuchen
            self.nudging = False

    def _hold(self, d):
        gimbal = getattr(d, "gimbal", None)
        log(f"Halten: prüfe (bekannte Posen {sorted(k + 1 for k in list(self.pose_cache) if k < HOLD_SLOT)})", "debug")
        if gimbal is None:
            return
        # Fällt der Slider mitten in der Sitzung aus, gleich sagen – nicht erst beim Laden.
        silent = (getattr(d.status, "modules_responding", None) is False
                  or self.has_slide and num(d.status.pose.slide_cm) is None)
        if silent and not self.slider_silent:
            log(SLIDER_SILENT, "warning")
            emit("error", msg=SLIDER_SILENT)
        self.slider_silent = silent
        if gimbal.is_locked or getattr(gimbal, "is_connected", None) is False:
            log(f"Halten: übersprungen (gesperrt={gimbal.is_locked}, "
                f"verbunden={getattr(gimbal, 'is_connected', None)})", "debug")
            return
        d.refresh()
        pose = d.status.pose
        on = self._counted_pose(d)
        a, b = HOLD_SLOT, HOLD_SLOT + 1
        if on is not None and on < HOLD_SLOT:
            # b) Anlage steht auf Keyframe `on`: Ein Loop würde über die Kette laufen.
            # Stattdessen Halte-Impuls: Slider minimal versetzen, dann direkte geplante
            # Fahrt auf die Ausgangsposition (das SDK hebt dabei zuerst vom Keyframe ab).
            # Das ist eine echte geplante Fahrt und setzt den Zähler des Moduls zurück.
            known = self.pose_cache.get(on)
            if known is None or abs(known[2] - pose.slide_cm) > HOLD_MAX_SLIDE:
                log(f"Halten: Anlage zählt sich auf Keyframe {on + 1}, dessen Slider-Position "
                    f"{'unbekannt ist' if known is None else 'abweicht'} – kein Halte-Impuls", "debug")
                return
            self._poses(d, "store", a)
            if self._hold_aborted():
                return
            self._slider_pulse(d)
            if self._hold_aborted():
                return
            self.holding = True
            self._poses(d, "start_move_to", a, chain=False,
                        style=MoveStyle_cls()(speed=HOLD_SPEED, acceleration=0.25, loop=False))
            end = time.monotonic() + 15.0
            while not self._hold_aborted() and time.monotonic() < end:
                if d.move.wait_until_idle(timeout=1.5):
                    break
            kind = f"Impuls an Keyframe {on + 1}"
        else:
            # a) Halte-Loop zwischen aktueller Position und minimal versetzter Position
            self._poses(d, "store", a)
            if self._hold_aborted():
                return
            self._slider_pulse(d)
            if self._hold_aborted():
                return
            self._poses(d, "store", b)
            if self._hold_aborted():
                return
            self.holding = True
            style = MoveStyle_cls()(speed=HOLD_SPEED, acceleration=0.0, loop=True)
            self._poses(d, "start_move_to", b, start=a, style=style)
            kind = "Loop"
        if not self._hold_aborted():
            log(f"Halten: {kind} (Slider {num(pose.slide_cm)} cm)", "debug")

    def _slider_pulse(self, d):
        """Slider um Bruchteile eines Millimeters versetzen (Richtung wechselt jedes Mal)."""
        d.move.joystick(slide=self.hold_dir * HOLD_OFFSET_SPEED)
        time.sleep(HOLD_OFFSET_PULSE)
        d.move.joystick()
        d.move.stop(settle=0.8)
        self.hold_dir *= -1

    def _counted_pose(self, d):
        """Slot, auf dem sich das Gerät zählt (SDK-intern), oder None."""
        try:
            from edelkrone.session.queries import current_pose
            d.refresh()
            return current_pose(d.poses._session.state)
        except Exception:
            return None

    def _clear_hold_slot(self, d):
        # Löschen nimmt alle Slots dahinter mit – dahinter liegt nur der zweite Halte-Slot.
        stored = set(getattr(d.status, "stored_pose_slots", None) or [])
        if HOLD_SLOT in stored or HOLD_SLOT + 1 in stored:
            self._poses(d, "clear", HOLD_SLOT if HOLD_SLOT in stored else HOLD_SLOT + 1)

    def _hold_loop_running(self, d):
        a = getattr(d.status, "activity", None)
        return self.holding and getattr(a, "value", a) == "moving"

    def _need_device(self):
        if self.device is None:
            raise RuntimeError("Nicht verbunden")
        return self.device

    # ---------------- Threads ----------------

    def _worker(self):
        while True:
            fn, label, name, stops = self.jobs.get()
            with self.job_lock:
                self.job_stops = stops
            if not self.cancelled:
                self._run_job(fn, label, name)
            if self.jobs.empty():
                self._set_busy(None)

    def _run_job(self, fn, label, name):
        if name != "hold":
            self._set_busy(label)
        try:
            if name not in ("buzzer", "hold", "auto_power_off") and self.device is not None:
                if self.holding:
                    self.holding = False
                    self.device.move.stop(settle=0.3)
                try:
                    self._clear_hold_slot(self.device)
                except Exception as e:
                    log(f"Halte-Slots: {getattr(e, 'message', None) or e}", "debug")
            fn()
        except Exception as e:
            reason = getattr(e, "reason", None)
            msg = getattr(e, "message", None) or str(e)
            emit("error", msg=f"{label}: {msg}" + (f" ({reason})" if reason else ""), job=name)
            log(traceback.format_exc(), "debug")
        finally:
            if name not in ("buzzer", "hold", "auto_power_off"):
                self.last_planned = time.monotonic()

    def _jog_values(self):
        """Joystick-Werte und ob gerade gefahren werden soll."""
        with self.jog_lock:
            values = dict(self.jog)
            fresh = time.monotonic() - self.jog_at < JOG_WATCHDOG
        return values, fresh and any(abs(v) > 1e-3 for v in values.values())

    def _jog_loop(self):
        while True:
            time.sleep(JOG_INTERVAL)
            d = self.device
            if d is None:
                continue
            values, active = self._jog_values()
            try:
                # Das SDK sendet eine geplante Fahrt bis zu ~1 s nach dem Aufruf: STOP wiederholen,
                # bis der abgebrochene Auftrag wirklich zu Ende ist.
                with self.job_lock:
                    if self.cancelled and (self.busy_label is not None or self.nudging):
                        d.move.stop(settle=0)
                        continue
                if active:
                    if self.busy_label is not None or self.nudging:
                        continue  # während einer geplanten Fahrt kein Joystick
                    self.last_jog = time.monotonic()
                    if self.holding:
                        self.holding = False
                        d.move.stop(settle=0)
                    if not self.jogging and (values["pan"] or values["tilt"]):
                        self._ensure_unlocked()
                    d.move.joystick(**values)
                    self.jogging = True
                elif self.jogging:
                    self.jogging = False
                    d.move.joystick()          # alle Achsen 0: stoppt sofort
                    d.move.stop(settle=0)
                now = time.monotonic()
                if (not active and not self.jogging and self.busy_label is None
                        and not self.nudging and self.jobs.empty() and now - self.last_jog >= 1.0
                        and now - self.last_planned >= HOLD_INTERVAL):
                    self.last_planned = now
                    if self._hold_loop_running(d):
                        log("Halten: Loop läuft weiter", "debug")
                    else:
                        self.jobs.put((lambda: self._nudge(d), "Halten", "hold", self.stops))
            except Exception as e:
                self.jogging = False
                emit("error", msg=f"Joystick: {getattr(e, 'message', None) or e}")
                with self.jog_lock:
                    self.jog = {"pan": 0.0, "tilt": 0.0, "slide": 0.0}

    def _status_loop(self):
        while True:
            time.sleep(STATUS_INTERVAL)
            d = self.device
            if d is None:
                continue
            try:
                s = d.status
                pose = s.pose
                emit(
                    "status",
                    pan=num(getattr(pose, "pan_deg", None)),
                    tilt=num(getattr(pose, "tilt_deg", None)),
                    slide=num(getattr(pose, "slide_cm", None)),
                    activity=getattr(getattr(s, "activity", None), "value", None),
                    battery=num(getattr(s, "battery_percent", None)),
                    gimbal_connected=getattr(s, "gimbal_connected", None),
                    gimbal_locked=getattr(s, "gimbal_locked", None),
                    stored=[x for x in (getattr(s, "stored_pose_slots", None) or []) if x < HOLD_SLOT],
                    has_focus_motor=getattr(s, "has_focus_motor", None),
                    progress=num(getattr(s, "move_progress", None)),
                    modules_responding=getattr(s, "modules_responding", None),
                    connected=bool(getattr(d, "is_connected", True)),
                    holding=self.holding,
                )
            except Exception as e:
                log(f"Status: {e}", "debug")

    # ---------------- Befehle ----------------

    def handle(self, cmd: dict):
        name = cmd.get("cmd")
        if name == "stop":
            return self.stop()
        if name == "known_poses":
            # Posen der geladenen Kamerafahrt (von der App), ergänzt eigene Speicherungen
            for k in list(self.pose_cache):
                if k < HOLD_SLOT:
                    self.pose_cache.pop(k, None)
            for p in cmd.get("poses", []):
                self.pose_cache[int(p["slot"])] = (float(p["pan"]), float(p["tilt"]), float(p["slide"]))
            return
        if name == "jog":
            with self.jog_lock:
                self.jog = {k: max(-1.0, min(1.0, float(cmd.get(k, 0.0)))) for k in ("pan", "tilt", "slide")}
                self.jog_at = time.monotonic()
            return
        jobs = {
            "discover": (self.discover, "Suche Geräte"),
            "connect": (self.connect, "Verbinde"),
            "disconnect": (self.disconnect, "Trenne"),
            "store": (self.store, "Keyframe speichern"),
            "clear": (self.clear, "Keyframe löschen"),
            "clear_all": (self.clear_all, "Alle Keyframes löschen"),
            "goto": (self.goto, "Fahre zu Keyframe"),
            "sequence": (self.sequence, "Play"),
            "loop": (self.loop, "Loop"),
            "loop_cycle": (self.loop_cycle, "Loop"),
            "unlock": (self.unlock, "Gimbal entsperren"),
            "lock": (self.lock, "Gimbal sperren"),
            "recenter": (self.recenter, "Gimbal zentrieren"),
            "focus_setup": (self.focus_setup, "Fokusmotor einrichten"),
            "buzzer": (self.buzzer, "Piepen umschalten"),
            "auto_power_off": (self.auto_power_off, "Auto-Abschaltung"),
            "restore": (self.restore, "Keyframes wiederherstellen"),
            "reference_center": (self.reference_center, "Gimbal zentrieren"),
            "reference_mark": (self.reference_mark, "Referenz übernehmen"),
            "reference_quick": (self.reference_quick, "Mitte übernehmen"),
            "reference_assume": (self.reference_assume, "Geparkte Position übernehmen"),
            "goto_slide": (self.goto_slide, "Slider zur Mitte"),
            "park": (self.park, "Parken"),
        }
        if name not in jobs:
            emit("error", msg=f"Unbekannter Befehl: {name}")
            return
        fn, label = jobs[name]
        self.jobs.put((lambda: fn(cmd), label, name, self.stops))

    def stop(self):
        self.stops += 1   # laufender Auftrag bricht ab, wartende werden übersprungen
        with self.jog_lock:
            self.jog = {"pan": 0.0, "tilt": 0.0, "slide": 0.0}
        self.looping = False
        d = self.device
        if d is not None:
            try:
                d.move.stop(settle=0.5)
            except Exception as e:
                emit("error", msg=f"Stop: {e}")
        self.holding = False
        log("STOP")
        emit("stopped")

    def discover(self, cmd):
        if SIMULATE:
            emit("discovered", units=[{
                "name": "Gimbal Module V1 (Simulation)", "mac": "00:00:00:00:00:00",
                "signal": -40, "layout": "pan_tilt_and_slide", "modules": ["SliderPLUS V6"],
                "recognised": True}])
            return
        import edelkrone
        seconds = float(cmd.get("seconds", 6.0))
        if self.radio is None:
            self.radio = edelkrone.open_radio()
        units = edelkrone.discover(seconds=seconds, transport=self.radio)
        emit("discovered", units=[json.loads(u.to_json()) for u in units])

    def connect(self, cmd):
        if self.device is not None:
            self.disconnect({})
        if SIMULATE:
            self.device = SimDevice()
        else:
            import edelkrone
            if self.radio is None:
                self.radio = edelkrone.open_radio()
            mac = cmd.get("mac") or None
            modules = [m for m in (cmd.get("with_modules") or []) if m] or None
            if cmd.get("auto"):
                mac, modules = self._auto_targets(edelkrone, mac, modules[0] if modules else None)
            try:
                self.device = edelkrone.connect(mac=mac, with_modules=modules,
                                                timeout=20.0, transport=self.radio)
            except edelkrone.ConnectionError as e:
                hints = {
                    "layout_refused": "Gimbal Module und Slider wollen keinen gemeinsamen Verbund bilden. "
                                      "Beide ausschalten, möglichst per 3,5-mm-Klinkenkabel verbinden, einschalten, "
                                      "edelkrone-App auf dem Handy schließen, dann erneut verbinden.",
                    "not_found": "Gerät nicht gefunden. Ist es eingeschaltet, in Reichweite und nicht mit "
                                 "der edelkrone-App auf dem Handy verbunden?",
                    "timed_out": "Gerät gefunden, nimmt aber keine Verbindung an. edelkrone-App auf dem "
                                 "Handy schließen oder das Gerät neu starten.",
                    "no_permission": "Kein Bluetooth-Zugriff: Systemeinstellungen → Datenschutz & "
                                     "Sicherheit → Bluetooth → schwenkwerk erlauben.",
                }
                raise RuntimeError(hints.get(e.reason, e.message) + f" ({e.reason})") from e
            # Steht noch der Rest eines gescheiterten Verbunds, verbindet das SDK
            # trotzdem – nur ohne Slider. Lieber gleich ehrlich abbrechen.
            if self.device.status.modules_responding is False:
                self.device.disconnect()
                self.device = None
                raise RuntimeError(SLIDER_SILENT + " (modules_silent)")
            self.device.poll_position(every=0.25)
        info = self.device.info
        layout = getattr(getattr(info, "layout", None), "name", None)
        axes = [a.name.lower() for a in getattr(info, "axes", [])]
        emit("connected", name=info.name, mac=info.mac,
             firmware=getattr(info, "firmware", None),
             firmware_ok=getattr(info, "firmware_ok", None),
             layout=layout.lower() if layout else None,
             modules=list(getattr(info, "modules", [])), axes=axes)
        try:
            self._clear_hold_slot(self.device)   # Rest eines abgebrochenen Halte-Impulses
        except Exception as e:
            log(f"Halte-Slots: {getattr(e, 'message', None) or e}", "debug")
        self.has_slide = "slide" in axes
        if "slide" not in axes:
            log("Achtung: Das Layout hat keine Slider-Achse. Slider beim Verbinden als Modul angeben.", "warning")
        if getattr(info, "firmware_ok", True) is False:
            log("Firmware zu alt: bitte mit der edelkrone App aktualisieren.", "warning")
        if "mute_buzzer" in cmd:
            try:
                self.buzzer({"muted": cmd["mute_buzzer"]})
            except Exception as e:
                log(f"Piepen-Einstellung nicht übernommen: {getattr(e, 'message', None) or e}", "warning")
        try:
            self.auto_power_off({})
        except Exception as e:
            log(f"Auto-Abschaltung nicht gelesen: {getattr(e, 'message', None) or e}", "debug")

    def _auto_targets(self, edelkrone, head, module):
        """Entscheidet beim automatischen Verbinden, ob der Slider beitreten muss.

        Bilden Gimbal Module und Slider schon einen Verbund, meldet das Gimbal
        Module ihn (pan_tilt_and_slide) und der Slider wirbt nicht mehr selbst.
        Dann reicht der Head. Sonst wird der zuletzt benutzte Slider beigefügt.
        """
        log("Suche die zuletzt benutzten Geräte …")
        try:
            units = edelkrone.discover(seconds=5.0, transport=self.radio)
        except edelkrone.ConnectionError as e:
            if e.reason != "timed_out":
                raise
            # Direkt nach dem Beenden einer anderen Bluetooth-Verbindung startet
            # der Scan manchmal nicht rechtzeitig: einmal neu versuchen.
            log("Bluetooth-Scan startete nicht, neuer Versuch …", "warning")
            time.sleep(2.0)
            units = edelkrone.discover(seconds=5.0, transport=self.radio)
        emit("discovered", units=[json.loads(u.to_json()) for u in units])
        norm = lambda m: (m or "").replace(":", "").replace("-", "").upper()
        seen = {norm(u.mac): u for u in units}
        h = seen.get(norm(head))
        if h is None:
            raise RuntimeError("Das zuletzt benutzte Gimbal Module wurde nicht gefunden. Ist es eingeschaltet "
                               "und nicht mit der edelkrone-App auf dem Handy verbunden?")
        layout = (h.layout.name if h.layout is not None else "").lower()
        if "slide" in layout:
            log("Verbund mit Slider besteht schon")
            return head, None
        if module and norm(module) in seen:
            log("Slider wird dem Gimbal Module beigefügt")
            return head, [module]
        log("Slider nicht gefunden – verbinde nur das Gimbal Module", "warning")
        return head, None

    # ---------------- Referenz ----------------
    # Im Verbund meldet das Gimbal Module die Slider-Position ab einem eigenen
    # Nullpunkt, der beim Bilden des Verbunds neu entsteht; die Pan-Zählung
    # beginnt nach dem Einschalten des Gimbals neu. Absolute Werte gibt das
    # SDK nicht heraus. Die Referenz besteht deshalb aus zwei physischen
    # Punkten:
    #   1. Gimbal-Mitte: gimbal.recenter(), danach Pan messen.
    #   2. Markierung auf der Schiene: der Nutzer fährt den Slider per Joystick
    #      dorthin und bestätigt. (Eine Fahrt an den Anschlag ist NICHT erlaubt:
    #      am echten SliderPLUS hat der Motor dort gegen das Ende gedrückt.)

    def reference_center(self, cmd):
        """Schritt 1: Gimbal zentrieren und die Pan-Mitte messen."""
        d = self._need_device()
        self._ensure_unlocked()
        if self.cancelled:
            return
        log("Referenz: Gimbal fährt zur Mitte …")
        d.gimbal.recenter()
        time.sleep(1.0)
        pos = self._settle(d, timeout=20.0)
        if self.cancelled or pos[0] is None:
            log("Referenz abgebrochen", "warning")
            return
        self._pan_ref = pos[0]
        log(f"Referenz: Gimbal-Mitte bei Pan {pos[0]:.1f}°")
        emit("reference_pan", pan=pos[0])

    def reference_quick(self, cmd):
        """Mitte mit einem Klick: Der Slider steht schon in der Mitte (beide
        Schienen bündig). Ist "pan" angegeben (vorhandene Gimbal-Mitte dieser
        Sitzung), wird nur der Slider neu gesetzt; sonst wird zuerst zentriert."""
        d = self._need_device()
        if cmd.get("pan") is not None:
            self._pan_ref = float(cmd["pan"])
        else:
            self.reference_center({})
            if self.cancelled or getattr(self, "_pan_ref", None) is None:
                return
        self.reference_mark({})

    def reference_assume(self, cmd):
        """Beim Start nach dem Parken: die aktuelle Position ist die Referenz
        (Gimbal-Mitte, Slider-Mitte) abzüglich des Restfehlers beim Parken.
        Keine Bewegung, keine Rückfrage."""
        d = self._need_device()
        if "pan" not in [a.name.lower() for a in d.info.axes]:
            return   # z. B. Slider allein verbunden: keine Referenz nötig (d.gimbal gibt es im SDK immer)
        d.refresh()
        pos = self._settle(d, timeout=5.0)
        if pos[0] is None or pos[2] is None:
            raise RuntimeError("Position wird nicht gemeldet" if pos[2] is not None else SLIDER_SILENT)
        self._pan_ref = pos[0]
        ref = {"pan": pos[0], "slide": pos[2] - float(cmd.get("slide_offset", 0.0))}
        log(f"Geparkte Position als Referenz übernommen (Pan {ref['pan']:.1f}°, Slider {ref['slide']:.1f} cm)")
        emit("reference", assumed=True, **ref)

    def goto_slide(self, cmd):
        """Fährt nur den Slider auf einen Wert (z. B. die Mitte), per Joystick-Regelung."""
        d = self._need_device()
        target = {"slide": float(cmd["slide"])}
        speed = min(0.4, max(0.05, float(cmd.get("speed", 0.25))))
        log(f"Slider fährt zur Mitte ({target['slide']:.1f} cm) …")
        if self._drive_to(d, target, speed):
            log("Slider steht in der Mitte")
            emit("slide_arrived", slide=target["slide"])

    def park(self, cmd):
        """Parken vor dem Ausschalten: Gimbal zentrieren, Slider in die Mitte."""
        d = self._need_device()
        self._ensure_unlocked()
        if self.cancelled:
            return
        log("Parken: Gimbal fährt zur Mitte …")
        d.gimbal.recenter()
        time.sleep(1.0)
        self._settle(d, timeout=20.0)
        if self.cancelled:
            return
        if cmd.get("slide") is not None:
            log("Parken: Slider fährt in die Mitte …")
            if not self._drive_to(d, {"slide": float(cmd["slide"])},
                                  min(0.4, max(0.05, float(cmd.get("speed", 0.25))))):
                return
        # Zum Schluss den Gimbal sperren (Gimbal Module hält die Achsen).
        try:
            d.gimbal.lock()
            log("Parken: Gimbal gesperrt")
        except Exception as e:
            log(f"Gimbal konnte nicht gesperrt werden: {getattr(e, 'message', None) or e}", "warning")
        pos = self._settle(d, timeout=5.0)
        if self.cancelled:
            return
        log("Geparkt")
        emit("parked", slide=pos[2])   # die App merkt sich den Restfehler zur Mitte

    def reference_mark(self, cmd):
        """Schritt 2: Slider steht an der Markierung – Position übernehmen."""
        d = self._need_device()
        pan_ref = getattr(self, "_pan_ref", None)
        if pan_ref is None:
            raise RuntimeError("Zuerst den Gimbal zentrieren (Schritt 1)")
        try:
            d.move.stop(settle=1.0)
        except Exception:
            pass
        pos = self._settle(d, timeout=10.0)
        if pos[2] is None:
            raise RuntimeError(SLIDER_SILENT)
        ref = {"pan": pan_ref, "slide": pos[2]}
        log(f"Referenz gemessen: Gimbal-Mitte bei Pan {ref['pan']:.1f}°, Markierung bei {ref['slide']:.1f} cm")
        emit("reference", **ref)

    def buzzer(self, cmd):
        d = self._need_device()
        muted = bool(cmd.get("muted", True))
        d.settings.buzzer(muted=muted)
        emit("buzzer", muted=muted)
        log("Piepen aus" if muted else "Piepen an")

    def auto_power_off(self, cmd):
        """Liest die Auto-Abschaltung des verbundenen Geräts, setzt sie mit "seconds"."""
        d = self._need_device()
        s = d._session  # shortcut: interne SDK-Einstellung (SDK 0.1.4, nicht öffentlich), bei SDK-Update prüfen
        sec = cmd.get("seconds")
        if sec is not None:
            sec = max(0, int(sec))
            if not s.send_setting(s.commands.settings.auto_power_off(seconds=sec),
                                  # Gimbal Module V1 rundet (3600 → 3584 s, an der Hardware gesehen)
                                  taken=lambda st: abs(st.settings.auto_power_off_sec - sec) < 256):
                raise RuntimeError(f"{d.info.name} hat die Auto-Abschaltung nicht bestätigt")
        s.send(s.commands.settings_get())
        cur = s.state.settings.auto_power_off_sec
        emit("auto_power_off", seconds=cur, device=d.info.name)
        log(f"Auto-Abschaltung {d.info.name}: {cur} s")

    def disconnect(self, cmd):
        d, self.device = self.device, None
        self.looping = False
        if d is not None:
            try:
                d.move.stop(settle=0.5)
            finally:
                d.disconnect()
        emit("disconnected")

    def store(self, cmd):
        d = self._need_device()
        slot = int(cmd["slot"])
        try:
            d.move.stop(settle=1.0)
        except Exception:
            pass
        ok = self._poses(d, "store", slot)
        d.refresh()
        time.sleep(0.3)
        pose = d.status.pose
        emit("stored", slot=slot, ok=bool(ok), move=cmd.get("move"),
             restored=cmd.get("restored", False), by_reference=cmd.get("by_reference", False),
             pan=num(pose.pan_deg), tilt=num(pose.tilt_deg), slide=num(pose.slide_cm))
        if not ok:
            emit("error", msg=f"Gerät hat Slot {slot} nicht gespeichert")

    def clear(self, cmd):
        d = self._need_device()
        self._poses(d, "clear", int(cmd["slot"]))
        emit("cleared", slots=[int(cmd["slot"])])

    def clear_all(self, cmd):
        d = self._need_device()
        self._poses(d, "clear_all")
        emit("cleared", slots="all")

    def _settle(self, d, timeout=SETTLE_TIMEOUT):
        """Wartet, bis Pan, Tilt und Slider wirklich stillstehen.

        Das Gimbal Module meldet "idle", sobald Pan/Tilt angekommen sind,
        auch wenn der Slider noch nachläuft. Deshalb wird hier die Position
        selbst beobachtet: still = 1 s lang keine Änderung.
        """
        def snapshot():
            p = d.status.pose
            return (num(p.pan_deg), num(p.tilt_deg), num(p.slide_cm))

        end = time.monotonic() + timeout
        last, still_since = snapshot(), time.monotonic()
        while time.monotonic() < end and not self.cancelled:
            time.sleep(0.1)
            now = snapshot()
            moved = any(a is not None and b is not None and abs(a - b) > 0.05
                        for a, b in zip(now, last))
            if moved:
                last, still_since = now, time.monotonic()
            elif time.monotonic() - still_since >= 1.0:
                return now
        return snapshot()

    @staticmethod
    def _offsets(pos, target):
        """Abweichung je Achse (pan, tilt, slide); None, wo kein Wert bekannt ist."""
        keys = ("pan", "tilt", "slide")
        return {k: (None if pos[i] is None or target.get(k) is None else abs(pos[i] - float(target[k])))
                for i, k in enumerate(keys)}

    def _move(self, slot, chain, style, start=None, target=None):
        d = self.device
        if self.cancelled:
            return False
        self._ensure_unlocked()
        if self.cancelled:
            return False
        result = self._poses(d, "move_to", slot, chain=chain, style=style, start=start, timeout=MOVE_TIMEOUT)
        if self.cancelled:
            return False
        if result.is_success:
            # Auch bei Erfolg den Nachlauf abwarten, damit die nächste Fahrt
            # nicht startet, während der Slider noch fährt.
            self._settle(d)
            emit("arrived", slot=slot, duration=num(result.duration))
            return True

        accepted = getattr(result, "accepted", True)
        if not accepted or not target:
            emit("error", msg=f"Keyframe {slot + 1} nicht erreicht: {result.reason}")
            return False

        log(f"Keyframe {slot + 1}: Gerät meldet fertig, eine Achse läuft evtl. noch nach – warte …", "debug")
        pos = self._settle(d)
        if self.cancelled:
            return False
        off = self._offsets(pos, target)
        pan_tilt_ok = all(off[k] is None or off[k] <= POSE_TOL_DEG for k in ("pan", "tilt"))
        slide_off = off["slide"] or 0.0
        if pan_tilt_ok and slide_off <= POSE_TOL_CM:
            log(f"Keyframe {slot + 1} erreicht (Slider kam verzögert an)")
            emit("arrived", slot=slot, duration=num(result.duration))
            return True
        if pan_tilt_ok and slide_off <= POSE_WARN_CM:
            log(f"Keyframe {slot + 1}: Slider {slide_off:.1f} cm neben dem Ziel, fahre trotzdem weiter "
                "(z. B. Endanschlag – Keyframe evtl. etwas weiter vom Schienenende weg setzen)", "warning")
            emit("arrived", slot=slot, duration=num(result.duration))
            return True
        parts = [f"{k} {v:.1f}{'°' if k != 'slide' else ' cm'}" for k, v in off.items() if v is not None]
        emit("error", msg=f"Keyframe {slot + 1} nicht erreicht, Abweichung nach Stillstand: "
                          f"{', '.join(parts)}. Gerät: {result.reason}")
        return False

    # ---------------- Keyframes wiederherstellen ----------------
    # SDK 0.1.4 kann nicht direkt zu Koordinaten fahren. Deshalb wird jeder
    # Keyframe mit dem Joystick und der gemessenen Position angefahren
    # (Regelkreis) und dort wieder als Pose auf dem Gerät gespeichert.

    def _drive_to(self, d, target, max_speed):
        """Fährt per Joystick zu einer Position, in zwei Stufen.

        Der DJI-Gimbal reagiert träge auf Joystick-Befehle und läuft nach.
        Ein schneller Regelkreis schwingt deshalb um das Ziel. Stattdessen:
        1. Grob: proportional heranfahren, Achse stoppt ab COARSE_BAND vor dem Ziel.
        2. Fein: anhalten, Nachlauf abwarten, messen, dann ein kurzer Impuls
           pro Achse, dessen Dauer aus der zuletzt gemessenen Wirkung geschätzt
           wird. Wiederholen, bis alle Achsen in der Toleranz sind.
        """
        axes = [a for a in ("pan", "tilt", "slide") if target.get(a) is not None]
        tol = {"pan": RESTORE_TOL_DEG, "tilt": RESTORE_TOL_DEG, "slide": RESTORE_TOL_CM}
        band = {"pan": 2.0, "tilt": 2.0, "slide": 0.6}
        gain = {"pan": 1 / 40.0, "tilt": 1 / 40.0, "slide": 1 / 25.0}
        deadline = time.monotonic() + RESTORE_TIMEOUT

        def errors(pos=None):
            if pos is None:
                p = d.status.pose
                pos = (num(p.pan_deg), num(p.tilt_deg), num(p.slide_cm))
            cur = dict(zip(("pan", "tilt", "slide"), pos))
            if any(cur[a] is None for a in axes):
                raise RuntimeError(SLIDER_SILENT if cur["slide"] is None and "slide" in axes
                                   else "Position wird nicht gemeldet")
            return {a: float(target[a]) - cur[a] for a in axes}

        def check_time():
            if time.monotonic() > deadline:
                raise RuntimeError("Zeitüberschreitung beim Anfahren")

        # --- Stufe 1: grob heranfahren ---
        last_pos, last_move = None, time.monotonic()
        min_speed = {a: RESTORE_MIN_SPEED for a in axes}
        try:
            while not self.cancelled:
                check_time()
                err = errors()
                speeds = {}
                for a in axes:
                    if abs(err[a]) <= band[a]:
                        continue
                    s = max(min_speed[a], min(max_speed, abs(err[a]) * gain[a]))
                    speeds[a] = math.copysign(s, err[a])
                if not speeds:
                    break
                # Nur wenn sich 2,5 s lang gar nichts bewegt, Mindesttempo anheben.
                pos = tuple(round(v, 1) for v in errors().values())
                if pos != last_pos:
                    last_pos, last_move = pos, time.monotonic()
                elif time.monotonic() - last_move > 2.5:
                    for a in speeds:
                        min_speed[a] = min(0.2, min_speed[a] + 0.03)
                    last_move = time.monotonic()
                d.move.joystick(**speeds)
                time.sleep(JOG_INTERVAL)
        finally:
            d.move.stop(settle=1.0)
        if self.cancelled:
            return False

        # --- Stufe 2: Feinpositionierung mit Impulsen ---
        rate = {"pan": None, "tilt": None, "slide": None}   # Wirkung je Sekunde Impuls
        speed = {"pan": RESTORE_FINE_SPEED, "tilt": RESTORE_FINE_SPEED, "slide": RESTORE_FINE_SPEED}
        for step in range(RESTORE_FINE_STEPS):
            check_time()
            before = self._settle(d, timeout=8.0)
            if self.cancelled:
                return False
            err = errors(before)
            todo = {a: e for a, e in err.items() if abs(e) > tol[a]}
            if not todo:
                return True
            durations = {}
            for a, e in todo.items():
                if rate[a]:
                    t = 0.8 * abs(e) / rate[a]      # etwas kürzer zielen, Nachlauf bringt den Rest
                else:
                    t = 0.25                        # erster Impuls: Wirkung messen
                durations[a] = min(1.5, max(0.1, t))
            log(f"Feinkorrektur {step + 1}: " + ", ".join(
                f"{a} {todo[a]:+.2f} ({durations[a]:.2f} s)" for a in todo), "debug")
            t0 = time.monotonic()
            try:
                while not self.cancelled:
                    elapsed = time.monotonic() - t0
                    active = {a: math.copysign(speed[a], todo[a]) for a in todo if elapsed < durations[a]}
                    if not active:
                        break
                    d.move.joystick(**active)
                    time.sleep(0.05)
            finally:
                d.move.stop(settle=0.5)
            if self.cancelled:
                return False
            after = self._settle(d, timeout=8.0)
            moved = {a: abs(errors(before)[a] - errors(after)[a]) for a in todo}
            for a in todo:
                if moved[a] < tol[a] / 3:
                    # Achse hat nicht reagiert: Impuls-Tempo erhöhen
                    speed[a] = min(0.2, speed[a] + 0.03)
                    rate[a] = None
                else:
                    rate[a] = moved[a] / durations[a]
        err = errors()
        if all(abs(err[a]) <= tol[a] * 1.5 for a in axes):
            return True
        raise RuntimeError("Ziel nicht genau genug erreicht: "
                           + ", ".join(f"{a} {err[a]:+.2f}" for a in axes))

    def restore(self, cmd):
        d = self._need_device()
        frames = sorted(cmd.get("keyframes", []), key=lambda k: int(k["slot"]))
        pan_offset = float(cmd.get("pan_offset", 0.0))
        max_speed = min(0.5, max(0.05, float(cmd.get("speed", 0.25))))
        if not frames:
            return
        self._ensure_unlocked()
        ref = cmd.get("reference")  # {pan, slide} der aktuellen Sitzung, gemessen mit reference_center/_mark
        turns = 0
        if ref is not None:
            # Gleiche Ausrichtung kann um ganze Umdrehungen versetzt gezählt werden.
            # Alle Keyframes gemeinsam so verschieben, dass Keyframe 1 dem aktuellen
            # Pan am nächsten liegt – keine unnötige volle Drehung.
            first_pan = float(frames[0]["rel_pan"]) + float(ref["pan"])
            now_pan = num(d.status.pose.pan_deg)
            if now_pan is not None:
                turns = round((now_pan - first_pan) / 360.0)
                if turns:
                    log(f"Pan um {turns * 360:+.0f}° versetzt gezählt – wird ausgeglichen", "debug")
        self._poses(d, "clear_all")
        # reverse: vom letzten zum ersten Keyframe, damit die Anlage am Ende an
        # Keyframe 1 steht (Auswahl einer Kamerafahrt fährt den Anfang an).
        order = list(reversed(frames)) if cmd.get("reverse") else frames
        for i, kf in enumerate(order):
            if self.cancelled:
                log("Wiederherstellen abgebrochen", "warning")
                return
            slot = int(kf["slot"])
            if ref is not None:
                target = {"pan": float(kf["rel_pan"]) + float(ref["pan"]) + turns * 360.0,
                          "tilt": kf.get("tilt"),
                          "slide": float(kf["rel_slide"]) + float(ref["slide"])}
            else:
                target = {"pan": None if kf.get("pan") is None else float(kf["pan"]) + pan_offset,
                          "tilt": kf.get("tilt"), "slide": kf.get("slide")}
            self._set_busy(f"Wiederherstellen {i + 1}/{len(frames)}")
            log(f"Fahre zu Keyframe {slot + 1} …")
            if not self._drive_to(d, target, max_speed):
                log("Wiederherstellen abgebrochen", "warning")
                return
            self.store({"slot": slot, "move": cmd.get("move"), "restored": True,
                        "by_reference": ref is not None})
        log(f"{len(frames)} Keyframes wiederhergestellt")
        emit("restored", count=len(frames), move=cmd.get("move"))

    def goto(self, cmd):
        self._need_device()
        self._move(int(cmd["slot"]), chain=False, style=self._style(cmd), target=cmd.get("target"))

    def sequence(self, cmd):
        """Fährt nacheinander die Schritte [{slot, chain, target}] ab."""
        self._need_device()
        style = self._style(cmd)
        for step in cmd.get("steps", []):
            if not self._move(int(step["slot"]), chain=bool(step.get("chain", True)), style=style,
                              target=step.get("target")):
                return
        emit("finished")

    def loop(self, cmd):
        d = self._need_device()
        first, last = int(cmd["first"]), int(cmd["last"])
        style = self._style(cmd)
        if cmd.get("go_to_start", True):
            log("Loop: fahre zuerst zum ersten Keyframe")
            if not self._move(first, chain=False, style=style, target=cmd.get("first_target")):
                return
        self._ensure_unlocked()
        if self.cancelled:
            return
        self._poses(d, "start_move_to", last, start=first, style=self._style(cmd, loop=True))
        self.looping = True
        log(f"Loop läuft: Keyframe {first + 1} ↔ {last + 1} (Stop beendet)")
        emit("busy", busy=True, label="Loop", looping=True)
        # Der Worker bleibt bis Stop belegt, damit keine anderen Fahrten dazwischenkommen.
        while self.looping and not self.cancelled and self.device is d:
            time.sleep(0.1)
        self.looping = False

    def loop_cycle(self, cmd):
        """Loop im Kreis: erster → letzter Keyframe (Kette bzw. schrittweise), dann direkt
        zurück zum ersten, endlos bis Stop. Das Gerät selbst kann nur hin und zurück."""
        self._need_device()
        first, last = int(cmd["first"]), int(cmd["last"])
        targets = {int(k): v for k, v in (cmd.get("targets") or {}).items()}
        smooth = bool(cmd.get("smooth", True))
        style = self._style(cmd)
        if cmd.get("go_to_start", True):
            log("Loop: fahre zuerst zum ersten Keyframe")
            if not self._move(first, chain=False, style=style, target=targets.get(first)):
                return
        if self.cancelled:
            return
        self.looping = True
        emit("busy", busy=True, label="Loop", looping=True)
        log(f"Loop im Kreis: Keyframe {first + 1} → {last + 1}, direkt zurück zu {first + 1} (Stop beendet)")
        rounds = 0
        try:
            while self.looping and not self.cancelled:
                if smooth:
                    ok = self._move(last, chain=True, style=style, target=targets.get(last))
                else:
                    ok = True
                    for slot in range(first + 1, last + 1):
                        if not self._move(slot, chain=False, style=style, target=targets.get(slot)):
                            ok = False
                            break
                if not ok or self.cancelled:
                    break
                if not self._move(first, chain=False, style=style, target=targets.get(first)):
                    break
                rounds += 1
                log(f"Loop: Runde {rounds} fertig", "debug")
        finally:
            self.looping = False

    def unlock(self, cmd):
        self._need_device().gimbal.unlock()

    def lock(self, cmd):
        self._need_device().gimbal.lock()

    def recenter(self, cmd):
        d = self._need_device()
        self._ensure_unlocked()
        if self.cancelled:
            return
        d.gimbal.recenter()

    def focus_setup(self, cmd):
        d = self._need_device()
        log("Fokusmotor: Objektiv wird einmal von Ende zu Ende gedreht (10–25 s) …")
        d.focus.setup()
        log("Fokusmotor bereit")

    def shutdown(self):
        try:
            self.stop()
        finally:
            d, self.device = self.device, None
            if d is not None:
                try:
                    d.disconnect()
                except Exception:
                    pass
            if self.radio is not None:
                try:
                    self.radio.dispose()
                except Exception:
                    pass


def MoveStyle_cls():
    if SIMULATE:
        class _Style:
            def __init__(self, speed=0.5, acceleration=0.25, loop=False):
                self.speed, self.acceleration, self.loop = speed, acceleration, loop
        return _Style
    from edelkrone import MoveStyle
    return MoveStyle


def main():
    backend = Backend()
    if not SIMULATE:
        try:
            import edelkrone
            emit("hello", sdk=edelkrone.__version__, simulate=False, python=sys.version.split()[0])
        except Exception as e:
            emit("hello", sdk=None, simulate=False, error=f"edelkrone SDK nicht gefunden: {e}")
    else:
        emit("hello", sdk="simulation", simulate=True, python=sys.version.split()[0])
    try:
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                backend.handle(json.loads(line))
            except Exception as e:
                emit("error", msg=f"Befehl fehlerhaft: {e}")
    except KeyboardInterrupt:
        pass
    finally:
        backend.shutdown()


if __name__ == "__main__":
    main()
