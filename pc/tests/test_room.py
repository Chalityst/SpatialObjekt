"""Runs the whole tool on a rendered room whose true size is known. Takes several minutes."""

import subprocess
import sys

import numpy as np
import synthetic
import trimesh


def test_room_comes_out_the_right_size(tmp_path):
    truth = synthetic.write(tmp_path / "room")
    subprocess.run(
        [sys.executable, "-m", "spatialobjekt", "build", tmp_path / "room", "-o", tmp_path / "out",
         "--quality", "draft", "--triangles", "30000", "--triangles-per-mesh", "8000",
         "--texture-size", "1024"],
        check=True)

    scene = trimesh.load(tmp_path / "out" / "Test_room.glb", force="scene", process=False)
    assert len(scene.geometry) >= 4
    for mesh in scene.geometry.values():
        assert 0 < len(mesh.faces) <= 8000
        assert max(mesh.visual.material.baseColorTexture.size) <= 1024

    # Compare with the true room, moved to Roblox's origin and scale the same way.
    truth.apply_translation([0, -synthetic.FLOOR_Y, 0])
    truth.apply_scale(1 / 0.28)
    points = scene.to_geometry().sample(5000, seed=0)
    _, distance, _ = trimesh.proximity.closest_point(truth, points)
    studs = 0.05 / 0.28  # 5 cm
    print(f"median error {np.median(distance) * 28:.1f} cm, 90% {np.quantile(distance, .9) * 28:.1f} cm")
    assert np.median(distance) < studs
    size = np.ptp(points, axis=0) * 0.28
    np.testing.assert_allclose(size, synthetic.ROOM, atol=0.25)
