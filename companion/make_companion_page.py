"""Erzeugt die Companion-Seite „GimbalControl“ (Export-Format version 12, type "page").

Aufruf:  python make_companion_page.py <backup.json> <ausgabe.companionconfig>

Als Vorlage dient der Tastenaufbau aus einem Companion-Export (Seite 2,
Taste 0/1), damit Ebenen, Schrift und Größen zu den vorhandenen Seiten passen.
Die Seite setzt voraus:
  - Verbindung „gimbalcontrol“ (generic-http, Base URL http://<mac>:8090)
  - Custom Variables gc_status und gc_moves
  - Trigger, der jede Sekunde GET /status → gc_status und GET /moves → gc_moves
    abfragt („Store result as text“ aus, also als JSON-Objekt)
"""

import copy
import json
import secrets
import string
import sys

CONN_LABEL = "gimbalcontrol"

# Farben (RGB als Zahl)
DARK = 0x262626
EMPTY = 0x1A1A1A
GREEN = 0x1E7B3A
GREEN_ON = 0x22B24C
YELLOW = 0xC49A00
BLUE = 0x1F5FCC
RED = 0xC40000
RED_DARK = 0x7A0000
PLAY_IDLE = 0x0E4A22
LOOP_IDLE = 0x123A73
LOOP_ON = 0x1F6FDD
WHITE = 0xFFFFFF
GREY_TEXT = 0x9A9A9A

# Gemeinsamer Anfang aller Ausdrücke: Status lesen, veraltete Daten erkennen
STATUS_PRELUDE = (
    "s = $(custom:gc_status)\n"
    "online = s && s.ts && ($(internal:time_unix) - s.ts) <= 4\n"
)
MOVES_PRELUDE = (
    "m = $(custom:gc_moves)\n"
    "online = m && m.ts && ($(internal:time_unix) - m.ts) <= 4\n"
)


def nid(n=21):
    alphabet = string.ascii_letters + string.digits + "_-"
    return "".join(secrets.choice(alphabet) for _ in range(n))


def val(v, expr=False):
    return {"value": v, "isExpression": expr}


class Builder:
    def __init__(self, template_button, connection_id):
        self.tpl = template_button
        self.conn = connection_id

    def action(self, path, expr=False):
        return {
            "type": "action",
            "id": nid(),
            "connectionId": self.conn,
            "definitionId": "post",
            "options": {
                "url": val(path, expr),
                "body": val("{}"),
                "header": val(""),
                "contenttype": val("application/json"),
                "jsonResultDataVariable": {"isExpression": False},
                "result_stringify": val(True),
                "statusCodeVariable": {"isExpression": False},
            },
            "upgradeIndex": 3,
        }

    def button(self, text, bg, fg=WHITE, url=None, url_expr=False, text_expr=False, bg_expr=False,
               fg_expr=False, notes=""):
        b = copy.deepcopy(self.tpl)
        b["options"]["notes"] = notes
        b["feedbacks"] = []
        b["localVariables"] = []
        down = [self.action(url, url_expr)] if url else []
        b["steps"] = {"0": {"action_sets": {"down": down, "up": []}, "options": {"runWhileHeld": []}}}
        for layer in b["style"]["layers"]:
            if layer["type"] == "box":
                layer["color"] = val(bg, bg_expr)
            elif layer["type"] == "text":
                layer["text"] = val(text, text_expr)
                layer["color"] = val(fg, fg_expr)
                # Text über die ganze Taste, mehrzeilig
                layer["x"], layer["y"] = val(4), val(4)
                layer["width"], layer["height"] = val(92), val(92)
            elif layer["type"] == "image":
                layer["base64Image"] = val(None)
        return b


def move_button(bld, n):
    i = n - 1
    text = (
        MOVES_PRELUDE
        + f"mv = online && m.moves ? m.moves[{i}] : undefined\n"
        + f"mv ? `{n}\\n${{mv.name}}` : `{n}\\n–`"
    )
    bg = (
        MOVES_PRELUDE
        + f"mv = online && m.moves ? m.moves[{i}] : undefined\n"
        + f"!mv ? {EMPTY} : mv.loading ? {YELLOW} : mv.loaded ? {GREEN} : mv.selected ? {BLUE} : {DARK}"
    )
    return bld.button(text, bg, url=f"/move/{n}", text_expr=True, bg_expr=True,
                      notes=f"Kamerafahrt {n} auswählen, laden und Keyframe 1 anfahren. "
                            "Grün = geladen, gelb = lädt, blau = ausgewählt.")


