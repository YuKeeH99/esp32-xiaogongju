"""Local HTTP fixture. A real account and the general clipboard are never used."""
import base64
import io
import json
import os
import subprocess
import sys
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SUMMARY = "- 今天下午三点开会\n- 明天给小李发会议记录"
SENTENCE = "你好，今天下午3点开会，请帮我整理会议记录。"
checks = []


class Stub(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def reply(self, code, payload):
        data = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        if (self.path != "/api/v3/chat/completions"
                or self.headers.get("Authorization") != "Bearer fixture-only"):
            self.reply(403, {})
            return
        size = int(self.headers.get("Content-Length", 0))
        assert 1 <= size <= 6_000_000
        req = json.loads(self.rfile.read(size))
        assert req["thinking"] == {"type": "disabled"} and req["stream"] is False
        assert "tools" not in req and req["model"].startswith("doubao-seed-")
        system, user = req["messages"]
        assert system["role"] == "system" and user["role"] == "user"
        if isinstance(user["content"], list):
            audio, hint = user["content"]
            assert audio["type"] == "input_audio" and audio["input_audio"]["format"] == "wav"
            assert hint["type"] == "text" and "转写" in hint["text"]
            data = base64.b64decode(audio["input_audio"]["data"], validate=True)
            with wave.open(io.BytesIO(data)) as stream:
                assert stream.getnchannels() == 1 and stream.getframerate() == 16000
                assert stream.getsampwidth() == 2 and 1 <= stream.getnframes() / 16000 <= 120
                samples = stream.readframes(stream.getnframes())
                assert len(samples) == stream.getnframes() * 2
                assert max(abs(v) for v in memoryview(samples).cast("h")) > 100
            if "detected" not in checks:
                assert "不应随测试音频发送的内容" not in hint["text"]
                if "unavailable" not in checks:
                    assert req["model"] == "doubao-seed-2-2-turbo-261215"
                    checks.append("unavailable")
                    self.reply(404, {"error": {"code": "ModelNotOpen", "message": "private account"}})
                    return
                assert req["model"] == "doubao-seed-2-1-lite-260915"
                checks.append("detected")
            else:
                checks.append("wav")
            content = SENTENCE
        elif user["content"] == "模拟拒绝":
            checks.append("denied")
            self.reply(401, {"message": "do-not-echo"})
            return
        elif user["content"] == "取消这段话":
            checks.append("cancel")
            time.sleep(0.45)
            content = "不应出现"
        else:
            assert "待办清单" in system["content"]
            assert "给小李" in user["content"]
            checks.append("list")
            content = SUMMARY
        self.reply(200, {"choices": [{"message": {"role": "assistant", "content": content},
                                      "finish_reason": "stop"}]})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Stub) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            env = dict(os.environ, SJ_SMOKE_PORT=str(server.server_port))
            subprocess.run([".localwork/smoke", *sys.argv[1:]], env=env, timeout=90, check=True)
            expected = ["unavailable", "detected", "list", "list", "denied", "cancel"]
            if "--hardware" in sys.argv:
                expected.append("wav")
            assert checks == expected, checks
            print("ok local fixture requests", checks)
        finally:
            server.shutdown()
            thread.join()
