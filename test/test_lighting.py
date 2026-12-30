import unittest
from unittest.mock import Mock, patch

import horus
import lighting


class StreamTest(unittest.TestCase):
    def setUp(self):
        self.hid = Mock()
        self.hid.open.return_value = self.hid.send.return_value = 0
        self.identity = horus.IDENTITY[:8] + horus.K618_ID
        self.config = horus.QUERY[:134] + bytes.fromhex("5a a5")

    @patch("lighting.time.sleep")
    def test_presets_stop_and_verify(self, sleep):
        for name, colors in horus.FLAGS.items():
            with self.subTest(name=name):
                self.hid.reset_mock()
                self.hid.query.side_effect = [self.identity, self.config, self.config]
                with patch("lighting.select.select", side_effect=[([], [], []), ([1], [], [])]):
                    lighting.stream(self.hid, 1, name, 1)
                self.hid.send.assert_called_once()
                self.assertEqual(bytes(self.hid.send.call_args.args[3]), horus.Lights(colors).frame(0))
                self.hid.close.assert_called_once_with(1, 0)
                self.assertEqual(self.hid.query.call_count, 3)

    def test_unknown_device(self):
        self.hid.query.return_value = bytes(14)
        with self.assertRaises(ValueError):
            lighting.stream(self.hid, 1, "usa", 1)
        self.hid.send.assert_not_called()
