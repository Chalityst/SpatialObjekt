# SpatialObjekt

Scan a real place with an iPhone and turn it into a Roblox map. It works without LiDAR; the phone it
is made for is the iPhone XS Max.

1. **The iPhone app** (`SpatialObjekt/`) takes photos as you walk and records where each one was taken,
   along with the floors, walls and tables it finds.
2. **The PC tool** (`pc/`) turns that scan into files for Roblox Studio, at real size:
   - a textured mesh (`.glb`), cut into pieces that fit Studio's limit of 20,000 triangles each
   - a blockout (`.rbxmx`) with a plain Roblox part for every flat surface

![The app's screens](docs/screens.jpg)

_Drawn in the simulator with sample data. It has no camera, so a plain background stands in for the
camera picture._

## Install the app

You need a Mac with Xcode 16 or later. Intel machines stop at macOS 26 and Xcode 26, which is fine.

1. Open `SpatialObjekt.xcodeproj`.
2. Select the SpatialObjekt target, open Signing & Capabilities and pick your team. A free Apple ID
   works; the app then has to be installed again every 7 days. To keep your team out of git, put
   `DEVELOPMENT_TEAM = <your team id>` in a file called `Signing.local.xcconfig` instead.
3. If Xcode says the bundle identifier is taken, change `com.chalityst.SpatialObjekt` to your own.
4. Plug in the iPhone, choose it at the top of the window and press Run. The simulator has no camera.

## Scan

- **Auto** takes a photo each time you have moved or turned enough. Pan back over an area and it
  replaces blurred photos with sharper ones and adds photos where the area is still blue.
  **Manual** takes one per tap.
- Blue areas still need photos. White lines are flat surfaces that will become parts.
- Walk sideways around the place, once looking across and once looking down. 100 to 300 photos suit a
  room. Turning on the spot gives no depth.
- Blank walls, glass, mirrors and moving people don't scan well.

The arrow finishes the scan and opens a 3D preview to turn and zoom. It measures rough depth by
comparing overlapping photos, straightens walls and floors, and colours them from your photos. Buttons also
show the tracked points and where each photo was taken; the full mesh comes from the PC
tool. If you allow location access, the app also saves the scan's GPS position and shows it in the list.
The map button shows your scans and the path you walked. The position is part of the shared `.zip`. Share it as a `.zip` from the list, or copy it with the Files app.

## Make the Roblox files

Install [pixi](https://pixi.sh), then on Windows or Linux:

```
cd pc
pixi run blockout "C:\path\to\Scan.zip"
pixi run build "C:\path\to\Scan.zip" --quality draft
```

If the scan has a compass direction, the map is turned so that north is -Z in Studio. To put two scans
of the same area in one map, build the first one as usual, then build the second with
`--beside "C:\path\to\First.zip"`. GPS is often 5 m off or more, so expect to nudge it into place.

`blockout` takes seconds. `build` takes much longer, because it measures depth in every photo on the
processor, so start with `draft`. A 48-photo test took 13 minutes in draft on a
4-core machine; expect the time to grow with the number of photos. Results go to `pc/out`. `pixi run build --help` lists the settings.

`out/work/colmap` holds the photos and refined cameras in COLMAP format, which Gaussian splat trainers
also read. Studio imports meshes, not splats, so the tool doesn't make them.

## Put it in Roblox Studio

1. Import the `.glb` with the 3D Importer. Keep **Scale Unit** on **Studs**, and turn on **Insert
   Using Scene Position** so it lines up with the blockout.
2. Select the imported model and paste `out/studio_setup.luau` into the command bar. It anchors the
   pieces, turns on collisions that follow their shape and adds a spawn point.
3. For the blockout, drag the `.rbxmx` into the 3D view, or right-click Workspace and choose Insert
   from File.

A scan is a starting point. The best-playing maps usually use the blockout for floors and walls, and
keep scanned pieces for the things that make the place recognisable.

## Tests

- App: Product > Test in Xcode, on any iPhone simulator.
- PC tool: `cd pc && pixi run -e test test`. It includes a full run on a rendered room.
