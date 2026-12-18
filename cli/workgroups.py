#!/usr/bin/env python3
"""CLI for the Noctalia workspace-groups plugin.

Reads and writes the same ~/.config/workgroups.json as the plugin. A group
owns ten system workspaces starting at its ``base``, so local workspace N maps
to base + N - 1 and keybinds never leave the active group. A group lists a
workspace only while it holds windows; every run brings the file up to date
with the compositor. Groups have no custom name and are shown as roman
numerals by position.
"""

import json
import os
import subprocess
import sys

CONFIG = os.path.expanduser("~/.config/workgroups.json")
PANEL = "patrykmil/groups:groups"
SLOTS = 10
DEFAULT = {"active": 1, "groups": [{"base": 1, "workspaces": [1, 2]}]}

USAGE = """usage: workgroups <command> [arg]

  list              show groups and their local -> system mapping
  current           show the current group (roman) and local workspace
  focus N           focus local workspace N of the current group
  focus-next        focus the next local workspace
  focus-prev        focus the previous local workspace
  move N            move the active window to local workspace N
  move-silent N     move it without following
  group [G]         show or switch the current group (roman numeral or index)
  next / prev       cycle groups
  open              open the group picker panel
"""

ROMAN = (
    (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"),
    (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"),
    (5, "V"), (4, "IV"), (1, "I"),
)


def roman(value):
    parts = []
    for amount, glyph in ROMAN:
        count, value = divmod(value, amount)
        parts.append(glyph * count)
    return "".join(parts)


def normalize(raw):
    """Fix a hand-edited or older file; see the plugin's lib/config.luau."""
    if not isinstance(raw, dict) or not isinstance(raw.get("groups"), list):
        return json.loads(json.dumps(DEFAULT))
    groups, bases, name_to_base = [], set(), {}
    for index, group in enumerate(raw["groups"]):
        if not isinstance(group, dict):
            continue
        legacy = not isinstance(group.get("base"), (int, float))
        base = index * SLOTS + 1 if legacy else int(group["base"])
        # Buffers are ten-slot blocks starting at 1: snap hand-edited bases onto
        # the grid, or two groups could end up owning the same workspace.
        base = max(1, base)
        base = (base - 1) // SLOTS * SLOTS + 1
        while base in bases:
            base += SLOTS
        bases.add(base)
        if isinstance(group.get("name"), str):
            name_to_base[group["name"]] = base
        numbers = []
        for value in group.get("workspaces") or []:
            try:
                number = int(value)
            except (TypeError, ValueError):
                continue
            if legacy:
                number = number - base + 1
            if 1 <= number <= SLOTS and number not in numbers:
                numbers.append(number)
        groups.append({"base": base, "workspaces": sorted(numbers)})
    if not groups:
        return json.loads(json.dumps(DEFAULT))
    groups.sort(key=lambda item: item["base"])
    active = raw.get("active")
    if isinstance(active, str):
        active = name_to_base.get(active)
    if not isinstance(active, int) or not any(group["base"] == active for group in groups):
        active = groups[0]["base"]
    return {"active": active, "groups": groups}


def load():
    try:
        with open(CONFIG, encoding="utf-8") as source:
            return normalize(json.load(source))
    except (OSError, ValueError):
        return normalize(None)


def save(cfg):
    os.makedirs(os.path.dirname(CONFIG), exist_ok=True)
    temporary = CONFIG + ".tmp"
    with open(temporary, "w", encoding="utf-8") as target:
        json.dump(cfg, target, indent=2)
        target.write("\n")
    os.replace(temporary, CONFIG)


def by_base(cfg, base):
    return next((group for group in cfg["groups"] if group["base"] == base), None)


def active(cfg):
    return by_base(cfg, cfg.get("active")) or cfg["groups"][0]


def label(cfg, group):
    return roman(cfg["groups"].index(group) + 1)


def system(group, number):
    if not 1 <= number <= SLOTS:
        raise ValueError(f"workspace {number} is outside 1..{SLOTS}")
    return group["base"] + number - 1


def local(group, system_id):
    number = system_id - group["base"] + 1
    return number if 1 <= number <= SLOTS else None


def current_system():
    try:
        result = subprocess.run(
            ["hyprctl", "-j", "activeworkspace"], capture_output=True, text=True
        )
    except OSError:
        return None
    if result.returncode != 0:
        return None
    try:
        return json.loads(result.stdout).get("id")
    except (ValueError, AttributeError):
        return None


def occupied():
    """System workspace id -> window count; None when hyprctl cannot answer."""
    try:
        result = subprocess.run(
            ["hyprctl", "-j", "workspaces"], capture_output=True, text=True
        )
    except OSError:
        return None
    if result.returncode != 0:
        return None
    try:
        return {item["id"]: item.get("windows") or 0 for item in json.loads(result.stdout)}
    except (ValueError, TypeError, KeyError, AttributeError):
        return None


def owner(cfg, system_id):
    if system_id is not None:
        for group in cfg["groups"]:
            if local(group, system_id) is not None:
                return group
    return active(cfg)


def reconcile(cfg, counts):
    """List exactly the workspaces that hold windows, as the plugin's widget
    does (see lib/config.luau), so an emptied one leaves the file here too."""
    changed = False
    for group in cfg["groups"]:
        numbers = []
        for system_id, windows in counts.items():
            number = local(group, system_id)
            if number is not None and windows > 0:
                numbers.append(number)
        numbers.sort()
        if numbers != group["workspaces"]:
            group["workspaces"] = numbers
            changed = True
    if changed:
        save(cfg)


def eval_lua(code):
    subprocess.run(["hyprctl", "eval", code], check=False)


# Lua-configured Hyprland: `hyprctl dispatch workspace N` is parsed as Lua and
# fails, so use the same hl.dsp dispatchers the Hyprland config uses.
def focus_workspace(system_id):
    eval_lua(f"hl.dispatch(hl.dsp.focus({{ workspace = {system_id} }}))")


def move_window(system_id, follow=True):
    extra = "" if follow else ", follow = false"
    eval_lua(f"hl.dispatch(hl.dsp.window.move({{ workspace = {system_id}{extra} }}))")


def slots(group, system_id=None):
    numbers = sorted(set(group["workspaces"]))
    if system_id is not None:
        number = local(group, system_id)
        if number is not None and number not in numbers:
            numbers.append(number)
            numbers.sort()
    return numbers


def focus(group, number=None):
    if number is not None:
        focus_workspace(system(group, number))
        return
    ids = [system(group, item) for item in slots(group)]
    # A group without windows still lands on its first workspace.
    if current_system() not in ids:
        focus_workspace(ids[0] if ids else system(group, 1))


def cycle(group, delta):
    current = current_system()
    numbers = slots(group, current)
    if not numbers:
        return
    number = local(group, current) if current is not None else None
    if number in numbers:
        position = numbers.index(number)
    else:
        position = len(numbers) if delta < 0 else -1
    target = numbers[max(0, min(len(numbers) - 1, position + delta))]
    focus_workspace(system(group, target))


def switch_to(cfg, index):
    group = cfg["groups"][index]
    cfg["active"] = group["base"]
    save(cfg)
    focus(group)


def switch_group(cfg, wanted):
    index = None
    try:
        index = int(wanted) - 1
    except ValueError:
        for position in range(len(cfg["groups"])):
            if roman(position + 1).lower() == wanted.lower():
                index = position
                break
    if index is None or not 0 <= index < len(cfg["groups"]):
        raise ValueError(f"unknown group: {wanted}")
    switch_to(cfg, index)


def main():
    args = sys.argv[1:]
    command = args[0] if args else "list"
    # Ask the compositor before reading the file, so nothing is overwritten
    # between the read and the save that may follow.
    counts = occupied()
    cfg = load()
    if counts is not None:
        reconcile(cfg, counts)
    system_id = current_system()
    group = owner(cfg, system_id)

    if command == "list":
        for item in cfg["groups"]:
            marker = "*" if item["base"] == cfg.get("active") else " "
            pairs = " ".join(
                f"{number}->{system(item, number)}" for number in item["workspaces"]
            )
            pool = f"{item['base']}-{item['base'] + SLOTS - 1}"
            print(f"{marker} {label(cfg, item)} [{pool}]: {pairs}")
    elif command in ("current", "status"):
        number = local(group, system_id) if system_id is not None else None
        print(f"{label(cfg, group)} {number if number is not None else '-'}")
    elif command == "focus" and len(args) == 2:
        focus(group, int(args[1]))
    elif command in ("focus-next", "focus-prev"):
        cycle(group, 1 if command == "focus-next" else -1)
    elif command in ("move", "move-silent") and len(args) == 2:
        move_window(system(group, int(args[1])), follow=command == "move")
    elif command == "group":
        if len(args) == 1:
            print(label(cfg, group))
        elif len(args) == 2:
            switch_group(cfg, args[1])
        else:
            sys.exit(USAGE)
    elif command in ("next", "prev"):
        index = cfg["groups"].index(group)
        step = 1 if command == "next" else -1
        switch_to(cfg, (index + step) % len(cfg["groups"]))
    elif command == "open":
        subprocess.run(["noctalia", "msg", "panel-toggle", PANEL], check=False)
    else:
        sys.exit(USAGE)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, IndexError) as error:
        print(f"workgroups: {error}", file=sys.stderr)
        sys.exit(2)