def build_page(template_button, connection_id, connection_def):
    bld = Builder(template_button, connection_id)
    S = STATUS_PRELUDE
    controls = {
        "0": {"0": {"type": "pageup"}},
        "1": {"0": {"type": "pagenum"}},
        "2": {"0": {"type": "pagedown"}},
    }
    # Zeile 1: Kamerafahrten 1–4
    for n in range(1, 5):
        controls["0"][str(n)] = move_button(bld, n)

    # Zeile 2: PLAY · LOOP · STOP · MITTE anfahren
    controls["1"]["1"] = bld.button(
        "PLAY", S + f"!online ? {EMPTY} : s.playing ? {GREEN_ON} : {PLAY_IDLE}",
        url="/play", bg_expr=True,
        notes="Gewählte Kamerafahrt abspielen (lädt sie bei Bedarf zuerst).")
    controls["1"]["2"] = bld.button(
        "LOOP", S + f"!online ? {EMPTY} : s.looping ? {LOOP_ON} : {LOOP_IDLE}",
        url="/loop", bg_expr=True, notes="Loop der gewählten Kamerafahrt.")
    controls["1"]["3"] = bld.button("STOP", RED, url="/stop", notes="Alles sofort stoppen.")
    controls["1"]["4"] = bld.button(
        S + "!online ? `MITTE\\n?` : !s.referenced ? `MITTE\\nunbekannt` : s.centered ? `MITTE\\n✓` : `→\\nMITTE`",
        S + f"!online || !s.referenced ? {EMPTY} : s.centered ? {GREEN} : {DARK}",
        url="/center", text_expr=True, bg_expr=True, notes="Slider in die Mitte fahren.")

    # Zeile 3: MITTE setzen · PARKEN · GIMBAL · STATUS
    controls["2"]["1"] = bld.button("MITTE\nSETZEN", DARK, url="/setcenter",
                                    notes="Aktuelle Slider-Position (Schienen bündig) als Mitte setzen.")
    controls["2"]["2"] = bld.button("PARKEN", DARK, url="/park",
                                    notes="Gimbal zur Mitte, Slider in die Mitte, Gimbal sperren.")
    controls["2"]["3"] = bld.button(
        S + "!online ? `GIMBAL\\n?` : s.gimbal_locked ? `GIMBAL\\ngesperrt` : `GIMBAL\\nfrei`",
        S + f"!online ? {EMPTY} : s.gimbal_locked ? {YELLOW} : {DARK}",
        # Aktionsfelder: einzeiliger Ausdruck (mehrzeilige werden dort nicht ausgewertet)
        url="bool($(custom:gc_status) && $(custom:gc_status).gimbal_locked) ? '/unlock' : '/lock'", url_expr=True,
        text_expr=True, bg_expr=True, notes="Gimbal sperren bzw. entsperren (je nach Zustand).")
    controls["2"]["4"] = bld.button(
        S + "!online ? `GIMBAL\\nCONTROL\\nOFFLINE`"
            " : !s.connected ? `NICHT\\nVERBUNDEN`"
            " : s.busy ? `${s.activity ?? 'beschäftigt'}`"
            " : `${s.move ?? ''}\\n${s.battery ?? '?'} %`",
        S + f"!online || !s.connected ? {RED_DARK} : s.busy ? {YELLOW} : {DARK}",
        text_expr=True, bg_expr=True, notes="Status von GimbalControl (keine Aktion).")

    return {
        "version": 12,
        "type": "page",
        "companionBuild": "5.1.3",
        "page": {
            "id": nid(),
            "name": "GimbalControl",
            "controls": controls,
            "gridSize": {"minColumn": 0, "maxColumn": 4, "minRow": 0, "maxRow": 2},
            "pageVariables": [],
        },
        "instances": {connection_id: connection_def},
        "connectionCollections": [],
        "oldPageNumber": 3,
        "imageLibrary": [],
        "imageLibraryCollections": [],
    }


def main():
    backup, out = sys.argv[1], sys.argv[2]
    full = json.load(open(backup, encoding="utf-8"))
    template = full["pages"]["2"]["controls"]["0"]["1"]
    conn_id, conn = next((k, v) for k, v in full["instances"].items() if v.get("label") == CONN_LABEL)
    conn = {k: v for k, v in conn.items() if k != "secrets"}
    page = build_page(template, conn_id, conn)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(page, f, ensure_ascii=False, indent="\t")
    print(f"Seite „{page['page']['name']}“ mit Verbindung {conn['label']} ({conn_id}) → {out}")


if __name__ == "__main__":
    main()
