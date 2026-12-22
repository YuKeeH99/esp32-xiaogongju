"""Make a short, local speech fixture from a built-in macOS voice."""
import array
import math
from pathlib import Path
import subprocess
import tempfile
import wave

OUT = Path(".localwork")
OUT.mkdir(exist_ok=True, mode=0o700)
with tempfile.TemporaryDirectory(dir=OUT) as tmp:
    original = str(Path(tmp) / "speech.aiff")
    converted = str(Path(tmp) / "speech.wav")
    subprocess.run(["say", "-v", "Tingting", "-r", "170", "-o", original,
                    "你好，今天下午三点开会，请帮我整理会议记录。"], check=True)
    subprocess.run(["afconvert", "-d", "LEI16@16000", "-c", "1", "-f", "WAVE",
                    original, converted], check=True)
    with wave.open(converted, "rb") as src:
        audio = array.array("h", src.readframes(src.getnframes()))
        normalized = array.array("h", (round(29000 * math.tanh(x / 4000)) for x in audio))
        with wave.open(str(OUT / "loud.wav"), "wb") as out:
            out.setparams(src.getparams())
            out.writeframes(normalized)
