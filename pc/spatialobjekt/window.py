import ctypes
import os
import queue
import re
import signal
import subprocess
import sys
import threading
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

from tkinterdnd2 import DND_FILES, TkinterDnD

from . import OWN_SETTINGS

QUALITIES = {
    "Draft (fastest)": "draft",
    "Normal": "normal",
    "High (slowest)": "high",
}
IS_WINDOWS = sys.platform == "win32"


def results_folder(scan: Path) -> Path:
    name = re.sub(r"[^\w -]+", "_", scan.stem).strip() or "scan"
    return Path.home() / "Documents" / "SpatialObjekt" / name


def command(scan: Path, output: Path, quality: str, parts_only: bool, beside: Path | None) -> list[str]:
    arguments = [sys.executable, "-u", "-m", "spatialobjekt", "blockout" if parts_only else "build",
                 str(scan), "-o", str(output)]
    if not parts_only:
        arguments += ["--quality", quality]
    if beside:
        arguments += ["--beside", str(beside)]
    return arguments


def start(arguments: list[str]) -> subprocess.Popen:
    options = {"creationflags": subprocess.CREATE_NO_WINDOW} if IS_WINDOWS else {"start_new_session": True}
    return subprocess.Popen(
        arguments, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
        cwd=Path(__file__).parents[1], env=OWN_SETTINGS | {"PYTHONUTF8": "1"}, **options)


def stop(process: subprocess.Popen):
    if process.poll() is not None:
        return
    if IS_WINDOWS:
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(process.pid)], capture_output=True,
                       creationflags=subprocess.CREATE_NO_WINDOW)
    else:
        os.killpg(process.pid, signal.SIGKILL)


def show_folder(folder: Path):
    if IS_WINDOWS:
        os.startfile(folder)
    else:
        subprocess.Popen(["xdg-open", str(folder)])


