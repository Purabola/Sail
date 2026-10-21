#!/usr/bin/env python3
"""Summarise an energy log from scripts/energy-log.swift.

    python3 scripts/energy-report.py ~/Library/Logs/Sail/energy-<date>.jsonl

Per app: average power and CPU, memory, and what that costs in battery per hour — overall,
while the app is in front (you're using it) and while it's in the background. The per-app
energy figure is what the kernel attributes to the app's processes (CPU/GPU work). The screen,
Wi-Fi and the rest of the Mac are shared and not included; the whole-Mac draw from the battery
is shown next to it for scale.
"""
import json
import sys
from collections import defaultdict


def main(path):
    rows = [json.loads(line) for line in open(path) if line.strip()]
    if not rows:
        sys.exit("no samples yet")
    hours = sum(r["interval"] for r in rows) / 3600
    full_wh = max((r["battery"].get("full_wh") or 0) for r in rows) or 45
    on_battery = [r for r in rows if not r["battery"]["plugged"] and r["battery"]["watts"] > 0]
    mac_watts = sum(r["battery"]["watts"] for r in on_battery) / len(on_battery) if on_battery else None
    charges = [r["battery"]["charge"] for r in on_battery]

    print(f"{len(rows)} samples over {hours:.2f} h ({rows[0]['interval']:.0f} s apart); "
          f"{len(on_battery) * rows[0]['interval'] / 3600:.2f} h on battery")
    if mac_watts:
        print(f"Whole Mac on battery: {mac_watts:.1f} W average, {mac_watts / full_wh * 100:.1f}% of a full "
              f"{full_wh:.0f} Wh battery per hour; charge went {charges[0]}% → {charges[-1]}%")
    print()

    apps = sorted({app for r in rows for app in r["apps"]})
    header = f"{'App':<16}{'when':<12}{'hours':>6}{'avg W':>8}{'Wh':>7}{'batt %/h':>9}{'share':>7}{'CPU %':>7}{'mem MB':>8}{'peak':>7}"
    print(header)
    print("-" * len(header))
    for app in apps:
        for label, keep in (("overall", lambda r: True),
                            ("in front", lambda r: r["front"] == app),
                            ("background", lambda r: r["front"] != app)):
            picked = [r for r in rows if app in r["apps"] and keep(r)]
            if not picked:
                continue
            seconds = sum(r["interval"] for r in picked)
            joules = sum(r["apps"][app]["energy_j"] for r in picked)
            cpu = sum(r["apps"][app]["cpu_s"] for r in picked)
            memory = [r["apps"][app]["memory_mb"] for r in picked]
            watts = joules / seconds
            # Share of the whole Mac's battery draw over the same samples (on battery only).
            battery_rows = [r for r in picked if not r["battery"]["plugged"] and r["battery"]["watts"] > 0]
            share = ""
            if battery_rows:
                app_j = sum(r["apps"][app]["energy_j"] for r in battery_rows)
                mac_j = sum(r["battery"]["watts"] * r["interval"] for r in battery_rows)
                share = f"{app_j / mac_j * 100:.1f}%"
            print(f"{app if label == 'overall' else '':<16}{label:<12}{seconds / 3600:>6.2f}{watts:>8.2f}"
                  f"{joules / 3600:>7.2f}{watts / full_wh * 100:>9.2f}{share:>7}{cpu / seconds * 100:>7.1f}"
                  f"{sum(memory) / len(memory):>8.0f}{max(memory):>7.0f}")
        print()

    # Head-to-head, if another browser was also used in front for a while.
    def front_watts(app):
        picked = [r for r in rows if r["front"] == app and app in r["apps"]]
        seconds = sum(r["interval"] for r in picked)
        return (sum(r["apps"][app]["energy_j"] for r in picked) / seconds, seconds) if seconds >= 600 else (None, seconds)

    sail, sail_s = front_watts("Sail")
    for other in apps:
        if other == "Sail" or sail is None:
            continue
        theirs, their_s = front_watts(other)
        if theirs:
            saved = theirs - sail
            print(f"Sail vs {other} while in use: {sail:.2f} W vs {theirs:.2f} W "
                  f"({saved / theirs * 100:+.0f}% {'less' if saved > 0 else 'more'} for Sail), "
                  f"≈ {saved / full_wh * 100:.2f}% battery per hour saved "
                  f"(from {sail_s / 3600:.1f} h of Sail and {their_s / 3600:.1f} h of {other} in front)")
    if sail is None:
        print("Use Sail in front for at least 10 minutes for the in-use figures.")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else sys.exit(__doc__))
