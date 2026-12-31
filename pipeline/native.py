"""Builds the tools in native/, two steps of a map that are too slow in Python: `places` reads OpenStreetMap for places.py,
and `cut` cuts the drawn map's tiles for trim.py. They are built on their first use and after a change, into .build/native.
"""
import fcntl
import functools
import os
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.join(os.path.dirname(HERE), ".build/native")


@functools.cache
def tool(name):
    """The path of one of them, up to date."""
    os.makedirs(FOLDER, exist_ok=True)
    with open(os.path.join(FOLDER, "lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)  # Several maps may be built at once
        for step in (["-S", os.path.join(HERE, "native"), "-B", FOLDER], ["--build", FOLDER, "--parallel"]):
            r = subprocess.run(["cmake", *step], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if r.returncode:
                raise RuntimeError(f"pipeline/native can't be built. pipeline/README.md says what it needs.\n{r.stdout[-3000:]}")
    return os.path.join(FOLDER, name)
