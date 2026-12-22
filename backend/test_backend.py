"""Selbsttest mit dem Simulator (nichts bewegt sich): python3 test_backend.py"""

import sys
import threading
import time

sys.argv.append("--simulate")
sys.dont_write_bytecode = True
import rig_backend as rb  # noqa: E402

events = []
rb.emit = lambda event, **data: event != "status" and events.append((event, data))


def wait(cond, what, timeout=30.0):
    end = time.monotonic() + timeout
    while not cond():
        assert time.monotonic() < end, f"Zeitüberschreitung: {what}\n{events[-5:]}"
        time.sleep(0.01)


def backend():
    events.clear()
    b = rb.Backend()
    b.handle({"cmd": "connect"})
    wait(lambda: b.device is not None, "verbinden")
    b.device.unlock()
    return b


def idle(b):
    return b.jobs.empty() and b.busy_label is None and not b.nudging


def stays(b, seconds=2.5):
    before = list(b.device.pos)
    time.sleep(seconds)
    return before == b.device.pos


FRAMES = [{"slot": 0, "pan": 0, "tilt": 0, "slide": 30}, {"slot": 1, "pan": 10, "tilt": 0, "slide": 32}]


def test_stop_survives_next_command():
    # STOP, während ein Keyframe gespeichert wird; der nächste Befehl darf STOP nicht aufheben
    b = backend()
    storing, store = threading.Event(), b.store
    b.store = lambda cmd: (storing.set(), store(cmd))
    b.handle({"cmd": "restore", "keyframes": FRAMES, "reverse": True, "speed": 0.4, "move": "A"})
    assert storing.wait(30)
    b.handle({"cmd": "stop"})
    b.handle({"cmd": "unlock"})
    wait(lambda: idle(b), "Auftrag endet")
    assert stays(b), "Anlage fährt nach STOP weiter"
    assert not any(e == "restored" for e, _ in events)
    # „gespeichert“ nennt die Kamerafahrt
    assert [d["move"] for e, d in events if e == "stored"] == ["A"]


def test_stop_during_move_start():
    # Das SDK sendet die Fahrt verzögert: ein STOP davor muss trotzdem wirken
    b = backend()
    b.device.slots = {0: [40.0, 0.0, 30.0]}
    starting, move = threading.Event(), b.device.start_move_to

    def late(*a, **k):
        starting.set()
        time.sleep(1.0)
        move(*a, **k)
    b.device.start_move_to = late
    b.handle({"cmd": "goto", "slot": 0})
    assert starting.wait(5)
    b.handle({"cmd": "stop"})
    wait(lambda: idle(b), "Fahrt endet", 5)
    assert b.device.pos[0] < 10 and stays(b), "STOP vor dem Absenden ging verloren"


def test_stop_skips_waiting_jobs():
    b = backend()
    b.device.slots = {0: [40.0, 0.0, 30.0], 1: [0.0, 0.0, 30.0]}
    b.handle({"cmd": "goto", "slot": 0, "speed": 0.1})
    b.handle({"cmd": "goto", "slot": 1})
    time.sleep(0.5)
    b.handle({"cmd": "stop"})
    wait(lambda: idle(b), "wartender Auftrag übersprungen", 5)
    assert stays(b) and 0 < b.device.pos[0] < 40
    b.handle({"cmd": "goto", "slot": 0})   # danach geht es normal weiter
    wait(lambda: any(e == "arrived" for e, _ in events), "Fahrt nach STOP")


def hold(b):
    b.last_planned -= rb.HOLD_INTERVAL
    wait(lambda: b.nudging, "Halten beginnt", 5)


def test_hold_gives_way():
    for name, interrupt in (("STOP", {"cmd": "stop"}), ("Fahrt", {"cmd": "goto", "slot": 0})):
        b = backend()
        b.device.slots = {0: [40.0, 0.0, 30.0]}
        hold(b)
        b.handle(interrupt)
        time.sleep(0.3)
        wait(lambda: idle(b), f"Halten weicht {name}", 15)
        assert not b.holding and stays(b, 1.5), f"Halten läuft trotz {name}"
        assert (b.device.pos[0] > 39) == (name == "Fahrt")


def test_hold_starts_loop():
    b = backend()
    hold(b)
    wait(lambda: idle(b), "Halten gestartet", 15)
    assert b.holding and b.device._loop is not None
    b.handle({"cmd": "jog", "pan": 0.5})
    time.sleep(0.3)
    assert not b.holding and b.device._loop is None, "Joystick beendet das Halten nicht"


