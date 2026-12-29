"""Reconcile a native simulator capture with the known RGB-D input before YCbCr packing."""
import io
import json
from pathlib import Path
import struct
import sys
import zlib

import numpy as np
from PIL import Image


def unpack(path):
    with open(path, "rb") as f:
        assert f.readline() == b"RAUMSCAN-2\n"

        def block():
            size, crc = struct.unpack("<II", f.read(8))
            data = f.read(size)
            assert len(data) == size and zlib.crc32(data) == crc
            return data

        project = json.loads(block())
        cloud = np.frombuffer(block(), [("xyz", "<f4", (3,)), ("rgb", "3u1")])
        assert len(cloud) == project["count"] and project["frameCount"] == 28
        assert np.allclose(cloud["xyz"].min(axis=0), project["extent"]["low"])
        assert np.allclose(cloud["xyz"].max(axis=0), project["extent"]["high"])
        files = []
        for i in range(project["frameCount"]):
            header = json.loads(block())
            data = np.frombuffer(block(), [("z", "<f4"), ("rgb", "3u1"), ("v", "u1")])
            img = Image.open(io.BytesIO(block()))
            assert img.size == (header["imageWidth"], header["imageHeight"])
            img.load()
            files.append((header, data.reshape(header["height"], header["width"]), img))
        if project.get("hasViewData"):
            packed=np.frombuffer(block(),dtype=np.int8).reshape((-1,4))
            assert len(packed)==len(cloud)
            assert np.all((packed[:,3]>=1)&(packed[:,3]<=3))
            assert np.abs(np.linalg.norm(packed[:,:3].astype(float),axis=1)-127).max()<1.1
        assert not f.read(1)
        return project, cloud, files


def verify(path):
    project, cloud, frames = unpack(path)
    ref = Path(__file__).resolve().parents[1] / "App/Assets.xcassets/Practice.dataset/Orbit.raumscan"
    _, original, inputs = unpack(ref)
    assert len(cloud) > 21500
    assert np.allclose(project["extent"]["high"], original["xyz"].max(axis=0), atol=0.005)
    assert np.allclose(project["extent"]["low"], original["xyz"].min(axis=0), atol=0.005)
    assert np.ptp(cloud["rgb"].astype(int), axis=1).mean() > 25
    raw_errors, jpeg_errors = [], []
    rays, positions = [], []
    for i, ((h, pixels, photo), (request, source, _)) in enumerate(zip(frames, inputs)):
        assert h["viaAR"] and not h["gray"] and h["hasImage"]
        assert photo.format == "JPEG" and photo.size == (240, 320)
        assert not photo.getexif().get(0x8825)
        assert h["seconds"] == i * 0.5
        assert np.allclose(h["intrinsics"], request["intrinsics"])
        pose = np.asarray(h["cameraToScan"]).reshape(4, 4).T
        assert np.allclose(pose, np.asarray(request["cameraToScan"]).reshape(4, 4).T, atol=1e-6)
        positions.append(pose[:3, 3])
        assert np.array_equal(pixels["v"], source["v"])
        good = pixels["v"] != 0
        assert np.array_equal(pixels["z"][good], source["z"][good])
        rgb = source["rgb"][good].astype(float)
        raw_errors.append(np.abs(pixels["rgb"][good] - rgb))
        # The JPEG coexists with the original sensor-order depth. Check its
        # orientation as well as color, allowing for 4:2:0 and lossy encoding.
        decoded = np.rot90(np.array(photo.convert("RGB")), 1).astype(float)
        shrunk = decoded.reshape(h["height"], 2, h["width"], 2, 3).mean(axis=(1, 3))
        jpeg_errors.append(np.abs(shrunk[good] - rgb))
        fx, fy, cx, cy = h["intrinsics"]
        y, x = np.where(good)
        local = np.column_stack((((x + 0.5) / h["width"] - cx) / fx,
                                 (cy - (y + 0.5) / h["height"]) / fy, -np.ones_like(x)))
        local *= pixels["z"][good, None]
        rays.append(local @ pose[:3, :3].T + pose[:3, 3])
    assert np.array_equal(positions[0], np.zeros(3))
    assert np.ptp(positions, axis=0).min() > .25
    raw = np.concatenate(raw_errors)
    jpg = np.concatenate(jpeg_errors)
    print("28 poses, 28 upright JPEGs,", len(raw), "matched RGB-D rays,", len(cloud), "scan points")
    print("mean absolute RGB error", raw.mean(), "max", raw.max(), "JPEG mean", jpg.mean())
    assert raw.mean() <= 1 and raw.max() <= 2 and jpg.mean() <= 12
    # Match the saved points against real input rays, allowing a rounding
    # difference at a micrometre boundary.
    rays = np.concatenate(rays)
    def bins(p):
        return {tuple(row) for row in np.rint(p.astype(float) * 10000).astype(int)}
    matched = len(bins(cloud["xyz"]) & bins(rays))
    print("points present to 0.1 mm rounding", matched)
    assert matched > len(cloud) * .99


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
