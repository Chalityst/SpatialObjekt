"""Cuts a textured mesh into pieces that Roblox Studio accepts.

Studio takes at most 20,000 triangles per mesh, one material per mesh and textures up to
4096 x 4096, so each piece gets its own triangles and its own packed texture.
"""

from pathlib import Path

import numpy as np
import trimesh
from PIL import Image
from scipy.sparse import coo_matrix
from scipy.sparse.csgraph import connected_components

MAX_TRIANGLES = 20_000
PADDING = 4  # texels around each patch, so neighbours don't bleed in at a distance


def load_triangles(path: Path):
    """Returns triangle corners (n,3,3), their UVs (n,3,2), texture index (n,) and the textures."""
    scene = trimesh.load(path, process=False, force="scene")
    corners, uvs, which, textures = [], [], [], []
    for mesh in scene.dump():
        material = mesh.visual.material
        image = getattr(material, "image", None) or getattr(material, "baseColorTexture", None)
        if image is None or mesh.visual.uv is None:
            raise ValueError(f"{path} has a mesh without a texture")
        corners.append(mesh.vertices[mesh.faces])
        uvs.append(np.asarray(mesh.visual.uv)[mesh.faces])
        which.append(np.full(len(mesh.faces), len(textures)))
        textures.append(np.asarray(image.convert("RGB")))
    return np.concatenate(corners), np.concatenate(uvs), np.concatenate(which), textures


def _groups(keys: np.ndarray) -> np.ndarray:
    """Labels triangles that share any corner key. keys is (n,3,k)."""
    n = len(keys)
    _, ids = np.unique(keys.reshape(n * 3, -1), axis=0, return_inverse=True)
    ids = ids.reshape(-1)
    faces = np.repeat(np.arange(n), 3)
    graph = coo_matrix((np.ones(n * 3), (faces, n + ids)), shape=(n + ids.max() + 1,) * 2)
    return connected_components(graph, directed=False)[1][:n]


def drop_floaters(corners: np.ndarray, smallest: float = 0.3) -> np.ndarray:
    """Mask of triangles to keep. Drops loose blobs smaller than `smallest` metres across."""
    labels = _groups(np.round(corners, 5))
    keep = np.zeros(len(corners), bool)
    for label in np.unique(labels):
        mask = labels == label
        points = corners[mask].reshape(-1, 3)
        if np.linalg.norm(np.ptp(points, axis=0)) >= smallest:
            keep |= mask
    return keep if keep.any() else np.ones(len(corners), bool)


def split(corners: np.ndarray, limit: int) -> list[np.ndarray]:
    """Halves the mesh across its longest side until every piece is under the limit."""
    centres = corners.mean(axis=1)

    def halve(faces):
        if len(faces) <= limit:
            return [faces]
        axis = np.ptp(centres[faces], axis=0).argmax()
        order = faces[np.argsort(centres[faces, axis], kind="stable")]
        middle = len(order) // 2
        return halve(order[:middle]) + halve(order[middle:])

    return halve(np.arange(len(corners)))


def _pack(sizes: np.ndarray, side: int):
    """Packs rectangles in rows, tallest first. Returns their corners, or None if they don't fit."""
    places = np.zeros_like(sizes)
    x = y = row = 0
    for i in np.lexsort((-sizes[:, 0], -sizes[:, 1])):
        width, height = sizes[i]
        if x + width > side:
            x, y, row = 0, y + row, 0
        if width > side or y + height > side:
            return None
        places[i] = x, y
        x += width
        row = max(row, height)
    return places


