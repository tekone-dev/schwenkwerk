"""Erzeugt die Companion-Seite „GimbalControl“ (Export-Format version 12, type "page").

Aufruf:  python make_companion_page.py <backup.json> <ausgabe.companionconfig> [de|en]
         (de = deutsche Tastenbeschriftung, Standard; en = englisch)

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

# Beschriftungen und Notizen je Sprache
TEXT = {
    "de": {
        "page": "schwenkwerk",
        "page_note": "Name der Seite (keine Aktion).",
        "move_note": "Kamerafahrt {n} auswählen, laden und Keyframe 1 anfahren. Grün = geladen, gelb = lädt, blau = ausgewählt.",
        "play_note": "Gewählte Kamerafahrt abspielen (lädt sie bei Bedarf zuerst).",
        "loop_note": "Loop der gewählten Kamerafahrt.",
        "stop_note": "Alles sofort stoppen.",
        "center": "MITTE", "center_unknown": "unbekannt", "center_note": "Slider in die Mitte fahren.",
        "setcenter": "MITTE\nSETZEN", "setcenter_note": "Aktuelle Slider-Position (Schienen bündig) als Mitte setzen.",
        "park": "PARKEN", "park_note": "Gimbal zur Mitte, Slider in die Mitte, Gimbal sperren.",
        "locked": "gesperrt", "free": "frei", "gimbal_note": "Gimbal sperren bzw. entsperren (je nach Zustand).",
        "offline": "SCHWENK-\nWERK\nOFFLINE", "not_connected": "NICHT\nVERBUNDEN", "busy": "beschäftigt",
        "status_note": "Status von schwenkwerk (keine Aktion).",
    },
    "en": {
        "page": "schwenkwerk",
        "page_note": "Page name (no action).",
        "move_note": "Select camera move {n}, load it and go to keyframe 1. Green = loaded, yellow = loading, blue = selected.",
        "play_note": "Play the selected camera move (loads it first if needed).",
        "loop_note": "Loop the selected camera move.",
        "stop_note": "Stop everything immediately.",
        "center": "CENTER", "center_unknown": "unknown", "center_note": "Move the slider to its center.",
        "setcenter": "SET\nCENTER", "setcenter_note": "Use the current slider position (rails flush) as the center.",
        "park": "PARK", "park_note": "Gimbal to center, slider to center, lock gimbal.",
        "locked": "locked", "free": "free", "gimbal_note": "Lock or unlock the gimbal (depending on its state).",
        "offline": "SCHWENK-\nWERK\nOFFLINE", "not_connected": "NOT\nCONNECTED", "busy": "busy",
        "status_note": "schwenkwerk status (no action).",
    },
}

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
               fg_expr=False, notes="", fontsize=None):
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
                if fontsize is not None:
                    layer["fontsize"] = val(fontsize)
            elif layer["type"] == "image":
                layer["base64Image"] = val(None)
        return b


def move_button(bld, n, T):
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
                      notes=T["move_note"].format(n=n))


def esc(text):
    """Zeilenumbruch für Companion-Ausdrücke als \\n schreiben."""
    return text.replace("\n", "\\n")


def build_page(template_button, connection_id, connection_def, lang="de"):
    T = TEXT[lang]
    bld = Builder(template_button, connection_id)
    S = STATUS_PRELUDE
    controls = {
        "0": {"0": {"type": "pageup"}},
        # Name statt Seitennummer: feste Zeilen, damit Companion nicht mitten im Wort umbricht
        "1": {"0": bld.button("schwenk\nwerk", 0x000000, fontsize=40, notes=T["page_note"])},
        "2": {"0": {"type": "pagedown"}},
    }
    # Zeile 1: Kamerafahrten 1–4
    for n in range(1, 5):
        controls["0"][str(n)] = move_button(bld, n, T)

    # Zeile 2: PLAY · LOOP · STOP · MITTE anfahren
    controls["1"]["1"] = bld.button(
        "PLAY", S + f"!online ? {EMPTY} : s.playing ? {GREEN_ON} : {PLAY_IDLE}",
        url="/play", bg_expr=True,
        notes=T["play_note"])
    controls["1"]["2"] = bld.button(
        "LOOP", S + f"!online ? {EMPTY} : s.looping ? {LOOP_ON} : {LOOP_IDLE}",
        url="/loop", bg_expr=True, notes=T["loop_note"])
    controls["1"]["3"] = bld.button("STOP", RED, url="/stop", notes=T["stop_note"])
    controls["1"]["4"] = bld.button(
        S + f"!online ? `{T['center']}\\n?` : !s.referenced ? `{T['center']}\\n{T['center_unknown']}` : s.centered ? `{T['center']}\\n✓` : `→\\n{T['center']}`",
        S + f"!online || !s.referenced ? {EMPTY} : s.centered ? {GREEN} : {DARK}",
        url="/center", text_expr=True, bg_expr=True, notes=T["center_note"])

    # Zeile 3: MITTE setzen · PARKEN · GIMBAL · STATUS
    controls["2"]["1"] = bld.button(T["setcenter"].replace("\\n", "\n"), DARK, url="/setcenter", notes=T["setcenter_note"])
    controls["2"]["2"] = bld.button(T["park"], DARK, url="/park", notes=T["park_note"])
    controls["2"]["3"] = bld.button(
        S + f"!online ? `GIMBAL\\n?` : s.gimbal_locked ? `GIMBAL\\n{T['locked']}` : `GIMBAL\\n{T['free']}`",
        S + f"!online ? {EMPTY} : s.gimbal_locked ? {YELLOW} : {DARK}",
        # Aktionsfelder: einzeiliger Ausdruck (mehrzeilige werden dort nicht ausgewertet)
        url="bool($(custom:gc_status) && $(custom:gc_status).gimbal_locked) ? '/unlock' : '/lock'", url_expr=True,
        text_expr=True, bg_expr=True, notes=T["gimbal_note"])
    controls["2"]["4"] = bld.button(
        S + f"!online ? `{esc(T['offline'])}`"
            f" : !s.connected ? `{esc(T['not_connected'])}`"
            f" : s.busy ? `${{s.activity ?? '{T['busy']}'}}`"
            " : `${s.move ?? ''}\\n${s.battery ?? '?'} %`",
        S + f"!online || !s.connected ? {RED_DARK} : s.busy ? {YELLOW} : {DARK}",
        text_expr=True, bg_expr=True, notes=T["status_note"])

    return {
        "version": 12,
        "type": "page",
        "companionBuild": "5.1.3",
        "page": {
            "id": nid(),
            "name": T["page"],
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
    lang = sys.argv[3] if len(sys.argv) > 3 else "de"
    full = json.load(open(backup, encoding="utf-8"))
    template = full["pages"]["2"]["controls"]["0"]["1"]
    conn_id, conn = next((k, v) for k, v in full["instances"].items() if v.get("label") == CONN_LABEL)
    conn = {k: v for k, v in conn.items() if k != "secrets"}
    page = build_page(template, conn_id, conn, lang)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(page, f, ensure_ascii=False, indent="\t")
    print(f"Seite „{page['page']['name']}“ mit Verbindung {conn['label']} ({conn_id}) → {out}")


if __name__ == "__main__":
    main()
