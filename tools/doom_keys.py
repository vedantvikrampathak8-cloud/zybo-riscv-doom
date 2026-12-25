#!/usr/bin/env python3
"""Play Doom on the Zybo with this PC's keyboard and mouse, over the board's USB cable.

    python doom_keys.py              finds the board's serial port by itself
    python doom_keys.py COM5         or name it (Linux: /dev/ttyUSB1)
    --sens 3                         mouse speed
    --updown                         moving the mouse up and down also walks

Click the window to use the mouse. F12 gives the pointer back, so does switching windows.
"""
import argparse, os, sys, threading, tkinter as tk
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
import serial
from serial.tools import list_ports

HELP = """Click here to play

W A S D / arrows   move          mouse        turn
Shift              run           left click   fire
Ctrl               fire          right click  open, use
E / Space          open, use     wheel        change weapon
1 - 7              weapons       Esc          menu
Tab                map           F12          free the mouse"""

FIRE, USE, STRAFE_L, STRAFE_R = 0xA3, 0xA2, 0xA0, 0xA1
UP, DOWN, LEFT, RIGHT, RUN, ALT = 0xAD, 0xAF, 0xAC, 0xAE, 0xB6, 0xB8
KEYS = {"Up": UP, "Down": DOWN, "Left": LEFT, "Right": RIGHT, "Control_L": FIRE, "Control_R": FIRE,
        "space": USE, "Shift_L": RUN, "Shift_R": RUN, "Alt_L": ALT, "Alt_R": ALT, "Escape": 27,
        "Return": 13, "KP_Enter": 13, "Tab": 9, "BackSpace": 0x7F, "Pause": 0xFF,
        "minus": 0x2D, "equal": 0x3D, "comma": 0x2C, "period": 0x2E}
KEYS.update({f"F{i}": 0x80 + 0x3A + i for i in range(1, 11)})
KEYS["F11"] = 0xD7
LETTERS = {"w": UP, "s": DOWN, "a": STRAFE_L, "d": STRAFE_R, "e": USE}

def codes(sym):
    """Doom key codes for a Tk key name. Mapped letters send the letter too, so names and cheats type."""
    if sym in KEYS: return [KEYS[sym]]
    if len(sym) == 1 and sym.isascii():
        c = sym.lower()
        return ([LETTERS[c]] if c in LETTERS else []) + [ord(c)]
    return []

def find_port():
    # The Zybo's FTDI chip has two channels: the first is JTAG, the last is the serial port
    p = sorted((x for x in list_ports.comports() if x.vid == 0x0403), key=lambda x: (len(x.device), x.device))
    if not p: sys.exit("No Zybo serial port found. Is the board on and connected? You can also name it: doom_keys.py COM5")
    return p[-1].device

class Pointer:
    """Reads and moves the system pointer. Windows is asked directly, others go through Tk."""
    def __init__(self, root):
        self.root = root
        self.win = None
        if sys.platform == "win32":
            import ctypes
            self.ct, self.win = ctypes, ctypes.windll.user32
    def get(self):
        if self.win:
            class P(self.ct.Structure): _fields_ = [("x", self.ct.c_long), ("y", self.ct.c_long)]
            p = P(); self.win.GetCursorPos(self.ct.byref(p)); return p.x, p.y
        return self.root.winfo_pointerxy()
    def center(self):
        r = self.root; w, h = r.winfo_width() // 2, r.winfo_height() // 2
        if self.win: self.win.SetCursorPos(r.winfo_rootx() + w, r.winfo_rooty() + h)
        else: r.event_generate("<Motion>", warp=True, x=w, y=h); r.update_idletasks()

