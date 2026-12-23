import binascii
import unittest

from scripts.touch_check import HEADER, HELLO, TouchTest, beacons


def packet(flags, kind=1, body=HELLO):
    data = HEADER.pack(b"SJ1~", kind, flags, len(body), 0, 0) + body
    return data + binascii.crc_hqx(data[4:], 0xFFFF).to_bytes(2, "little")


class TouchChecks(unittest.TestCase):
    def test_idle_touch_release(self):
        data = bytearray()
        values = []
        bad = bytearray(packet(135))
        bad[-1] ^= 4
        stream = b"ROM output\r\n" + packet(132) + bad + packet(135) + packet(132)
        for octet in stream:
            data.append(octet)
            values.extend(beacons(data))
        self.assertEqual(values, [132, 135, 132])
        test = TouchTest()
        self.assertEqual([test.observe(x) for x in values], ["idle", "pressed", "passed"])

    def test_must_see_both_edges(self):
        test = TouchTest()
        for value in (128, 129, 135):
            self.assertEqual(test.observe(value), "waiting")
        for value in (132, 133, 134, 132):
            self.assertEqual(test.observe(value), "idle")
        self.assertEqual(test.observe(135), "pressed")
        self.assertEqual(test.observe(128), "waiting")
        self.assertEqual(test.observe(132), "idle")

    def test_refuse_bad_status(self):
        for value in (0, 139):
            with self.assertRaises(SystemExit):
                TouchTest().observe(value)
        with self.assertRaises(SystemExit):
            list(beacons(bytearray(packet(5, kind=6))))
        self.assertEqual(list(beacons(bytearray(packet(135, body=b"wrong")))), [])


if __name__ == "__main__":
    unittest.main()
