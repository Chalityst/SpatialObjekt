import copy
import json
import shutil
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

import numpy as np
import pytest

from spatialobjekt import blockout, poses, roblox, scan

FIXTURE = Path(__file__).parent / "fixtures" / "scan.json"


@pytest.fixture
def captured(tmp_path):
    folder = tmp_path / "raw"
    (folder / "images").mkdir(parents=True)
    (folder / "images" / "00001.jpg").touch()
    shutil.copy(FIXTURE, folder)
    return scan.load(folder, tmp_path)


def test_reads_the_app_format(captured):
    assert captured.name == "Contract check"
    np.testing.assert_allclose(captured.frames[0].transform[:3, 3], [0.5, 0.25, -1])
    np.testing.assert_allclose(captured.origin(), [0.5, -1.5, -1])
    assert (captured.location.latitude, captured.location.longitude) == (48.8584, 2.2945)


def test_reads_scans_without_a_location(captured, tmp_path):
    data = json.loads(FIXTURE.read_text())
    del data["location"]
    (captured.root / "scan.json").write_text(json.dumps(data))
    assert scan.load(captured.root, tmp_path).location is None


def test_reads_a_zip(captured, tmp_path):
    archive = tmp_path / "place.zip"
    with zipfile.ZipFile(archive, "w") as z:
        z.write(FIXTURE, "Scan 1/scan.json")
        z.writestr("Scan 1/images/00001.jpg", b"")
        z.writestr("../escaped.txt", b"")
    loaded = scan.load(archive, tmp_path / "work")
    assert len(loaded.frames) == 1
    assert not (tmp_path / "escaped.txt").exists()
    assert not (tmp_path / "work" / "escaped.txt").exists()


def test_a_second_zip_replaces_the_first(tmp_path):
    for name in ("First", "Second", "First"):
        data = json.loads(FIXTURE.read_text()) | {"name": name}
        with zipfile.ZipFile(tmp_path / f"{name}.zip", "w") as z:
            z.writestr(f"{name}/scan.json", json.dumps(data))
            z.writestr(f"{name}/images/00001.jpg", b"")
        assert scan.load(tmp_path / f"{name}.zip", tmp_path / "work").name == name


def test_the_map_faces_north(captured):
    ahead = captured.placement() @ [0.5, -1.5, -2, 1]
    np.testing.assert_allclose(ahead, [1, 0, 0, 1], atol=1e-9)


def test_places_scans_side_by_side(captured):
    other = copy.deepcopy(captured)
    other.location.latitude -= 10 / 111_320
    other.north = 0
    other.location.x -= 3
    np.testing.assert_allclose(
        captured.placement(other)[:3, 3] - captured.placement()[:3, 3], [-3, 0, -10], atol=1e-3)
    other.north = None
    with pytest.raises(scan.ScanError, match="side by side"):
        captured.placement(other)


def test_uses_the_surfaces_measured_by_the_preview(captured, tmp_path):
    wall = json.loads(FIXTURE.read_text())["planes"][0] | {"alignment": "vertical", "classification": "wall"}
    (captured.root / "surfaces.json").write_text(json.dumps([wall]))
    loaded = scan.load(captured.root, tmp_path)
    assert [p.classification for p in loaded.planes] == ["floor", "wall"]


@pytest.mark.parametrize("text", ["{", "[]", '{"version": 1}', '{"version": 1, "name": "a", "frames": [{}]}'])
def test_explains_damaged_scans(captured, tmp_path, text):
    (captured.root / "scan.json").write_text(text)
    with pytest.raises(scan.ScanError, match="damaged"):
        scan.load(captured.root, tmp_path)


def test_explains_unusable_scans(captured, tmp_path):
    with pytest.raises(scan.ScanError, match="at least 12"):
        poses.refine(captured, tmp_path)
    data = json.loads(FIXTURE.read_text()) | {"version": 99}
    (captured.root / "scan.json").write_text(json.dumps(data))
    with pytest.raises(scan.ScanError, match="Update the app"):
        scan.load(captured.root, tmp_path)


def test_floor_part_has_its_top_at_zero(captured, tmp_path):
    path = tmp_path / "parts.rbxmx"
    assert blockout.write(captured, path, 1 / 0.28, captured.placement()) == 1
    part = ET.parse(path).getroot().find(".//Item[@class='Part']/Properties")
    height = float(part.find("Vector3[@name='size']/Y").text)
    y = float(part.find("CoordinateFrame[@name='CFrame']/Y").text)
    assert y + height / 2 == pytest.approx(0, abs=1e-4)
    assert float(part.find("Vector3[@name='size']/X").text) == pytest.approx(3 / 0.28, abs=1e-3)


