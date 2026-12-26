import argparse
import re
import shutil
import sys
from pathlib import Path

from . import blockout, scan
from .scan import ScanError

STUDS_PER_METRE = 1 / 0.28  # Roblox's own convention: one stud is 0.28 m
STUDIO_SETUP = Path(__file__).with_name("studio_setup.luau")


def _arguments():
    parser = argparse.ArgumentParser(
        prog="spatialobjekt", description="Turns a SpatialObjekt scan into Roblox Studio files.")
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("build", help="make the textured mesh and the blockout parts")
    parts = commands.add_parser("blockout", help="make only the blockout parts (takes seconds)")
    for command in (build, parts):
        command.add_argument("scan", type=Path, help="the .zip from the phone, or its folder")
        command.add_argument("-o", "--output", type=Path, default=Path("out"),
                             help="folder for the results (default: out)")
        command.add_argument("--studs-per-metre", type=float, default=STUDS_PER_METRE,
                             help="map scale (default: 3.571, real size)")
    build.add_argument("--quality", choices=["draft", "normal", "high"], default="normal")
    build.add_argument("--triangles", type=int, default=100_000,
                       help="triangles in the whole map (default: 100000)")
    build.add_argument("--triangles-per-mesh", type=int, default=10_000,
                       help="triangles in each piece, at most 20000 (default: 10000)")
    build.add_argument("--texture-size", type=int, default=2048, choices=[1024, 2048, 4096],
                       help="largest texture for each piece (default: 2048)")
    return parser.parse_args()


def main() -> int:
    options = _arguments()
    output = options.output.resolve()
    work = output / "work"
    work.mkdir(parents=True, exist_ok=True)
    try:
        captured = scan.load(options.scan, work)
        if not captured.frames:
            raise ScanError("This scan has no photos.")
        print(f"{captured.name}: {len(captured.frames)} photos, {len(captured.planes)} surfaces")
        stem = re.sub(r"[^\w-]+", "_", captured.name).strip("_") or "scan"
        results = []

        parts_path = output / f"{stem}_blockout.rbxmx"
        count = blockout.write(captured, parts_path, options.studs_per_metre)
        results.append(f"{parts_path}  ({count} parts)")

        if options.command == "build":
            # Imported late so that blockout works without the reconstruction tools.
            from . import poses, reconstruct, roblox
            reconstruct.check_tools()
            print("Refining camera positions...")
            colmap = poses.refine(captured, work)
            print("Building the mesh. This is the slow part.")
            mesh = reconstruct.reconstruct(colmap, work, options.quality, options.triangles)
            mesh_path = output / f"{stem}.glb"
            count = roblox.write(mesh, mesh_path, captured.origin(), options.studs_per_metre,
                                 options.triangles_per_mesh, options.texture_size)
            results.append(f"{mesh_path}  ({count} meshes)")
            shutil.copy(STUDIO_SETUP, output)
            results.append(str(output / STUDIO_SETUP.name))
    except ScanError as error:
        print(f"\nError: {error}", file=sys.stderr)
        return 1
    print("\nDone:\n  " + "\n  ".join(results))
    return 0


if __name__ == "__main__":
    sys.exit(main())
