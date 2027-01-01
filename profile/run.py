#!/usr/bin/env python3
"""Measures the app in the iOS Simulator, one scenario after another (App/Sources/Profile/Profile.swift).

Build it first, in Release and with the PROFILE condition:

  make project
  xcodebuild -project Wayfinder.xcodeproj -scheme Wayfinder -configuration Release -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/Profile CODE_SIGNING_ALLOWED=NO \
    ARCHS=arm64 STRIP_INSTALLED_PRODUCT=NO 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PROFILE' build

Then, with a booted simulator and one or more folders that hold maps:

  profile/run.py --device <udid> --app <path>.app --maps TestMaps --out <folder> launch map search

Each scenario adds its lines to <out>/results.jsonl. --sample also keeps what the threads did, in <out>/<label>-<scenario>.txt.
"""
import argparse, json, os, pathlib, re, shutil, subprocess, sys, threading, time

BUNDLE = "com.j23n.wayfinder"
ALL = ["launch", "idle", "tiles", "map", "search", "places", "directions", "guiding", "saved", "catalog"]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--device", required=True)
    p.add_argument("--app", help="installs it first")
    p.add_argument("--maps", nargs="*", default=[], help="folders with maps, or maps")
    p.add_argument("--networks", nargs="*", default=[], help="the same for countries' main roads")
    p.add_argument("--list", help="a maps.json")
    p.add_argument("--out", required=True)
    p.add_argument("--label", default="")
    p.add_argument("--city", default="bologna")
    p.add_argument("--area", default="")
    p.add_argument("--far", default="", help="name,lat,lon,lat,lon;…")
    p.add_argument("--repeat", type=int, default=1)
    p.add_argument("--timeout", type=int, default=900)
    p.add_argument("--sample", action="store_true")
    p.add_argument("--idle", type=float, default=50, help="waits until this much of the processor is idle, for up to 10 minutes")
    p.add_argument("scenarios", nargs="*", default=ALL)
    a = p.parse_args()
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    if a.app:
        subprocess.run(["xcrun", "simctl", "install", a.device, a.app], check=True)
    support = out / ("support-" + (a.label or "maps"))
    shutil.rmtree(support, ignore_errors=True)
    for name, sources in (("Maps", a.maps), ("Networks", a.networks)):
        (support / name).mkdir(parents=True)
        for s in map(lambda s: pathlib.Path(s).resolve(), sources):
            for one in [s] if (s / "manifest.json").exists() else [f for f in s.iterdir() if (f / "manifest.json").exists()]:
                (support / name / one.name).symlink_to(one)
    env = dict(os.environ, SIMCTL_CHILD_PROFILE_SUPPORT=str(support), SIMCTL_CHILD_PROFILE_OUT=str(out / "results.jsonl"), SIMCTL_CHILD_PROFILE_CITY=a.city,
               SIMCTL_CHILD_PROFILE_LABEL=a.label, SIMCTL_CHILD_PROFILE_FAR=a.far, SIMCTL_CHILD_PROFILE_AREA=a.area or a.city)
    if a.list:
        env["SIMCTL_CHILD_PROFILE_LIST"] = str(pathlib.Path(a.list).resolve())
    for scenario in a.scenarios:
        for i in range(a.repeat):
            mac = Mac()
            mac.wait(a.idle)
            r = subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", a.device, BUNDLE, "-profile", scenario], env=env, capture_output=True, text=True)
            if r.returncode:
                sys.exit(r.stderr)
            pid, start, sampler = int(r.stdout.rsplit(":", 1)[1]), time.time(), None
            if a.sample:
                sampler = subprocess.Popen(["sample", str(pid), str(a.timeout), "5", "-mayDie", "-file", str(out / f"{a.label}-{scenario}.txt")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            while alive(pid) and time.time() - start < a.timeout:
                time.sleep(0.5)
            state = "done"
            if alive(pid):
                state = "took too long"
                subprocess.run(["xcrun", "simctl", "terminate", a.device, BUNDLE])
            if sampler:
                sampler.wait()
            last = (out / "results.jsonl").read_text().splitlines()[-1:] if (out / "results.jsonl").exists() else []
            if state == "done" and (not last or json.loads(last[0])["phase"] != "end"):
                state = "CRASHED, see ~/Library/Logs/DiagnosticReports"
            idle = mac.stop()
            with open(out / "results.jsonl", "a") as f:
                f.write(json.dumps({"phase": "mac", "scenario": scenario, "label": a.label, "state": state, "idle_median": idle[len(idle) // 2], "idle_least": idle[0]}) + "\n")
            print(f"{a.label} {scenario} {i + 1}/{a.repeat}: {state}, {time.time() - start:.0f} s, the Mac was {idle[len(idle) // 2]:.0f}% idle, at least {idle[0]:.0f}%", flush=True)
    shutil.rmtree(support, ignore_errors=True)


class Mac:
    """How much of the Mac's processor nobody uses, every 2 seconds. Other work on it makes everything slower."""

    def __init__(self):
        self.idle = []
        self.top = subprocess.Popen(["top", "-l", "0", "-s", "2", "-n", "0"], stdout=subprocess.PIPE, text=True)
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        first = True
        for line in self.top.stdout:
            if found := re.search(r"([0-9.]+)% idle", line):
                # The first one is since the Mac started
                if not first:
                    self.idle.append(float(found[1]))
                first = False

    def wait(self, least):
        start = time.time()
        while time.time() - start < 600 and not (len(self.idle) >= 3 and min(self.idle[-3:]) >= least):
            time.sleep(1)
        self.idle = []

    def stop(self):
        self.top.terminate()
        return sorted(self.idle) or [0]


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


if __name__ == "__main__":
    main()
