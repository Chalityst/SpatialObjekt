import shutil
from pathlib import Path

import numpy as np
import pycolmap

from .scan import Scan, ScanError

MIN_FRAMES = 12
FLIP = np.diag([1.0, -1.0, -1.0])


def camera_from_world(transform: np.ndarray) -> pycolmap.Rigid3d:
    rotation = (transform[:3, :3] @ FLIP).T
    return pycolmap.Rigid3d(pycolmap.Rotation3d(rotation), -rotation @ transform[:3, 3])


def nearby_pairs(transforms: np.ndarray, sequential=8, neighbours=12) -> list[tuple[int, int]]:
    centres = transforms[:, :3, 3]
    views = -transforms[:, :3, 2]
    pairs = set()
    for i in range(len(transforms)):
        for j in range(i + 1, min(i + 1 + sequential, len(transforms))):
            pairs.add((i, j))
        distance = np.linalg.norm(centres - centres[i], axis=1)
        facing = views @ views[i] > 0.5
        candidates = np.flatnonzero(facing & (distance < 5.0))
        for j in candidates[np.argsort(distance[candidates])][: neighbours + 1]:
            if j != i:
                pairs.add((min(i, int(j)), max(i, int(j))))
    return sorted(pairs)


def refine(scan: Scan, work: Path) -> Path:
    if len(scan.frames) < MIN_FRAMES:
        raise ScanError(
            f"This scan has {len(scan.frames)} photos. A mesh needs at least {MIN_FRAMES}, "
            "and a room usually takes 100 to 300."
        )

    out = work / "colmap"
    shutil.rmtree(out, ignore_errors=True)
    (out / "sparse").mkdir(parents=True)
    database_path = out / "database.db"
    names = [f.file for f in scan.frames]

    lenses = {f.file: [f.fx, f.fy, f.cx, f.cy] for f in scan.frames}
    params = np.median(list(lenses.values()), axis=0)
    reader = pycolmap.ImageReaderOptions()
    reader.camera_model = "PINHOLE"
    reader.camera_params = ",".join(f"{p:.6f}" for p in params)
    extraction = pycolmap.FeatureExtractionOptions()
    extraction.sift.max_num_features = 4096
    pycolmap.extract_features(
        database_path, scan.images, image_names=names, camera_mode=pycolmap.CameraMode.PER_IMAGE,
        reader_options=reader, extraction_options=extraction,
    )

    with pycolmap.Database.open(database_path) as database:
        for image in database.read_all_images():
            camera = database.read_camera(image.camera_id)
            camera.params = lenses[image.name]
            database.update_camera(camera)

    transforms = np.array([f.transform for f in scan.frames])
    pairs_path = out / "pairs.txt"
    pairs_path.write_text(
        "\n".join(f"{names[i]} {names[j]}" for i, j in nearby_pairs(transforms)), encoding="utf-8")
    pairing = pycolmap.ImportedPairingOptions()
    pairing.match_list_path = str(pairs_path)
    pycolmap.match_image_pairs(database_path, pairing_options=pairing)

    known = {f.file: f.transform for f in scan.frames}
    with pycolmap.Database.open(database_path) as database:
        start = pycolmap.Reconstruction()
        for camera in database.read_all_cameras():
            start.add_camera_with_trivial_rig(camera)
        for image in database.read_all_images():
            start.add_image_with_trivial_frame(image, camera_from_world(known[image.name]))

    model = start
    for max_error in (12.0, 6.0, 3.0):
        options = pycolmap.IncrementalPipelineOptions()
        options.triangulation.create_max_angle_error = max_error / params[0] * 180 / np.pi
        options.triangulation.continue_max_angle_error = max_error / params[0] * 180 / np.pi
        options.mapper.filter_max_reproj_error = max_error
        model = pycolmap.triangulate_points(
            model, database_path, scan.images, out / "sparse", clear_points=True, options=options)
        if model.num_points3D() < 100:
            raise ScanError(
                "The photos don't have enough matching detail to build a mesh. Scan again in "
                "brighter light, move slower, and keep surfaces with texture in view."
            )
        adjustment = pycolmap.BundleAdjustmentOptions()
        adjustment.refine_focal_length = False
        adjustment.refine_principal_point = False
        adjustment.print_summary = False
        pycolmap.bundle_adjustment(model, adjustment)
        model.update_point_3d_errors()
        pycolmap.ObservationManager(model).filter_all_points3D(max_error, 1.0)

    ransac = pycolmap.RANSACOptions()
    ransac.max_error = max(0.10, 0.01 * np.linalg.norm(np.ptp(transforms[:, :3, 3], axis=0)))
    images = list(model.images.values())
    fit = pycolmap.align_reconstruction_to_locations(
        model, [i.name for i in images], np.array([known[i.name][:3, 3] for i in images]),
        3, ransac)
    if fit is None:
        raise ScanError(
            "The refined camera path doesn't agree with the phone's tracking. This usually means "
            "tracking was lost during the scan. Scan again and move more slowly."
        )
    model.transform(fit)
    model.update_point_3d_errors()
    model.write_binary(out / "sparse")
    model.write_text(out / "sparse")
    if (out / "images").exists():
        shutil.rmtree(out / "images")
    shutil.copytree(scan.images, out / "images")
    print(f"  {model.num_reg_images()} photos, {model.num_points3D()} points, "
          f"{model.compute_mean_reprojection_error():.2f} px error")
    return out
