"""Check G11 via passive v1 idle beacons. Never send PING/START or open an audio device."""
import argparse
import binascii
import struct
import time

import serial

if __package__:
    from .board import boards, require
else:
    from board import boards, require


HELLO = b"shengjian-s3/1"
HEADER = struct.Struct("<4sBBHII")
CAPABLE, BLOCKED, ARMED, DOWN, HIGH = 128, 8, 4, 2, 1


def beacons(data):
    """Yield only checked idle flags. Skip boot chatter and partial or damaged frames."""
    while len(data) >= HEADER.size:
        pos = data.find(b"SJ1~")
        if pos < 0:
            del data[:-3]
            return
        del data[:pos]
        if len(data) < HEADER.size:
            return
        _, kind, flags, length, _, _ = HEADER.unpack_from(data)
        if length > 640:
            del data[0]
            continue
        end = HEADER.size + length
        if len(data) < end + 2:
            return
        if binascii.crc_hqx(data[4:end], 0xFFFF) != int.from_bytes(data[end:end+2], "little"):
            del data[0]
            continue
        payload = data[HEADER.size:end]
        del data[:end+2]
        if kind == 6 and payload == HELLO:
            raise SystemExit("开发板报告麦克风初始化失败")
        if kind == 1 and payload == HELLO:
            yield flags


class TouchTest:
    def __init__(self):
        self.phase = "waiting"

    def observe(self, flags):
        require(flags & CAPABLE, "当前运行的是旧固件，未报告触摸状态")
        require(not flags & BLOCKED, "G11 上电时为高，已禁用触摸。请断电检查接线，勿碰白圈再上电")
        if not flags & ARMED:
            self.phase = "waiting"
        elif (flags & (HIGH | DOWN)) == 0:
            if self.phase == "pressed":
                self.phase = "passed"
            elif self.phase == "waiting":
                self.phase = "idle"
        elif (flags & (HIGH | DOWN)) == (HIGH | DOWN) and self.phase == "idle":
            self.phase = "pressed"
        return self.phase


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True, help="Exact ESP32 USB serial from board.py list")
    parser.add_argument("--timeout", type=int, default=45)
    parser.add_argument("--idle-only", action="store_true", help="Check firmware and idle level only")
    args = parser.parse_args()
    require(1 <= args.timeout <= 3600, "超时范围为 1 至 3600 秒")
    targets = [p for p in boards() if p.serial_number.upper() == args.serial.upper()]
    require(len(targets) == 1, "指定的开发板没有连接")
    port = serial.Serial(baudrate=115200, timeout=0.15, exclusive=True)
    port.port, port.dtr, port.rts = targets[0].device, False, False
    deadline = time.monotonic() + args.timeout
    data = bytearray()
    test = TouchTest()
    print("只读检测 G11。请保持声笺退出，先不要碰白圈。", flush=True)
    try:
        with port:
            while time.monotonic() < deadline:
                data.extend(port.read(max(1, min(port.in_waiting, 1024))))
                for flags in beacons(data):
                    last = test.phase
                    phase = test.observe(flags)
                    if phase == last:
                        continue
                    if phase == "idle":
                        print("触摸固件已就绪，G11 当前为低电平。", flush=True)
                        if args.idle_only:
                            return
                        print("请碰住白圈 1 秒，再松开。", flush=True)
                    elif phase == "pressed":
                        print("G11 已稳定变高。请松开白圈。", flush=True)
                    elif phase == "passed":
                        print("通过。G11 低 → 高 → 低，按下和释放均已收到。", flush=True)
                        return
    except serial.SerialException as error:
        raise SystemExit("无法读取 USB。请检查连接并退出占用串口的程序。") from error
    raise SystemExit({"waiting": "未收到就绪信号，请检查固件、接线和 USB 口。",
                      "idle": "未检测到触摸。请检查 SIG 是否接到 G11。",
                      "pressed": "未检测到松开。请检查模块是否为自锁型。"}[test.phase])


if __name__ == "__main__":
    main()