def repack(uvs: np.ndarray, which: np.ndarray, textures: list[np.ndarray], limit: int):
    """Copies only the texture patches these triangles use into one new square texture."""
    pixels = np.empty_like(uvs)
    for index, texture in enumerate(textures):
        height, width = texture.shape[:2]
        mask = which == index
        pixels[mask] = uvs[mask] * (width, height)
        pixels[mask, :, 1] = height - pixels[mask, :, 1]  # UVs count up from the bottom

    keys = np.concatenate(
        [np.round(pixels, 2), np.broadcast_to(which[:, None, None], (len(which), 3, 1))], axis=2)
    patch = _groups(keys)
    count = patch.max() + 1
    low = np.full((count, 2), np.inf)
    high = np.full((count, 2), -np.inf)
    np.minimum.at(low, patch, pixels.min(axis=1))
    np.maximum.at(high, patch, pixels.max(axis=1))
    low, high = np.floor(low).astype(int), np.ceil(high).astype(int) + 1
    source = np.zeros(count, int)
    source[patch] = which

    # Find the largest scale, up to full detail, at which every patch fits.
    span = high - low
    area = ((span + 2 * PADDING).prod(axis=1)).sum()
    side = min(limit, max(256, 2 ** int(np.ceil(np.log2(np.sqrt(area))))))
    scale = 1.0
    while True:
        inner = np.maximum(1, np.round(span * scale)).astype(int)
        places = _pack(inner + 2 * PADDING, side)
        if places is not None:
            break
        if side < limit:
            side *= 2
        else:
            scale *= 0.95

    atlas = np.zeros((side, side, 3), np.uint8)
    for i in range(count):
        texture = textures[source[i]]
        rows = np.clip(np.arange(low[i, 1], high[i, 1]), 0, texture.shape[0] - 1)
        columns = np.clip(np.arange(low[i, 0], high[i, 0]), 0, texture.shape[1] - 1)
        crop = texture[rows[0]:rows[-1] + 1, columns[0]:columns[-1] + 1]
        crop = crop[rows - rows[0]][:, columns - columns[0]]
        if scale < 1.0:
            crop = np.asarray(Image.fromarray(crop).resize(tuple(inner[i]), Image.LANCZOS))
        crop = np.pad(crop, ((PADDING, PADDING), (PADDING, PADDING), (0, 0)), mode="edge")
        x, y = places[i]
        atlas[y:y + crop.shape[0], x:x + crop.shape[1]] = crop

    moved = (pixels - low[patch][:, None]) * (inner / span)[patch][:, None] \
        + places[patch][:, None] + PADDING
    moved = moved / side
    moved[..., 1] = 1 - moved[..., 1]
    return moved, atlas


def write(obj: Path, path: Path, origin: np.ndarray, studs_per_metre: float,
          triangles_per_mesh: int, texture_size: int) -> int:
    """Writes a .glb in studs and returns how many meshes it holds."""
    corners, uvs, which, textures = load_triangles(obj)
    keep = drop_floaters(corners)
    # Slivers with no area make Studio's importer complain.
    keep &= np.linalg.norm(
        np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]), axis=1) > 1e-10
    corners, uvs, which = corners[keep], uvs[keep], which[keep]

    pieces = split(corners, min(triangles_per_mesh, MAX_TRIANGLES))
    placed = (corners - origin) * studs_per_metre
    scene = trimesh.Scene()
    for number, faces in enumerate(pieces, start=1):
        new_uvs, atlas = repack(uvs[faces], which[faces], textures, texture_size)
        rows = np.concatenate([placed[faces], new_uvs], axis=2).reshape(-1, 5)
        rows, index = np.unique(np.round(rows, 6), axis=0, return_inverse=True)
        name = f"Scan_{number:02d}"
        image = Image.fromarray(atlas)
        image.format = "JPEG"  # an 4096 PNG is around 30 MB, the photos were JPEG already
        material = trimesh.visual.material.PBRMaterial(
            name=name, baseColorTexture=image, metallicFactor=0.0, roughnessFactor=1.0,
            doubleSided=True)
        mesh = trimesh.Trimesh(
            rows[:, :3], index.reshape(-1, 3), process=False,
            visual=trimesh.visual.TextureVisuals(uv=rows[:, 3:], material=material))
        scene.add_geometry(mesh, node_name=name, geom_name=name)
    scene.export(path, include_normals=True)
    return len(pieces)
