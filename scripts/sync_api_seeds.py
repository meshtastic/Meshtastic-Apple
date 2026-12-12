#!/usr/bin/env python3
"""Refresh the bundled API seeds the app falls back to offline.

Each seed is written exactly as served, and only when its parsed content differs from the
bundled copy. A response that fails its guard leaves the bundled copy alone, so a degraded
API never replaces a good seed. DeviceHardware.json is synced by download_images.py instead,
since it travels with the device images.

Exits 1 when a fetch or guard fails, so the workflow run shows it.
"""

import json
import os
import re
import sys
import urllib.request

RESOURCES_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Meshtastic", "Resources")
REQUEST_TIMEOUT = 30


def event_firmware_ok(doc):
    return doc.get("version") == 2 and isinstance(doc.get("editions"), list) and len(doc["editions"]) > 0


def urls_ok(doc):
    # msh.to's own catalog, not api's resource/deviceLinks: the app decodes this
    # { Routes, Marketplaces } shape (MshToUrlsFile).
    return isinstance(doc.get("Routes"), list) and len(doc["Routes"]) > 0 and isinstance(doc.get("Marketplaces"), dict)


def is_str_list(value):
    return isinstance(value, list) and all(isinstance(v, str) for v in value)


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def is_uint32(value):
    return isinstance(value, int) and not isinstance(value, bool) and 0 <= value <= 0xFFFFFFFF


def mqtt_entry_ok(entry):
    # MqttRootDirectory.Entry: root and name required, the rest optional but typed.
    return (
        isinstance(entry, dict)
        and isinstance(entry.get("root"), str)
        and isinstance(entry.get("name"), str)
        and ("subdivisions" not in entry or is_str_list(entry["subdivisions"]))
        and ("center" not in entry or (isinstance(entry["center"], list) and all(is_number(c) for c in entry["center"])))
        and ("radiusKm" not in entry or is_number(entry["radiusKm"]))
    )


def mqtt_roots_ok(doc):
    # Mirrors MqttRootDirectory.decode: a document it cannot decode, or one without
    # subdivision names, would leave the bundled directory empty.
    entries = doc.get("entries", [])
    neighbors = doc.get("neighbors", {})
    segments = doc.get("subdivisionSegments")
    return (
        isinstance(entries, list)
        and all(mqtt_entry_ok(e) for e in entries)
        and isinstance(neighbors, dict)
        and all(is_str_list(v) for v in neighbors.values())
        and isinstance(segments, dict)
        and all(isinstance(names, dict) and all(isinstance(v, str) for v in names.values()) for names in segments.values())
        and any(segments.values())
    )


HEX_DIGEST = re.compile(r"[0-9a-f]{64}")
SAFE_SLUG = re.compile(r"[A-Za-z0-9_.-]+")
SAFE_UF2 = re.compile(r"[A-Za-z0-9._-]+\.uf2")
SAFE_ZIP = re.compile(r"[A-Za-z0-9._-]+\.zip")
PLAIN_TAG = re.compile(r"\d{1,3}\.\d{1,3}\.\d{1,3}")
RELEASE_BASE = re.compile(r"https://github\.com/meshtastic/nRF52_Bootloader/releases/download/[A-Za-z0-9._-]+")
SOFT_DEVICES = {"6.1.1", "7.3.0"}


def matches(pattern, value):
    return isinstance(value, str) and pattern.fullmatch(value) is not None


def erase_row_ok(row):
    return (
        isinstance(row, dict)
        and matches(SAFE_UF2, row.get("fileName"))
        and matches(HEX_DIGEST, row.get("sha256"))
        and all(key not in row or is_uint32(row[key]) for key in ("expectedFirstTargetAddress", "expectedFamilyId"))
    )


