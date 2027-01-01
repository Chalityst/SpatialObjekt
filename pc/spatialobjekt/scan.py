import json
import shutil
import zipfile
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

FORMAT_VERSION = 1
METRES_PER_DEGREE = 111_320
FARTHEST = 2000
FASTEST = 20


class ScanError(Exception):
    pass


@dataclass
class Frame:
    file: str
    width: int
    height: int
    fx: float
    fy: float
    cx: float
    cy: float
    transform: np.ndarray
    time: float = 0.0


@dataclass
class Plane:
    alignment: str
    classification: str
    transform: np.ndarray
    width: float
    length: float


@dataclass
class Place:
    latitude: float
    longitude: float
    accuracy: float
    x: float
    z: float
    altitude: float | None = None


@dataclass
class Scan:
    root: Path
    name: str
    frames: list[Frame] = field(default_factory=list)
    planes: list[Plane] = field(default_factory=list)
    location: Place | None = None
    north: float | None = None
    dropped: int = 0

    @property
    def images(self) -> Path:
        return self.root / "images"

    def floor_height(self) -> float:
        horizontal = [p for p in self.planes if p.alignment == "horizontal"]
        floors = [p for p in horizontal if p.classification == "floor"]
        if floors:
            return float(max(floors, key=lambda p: p.width * p.length).transform[1, 3])
        if horizontal:
            return float(min(p.transform[1, 3] for p in horizontal))
        return float(np.median([f.transform[1, 3] for f in self.frames]) - 1.4)

    def origin(self) -> np.ndarray:
        centres = np.array([f.transform[:3, 3] for f in self.frames])
        middle = (centres.min(axis=0) + centres.max(axis=0)) / 2
        return np.array([middle[0], self.floor_height(), middle[2]])

    def facing(self) -> np.ndarray:
        turn = -np.radians(self.north or 0)
        return np.array([[np.cos(turn), 0, np.sin(turn)], [0, 1, 0], [-np.sin(turn), 0, np.cos(turn)]])

    def placement(self, beside: "Scan | None" = None) -> np.ndarray:
        placed = np.eye(4)
        placed[:3, :3] = self.facing()
        placed[:3, 3] = -self.facing() @ self.origin()
        if beside is not None:
            placed[:3, 3] += self._offset(beside)
        return placed

    def _offset(self, other: "Scan") -> np.ndarray:
        for scan in (self, other):
            if scan.location is None or scan.north is None:
                raise ScanError(f"{scan.name} has no GPS position or compass direction, so the "
                                "scans can't be placed side by side.")

        def from_fix(scan):
            fix = np.array([scan.location.x, scan.floor_height(), scan.location.z])
            return scan.facing() @ (scan.origin() - fix)

        east = (self.location.longitude - other.location.longitude + 180) % 360 - 180
        east *= METRES_PER_DEGREE * np.cos(np.radians(other.location.latitude))
        north = (self.location.latitude - other.location.latitude) * METRES_PER_DEGREE
        if np.hypot(east, north) > FARTHEST:
            raise ScanError(f"{self.name} and {other.name} are more than {FARTHEST} m apart.")
        return np.array([east, 0, -north]) + from_fix(self) - from_fix(other)


def _matrix(values) -> np.ndarray:
    matrix = np.array(values, dtype=float)
    if matrix.shape != (16,) or not np.isfinite(matrix).all():
        raise ScanError("The scan holds a damaged camera position.")
    return matrix.reshape(4, 4, order="F")


def without_jumps(frames: list[Frame]) -> list[Frame]:
    if len(frames) <= 10:
        return frames
    ordered = sorted(frames, key=lambda f: f.time)
    places = np.array([f.transform[:3, 3] for f in ordered])
    lengths = np.linalg.norm(np.diff(places, axis=0), axis=1)
    speeds = lengths / np.maximum(np.diff([f.time for f in ordered]), 0.05)
    starts = [0]
    for i, (length, speed) in enumerate(zip(lengths, speeds)):
        around = np.sort(speeds[max(0, i - 5):i + 6])
        if length > 1.5 and speed > min(FASTEST, max(2, 4 * around[len(around) // 2])):
            starts.append(i + 1)
    if len(starts) == 1:
        return frames
    runs = [ordered[a:b] for a, b in zip(starts, starts[1:] + [len(ordered)])]
    return max(runs, key=len)


def _seen_from(planes: list[Plane], kept: list[Frame], frames: list[Frame]) -> list[Plane]:
    names = {f.file for f in kept}
    ours = np.array([f.file in names for f in frames])
    if ours.all():
        return planes
    places = np.array([f.transform[:3, 3] for f in frames])
    return [p for p in planes
            if ours[np.argmin(np.linalg.norm(places - p.transform[:3, 3], axis=1))]]


def _unzip(archive: Path, target: Path) -> Path:
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir(parents=True)
    try:
        with zipfile.ZipFile(archive) as z:
            z.extractall(target)
    except zipfile.BadZipFile:
        raise ScanError(f"{archive.name} is not a complete zip file. Copy it from the phone again.")
    found = sorted(target.rglob("scan.json"), key=lambda p: len(p.parts))
    if not found:
        raise ScanError(f"{archive.name} has no scan.json, so it is not a SpatialObjekt scan.")
    return found[0].parent


def load(path: Path, work: Path) -> Scan:
    try:
        return _load(path, work)
    except (KeyError, TypeError, AttributeError, ValueError) as error:
        raise ScanError(f"{Path(path).name} is damaged, so it can't be read. Share it from the phone again.") from error


def _load(path: Path, work: Path) -> Scan:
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
                      _matrix(f["transform"]), float(f.get("time", 0)))
            )
    kept = without_jumps(frames)
    dropped = len(frames) - len(kept)
    surfaces = root / "surfaces.json"
    measured = json.loads(surfaces.read_text(encoding="utf-8")) if surfaces.exists() else []
    found, fitted = [
        [Plane(p["alignment"], p["classification"], _matrix(p["transform"]), p["width"], p["length"])
         for p in listed]
        for listed in (data.get("planes", []), measured)
    ]
    planes = _seen_from(found, kept, frames) + fitted
    spot = data.get("location")
    location = spot and Place(
        spot["latitude"], spot["longitude"], spot["accuracy"],
        spot["x"], spot["z"], spot.get("altitude"))
    return Scan(root, data["name"], kept, planes, location, data.get("north"), dropped)
