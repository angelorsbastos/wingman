"""Start Wingman when you sign in to Windows (or not): the "Wingman" entry in
HKEY_CURRENT_USER\\...\\Run, the same list Task Manager's Startup apps tab shows.

It starts the installed Wingman.exe, or, run from the source code, pythonw.exe
with tray.py, so it opens with its tray icon and no terminal either way.
"""
import pathlib
import sys
import winreg

import paths

RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
NAME = "Wingman"


def command():
    """What Windows runs at sign-in."""
    if paths.FROZEN:
        return f'"{sys.executable}"'
    pythonw = pathlib.Path(sys.executable).with_name("pythonw.exe")
    tray = pathlib.Path(__file__).with_name("tray.py")
    return f'"{pythonw}" "{tray}"'


def is_enabled():
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as key:
            winreg.QueryValueEx(key, NAME)
            return True
    except OSError:
        return False


def set_enabled(on):
    """Add or remove the entry. Re-adding also refreshes the path (e.g. after
    the project folder moved)."""
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
        if on:
            winreg.SetValueEx(key, NAME, 0, winreg.REG_SZ, command())
        else:
            try:
                winreg.DeleteValue(key, NAME)
            except FileNotFoundError:
                pass
    print(f"start with Windows: {'on' if on else 'off'}")
