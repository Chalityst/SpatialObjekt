"""Builds a textured mesh from refined cameras, using OpenMVS."""

import shutil
import subprocess
import time
from pathlib import Path

from .scan import ScanError

# How many times photos are halved before depth matching (each step is about 4x faster), and how
# many extra passes check each photo's depth against its neighbours.
QUALITY = {"draft": (2, 0), "normal": (1, 1), "high": (0, 2)}


TOOLS = ("InterfaceCOLMAP", "DensifyPointCloud", "ReconstructMesh", "TextureMesh")


def check_tools():
    for tool in TOOLS:
        if shutil.which(tool) is None:
            raise ScanError(f"{tool} isn't installed. Start this with pixi: pixi run build ...")


def _run(step: str, tool: str, arguments: list, work: Path):
    log = work / f"{tool}.txt"
    print(f"  {step}...", end="", flush=True)
    start = time.monotonic()
    with log.open("w", encoding="utf-8") as output:
        result = subprocess.run([shutil.which(tool), "-w", ".", *map(str, arguments)], cwd=work,
                                stdout=output, stderr=subprocess.STDOUT)
    if result.returncode != 0:
        print()
        raise ScanError(f"{tool} failed while {step.lower()}. Its log is in {log}.")
    print(f" {(time.monotonic() - start) / 60:.1f} min")


def reconstruct(colmap: Path, work: Path, quality: str, triangles: int) -> Path:
    """Returns the textured mesh as an .obj, in ARKit's world axes and metres."""
    folder = work / "mvs"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    colmap = colmap.resolve()

    _run("Loading cameras", "InterfaceCOLMAP",
         ["-i", colmap, "-o", "scene.mvs", "--image-folder", colmap / "images"], folder)
    # The default region of interest suits one object on a table and would cut walls off a room.
    whole = ["--crop-to-roi", 0]
    halvings, passes = QUALITY[quality]
    _run("Measuring depth in every photo", "DensifyPointCloud",
         ["scene.mvs", "-o", "dense.mvs", "--resolution-level", halvings, "--geometric-iters", passes,
          "--estimate-roi", 0, "--remove-dmaps", 1, *whole], folder)
    _run("Building the mesh", "ReconstructMesh",
         ["dense.mvs", "-p", "dense.ply", "-o", "mesh.ply", "--target-face-num", triangles,
          "--min-point-distance", 2.5, *whole],
         folder)
    _run("Adding colour from the photos", "TextureMesh",
         ["dense.mvs", "-m", "mesh.ply", "-o", "textured.obj", "--export-type", "obj",
          "--max-texture-size", 8192,
          "--empty-color", 0x808080,  # grey where no photo looked; the default is bright orange
          # Seam levelling left most of the texture black when tested with conda-forge's 2.4.0.
          "--global-seam-leveling", 0, "--local-seam-leveling", 0], folder)
    return folder / "textured.obj"