def test_camera_axes_become_colmap_axes():
    pose = poses.camera_from_world(np.eye(4))
    np.testing.assert_allclose(pose * np.array([1.0, 2.0, -3.0]), [1, -2, 3], atol=1e-12)


def test_splits_under_the_limit():
    corners = np.random.default_rng(0).random((25_000, 3, 3))
    pieces = roblox.split(corners, 10_000)
    assert max(map(len, pieces)) <= 10_000
    assert sorted(np.concatenate(pieces)) == list(range(25_000))


@pytest.mark.parametrize("limit", [512, 128])
def test_repacked_texture_keeps_its_colours(limit):
    ramp = np.linspace(0, 255, 400).astype(np.uint8)
    texture = np.stack(np.broadcast_arrays(ramp[None, :], ramp[:, None], np.uint8(90)), -1)
    rng = np.random.default_rng(0)
    corner = rng.uniform(0.05, 0.75, (12, 1, 2))
    uvs = corner + np.array([[0, 0], [0.15, 0], [0, 0.15]])
    which = np.arange(12) % 2
    new, atlas = roblox.repack(uvs, which, [texture, texture[:, ::-1]], limit)
    assert atlas.shape[0] <= limit
    assert new.min() >= 0 and new.max() <= 1

    def sample(image, uv):
        h, w = image.shape[:2]
        return image[int((1 - uv[1]) * h), int(uv[0] * w)].astype(int)

    for i in range(12):
        source = [texture, texture[:, ::-1]][which[i]]
        difference = sample(source, uvs[i].mean(axis=0)) - sample(atlas, new[i].mean(axis=0))
        assert np.abs(difference).max() <= 8


def test_keeps_the_longest_part_of_a_scan_that_jumped():
    def walk(places, seconds):
        frames = []
        for i, place in enumerate(places):
            transform = np.eye(4)
            transform[0, 3] = place
            frames.append(scan.Frame(f"{i}.jpg", 4, 3, 4, 4, 2, 1.5, transform, i * seconds))
        return frames

    jumped = walk([*np.arange(10) * 0.15, *(np.arange(20) * 0.15 + 8)], 0.4)
    kept = scan.without_jumps(jumped)
    assert [f.file for f in kept] == [f"{i}.jpg" for i in range(10, 30)]
    ride = walk(np.arange(30) * 1.8, 0.33)
    assert len(scan.without_jumps(ride)) == 30
    lost = walk([*np.arange(20) * 0.15, 40, 90, 20, 160, 60, 200], 0.4)
    assert [f.file for f in scan.without_jumps(lost)] == [f"{i}.jpg" for i in range(20)]


def test_keeps_the_surfaces_near_the_kept_photos(tmp_path):
    data = json.loads(FIXTURE.read_text())
    frame, plane = data["frames"][0], data["planes"][0]

    def moved(item, x):
        transform = list(item["transform"])
        transform[12] = x
        return item | {"transform": transform}

    folder = tmp_path / "raw"
    (folder / "images").mkdir(parents=True)
    places = [*np.arange(10) * 0.15, *(np.arange(20) * 0.15 + 8)]
    data["frames"] = [moved(frame, x) | {"file": f"{i}.jpg", "time": i * 0.4} for i, x in enumerate(places)]
    data["planes"] = [moved(plane, 0.5), moved(plane, 9)]
    for i in range(len(places)):
        (folder / "images" / f"{i}.jpg").touch()
    (folder / "scan.json").write_text(json.dumps(data))
    loaded = scan.load(folder, tmp_path)
    assert loaded.dropped == 10
    assert [p.transform[0, 3] for p in loaded.planes] == [9]


def test_says_when_there_are_no_surfaces(captured, tmp_path, monkeypatch, capsys):
    from spatialobjekt import __main__

    data = json.loads(FIXTURE.read_text()) | {"planes": []}
    (captured.root / "scan.json").write_text(json.dumps(data))
    monkeypatch.setattr("sys.argv", ["spatialobjekt", "blockout", str(captured.root), "-o", str(tmp_path / "out")])
    assert __main__.main() == 1
    assert "no flat surfaces" in capsys.readouterr().err
    assert not list((tmp_path / "out").glob("*.rbxmx"))
