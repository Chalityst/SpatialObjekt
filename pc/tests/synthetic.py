"""Renders a fake scan of a textured room, in the same format the iPhone app exports."""

import json
from pathlib import Path

import numpy as np
import trimesh
from PIL import Image
from scipy.ndimage import map_coordinates, gaussian_filter

ROOM = (4.0, 2.5, 3.0)  # metres
FLOOR_Y = -1.4  # ARKit's origin is where the phone started, so the floor is below it
WIDTH, HEIGHT, FOCAL = 960, 720, 720.0


def room() -> trimesh.Trimesh:
    shell = trimesh.creation.box(ROOM)
    shell.invert()
    table = trimesh.creation.box((1.0, 0.8, 0.7))
    table.apply_translation((0.3, -ROOM[1] / 2 + 0.4, -0.2))
    mesh = trimesh.util.concatenate([shell, table])
    mesh.apply_translation((0, FLOOR_Y + ROOM[1] / 2, 0))
    return mesh


def _look_at(eye, target):
    back = eye - target
    back /= np.linalg.norm(back)
    right = np.cross((0, 1, 0), back)
    right /= np.linalg.norm(right)
    pose = np.eye(4)
    pose[:3, 0], pose[:3, 1], pose[:3, 2], pose[:3, 3] = right, np.cross(back, right), back, eye
    return pose


def _colour(points, normals, noise):
    """Texture from each point's position on its surface, so every photo sees the same detail."""
    axis = np.abs(normals).argmax(axis=1)
    side = (normals[np.arange(len(axis)), axis] > 0).astype(int)
    others = np.array([[2, 1], [0, 2], [0, 1]])[axis]
    uv = np.take_along_axis(points, others, axis=1) * 150 + 700  # 150 texels per metre
    layer = axis * 2 + side
    out = np.empty((len(points), 3))
    for k in range(6):
        mask = layer == k
        for c in range(3):
            out[mask, c] = map_coordinates(noise[k, c], uv[mask].T, order=1, mode="wrap")
    return out


def write(folder: Path, frames: int = 48, pose_noise: float = 0.01) -> trimesh.Trimesh:
    """Writes the scan and returns the true room. pose_noise is in metres."""
    rng = np.random.default_rng(1)
    noise = np.zeros((6, 3, 1400, 1400), np.float32)
    for k in range(6):
        for c in range(3):
            for sigma in (1, 4, 16):
                n = gaussian_filter(rng.standard_normal((1400, 1400)), sigma, mode="wrap")
                noise[k, c] += n / n.std()
    noise = np.clip(noise * 28 + 128, 0, 255)

    mesh = room()
    (folder / "images").mkdir(parents=True)
    v, u = np.mgrid[0:HEIGHT, 0:WIDTH] + 0.5
    rays = np.stack([(u - WIDTH / 2) / FOCAL, -(v - HEIGHT / 2) / FOCAL, -np.ones_like(u)], -1)
    rays = rays.reshape(-1, 3)
    rays /= np.linalg.norm(rays, axis=1, keepdims=True)

    records = []
    for i in range(frames):
        a = 2 * np.pi * i / frames * 2
        height = 0.1 if i < frames / 2 else -0.4
        eye = np.array([1.5 * np.cos(a), height, 1.05 * np.sin(a)])
        # The first lap looks across the room at the far wall, the second down at the table.
        target = np.array([-1.6 * np.cos(a), -0.3, -1.2 * np.sin(a)]) if i < frames / 2 \
            else np.array([0.3, -1.1, -0.2])
        pose = _look_at(eye, target)
        directions = rays @ pose[:3, :3].T
        hit, ray, tri = mesh.ray.intersects_location(
            np.broadcast_to(eye, directions.shape), directions, multiple_hits=False)
        image = np.zeros((HEIGHT * WIDTH, 3), np.uint8)
        image[ray] = _colour(hit, mesh.face_normals[tri], noise)
        name = f"{i + 1:05d}.jpg"
        Image.fromarray(image.reshape(HEIGHT, WIDTH, 3)).save(folder / "images" / name, quality=92)

        reported = pose.copy()
        reported[:3, 3] += rng.normal(0, pose_noise, 3)
        records.append(dict(file=name, width=WIDTH, height=HEIGHT, fx=FOCAL, fy=FOCAL,
                            cx=WIDTH / 2, cy=HEIGHT / 2, time=i * 0.5,
                            transform=reported.flatten(order="F").tolist()))

    floor = np.eye(4)
    floor[1, 3] = FLOOR_Y
    wall = np.array([[0, 1, 0, -ROOM[0] / 2], [1, 0, 0, FLOOR_Y + ROOM[1] / 2],
                     [0, 0, -1, 0], [0, 0, 0, 1]], float)  # normal points into the room
    planes = [
        dict(alignment="horizontal", classification="floor", width=ROOM[0], length=ROOM[2],
             transform=floor.flatten(order="F").tolist()),
        dict(alignment="vertical", classification="wall", width=ROOM[1], length=ROOM[2],
             transform=wall.flatten(order="F").tolist()),
    ]
    (folder / "scan.json").write_text(json.dumps(
        dict(version=1, name="Test room", device="synthetic", frames=records, planes=planes)))
    return mesh