def test_device_drops_later_slots():
    b = backend()
    for slot in (0, 1, 2):
        b.handle({"cmd": "store", "slot": slot, "move": "A"})
    b.handle({"cmd": "store", "slot": 1, "move": "A"})
    wait(lambda: sum(e == "stored" for e, _ in events) == 4 and idle(b), "speichern")
    assert sorted(b.device.slots) == sorted(b.pose_cache) == [0, 1]


def test_park_reports_rest_and_assume_subtracts_it():
    b = backend()
    b.handle({"cmd": "park", "slide": 33.0, "speed": 0.3})
    wait(lambda: any(e == "parked" for e, _ in events), "parken", 60)
    parked = next(d for e, d in events if e == "parked")["slide"]
    wait(lambda: idle(b), "Parken endet")
    b.handle({"cmd": "reference_assume", "slide_offset": parked - 33.0})
    wait(lambda: any(e == "reference" for e, _ in events), "Referenz")
    ref = next(d for e, d in events if e == "reference")
    assert abs(ref["slide"] - 33.0) < 0.01, "Mitte wandert beim Parken"


def test_connect_without_slider_fails():
    """Verbund-Rest ohne antwortenden Slider: kein halbes „verbunden“."""
    import types
    events.clear()
    gone = []
    dev = types.SimpleNamespace(status=types.SimpleNamespace(modules_responding=False),
                                disconnect=lambda: gone.append(1))
    sdk = types.SimpleNamespace(open_radio=lambda: object(), connect=lambda **kw: dev,
                                ConnectionError=type("CE", (Exception,), {}))
    sys.modules["edelkrone"] = sdk
    rb.SIMULATE = False
    try:
        b = rb.Backend()
        b.handle({"cmd": "connect", "mac": "x"})
        wait(lambda: any(e == "error" for e, _ in events), "Fehler")
    finally:
        rb.SIMULATE = True
        del sys.modules["edelkrone"]
    assert "modules_silent" in next(d for e, d in events if e == "error")["msg"] and gone and b.device is None


def test_silent_slider_is_reported_once():
    """Slider fällt mitten in der Sitzung aus: einmal melden, Laden nennt den Slider."""
    import types
    b = backend()
    real = b.device.status
    b.device.status = types.SimpleNamespace(modules_responding=False, pose=types.SimpleNamespace(
        pan_deg=real.pose.pan_deg, tilt_deg=real.pose.tilt_deg, slide_cm=None))
    b.device.lock()
    b._hold(b.device)
    b._hold(b.device)
    assert [d["msg"] for e, d in events if e == "error"] == [rb.SLIDER_SILENT]
    try:
        b._drive_to(b.device, {"pan": 0.0, "tilt": 0.0, "slide": 10.0}, 0.5)
        assert False, "Fahrt ohne Slider-Position"
    except RuntimeError as e:
        assert str(e) == rb.SLIDER_SILENT


def test_auto_power_off_set_and_read():
    """Auto-Abschaltung setzen: Wert geht ans Gerät und wird gemeldet."""
    import types
    b = backend()
    st = types.SimpleNamespace(settings=types.SimpleNamespace(auto_power_off_sec=0))
    sent = []

    def send_setting(cmd, taken):
        st.settings.auto_power_off_sec = cmd // 256 * 256   # rundet wie das Gimbal Module V1
        return taken(st)
    cmds = types.SimpleNamespace(settings_get=lambda: "get",
                                 settings=types.SimpleNamespace(auto_power_off=lambda seconds: seconds))
    b.device._session = types.SimpleNamespace(state=st, commands=cmds, send=sent.append, send_setting=send_setting)
    b.handle({"cmd": "auto_power_off", "seconds": 3600})
    wait(lambda: any(e == "auto_power_off" for e, _ in events), "Meldung")
    assert next(d for e, d in events if e == "auto_power_off")["seconds"] == 3584 and sent == ["get"]


def test_slider_alone_needs_no_reference():
    import types
    b = backend()
    b.device.info = types.SimpleNamespace(axes=[types.SimpleNamespace(name="SLIDE")])
    b.reference_assume({})
    assert not any(e == "reference" for e, _ in events)


def test_connect_survives_unreadable_auto_power_off():
    b = backend()   # SimDevice hat keine Einstellungen zum Lesen
    wait(lambda: idle(b), "verbinden")
    assert not any(e == "error" for e, _ in events)


if __name__ == "__main__":
    for test in [f for n, f in list(globals().items()) if n.startswith("test_")]:
        test()
        print("ok", test.__name__)
