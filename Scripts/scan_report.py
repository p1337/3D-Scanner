#!/usr/bin/env python3
"""Read local JSON, a compact diagnostic ZIP or a RAUMSCAN-2 metadata block.

The output includes no project titles, paths, coordinates, images, dates, IDs
or free-form strings from the input. All values refer to one saved scan.
"""
import argparse
import json
import math
from pathlib import Path
import struct
import zlib
import zipfile

MAGIC = b"RAUMSCAN-2\n"
LIMIT = 1_048_576


def checked(value, lower=0, upper=10**14, integer=True):
    if (type(value) not in (int, float) or (integer and type(value) is not int)
            or not lower <= value <= upper or not math.isfinite(value)):
        raise ValueError("invalid measurement")
    return value


def dictionary(value):
    if not isinstance(value, dict):
        raise ValueError("invalid structure")
    return value


def load(path):
    with path.open("rb") as f:
        signature = f.read(len(MAGIC))
        archive = signature == MAGIC
        if signature.startswith(b"PK\x03\x04"):
            # Read the one small stored log. Never unpack paths, images or the
            # point cloud. Camera ZIPs and unrelated archives are rejected.
            checked(f.seek(0, 2), 1, 16*1024*1024)
            f.seek(0)
            with zipfile.ZipFile(f) as packet:
                if sorted(packet.namelist()) != ["Ansichten.jpg", "Protokoll.json", "Punktwolke.ply"]:
                    raise ValueError("unexpected archive")
                info = packet.getinfo("Protokoll.json")
                if info.compress_type != zipfile.ZIP_STORED or info.flag_bits & 1:
                    raise ValueError("unexpected log format")
                checked(info.file_size, 1, LIMIT)
                if info.compress_size != info.file_size:
                    raise ValueError("invalid log length")
                data = packet.read(info)
        elif archive:
            size, crc = struct.unpack("<II", f.read(8))
            checked(size, 1, LIMIT)
            data = f.read(size)
            if len(data) != size or zlib.crc32(data) != crc:
                raise ValueError("invalid header")
        else:
            f.seek(0)
            data = f.read(LIMIT+1)
            checked(len(data), 1, LIMIT)
    meta = dictionary(json.loads(data))
    if archive:
        return {"pointCount": meta["count"], "frameCount": meta.get("frameCount", 0),
                "capture": meta.get("captureLog"), "retiredPoints": meta.get("retiredPoints"),
                "correctedFrames": meta.get("correctedFrames")}
    checked(meta["schema"], 1, 2)
    return meta


