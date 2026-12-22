"""Provision the tested S3 layout without erasing the bootloader, NVS or filesystem.

Use the ESP-IDF Python environment (esptool 5 and pyserial). A backup is private
and may contain credentials. The only write range is app0 on a matching device.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from datetime import datetime

from serial.tools.list_ports import comports

ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
FLASH = 16 * 1024 * 1024
OFFSET = 0x10000
SIZE = 0x300000
TABLE_HASH = "ace02503447d0f470692e65fa76002f2d77a92dc81cd3813d8aa66718d716da9"
DEFAULT_IMAGE = ROOT / "firmware/build/shengjian_mic.bin"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(test, message):
    if not test:
        raise SystemExit(message)


def boards():
    return [
        p for p in comports()
        if (p.vid, p.pid) == (0x303A, 0x1001) and p.serial_number
        and p.device.startswith("/dev/cu.")
    ]


def check_layout(data):
    require(len(data) == FLASH, "Expected a complete 16 MiB dump")
    require(digest(data[0x8000:0x8C00]) == TABLE_HASH, "Partition layout differs, refusing write")
    entries = [int.from_bytes(data[p:p+4], "little") for p in (0xE000, 0xF000)]
    require(entries in ([1, 0], [1, 0xFFFFFFFF], [0xFFFFFFFF, 0xFFFFFFFF]),
            "Unfamiliar OTA selection, refusing write")
    require(data[0] == 0xE9 and data[OFFSET] == 0xE9, "Missing bootloader or original app0")


def check_app(image):
    require(0x1000 <= len(image) <= SIZE and image[0] == 0xE9, "Invalid application size or header")
    require(int.from_bytes(image[12:14], "little") == 9, "Expected an ESP32-S3 image")
    require(image[80:112].split(b"\0")[0] == b"shengjian_mic" and b"shengjian-s3/1" in image,
            "Expected ShengJian microphone firmware")
    require(image[23] == 1 and hashlib.sha256(image[:-32]).digest() == image[-32:],
            "Firmware digest mismatch")


def previous(folder, serial):
    meta = json.loads((folder / "device.json").read_text())
    data = (folder / "current.bin").read_bytes()
    require(serial == meta["serial"] and digest(data) == meta["sha256"], "Backup ID or checksum mismatch")
    check_layout(data)
    return data[OFFSET:OFFSET+SIZE]


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("list", "backup", "install", "restore-app"))
    parser.add_argument("--serial", help="Exact USB serial of this board")
    parser.add_argument("--image", type=Path, default=DEFAULT_IMAGE)
    parser.add_argument("--backup-dir", type=Path, help="Private backup to restore app0 from")
    args = parser.parse_args()
    if args.action == "list":
        for target in boards():
            print(target.device, target.serial_number)
        return
    serial = (args.serial or "").upper()
    require(re.fullmatch(r"[0-9A-F]{2}(?::[0-9A-F]{2}){5}", serial), "Specify --serial from list")
    image = None
    if args.action == "install":
        image = args.image.read_bytes()
        check_app(image)
    elif args.action == "restore-app":
        require(args.backup_dir, "Specify --backup-dir")
        image = previous(args.backup_dir, serial)
    base = HOME / "esp/backups"
    base.mkdir(mode=0o700, parents=True, exist_ok=True)
    d = Path(tempfile.mkdtemp(prefix="shengjian-"+datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=base))
    print("Private backup", d, flush=True)

    def esp(command, *arguments, stub=False, reset="no-reset", before="usb-reset"):
        choices = [p for p in boards() if p.serial_number.upper() == serial]
        require(len(choices) == 1, "Board unavailable or USB identity changed")
        cmd = [sys.executable, "-m", "esptool", "--chip", "esp32s3", "--port", choices[0].device,
               "--baud", "921600", "--before", before, "--after", reset]
        if not stub:
            cmd.append("--no-stub")
        cmd.extend([command, *map(str, arguments)])
        run = subprocess.run(cmd, capture_output=True, text=True, timeout=360)
        log = run.stdout + run.stderr
        (d / (command+".log")).write_text(log)
        require(run.returncode == 0, f"{command} failed. See {d}/{command}.log")
        require(serial in log.upper(), f"Unexpected chip identity during {command}")
        return log

    did_reset = False
    try:
        ident = esp("flash-id")
        require("16MB" in ident, "Expected a 16 MB flash chip")
        sec = esp("get-security-info", before="no-reset")
        require("Secure Boot: Disabled" in sec and "Flash Encryption: Disabled" in sec,
                "Only unencrypted and non-secure-boot boards are supported")
        print("Reading the full flash and comparing device digest…", flush=True)
        dump = d / "current.bin"
        esp("read-flash", "0", hex(FLASH), dump, stub=True, before="no-reset")
        data = dump.read_bytes()
        require(len(data) == FLASH, "Incomplete read")
        result = esp("verify-flash", "0", dump)
        require("digest matched" in result, "Backup verification failed")
        (d / "SHA256SUMS").write_text(digest(data)+"  current.bin\n")
        (d / "device.json").write_text(json.dumps({"serial":serial, "sha256":digest(data)})+"\n")
        print("Verified", digest(data), flush=True)
        if image is None:
            return
        check_layout(data)
        target = d / "write-app.bin"
        target.write_bytes(image)
        esp("write-flash", hex(OFFSET), target, stub=True, before="no-reset")
        verified = esp("verify-flash", hex(OFFSET), target, reset="watchdog-reset")
        did_reset = True
        require("digest matched" in verified, "Readback verification failed")
        print("app0 verified", digest(image))
        if args.action == "install":
            path = HOME / "Library/Application Support/ShengJian"
            path.mkdir(parents=True, exist_ok=True)
            (path / "board.txt").write_text(serial+"\n")
    finally:
        if not did_reset:
            esp("read-mac", reset="watchdog-reset")


if __name__ == "__main__":
    main()
