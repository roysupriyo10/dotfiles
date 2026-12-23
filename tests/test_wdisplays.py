"""Saving layouts from the wdisplays wrapper (system/septimus/root/usr/local/bin/wdisplays)."""
import importlib.machinery
import importlib.util
import tomllib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "system/septimus/root"


def load(path):
    loader = importlib.machinery.SourceFileLoader("wdisplays", str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("wdisplays", loader))
    loader.exec_module(module)
    return module


w = load(ROOT / "usr/local/bin/wdisplays")
BASE = (ROOT / "etc/shikane/config.toml").read_text()


def out(model, vendor, mode, position, scale, transform="normal"):
    return dict(enable=True, search=[f"m={model}", "s=X", f"v={vendor}"], mode=mode,
                position=position, scale=scale, transform=transform)


def office(position, scale=1.6015625, **extra):
    return out("LG HDR 4K", "LG Electronics", "3840x2160@59.997Hz", position, scale, **extra)


def dell(scale):
    return out("DELL U2720Q", "Dell Inc.", "3840x2160@59.997Hz", "1440,0", scale)


def laptop(position):
    return out("0x4171", "Samsung Display Corp.", "2880x1800@90.001Hz", position, 2.0)


def save(text, *outputs):
    return w.update(text, w.clean(list(outputs)))


def profile(text, name):
    return next(p for p in tomllib.loads(text)["profile"] if p["name"] == name)


class SaveLayoutTests(unittest.TestCase):
    def test_a_changed_layout_only_touches_its_own_setup(self):
        text, name = save(BASE, office("0,0", 1.80078125, transform="90"), laptop("1200,300"))
        self.assertEqual(name, "office")
        monitor, panel = profile(text, "office")["output"]
        self.assertEqual((monitor["scale"], monitor["transform"], panel["position"]), (1.8, "90", "1200,300"))
        for other in ("home", "other-monitor", "laptop"):
            self.assertEqual(profile(text, other), profile(BASE, other))
        comments = lambda t: [line for line in t.splitlines() if line.startswith("#")]
        self.assertEqual(comments(text), comments(BASE))

    def test_negative_positions_are_moved_to_zero(self):
        up, _ = save(BASE, office("1440,-450"), laptop("0,0"))
        down, _ = save(BASE, office("1440,0"), laptop("0,450"))
        self.assertEqual(up, down)

    def test_saving_twice_changes_nothing(self):
        once, _ = save(BASE, office("0,0"), laptop("2400,0"))
        self.assertEqual(save(once, office("0,0"), laptop("2400,0"))[0], once)

    def test_a_new_monitor_gets_its_own_setup_once(self):
        first, name = save(BASE, dell(1.5), laptop("0,0"))
        again, _ = save(first, dell(1.25), laptop("0,0"))
        self.assertEqual(name, "dell-u2720q")
        self.assertTrue(first.startswith(BASE.rstrip()))
        self.assertEqual(len(tomllib.loads(again)["profile"]), len(tomllib.loads(BASE)["profile"]) + 1)
        self.assertEqual(profile(again, name)["output"][0]["scale"], 1.25)


if __name__ == "__main__":
    unittest.main()
