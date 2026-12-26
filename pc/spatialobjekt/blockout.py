"""Writes the flat surfaces ARKit found as Roblox parts, in an .rbxmx model file."""

import xml.etree.ElementTree as ET
from pathlib import Path

import numpy as np

from .scan import Scan

THICKNESS = 0.2  # metres
MIN_AREA = 0.25  # square metres; smaller planes are mostly noise
COLOURS = {
    "floor": (163, 162, 165),
    "wall": (242, 243, 243),
    "ceiling": (229, 228, 223),
    "table": (160, 132, 79),
    "seat": (105, 102, 92),
    "door": (124, 92, 70),
    "window": (175, 221, 255),
}
OTHER = (198, 198, 198)


def _property(parent, kind, name, value):
    ET.SubElement(parent, kind, name=name).text = str(value)


def _vector(parent, name, values):
    node = ET.SubElement(parent, "Vector3", name=name)
    for axis, value in zip("XYZ", values):
        ET.SubElement(node, axis).text = f"{value:.5f}"


def _cframe(parent, position, rotation):
    node = ET.SubElement(parent, "CoordinateFrame", name="CFrame")
    for axis, value in zip("XYZ", position):
        ET.SubElement(node, axis).text = f"{value:.5f}"
    for row in range(3):
        for column in range(3):
            ET.SubElement(node, f"R{row}{column}").text = f"{rotation[row, column]:.6f}"


def write(scan: Scan, path: Path, studs_per_metre: float) -> int:
    """Writes the parts and returns how many there are."""
    planes = [p for p in scan.planes if p.width * p.length >= MIN_AREA]
    origin = scan.origin()

    root = ET.Element("roblox", version="4")
    model = ET.SubElement(root, "Item", {"class": "Model", "referent": "RBX0"})
    _property(ET.SubElement(model, "Properties"), "string", "Name", f"{scan.name} blockout")

    for index, plane in enumerate(planes, start=1):
        rotation = plane.transform[:3, :3]
        # The scanned surface is the top face, so the part's centre sits half a thickness behind it.
        centre = plane.transform[:3, 3] - rotation[:, 1] * THICKNESS / 2 - origin

        part = ET.SubElement(model, "Item", {"class": "Part", "referent": f"RBX{index}"})
        properties = ET.SubElement(part, "Properties")
        _property(properties, "string", "Name", plane.classification.capitalize())
        _property(properties, "bool", "Anchored", "true")
        r, g, b = COLOURS.get(plane.classification, OTHER)
        _property(properties, "Color3uint8", "Color3uint8", 0xFF000000 | r << 16 | g << 8 | b)
        _property(properties, "token", "TopSurface", 0)
        _property(properties, "token", "BottomSurface", 0)
        _cframe(properties, centre * studs_per_metre, rotation)
        _vector(properties, "size",
                np.array([plane.width, THICKNESS, plane.length]) * studs_per_metre)

    ET.indent(root)
    ET.ElementTree(root).write(path, encoding="utf-8")
    return len(planes)