def sensor_summary(meta):
    reasons = {"waiting": "Sensor startet", "permission": "Kamerazugriff fehlt",
               "stopped": "Kein aktuelles Kamerasignal", "calibration": "Kalibrierung fehlt",
               "noMap": "Keine Tiefenkarte", "near": "Motiv zu nah", "far": "Motiv zu weit",
               "lowConfidence": "Geringe Zuverlässigkeit", "noReturn": "Zu wenige Messwerte",
               "flat": "Wenig Struktur", "ready": "Tiefe verfügbar"}
    mode = "LiDAR S/W" if meta["direct"] is True else "Automatik"
    result = [f"Sensor · Build {checked(meta['exportBuild'])} · {mode}", reasons[meta["reason"]]]
    elapsed = checked(meta["elapsedMS"], 0, 86_400_000)
    if meta.get("needsMotion") is True:
        result.append("Bewegungsdaten fehlen.")
    for field, title in (("lastFrameMS", "Letztes Bild"), ("lastGoodMS", "Letzte gültige Tiefe")):
        if meta.get(field) is not None:
            result.append(f"{title} vor {checked(meta[field], 0, elapsed)/1000:.2f} s")
    rows = meta["readings"]
    if not isinstance(rows, list) or len(rows) > 96:
        raise ValueError("invalid sensor log")
    previous = -1
    coverage = []
    missing = dim = total = near = far = rejected = empty = 0
    for row in rows:
        item = dictionary(row)
        ms = checked(item["milliseconds"], previous+1, elapsed)
        if len(rows)>1 and ms < elapsed-30_000:
            raise ValueError("invalid sensor window")
        previous = ms
        w, h = checked(item["width"], 0, 2048), checked(item["height"], 0, 2048)
        valid = checked(item["valid"], 0, w*h)
        if not w or not h:
            missing += 1
        else:
            coverage.append(valid/(w*h))
        dim += int(item.get("dim") is True)
        n = checked(item["tested"], 0, 1_500_000)
        numbers = [checked(item[k], 0, n) for k in ("accepted", "near", "far", "rejected", "empty")]
        if sum(numbers) != n:
            raise ValueError("inconsistent sensor counts")
        total += n
        near += numbers[1]
        far += numbers[2]
        rejected += numbers[3]
        empty += numbers[4]
    if rows:
        result.append(f"{len(rows)} Stichproben · {missing} ohne Tiefenkarte · {dim} mit zu wenig Licht")
    elif meta.get("lastFrameMS") is None:
        result.append("Noch kein Kamerabild eingetroffen.")
    else:
        result.append("Keine aktuellen Sensorwerte.")
    if coverage:
        result.append(f"{100*sum(coverage)/len(coverage):.1f} % gültige Tiefe bei verfügbarem Tiefenbild")
    if total:
        result.append(f"{total} geprüfte Strahlen · {near} zu nah · {far} zu weit · "
                      f"{rejected} unsicher · {empty} leer")
    return result


