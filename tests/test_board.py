"""Layout and image checks without opening a port or writing any hardware."""
import unittest
from scripts import board


class FirmwareChecks(unittest.TestCase):
    def test_wrong_size_rejected(self):
        with self.assertRaises(SystemExit):
            board.check_layout(b"short")

    def test_wrong_partition_rejected(self):
        with self.assertRaises(SystemExit):
            board.check_layout(bytes(board.FLASH))

    def test_app_magic_not_enough(self):
        damaged = bytearray(12000)
        damaged[0] = 0xE9
        damaged[12] = 9
        damaged[23] = 1
        damaged[80:93] = b"shengjian_mic"
        damaged[240:254] = b"shengjian-s3/1"
        with self.assertRaisesRegex(SystemExit, "digest"):
            board.check_app(damaged)

    @unittest.skipUnless(board.DEFAULT_IMAGE.exists(), "Build the firmware first")
    def test_current_image(self):
        app = board.DEFAULT_IMAGE.read_bytes()
        board.check_app(app)
        with self.assertRaises(SystemExit):
            board.check_app(app[:-10])

    @unittest.skipUnless(board.DEFAULT_IMAGE.exists(), "Build the firmware first")
    def test_current_table_and_slot(self):
        table = (board.DEFAULT_IMAGE.parent / "partition_table/partition-table.bin").read_bytes()
        flash = bytearray(board.FLASH)
        flash[0] = flash[board.OFFSET] = 0xE9
        flash[0x8000:0x8c00] = table
        flash[0xe000] = 1
        board.check_layout(flash)
        flash[0xf000] = 2
        with self.assertRaisesRegex(SystemExit, "OTA"):
            board.check_layout(flash)


if __name__ == "__main__":
    unittest.main()
