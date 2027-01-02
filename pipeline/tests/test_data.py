"""The folder with the raw downloads. `make test-pipeline` runs them."""
import contextlib
import io
import os
import shutil
import sys
import tempfile
import threading
import time
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import data


class Data(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.folder)
        changed = unittest.mock.patch.dict(os.environ, WAYFINDER_DATA=self.at("data"))
        changed.start()
        self.addCleanup(changed.stop)
        self.addCleanup(setattr, data, "ROOT", data.ROOT)
        data.ROOT = self.at("clone")

    def at(self, *names):
        return os.path.join(self.folder, *names)

    def write(self, text, *names):
        os.makedirs(os.path.dirname(self.at(*names)), exist_ok=True)
        with open(self.at(*names), "w") as f:
            f.write(text)

    def read(self, path):
        with open(path) as f:
            return f.read()

    def fetch(self, **more):
        with contextlib.redirect_stdout(io.StringIO()):
            return self.read(data.fetch("file://" + self.at("web"), self.at("data", "osm", "italy"), **more))

    def test_says_what_the_folder_is(self):
        self.assertEqual(data.at("articles.sqlite"), self.at("data", "articles.sqlite"))
        self.assertIn("Don't delete", self.read(self.at("data", "README.txt")))

    def test_names_what_an_older_clone_still_has(self):
        self.write("", "clone", ".build", "articles.sqlite")
        with self.assertRaisesRegex(RuntimeError, "Move it there"):
            data.at("articles.sqlite")
        self.write("", "data", "articles.sqlite")
        data.at("articles.sqlite")

    def test_replaces_only_an_old_file(self):
        self.write("first", "web")
        self.assertEqual(self.fetch(days=30), "first")
        self.write("second", "web")
        self.assertEqual(self.fetch(days=30), "first")
        os.utime(self.at("data", "osm", "italy"), (0, 0))
        self.assertEqual((self.fetch(), self.fetch(days=30)), ("first", "second"))

    def test_a_failed_download_leaves_the_old_file(self):
        self.write("first", "web")
        self.fetch()
        os.utime(self.at("data", "osm", "italy"), (0, 0))
        os.remove(self.at("web"))
        with self.assertRaises(OSError):
            self.fetch(days=30)
        self.assertEqual(self.read(self.at("data", "osm", "italy")), "first")

    def test_two_runs_download_a_file_once(self):
        loads, real = [], data.urllib.request.urlretrieve
        def load(url, path):
            loads.append(url)
            time.sleep(0.2)
            real(url, path)
        self.addCleanup(setattr, data.urllib.request, "urlretrieve", real)
        data.urllib.request.urlretrieve = load
        self.write("first", "web")
        runs = [threading.Thread(target=data.fetch, args=("file://" + self.at("web"), self.at("data", "italy")), kwargs={"say": lambda _: None}) for _ in range(2)]
        for r in runs:
            r.start()
        for r in runs:
            r.join()
        self.assertEqual((len(loads), self.read(self.at("data", "italy"))), (1, "first"))

    def test_names_openstreetmaps_files(self):
        self.addCleanup(setattr, data, "fetch", data.fetch)
        data.fetch = lambda url, path, days: (os.path.relpath(path, self.at("data")), days)
        self.assertEqual(data.openstreetmap("https://download.geofabrik.de/europe/italy/nord-est-latest.osm.pbf"), ("osm/europe-italy-nord-est.osm.pbf", 30))


if __name__ == "__main__":
    unittest.main()
