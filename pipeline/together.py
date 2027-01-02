"""Ends everything that a release started as soon as the release itself ends, also when it's killed.

Its builds and the processes of its pools would go on without it, and write into the folders that the next run works in.
"""
import concurrent.futures
import multiprocessing
import os
import signal
import subprocess
import threading
import time

PARENT = "WAYFINDER_PARENT"


def workers(count):
    """A pool of processes that end with this one. Each starts anew, because a copy of this one would keep the others from noticing its end."""
    return concurrent.futures.ProcessPoolExecutor(count, multiprocessing.get_context("spawn"), initializer=watch)


def watch():
    def wait():
        multiprocessing.parent_process().join()
        os._exit(1)
    threading.Thread(target=wait, daemon=True).start()


def run(args, **more):
    """Like subprocess.run, for a program that calls `end_with_parent`. It gets a group of its own, which its tools are in too."""
    return subprocess.run(args, start_new_session=True, env={**os.environ, PARENT: str(os.getpid())}, **more)


def end_with_parent():
    """Ends this program and its tools once the one that started it with `run` is gone. Started in another way, it goes on."""
    parent = int(os.environ.pop(PARENT, 0))

    def wait():
        while os.getppid() == parent:
            time.sleep(1)
        os.killpg(os.getpid(), signal.SIGKILL)
    if parent:
        threading.Thread(target=wait, daemon=True).start()