class App:
    def __init__(self, port, sens, updown):
        self.port, self.sens, self.updown = port, sens, updown
        self.held, self.release, self.buttons, self.sent = set(), {}, 0, 0
        self.captured, self.ref, self.fx, self.fy = False, (0, 0), 0.0, 0.0
        r = self.root = tk.Tk(); r.title(f"Doom - {port.port}"); r.geometry("620x300"); r.configure(bg="#201010")
        self.label = tk.Label(r, text=HELP, font=("Consolas", 12), fg="#e0c090", bg="#201010", justify="left")
        self.label.pack(expand=True)
        self.ptr = Pointer(r)
        r.bind_all("<KeyPress>", self.press); r.bind_all("<KeyRelease>", self.up)
        r.bind_all("<ButtonPress>", self.btn_down); r.bind_all("<ButtonRelease>", self.btn_up)
        r.bind_all("<MouseWheel>", lambda e: self.wheel(e.delta > 0))
        r.bind("<FocusOut>", lambda e: self.blur() if e.widget is r else None)
        r.after(12, self.tick)

    # ---- keyboard
    def send(self, down, sym):
        for c in codes(sym): self.port.write(bytes([0xF1 if down else 0xF0, c]))
    @staticmethod
    def name(e): return e.keysym.lower() if len(e.keysym) == 1 else e.keysym
    def press(self, e):
        k = self.name(e)
        if k == "F12": self.capture(False); return "break"
        if k in self.release: self.root.after_cancel(self.release.pop(k))   # Linux auto-repeat
        if k not in self.held: self.held.add(k); self.send(True, k)
        return "break"
    def up(self, e):
        k = self.name(e)
        def do():
            self.release.pop(k, None)
            if k in self.held: self.held.discard(k); self.send(False, k)
        if sys.platform == "win32": do()
        else: self.release[k] = self.root.after(8, do)
        return "break"

    # ---- mouse: bit 0 left, 1 right, 2 middle, 3 wheel up, 4 wheel down
    BITS = {1: 1, 3: 2, 2: 4}
    def btn_down(self, e):
        if e.num in (4, 5): return self.wheel(e.num == 4)                   # Linux wheel
        if not self.captured: return self.capture(True)
        self.buttons |= self.BITS.get(e.num, 0); self.mouse(0, 0)
    def btn_up(self, e):
        if self.captured and e.num in self.BITS: self.buttons &= ~self.BITS[e.num]; self.mouse(0, 0)
    def wheel(self, up):
        if not self.captured: return
        bit = 8 if up else 16
        self.buttons |= bit; self.mouse(0, 0)
        def off(): self.buttons &= ~bit; self.mouse(0, 0)
        self.root.after(60, off)
    def mouse(self, dx, dy):
        while True:
            x, y = max(-63, min(63, dx)), max(-63, min(63, dy)); dx -= x; dy -= y
            self.port.write(bytes([0xF2, self.buttons, x + 64, y + 64]))
            if not dx and not dy: return
    def capture(self, on):
        if on == self.captured: return
        self.captured = on
        for w in (self.root, self.label): w.configure(cursor="none" if on else "")
        self.label.configure(fg="#604030" if on else "#e0c090")
        if on: self.root.focus_force(); self.ptr.center(); self.ref = self.ptr.get()
        elif self.buttons: self.buttons = 0; self.mouse(0, 0)
    def tick(self):
        if self.captured:
            x, y = self.ptr.get(); mx, my = x - self.ref[0], y - self.ref[1]
            if mx or my:
                self.ref = (x, y)
                r = self.root                                               # back to the middle only near the edge
                if abs(x - r.winfo_rootx() - r.winfo_width() // 2) > r.winfo_width() // 4 or \
                   abs(y - r.winfo_rooty() - r.winfo_height() // 2) > r.winfo_height() // 4:
                    self.ptr.center(); self.ref = self.ptr.get()
                self.fx += mx * self.sens
                if self.updown: self.fy -= my * self.sens
                dx, dy = int(self.fx), int(self.fy); self.fx -= dx; self.fy -= dy
                if dx or dy: self.mouse(dx, dy)
        self.root.after(12, self.tick)
    def blur(self):
        self.capture(False); self.held.clear(); self.buttons = 0
        self.port.write(b"\xF3")

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("port", nargs="?"); ap.add_argument("--sens", type=float, default=3.0); ap.add_argument("--updown", action="store_true")
    a = ap.parse_args()
    if sys.platform == "win32":
        import ctypes; ctypes.windll.user32.SetProcessDPIAware()
    name = a.port or find_port()
    try: port = serial.Serial(name, 115200, timeout=0.1, write_timeout=1)
    except serial.SerialException as e: sys.exit(f"Cannot open {name}: {e}\nClose other serial terminals first.")
    print(f"connected to {name}")
    app = App(port, a.sens, a.updown)
    def console():
        while True:
            try: d = port.read(256)
            except Exception: return
            if d: sys.stdout.write(d.decode("ascii", "replace").replace("\r", "")); sys.stdout.flush()
    threading.Thread(target=console, daemon=True).start()
    app.root.focus_force(); app.root.mainloop()

if __name__ == "__main__": main()
