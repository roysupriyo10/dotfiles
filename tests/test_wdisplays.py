"""Saving layouts from the wdisplays wrapper (system/septimus/root/usr/local/bin/wdisplays)."""
import importlib.machinery
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "system/septimus/root"


def load(path):
    loader = importlib.machinery.SourceFileLoader("wdisplays", str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("wdisplays", loader))
    loader.exec_module(module)
    return module


w = load(ROOT / "usr/local/bin/wdisplays")
BASE = """\
# A comment.
output "Samsung Display Corp. 0x4171 Unknown" {
    mode 2880x1800@90.001Hz
    position 0 593
    scale 2
}

# At the office.
output "LG Electronics LG HDR 4K 1" {
    mode 3840x2160@59.997Hz
    position 1440 143
    scale 1.6
    color_profile srgb
}

output "LG Electronics LG ULTRAGEAR 2" {
    mode 2560x1440@143.991Hz
    position 1440 0
    scale 1
}
"""


def screen(name, make, model, serial, mode, at, scale, transform="normal"):
    width, height, refresh = mode
    return dict(name=name, make=make, model=model, serial=serial, active=True, scale=scale, transform=transform,
                current_mode=dict(width=width, height=height, refresh=refresh), rect=dict(x=at[0], y=at[1]))


def laptop(at):
    return screen("eDP-1", "Samsung Display Corp.", "0x4171", "Unknown", (2880, 1800, 90001), at, 2.0)


def office(at, scale=1.6015625, **more):
    return screen("HDMI-A-1", "LG Electronics", "LG HDR 4K", "1", (3840, 2160, 59997), at, scale, **more)


def dell(at, scale=1.5):
    return screen("HDMI-A-1", "Dell Inc.", "DELL U2720Q", None, (3840, 2160, 59997), at, scale)


def save(text, *outputs):
    return w.update(text, {w.monitor(o): (o["name"].startswith("eDP"), w.settings(o)) for o in outputs})


class SaveLayoutTests(unittest.TestCase):
    def test_what_is_saved_already_changes_nothing(self):
        self.assertEqual(save(BASE, laptop((0, 593)), office((1440, 143))), BASE)

    def test_only_where_it_stands_from_the_laptop_counts(self):
        moved = save(BASE, office((1440, 0)), laptop((0, 450)))
        self.assertEqual(moved, BASE)

    def test_a_change_touches_only_its_own_monitor(self):
        text = save(BASE, laptop((0, 593)), office((1440, 300), 1.80078125, transform="90"))
        expected = BASE.replace("position 1440 143\n    scale 1.6\n    color_profile srgb\n",
                                "position 1440 300\n    scale 1.8\n    color_profile srgb\n    transform 90\n")
        self.assertEqual(text, expected)

    def test_a_turned_monitor_can_be_turned_back(self):
        turned = save(BASE, laptop((0, 593)), office((1440, 143), transform="90"))
        self.assertIn("transform normal", save(turned, laptop((0, 593)), office((1440, 143))))

    def test_nothing_ends_up_left_of_or_above_zero(self):
        text = save(BASE, laptop((0, 1350)), office((0, 0)))
        places = w.positions(text)
        self.assertEqual(places["LG Electronics LG HDR 4K 1"], (0, 0))
        self.assertEqual(places["Samsung Display Corp. 0x4171 Unknown"], (0, 1350))
        self.assertEqual(places["LG Electronics LG ULTRAGEAR 2"], (1440, 757), "it moves along")

    def test_a_new_monitor_gets_a_block_of_its_own_once(self):
        first = save(BASE, laptop((0, 0)), dell((1440, 0)))
        self.assertTrue(first.startswith(BASE))
        self.assertEqual(w.positions(first)["Dell Inc. DELL U2720Q Unknown"], (1440, 593))
        again = save(first, laptop((0, 0)), dell((1440, 0), 1.25))
        self.assertEqual(again, first.replace("scale 1.5", "scale 1.25"))

    def test_the_first_layout_makes_the_file(self):
        text = save("", laptop((0, 0)))
        self.assertTrue(text.startswith(w.HEADER))
        self.assertEqual(save(text, laptop((0, 0))), text)


if __name__ == "__main__":
    unittest.main()
