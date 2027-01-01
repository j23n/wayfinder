import json
import os
import re
import sys
import tempfile
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import publish


class Site:
    """Stands in for GitHub behind its command line tool. `fails` has what goes wrong, as a part of the request and whether
    GitHub does it all the same."""

    def __init__(self):
        self.releases, self.files, self.fails, self.asked = {"maps": 1}, {}, [], []

    def add(self, name, data, release=1, state="uploaded"):
        id = 100 + len(self.asked) + len(self.files)
        self.files[id] = {"id": id, "name": name, "data": data, "size": len(data), "state": state, "release": release, "created_at": "2027-01-01T00:00:00Z"}
        return self.files[id]

    def names(self):
        return sorted(f["name"] for f in self.files.values())

    def run(self, args, **more):
        done = lambda code, out="", err="": type("Done", (), {"returncode": code, "stdout": out, "stderr": err})
        line = " ".join(args[2:])
        self.asked.append(line)
        fail = next((f for f in self.fails if f[0] in line), None)
        if fail:
            self.fails.remove(fail)
            if fail[1] == "part":
                self.add(re.search("name=(.*)", line)[1], b"", state="starter")
            if fail[1] != "done":
                return done(1, err="gh: No server is currently available to service your request. (HTTP 503)")
        try:
            answer = self.answer(args[2:], line)
        except KeyError:
            return done(1, err="gh: Not Found (HTTP 404)")
        return done(1, err="gh: Bad Gateway (HTTP 502)") if fail else done(0, json.dumps(answer) if answer is not None else "")

    def answer(self, args, line):
        if found := re.search(r"releases/tags/(\S+)", line):
            return {"id": self.releases[found[1]]}
        if "POST" in args and (found := re.search(r"releases/(\d+)/assets\?name=(.*)", line)):
            if found[2] in self.names():
                raise AssertionError("already_exists")
            with open(args[args.index("--input") + 1], "rb") as f:
                return {k: v for k, v in self.add(found[2], f.read(), int(found[1])).items() if k != "data"}
        if found := re.search(r"releases/(\d+)/assets\?", line):
            return [{k: v for k, v in f.items() if k != "data"} for f in self.files.values() if f["release"] == int(found[1])]
        if found := re.search(r"assets/(\d+)", line):
            file = self.files[int(found[1])]
            if "DELETE" in args:
                del self.files[file["id"]]
                return None
            if "PATCH" in args:
                file["name"] = args[-1].removeprefix("name=")
                return {k: v for k, v in file.items() if k != "data"}
            return json.loads(file["data"])
        return [{"tag_name": tag} for tag in self.releases]


class GitHub(unittest.TestCase):
    def setUp(self):
        self.site, self.slept = Site(), []
        for what in (unittest.mock.patch.object(publish.subprocess, "run", self.site.run), unittest.mock.patch.object(publish.time, "sleep", self.slept.append)):
            what.start()
            self.addCleanup(what.stop)
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.file = os.path.join(work.name, "file")
        with open(self.file, "w") as f:
            json.dump({"maps": ["new"]}, f)

    def test_tries_again_when_it_is_down(self):
        for what in (None, "part", "done"):  # Nothing came, a part, or all of it
            self.site.files.clear()
            place = publish.GitHub()
            self.site.fails = [("POST", what)]
            place.put(self.file, "a.gz")
            self.assertEqual((self.site.names(), [f["state"] for f in self.site.files.values()], place.has("a.gz")), (["a.gz"], ["uploaded"], True))
        self.assertEqual(self.slept, [5, 5, 5])

    def test_gives_up_after_a_while(self):
        place = publish.GitHub()
        self.site.fails = [("POST", None)] * 9
        with self.assertRaises(publish.Down):
            place.put(self.file, "a.gz")
        self.assertEqual(self.slept, list(publish.WAITS))

    def test_deletes_a_file_once(self):
        self.site.add("a.gz", b"1")
        place = publish.GitHub()
        self.site.fails = [("DELETE", "done")]
        place.delete("a.gz")
        self.assertEqual((self.site.names(), place.has("a.gz")), ([], False))

    def test_finds_the_list_that_a_run_left_under_its_other_name(self):
        self.site.add(publish.LIST, json.dumps({"maps": ["old"]}).encode())
        self.site.fails = [("PATCH", None)] * 9
        with self.assertRaises(publish.Down):
            publish.GitHub().write_list(self.file)
        self.assertEqual(self.site.names(), [publish.NEW])
        self.site.fails = []
        self.assertEqual(publish.GitHub().read_list(), {"maps": ["new"]})
        self.assertEqual(self.site.names(), [publish.LIST])

    def test_starts_no_empty_list_when_there_are_maps(self):
        self.assertEqual(publish.GitHub().read_list(), {"maps": []})
        self.site.releases["maps-italy"] = 2
        with self.assertRaises(RuntimeError):
            publish.GitHub().read_list()


class Publish(unittest.TestCase):
    def test_each_content_goes_up_once_and_the_list_last(self):
        with tempfile.TemporaryDirectory() as folder:
            at, puts = os.path.join(folder, "map"), []
            os.makedirs(os.path.join(at, "timetable"))
            for name, text in {"map.mbtiles": "a", "places.sqlite": "b", "trails.sqlite": "b", "timetable/tt.bin": "c"}.items():
                with open(os.path.join(at, name), "w") as f:
                    f.write(text)
            with open(os.path.join(at, "manifest.json"), "w") as f:
                json.dump({"id": "x", "name": "X", "format": 4, "country": "Italy", "sizes": {"map": 1, "places": 1, "trails": 1, "timetable": 1}}, f)
            place = publish.Folder(os.path.join(folder, "web"))
            keep = place.put
            place.put = lambda path, name: (keep(path, name), puts.append(name))
            first = publish.publish([at], place, lambda _: None)
            self.assertEqual((len(puts), puts[-1]), (5, publish.LIST))
            files = {f["path"]: f for f in first["maps"][0]["files"]}
            self.assertEqual(files["places.sqlite"]["sha256"], files["trails.sqlite"]["sha256"])
            self.assertTrue(files["timetable"]["isFolder"])
            for f in files.values():
                self.assertTrue(place.has(f["sha256"] + ".gz"))
            # Only the list, when nothing changed
            puts.clear()
            self.assertEqual(publish.publish([at], place, lambda _: None), first)
            self.assertEqual(puts, [publish.LIST])


if __name__ == "__main__":
    unittest.main()
