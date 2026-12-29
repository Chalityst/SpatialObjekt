import sys
import time
import tkinter as tk
import zipfile
from pathlib import Path

import pytest

from spatialobjekt import window

FIXTURE = Path(__file__).parent / "fixtures" / "scan.json"


@pytest.fixture
def scan_zip(tmp_path):
    path = tmp_path / "My scan.zip"
    with zipfile.ZipFile(path, "w") as z:
        z.write(FIXTURE, "Scan/scan.json")
        z.writestr("Scan/images/00001.jpg", b"")
    return path


@pytest.fixture
def app(scan_zip, tmp_path, monkeypatch):
    monkeypatch.setattr(window, "results_folder", lambda scan: tmp_path / "results")
    try:
        app = window.Window(scan_zip)
    except tk.TclError as error:
        if sys.platform == "win32":
            raise
        pytest.skip(f"no screen: {error}")
    yield app
    app.stop()
    app.destroy()


def finish(app):
    end = time.monotonic() + 60
    while app.process and time.monotonic() < end:
        app.update()
        time.sleep(0.02)
    assert app.process is None


def test_makes_parts_from_a_scan(app, tmp_path):
    assert app.drop["text"] == "My scan.zip"
    app.parts_only.set(True)
    app.convert_button.invoke()
    assert str(app.convert_button["state"]) == "disabled"
    finish(app)
    assert app.status["text"].startswith("Done"), app.log.get("1.0", "end")
    assert (tmp_path / "results" / "Contract_check_blockout.rbxmx").exists()
    assert str(app.folder_button["state"]) == "normal"


def test_shows_why_a_scan_failed(app):
    app.convert_button.invoke()
    finish(app)
    assert app.status["text"].startswith("It didn't work")
    assert "at least 12" in app.log.get("1.0", "end")


def test_stop_ends_the_conversion(app, monkeypatch):
    monkeypatch.setattr(window, "command", lambda *_: [sys.executable, "-c", "import time; time.sleep(60)"])
    app.convert_button.invoke()
    app.stop_button.invoke()
    finish(app)
    assert app.status["text"] == "Stopped"


def test_builds_the_command():
    made = window.command(Path("a.zip"), Path("out"), "draft", False, Path("b.zip"))
    assert made[3:] == ["spatialobjekt", "build", "a.zip", "-o", "out", "--quality", "draft", "--beside", "b.zip"]