def summary(meta):
    if meta.get("kind") == "sensor":
        return sensor_summary(meta)
    count = checked(meta["pointCount"], 1, 750_000)
    frames = checked(meta["frameCount"])
    result = [f"{count} Punkte · {frames} Tiefenbilder"]
    if meta.get("visiblePoints") is not None:
        visible = checked(meta["visiblePoints"], 0, count)
        if visible < count:
            result.append(f"{visible} Punkte im sichtbaren Ausschnitt")
    if meta.get("frameSummary") is not None:
        f = dictionary(meta["frameSummary"])
        sampled = checked(f["sampled"], 0, min(frames, 512))
        unreadable = checked(f["unreadable"], 0, min(frames, 512)-sampled)
        if sampled:
            photos = checked(f["photos"], 0, sampled)
            gray = checked(f["grayscale"], 0, sampled)
            result.append(f"{sampled} Bildköpfe ausgewertet · {photos} Fotos · {gray} in S/W")
            for key, label in (("depthFraction", "gültige Tiefe"), ("overlap", "Überlappung")):
                if f.get(key) is not None:
                    percent = 100*checked(f[key], 0, 1, False)
                    result.append(f"Bildmittel · {percent:.1f} % {label}")
        if unreadable:
            result.append(f"{unreadable} Bildköpfe konnten nicht gelesen werden")
    if meta.get("correctedFrames") is not None and meta.get("retiredPoints") is not None:
        corrected = checked(meta["correctedFrames"])
        retired = checked(meta["retiredPoints"])
        poses = "Position" if corrected == 1 else "Positionen"
        points = "alter Punkt" if retired == 1 else "alte Punkte"
        result.append(f"{corrected} {poses} korrigiert · {retired} {points} entfernt")
    if meta.get("selected") is not None:
        selected = dictionary(meta["selected"])
        if selected.get("faces") is not None and selected.get("pitchMM") is not None:
            pitch = checked(selected["pitchMM"], 0, 10000, False)
            result.append(f"{checked(selected['faces'])} Dreiecke · {pitch:.2f} mm Raster")
        if selected.get("texturePercent") is not None and selected.get("photos"):
            result.append(f"{checked(selected['photos'])} Fotos · "
                          f"{checked(selected['texturePercent'], 0, 100)} % der Dreiecke mit Textur")
    if meta.get("capture") is None:
        return result + ["Keine zeitliche Messstatistik gespeichert."]
    cap = dictionary(meta["capture"])
    elapsed = checked(cap["elapsed"], 0, 86400)
    interval = checked(cap["interval"], 2, 4096)
    windows = cap["windows"]
    if not isinstance(windows, list) or len(windows) > 120:
        raise ValueError("invalid timeline")
    interruptions = checked(cap["interrupted"])
    term = "Unterbrechung" if interruptions == 1 else "Unterbrechungen"
    result.append(f"Build {checked(cap['build'])} · {elapsed} s · {interruptions} {term}")
    if cap.get("writeIssue") is True:
        result.append("Beim Speichern der Einzelbilder gab es eine Warnung.")
    last = -1
    lost = []
    hot = 0
    tracked = 0
    untracked = 0
    gray = 0
    matches = 0
    registered = 0
    before = 0
    after = 0
    peak = 0
    peak_time = 0
    confirmed = 0
    samples = 0
    overlap = 0
    for row in windows:
        w = dictionary(row)
        start = checked(w["second"], last+1, elapsed)
        last = start
        ok, bad = checked(w["tracked"]), checked(w["untracked"])
        tracked += ok
        untracked += bad
        gray += checked(w["gray"], 0, ok+bad)
        hot += checked(w["warm"])
        if bad:
            lost.append((bad, start))
        if w.get("alignment") is None:
            continue
        a = dictionary(w["alignment"])
        matched = checked(a["matchedFrames"])
        matches += matched
        overlap += checked(a["overlapPermilleSum"], 0, 1000*matched)
        adjusted = checked(a["adjustments"], 0, matched)
        registered += adjusted
        errors = checked(a["residualBeforeMicrons"], 0, adjusted*100_000)
        before += errors
        after += checked(a["residualAfterMicrons"], 0, errors)
        used = checked(a["samples"])
        samples += used
        confirmed += checked(a["confirmed"], 0, used)
        shift = checked(a["maxShiftMicrons"], 0, 100_000)
        if shift > peak:
            peak, peak_time = shift, start
    if tracked+untracked:
        result.append(f"{tracked} von {tracked+untracked} Abtastungen mit Position · "
                      f"{gray} in S/W · {hot} bei reduzierter Leistung")
    if lost:
        for bad, start in sorted(lost, key=lambda x: -x[0])[:3]:
            result.append(f"Ab {start} s · {bad} fehlende Positionen im {interval}-s-Fenster")
    if samples:
        result.append(f"{100*confirmed/samples:.1f} % bestätigte Tiefenmessungen")
    if matches:
        result.append(f"{matches} Bilder mit Punktzuordnung · "
                      f"{overlap/(10*matches):.1f} % mittlere Überlappung")
    if registered:
        noun = "Korrektur" if registered == 1 else "Korrekturen"
        result.append(f"{registered} {noun} · mittlere Abweichung "
                      f"{before/(1000*registered):.2f} → {after/(1000*registered):.2f} mm")
        if peak:
            result.append(f"Größte Verschiebung {peak/1000:.2f} mm im Zeitfenster ab {peak_time} s")
        result.append("Die Abweichungen beziehen sich auf die verglichenen Flächen. "
                      "Die absolute Messgenauigkeit erfordert einen externen Vergleich.")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Lokale RaumScan-Diagnose ohne Fotos und Standortangaben")
    parser.add_argument("datei", type=Path, help="Protokoll (.json), Kompakte Diagnose (.zip) oder Projekt (.raumscan)")
    try:
        print("\n".join(summary(load(parser.parse_args().datei))))
    except (OSError, KeyError, TypeError, ValueError, UnicodeError, struct.error,
            OverflowError, RecursionError, RuntimeError, zipfile.BadZipFile, EOFError):
        parser.exit(1, "Das Protokoll oder der Projektkopf ist unvollständig oder ungültig.\n")