def ble_row_ok(row, tag, base):
    # The app drops a bad row silently, so a seed carrying one would lose that board's
    # Bluetooth upgrade without failing anything.
    return (
        isinstance(row, dict)
        and matches(SAFE_SLUG, row.get("otafixBoardSlug"))
        and row.get("softDevice") in SOFT_DEVICES
        and isinstance(row.get("bleModel"), str) and row["bleModel"].strip() != ""
        and matches(HEX_DIGEST, row.get("sha256"))
        and matches(PLAIN_TAG, tag) and all(int(part) <= 255 for part in tag.split("."))
        and matches(RELEASE_BASE, base)
        and matches(SAFE_ZIP, f"{row['otafixBoardSlug']}_bootloader-{tag}_s140_{row['softDevice']}.zip")
    )


def maintenance_uf2_ok(doc):
    # Mirrors MaintenanceUf2ManifestPayload's decode and isStructurallyValid. The sync PR runs
    # no unit tests, and a seed the app refuses leaves every board without an image offline.
    tag = doc.get("otafixReleaseTag")
    base = doc.get("otafixBase")
    rows = doc.get("otafixByBoardId")
    targets = doc.get("otafixSupportedTargets")
    ble = doc.get("otafixBleDfuByTarget", {})
    erase = doc.get("erase", {})
    if not (
        is_uint32(doc.get("manifestVersion")) and doc["manifestVersion"] == 1
        and isinstance(tag, str) and tag and "/" not in tag and ".." not in tag
        and isinstance(base, str) and base.startswith("https://")
        and isinstance(rows, dict) and rows
        and is_str_list(targets) and targets
        and isinstance(ble, dict)
        and isinstance(erase, dict)
    ):
        return False
    for row in rows.values():
        if not (isinstance(row, dict) and matches(SAFE_SLUG, row.get("otafixBoardSlug")) and matches(HEX_DIGEST, row.get("sha256"))):
            return False
        overrides = row.get("targetOverrides", {})
        if not isinstance(overrides, dict):
            return False
        for override in overrides.values():
            if not (
                isinstance(override, dict)
                and isinstance(override.get("otafixBoardSlug"), str)
                and matches(SAFE_UF2, f"update-{override['otafixBoardSlug']}_bootloader-{tag}_nosd.uf2")
                and matches(HEX_DIGEST, override.get("sha256"))
            ):
                return False
    nrf52 = erase.get("nrf52", {})
    if not isinstance(nrf52, dict):
        return False
    erase_rows = list(nrf52.values()) + [r for r in (erase.get("nrf52Bootloader"), erase.get("rp2040")) if r is not None]
    return all(erase_row_ok(r) for r in erase_rows) and all(ble_row_ok(r, tag, base) for r in ble.values())


SEEDS = [
    ("event_firmware.json", "https://api.meshtastic.org/resource/eventFirmware", event_firmware_ok),
    ("urls.json", "https://msh.to/api/urls", urls_ok),
    ("mqtt_roots.json", "https://api.meshtastic.org/resource/mqttRoots", mqtt_roots_ok),
    ("maintenance_uf2.json", "https://api.meshtastic.org/resource/maintenanceUf2", maintenance_uf2_ok),
]


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "Meshtastic-Apple seed sync"})
    with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT) as response:
        return response.read()


def read_bundled(path):
    """The bundled seed's parsed content, or None when it is missing or not JSON."""
    try:
        with open(path, "rb") as existing:
            return json.loads(existing.read())
    except (OSError, ValueError):
        return None


def sync(file_name, url, guard):
    path = os.path.join(RESOURCES_DIR, file_name)
    try:
        body = fetch(url)
        doc = json.loads(body)
    except Exception as error:  # noqa: BLE001 - any fetch or parse failure keeps the seed
        print(f"{file_name}: fetch failed ({error}); keeping the bundled copy", file=sys.stderr)
        return False
    if not isinstance(doc, dict) or not guard(doc):
        print(f"{file_name}: degraded response from {url}; keeping the bundled copy", file=sys.stderr)
        return False

    if read_bundled(path) == doc:
        print(f"{file_name}: up to date")
        return True
    with open(path, "wb") as out:
        out.write(body)
    print(f"{file_name}: updated from {url}")
    return True


def main():
    results = [sync(*seed) for seed in SEEDS]
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
