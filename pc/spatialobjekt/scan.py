"""Reads the scan folder or .zip that the iPhone app exports."""

import json
import zipfile
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

FORMAT_VERSION = 1


class ScanError(Exception):
    """The scan can't be used. The message is shown to the user as is."""


@dataclass
class Frame:
    file: str
    width: int
    height: int
    fx: float
    fy: float
    cx: float
    cy: float
    transform: np.ndarray  # 4x4 camera-to-world in ARKit axes: x right, y up, z backwards


@dataclass
class Plane:
    alignment: str  # "horizontal" or "vertical"
    classification: str
    transform: np.ndarray  # 4x4 plane-to-world. The plane lies in its local XZ, normal +Y
    width: float  # metres along local X
    length: float  # metres along local Z


@dataclass
class Scan:
    root: Path
    name: str
    frames: list[Frame] = field(default_factory=list)
    planes: list[Plane] = field(default_factory=list)

    @property
    def images(self) -> Path:
        return self.root / "images"

    def floor_height(self) -> float:
        """World height of the floor, which becomes Y = 0 in Roblox."""
        horizontal = [p for p in self.planes if p.alignment == "horizontal"]
        floors = [p for p in horizontal if p.classification == "floor"]
        if floors:
            return float(max(floors, key=lambda p: p.width * p.length).transform[1, 3])
        if horizontal:
            return float(min(p.transform[1, 3] for p in horizontal))
        # No plane found: assume the phone was held about 1.4 m above the floor.
        return float(np.median([f.transform[1, 3] for f in self.frames]) - 1.4)

    def origin(self) -> np.ndarray:
        """World point that becomes (0, 0, 0) in Roblox: centre of the walk, on the floor."""
        centres = np.array([f.transform[:3, 3] for f in self.frames])
        middle = (centres.min(axis=0) + centres.max(axis=0)) / 2
        return np.array([middle[0], self.floor_height(), middle[2]])


def _matrix(values) -> np.ndarray:
    matrix = np.array(values, dtype=float)
    if matrix.shape != (16,) or not np.isfinite(matrix).all():
        raise ScanError("The scan holds a damaged camera position.")
    return matrix.reshape(4, 4, order="F")  # simd matrices are stored column by column


def _unzip(archive: Path, target: Path) -> Path:
    target.mkdir(parents=True, exist_ok=True)
    try:
        with zipfile.ZipFile(archive) as z:
            z.extractall(target)  # extractall drops "..", drives and absolute paths
    except zipfile.BadZipFile:
        raise ScanError(f"{archive.name} is not a complete zip file. Copy it from the phone again.")
    found = sorted(target.rglob("scan.json"), key=lambda p: len(p.parts))
    if not found:
        raise ScanError(f"{archive.name} has no scan.json, so it is not a SpatialObjekt scan.")
    return found[0].parent


def load(path: Path, work: Path) -> Scan:
    path = Path(path)
    if not path.exists():
        raise ScanError(f"Can't find {path}.")
    root = path if path.is_dir() else _unzip(path, work / "scan")
    manifest = root / "scan.json"
    if not manifest.exists():
        raise ScanError(f"{path} has no scan.json, so it is not a SpatialObjekt scan.")

    data = json.loads(manifest.read_text(encoding="utf-8"))
    if data.get("version") != FORMAT_VERSION:
        raise ScanError(
            f"This scan uses format {data.get('version')}, but this tool reads format "
            f"{FORMAT_VERSION}. Update the app and the tool to the same version."
        )

    frames = []
    for f in data["frames"]:
        name = Path(f["file"]).name
        if (root / "images" / name).exists():
            frames.append(
                Frame(name, f["width"], f["height"], f["fx"], f["fy"], f["cx"], f["cy"],
                      _matrix(f["transform"]))
            )
    planes = [
        Plane(p["alignment"], p["classification"], _matrix(p["transform"]), p["width"], p["length"])
        for p in data.get("planes", [])
    ]
    return Scan(root, data["name"], frames, planes)
