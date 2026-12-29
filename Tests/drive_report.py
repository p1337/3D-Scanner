#!/usr/bin/env python3
"""Check stats on logs and on the header of a full backup without loading photos."""
import json
from pathlib import Path
import struct
import sys
import tempfile
import zlib
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
import scan_report as report

row = {"second": 0, "tracked": 20, "untracked": 4, "gray": 7, "warm": 3,
       "alignment": {"samples": 1000, "confirmed": 350, "retired": 223,
                     "matchedFrames": 16, "adjustments": 2, "overlapPermilleSum": 13440,
                     "residualBeforeMicrons": 14000, "residualAfterMicrons": 3300,
                     "maxShiftMicrons": 7200, "maxRotationMillidegrees": 420}}
cap = {"build": 31, "elapsed": 4, "direct": False, "interval": 2, "interrupted": 1,
       "windows": [row, dict(row, second=2, untracked=6)]}
log = {"schema": 2, "pointCount": 2345, "frameCount": 8, "capture": cap,
       "selected": {"faces": 913, "pitchMM": 4.1, "photos": 7, "texturePercent": 95}}
project = {"name": "PRIVATE EXAMPLE", "id": "NOT FOR PUBLICATION", "location": [12, 31],
           "count": 2345, "frameCount": 8, "captureLog": cap}


def rejected(call):
    try:
        call()
    except (ValueError, KeyError, TypeError, struct.error):
        return
    raise AssertionError("invalid input accepted")


with tempfile.TemporaryDirectory() as output:
    path = Path(output) / "test.json"
    path.write_text(json.dumps(log), encoding="utf-8")
    lines = "\n".join(report.summary(report.load(path)))
    for expected in ["4 Korrekturen", "7.00 → 1.65", "Ab 2 s · 6", "84.0 %", "35.0 %", "95 %"]:
        assert expected in lines, lines
    old = dict(log, schema=1, capture=dict(cap, windows=[dict(row, alignment=None)]))
    assert "Korrekturen" not in "\n".join(report.summary(old))
    frames = dict(sampled=7, photos=6, grayscale=1, manual=0, masked=0, unreadable=1,
                  depthFraction=.32, overlap=.714)
    hist = dict(log,visiblePoints=143,frameSummary=frames)
    detail = "\n".join(report.summary(hist))
    for value in ["143 Punkte im sichtbaren Ausschnitt", "7 Bildköpfe", "32.0 % gültige Tiefe", "71.4 % Überlappung"]:
        assert value in detail
    rejected(lambda: report.summary(dict(log,visiblePoints=4000)))
    rejected(lambda: report.summary(dict(log,frameSummary=dict(frames,unreadable=2))))
    rejected(lambda: report.summary(dict(log,frameSummary=dict(frames,grayscale=8))))
    rejected(lambda: report.summary(dict(log,frameSummary=dict(frames,depthFraction=float("nan")))))
    for method, name, ok in [(zipfile.ZIP_STORED, "Protokoll.json", True),
                              (zipfile.ZIP_STORED, "../Protokoll.json", False),
                              (zipfile.ZIP_DEFLATED, "Protokoll.json", False)]:
        with zipfile.ZipFile(path, "w", compression=method) as packet:
            packet.writestr(name,json.dumps(log))
            packet.writestr("Punktwolke.ply", b"private points")
            packet.writestr("Ansichten.jpg", b"private overview")
        if ok:
            assert report.load(path) == log
        else:
            rejected(lambda: report.load(path))
    metadata = json.dumps(project).encode()
    full = report.MAGIC + struct.pack("<II", len(metadata), zlib.crc32(metadata)) + metadata
    path.write_bytes(full + b"unread block")
    lines = "\n".join(report.summary(report.load(path)))
    assert "2345 Punkte" in lines and "PRIVATE" not in lines and "PUBLICATION" not in lines
    path.write_bytes(full[:-1])
    rejected(lambda: report.load(path))
    path.write_bytes(full[:-1]+b"0")
    rejected(lambda: report.load(path))
    path.write_bytes(b" "*report.LIMIT+b"1")
    rejected(lambda: report.load(path))
    rejected(lambda: report.summary(dict(log, pointCount=-1)))
    rejected(lambda: report.summary(dict(log, capture=dict(cap, windows=[row, row]))))
    rejected(lambda: report.summary(dict(log, frameCount=project["name"])))
    rejected(lambda: report.summary(dict(log, selected={"faces": 2, "pitchMM": float("inf")})))
sensor = dict(schema=2, kind="sensor", exportBuild=41, reason="permission", direct=False, needsMotion=False,
              elapsedMS=5000,readings=[])
assert "Kamerazugriff fehlt" in report.summary(sensor)
sample = dict(milliseconds=3500, width=160, height=120, valid=9600, dim=True, tested=100,
              near=10,far=8,rejected=2,accepted=70,empty=10)
sampled = dict(sensor, reason="stopped", lastFrameMS=1500, readings=[sample])
summary = "\n".join(report.summary(sampled))
assert "Letztes Bild vor 1.50" in summary and "50.0 % gültige Tiefe" in summary and "10 zu nah" in summary
rejected(lambda: report.summary(dict(sensor,reason="PRIVATE")))
rejected(lambda: report.summary(dict(sampled,readings=[dict(sample,near=999)])))
rejected(lambda: report.summary(dict(sampled,readings=[sample,sample])))
rejected(lambda: report.summary(dict(sampled,readings=[sample]*97)))
print("Report · sensor startup, permission, missing stream and signal validation OK")
print("Report · legacy, 2 windows, source privacy and invalid metadata OK")
