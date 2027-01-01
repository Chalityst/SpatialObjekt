import shutil
import subprocess
import time
from pathlib import Path

from . import OWN_SETTINGS
from .scan import ScanError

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
                                stdout=output, stderr=subprocess.STDOUT, env=OWN_SETTINGS)
    if result.returncode != 0:
        print()
        raise ScanError(f"{tool} failed while {step.lower()}. Its log is in {log}.")
    print(f" {(time.monotonic() - start) / 60:.1f} min")


def reconstruct(colmap: Path, work: Path, quality: str, triangles: int) -> Path:
    folder = work / "mvs"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    colmap = Path("..") / colmap.name

    _run("Loading cameras", "InterfaceCOLMAP",
         ["-i", colmap.as_posix(), "-o", "scene.mvs", "--image-folder", (colmap / "images").as_posix()], folder)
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
          "--empty-color", 0x808080,
          "--global-seam-leveling", 0, "--local-seam-leveling", 0], folder)
    return folder / "textured.obj"