class Window(TkinterDnD.Tk):
    def __init__(self, scan: Path | None = None):
        super().__init__()
        self.title("SpatialObjekt")
        self.minsize(560, 520)
        self.scan: Path | None = None
        self.beside: Path | None = None
        self.output: Path | None = None
        self.process: subprocess.Popen | None = None
        self.was_stopped = False
        self.messages: queue.Queue = queue.Queue()

        body = ttk.Frame(self, padding=20)
        body.pack(fill="both", expand=True)

        self.drop = tk.Label(body, height=5, relief="groove", borderwidth=2, cursor="hand2",
                             font=("Segoe UI", 12), wraplength=480)
        self.drop.pack(fill="x")
        self.drop.bind("<Button-1>", lambda _: self.browse())
        self.drop.drop_target_register(DND_FILES)
        self.drop.dnd_bind("<<Drop>>", self.dropped)

        choices = ttk.Frame(body)
        choices.pack(fill="x", pady=(16, 0))
        choices.columnconfigure(1, weight=1)
        ttk.Label(choices, text="Quality").grid(row=0, column=0, sticky="w", padx=(0, 12))
        self.quality = ttk.Combobox(choices, values=list(QUALITIES), state="readonly")
        self.quality.current(0)
        self.quality.grid(row=0, column=1, sticky="ew")
        self.parts_only = tk.BooleanVar()
        self.parts_box = ttk.Checkbutton(
            choices, text="Only plain floors and walls (takes seconds)", variable=self.parts_only,
            command=self.refresh)
        self.parts_box.grid(row=1, column=1, sticky="w", pady=(8, 0))
        ttk.Label(choices, text="Next to").grid(row=2, column=0, sticky="w", pady=(8, 0))
        self.beside_button = ttk.Button(choices, command=self.choose_beside)
        self.beside_button.grid(row=2, column=1, sticky="ew", pady=(8, 0))

        buttons = ttk.Frame(body)
        buttons.pack(fill="x", pady=(16, 0))
        self.convert_button = ttk.Button(buttons, text="Convert", command=self.convert)
        self.convert_button.pack(side="left")
        self.stop_button = ttk.Button(buttons, text="Stop", command=self.stop)
        self.stop_button.pack(side="left", padx=8)
        self.folder_button = ttk.Button(
            buttons, text="Open results", command=lambda: show_folder(self.output))
        self.folder_button.pack(side="right")

        self.bar = ttk.Progressbar(body, mode="indeterminate")
        self.bar.pack(fill="x", pady=(16, 0))
        self.status = ttk.Label(body, text="Ready")
        self.status.pack(anchor="w", pady=(8, 0))
        self.log = tk.Text(body, height=10, state="disabled", wrap="word", font=("Consolas", 9))
        self.log.pack(fill="both", expand=True, pady=(8, 0))

        self.protocol("WM_DELETE_WINDOW", self.close)
        if scan:
            self.choose(scan)
        self.refresh()

    def browse(self):
        chosen = filedialog.askopenfilename(
            parent=self, title="Choose a scan", filetypes=[("Scan from the iPhone", "*.zip")])
        if chosen:
            self.choose(Path(chosen))

    def dropped(self, event):
        files = self.tk.splitlist(event.data)
        if files:
            self.choose(Path(files[0]))

    def choose(self, scan: Path):
        if self.process:
            return
        if not scan.is_dir() and scan.suffix.lower() != ".zip":
            messagebox.showinfo("SpatialObjekt", "Choose the .zip that the iPhone app shared.", parent=self)
            return
        self.scan = scan.resolve()
        self.output = None
        self.status["text"] = "Ready"
        self.refresh()

    def choose_beside(self):
        if self.beside:
            self.beside = None
        else:
            chosen = filedialog.askopenfilename(
                parent=self, title="Choose the scan to place it next to",
                filetypes=[("Scan from the iPhone", "*.zip")])
            self.beside = Path(chosen).resolve() if chosen else None
        self.refresh()

    def refresh(self):
        is_busy = self.process is not None
        self.drop["text"] = self.scan.name if self.scan else "Drop a scan .zip here, or click to choose one"
        self.beside_button["text"] = (
            f"{self.beside.name} (click to remove)" if self.beside
            else "Another scan of the same area (optional)...")
        self.quality["state"] = "disabled" if is_busy or self.parts_only.get() else "readonly"
        for widget, is_on in (
            (self.convert_button, self.scan and not is_busy),
            (self.stop_button, is_busy),
            (self.folder_button, self.output and self.output.exists() and not is_busy),
            (self.beside_button, not is_busy),
            (self.parts_box, not is_busy),
        ):
            widget["state"] = "normal" if is_on else "disabled"

    def convert(self):
        self.output = results_folder(self.scan)
        self.log["state"] = "normal"
        self.log.delete("1.0", "end")
        self.log["state"] = "disabled"
        self.was_stopped = False
        try:
            self.output.mkdir(parents=True, exist_ok=True)
            self.process = start(command(
                self.scan, self.output, QUALITIES[self.quality.get()], self.parts_only.get(), self.beside))
        except OSError as error:
            messagebox.showerror("SpatialObjekt", f"Can't start the conversion. {error}", parent=self)
            return
        threading.Thread(target=self.listen, args=(self.process,), daemon=True).start()
        self.status["text"] = "Converting. A big scan can take hours, so leave this window open."
        self.bar.start()
        self.refresh()
        self.after(100, self.update_log)

    def listen(self, process: subprocess.Popen):
        while chunk := process.stdout.read1(4096):
            self.messages.put(chunk.decode("utf-8", "replace"))
        self.messages.put(process.wait())

    def update_log(self):
        while not self.messages.empty():
            message = self.messages.get()
            if isinstance(message, int):
                self.finished(message)
                return
            self.log["state"] = "normal"
            self.log.insert("end", message.replace("\r\n", "\n"))
            self.log.see("end")
            self.log["state"] = "disabled"
        self.after(100, self.update_log)

    def finished(self, code: int):
        self.process = None
        self.bar.stop()
        if self.was_stopped:
            self.status["text"] = "Stopped"
        elif code == 0:
            self.status["text"] = "Done. Import the files into Roblox Studio."
        else:
            self.status["text"] = "It didn't work. The reason is at the end of the text below."
        self.refresh()
        self.bell()

    def stop(self):
        if self.process:
            self.was_stopped = True
            stop(self.process)

    def close(self):
        if self.process:
            if not messagebox.askyesno("SpatialObjekt", "Stop converting and close?", parent=self):
                return
            self.stop()
        self.destroy()


def main():
    if IS_WINDOWS:
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    Window(Path(sys.argv[1]) if len(sys.argv) > 1 else None).mainloop()


if __name__ == "__main__":
    main()
