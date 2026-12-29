"""Smoke-test RaumScan's Orbit exports with PrusaSlicer, without any printer.

Use the output of round_stand.py or the simulator's QA/export directory.
Use --editor to also exercise the HD preset proposed by the first gear tap.
Do not pass unrelated 3MF projects to this test. Only use RaumScan fixtures.
"""
from pathlib import Path
import argparse
import os
import re
import subprocess
import tempfile


def slicer(tmp, *args):
    command = [os.environ.get("PSLICER", "prusa-slicer"), "--datadir", str(tmp), *args]
    result = subprocess.run(command, cwd=tmp, timeout=360, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, env={**os.environ, "LC_ALL": "C"})
    if result.returncode or re.search(r"\b(warning|error|repair|empty layer|floating)\b", result.stdout, re.I):
        raise RuntimeError(result.stdout[-2400:])
    return result.stdout


def inspect(tmp, path, height):
    info = slicer(tmp, "--info", str(path))
    data = dict(re.findall(r"^(\w+) =\s*(\S+)", info, re.M))
    assert data.get("manifold") == "yes" and data.get("number_of_parts") == "1", info
    dims = tuple(float(data[f"size_{axis}"]) for axis in "xyz")
    assert max(dims[:2]) < 198 and abs(dims[2] - height) < 0.001, dims
    if height in (115, 185):
        # The 110 mm Max example and the 180 mm HD proposal are different meshes.
        diameter = 101.612 if height == 115 else 165.087
        assert abs(dims[0] - dims[1]) < 0.001 and abs(dims[0] - diameter) < 0.5, dims
    return int(data["number_of_facets"]), dims


def toolpaths(tmp, path, height):
    out = tmp / "test.gcode"
    slicer(tmp, "--threads", "2", "--export-gcode", "--center", "110,110",
           "--bed-shape", "0x0,220x0,220x220,0x220", "--nozzle-diameter", "0.4",
           "--layer-height", "0.2", "--first-layer-height", "0.2", "--perimeters", "3",
           "--filament-diameter", "1.75", "--fill-density", "15%", "--support-material",
           "--output", str(out), str(path))
    raw = out.read_bytes()
    out.unlink()
    layers = [float(val) for val in re.findall(rb"^;Z:([0-9.]+)", raw, re.M)]
    assert layers and layers[0] == 0.2 and abs(layers[-1] - height) < 0.21, path
    assert all(0 < upper - lower < 0.21 for lower, upper in zip(layers, layers[1:])), path
    assert b";TYPE:External perimeter" in raw and b";TYPE:Support material" in raw, path
    # The entire 5 mm pedestal needs external walls, not just removable supports.
    if height in (115, 185):
        base = raw.split(b";LAYER_CHANGE")[1:26]
        assert len(base) == 25 and all(b";TYPE:External perimeter" in layer for layer in base)
    print(f"{path.name} · {len(layers)} layers · {layers[-1]} mm · supports present", flush=True)
    return layers


def verify(folder, motif=110):
    for name, height in (("Orbit-Rund", motif + 5), ("Orbit-Ohne", motif)):
        outputs = []
        for extension in (".3mf", ".stl"):
            path = folder / (name + extension)
            if not path.is_file():
                raise FileNotFoundError(path)
            with tempfile.TemporaryDirectory() as work:
                tmp = Path(work).resolve()
                outputs.append((inspect(tmp, path, height), toolpaths(tmp, path, height)))
        assert outputs[0] == outputs[1], f"{name}: mismatched geometry or layers"
        print(f"{name} · 3MF and STL match in dimensions, facet count and layer heights", flush=True)


def verify_editor():
    # Keep generated files separate from the downloadable 110 mm examples.
    import practice
    import print_colors
    import print_mesh
    import round_stand
    with tempfile.TemporaryDirectory() as work:
        lib = print_colors.api(print_mesh.library(work))
        project, orbit = practice.read()
        folder = Path(work).resolve() / "editor"
        for stand in (True, False):
            round_stand.check(lib, orbit["xyz"], project["voxelSize"], 180, stand, 0,
                              orbit["rgb"], folder, feet=True)
        verify(folder, 180)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?")
    parser.add_argument("--editor", action="store_true", help="Build and slice the 180 mm HD preset")
    args = parser.parse_args()
    if not (args.folder or args.editor):
        parser.error("Provide the simulator export directory or --editor")
    if args.folder:
        verify(args.folder.resolve())
    if args.editor:
        verify_editor()
