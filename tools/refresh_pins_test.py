"""Tests for the pin refresh."""

import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import refresh_pins


class RefreshPinsTest(unittest.TestCase):
    def test_refresh_pins_writes_the_live_build_despite_a_newer_classic_beta(self):
        listing = {
            "wowf": [{"version": "1.60.1.71427"}],
            "wow_classic_beta": [{"version": "1.60.2.71347"}],
        }
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            routes = root / "gen_routes.py"
            routes.write_text('BUILD = "1.60.1.71346"\n', encoding="utf-8")
            with (
                patch.object(refresh_pins, "TOOLS", root),
                patch.object(refresh_pins.gen_routes, "BUILD", "1.60.1.71346"),
                patch.object(refresh_pins, "inflight_revision", side_effect=lambda pinned: pinned),
                patch("urllib.request.urlopen", return_value=io.BytesIO(json.dumps(listing).encode())) as fetch,
                patch.dict("os.environ", {"GITHUB_OUTPUT": str(root / "output")}),
            ):
                refresh_pins.main()
            fetch.assert_called_once()
            self.assertEqual(fetch.call_args.args[0].full_url, refresh_pins.latest_build.BUILDS_URL)
            self.assertEqual(routes.read_text(), 'BUILD = "1.60.1.71427"\n')
            self.assertIn("build=1.60.1.71427\n", (root / "output").read_text())

    def test_refresh_rejects_a_beta_only_listing(self):
        listing = {"wow_classic_beta": [{"version": "1.60.2.71347"}]}
        with (
            patch("urllib.request.urlopen", return_value=io.BytesIO(json.dumps(listing).encode())),
            patch.object(refresh_pins, "inflight_revision", side_effect=AssertionError("beta reached InFlight")),
            self.assertRaises(SystemExit),
        ):
            refresh_pins.main()

    def test_pin_rewrites_only_the_named_assignment(self):
        text = 'BUILD = "1.60.1.1"\nOTHER_BUILD = "x"\nURL = f"{BUILD}"\n'
        self.assertEqual(refresh_pins.pin(text, "BUILD", "1.60.1.2"), text.replace("1.60.1.1", "1.60.1.2"))

    def test_pin_rejects_a_missing_assignment(self):
        with self.assertRaises(SystemExit):
            refresh_pins.pin('BUILD = f"{x}"\n', "INFLIGHT_REV", "abc")


if __name__ == "__main__":
    unittest.main()
