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

Allow camera access. Location access is optional; see [GPS and direction](#gps-and-direction).

- **Auto** keeps taking photos while you pan or walk, up to 3 a second, whenever the view has changed by
  about a tenth. Photos get further apart as the 500 limit comes closer. Pan back over an area and it
  replaces blurred photos with sharper ones and adds photos where the area is still blue.
  Shaky moments are skipped, so only sharp photos are kept.
  The camera focuses once and holds it; tap the picture to focus again.
  **Manual** takes one per tap. A scan holds up to 500 photos.
- White triangles show the 3D shape measured so far: large on flat areas, small around details.
  Everything the app can't measure for sure stays blue, a little lighter once it has photos, so step
  sideways there. Blank walls, sky and things more than 5 m away may stay blue.
- The mini map follows the phone. Points and photos float where they were taken, and the phone passes
  through them.
- Walk sideways around the place, once looking across and once looking down. 100 to 300 photos suit a
  room. Turning on the spot gives no depth.
- Blank walls, glass, mirrors and moving people don't scan well.

The arrow finishes the scan. The app also saves after the first photo, every 20 photos, and when you
switch to another app, so a crash doesn't lose the whole scan.

## Preview

A finished scan opens as a 3D preview to turn and zoom. The phone measures rough depth by comparing
overlapping photos, joins it into one mesh, and colours it from your photos. Sky and things more than
10 m away are left out. Buttons show or
hide the surfaces, the tracked points and the place each photo was taken. With fewer than 30 photos
it is only a rough guess. The walls and floors it finds are saved with the scan, so open the preview once
before sharing and the PC tool turns them into parts too. The full mesh comes from the PC tool.

Share a scan as a `.zip` from the list or the preview, or copy it with the Files app.

## GPS and direction

If you allow location access, each scan stores its GPS position and which way is north.

- The capture screen shows the current accuracy, such as "GPS ±5 m".
- The map button shows your scans on a satellite map, with the path you walked. The path needs a
  steady compass reading, so indoors there may only be a pin.
- The PC tool uses both to turn the map north and to place scans next to each other.

The position is part of the shared `.zip`, so anyone you send it to can see where you scanned.

## Make the Roblox files

On Windows, download this repository and double-click `pc/SpatialObjekt.bat`. The first start installs
[pixi](https://pixi.sh) and downloads the tools, which can take several minutes. Then drop the scan
`.zip` on the window, pick a quality and press Convert. Results go to `Documents\SpatialObjekt`.

To use commands instead, install pixi, then on Windows or Linux:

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

## What has been tested

- The PC tool rebuilds a rendered 4 x 2.5 x 3 m room with a median error of 0.3 cm.
- The app has been installed and opened on an iPhone XS Max. Its preview, depth and plane code are
  tested with a rendered room.
- Not tested yet: a full scan of a real place, GPS and compass readings on a phone, and importing the
  results into Roblox Studio.

## Tests

- App: Product > Test in Xcode, on any iPhone simulator.
- PC tool: `cd pc && pixi run -e test test`. It includes a full run on a rendered room.
