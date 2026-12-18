"""Compare end-of-turn delays on mono PCM WAV. Local energy proxy, not a provider or ASR test."""
import array
import math
import sys
import wave
from pathlib import Path

def segment(pcm, fps, threshold=-42, hang_ms=380):
    # 10 ms RMS windows. Require at least 60 ms of energy per segment.
    quiet = 0
    active = 0
    found = []
    for frame in range(math.ceil(len(pcm)*100/fps)):
        buf = pcm[round(frame*fps/100):round((frame+1)*fps/100)]
        if not buf:
            break
        voiced = sum(x*x for x in buf) / len(buf) > (32768*10**(threshold/20))**2
        if voiced:
            active += 10
            quiet = 0
        else:
            quiet += 10
            if quiet >= hang_ms and active:
                if active >= 60:
                    found.append((frame+1)*10)
                active = 0
    return found

if __name__ == "__main__":
    folder = Path(sys.argv[1])
    files = sorted(folder.glob("*.wav"))
    if not files:
        raise SystemExit("No .wav in folder")
    for path in files:
        with wave.open(str(path)) as f:
            if (f.getnchannels(),f.getsampwidth()) != (1,2):
                raise ValueError("Use mono 16-bit PCM WAV")
            pcm = array.array('h',f.readframes(f.getnframes()))
            fps = f.getframerate()
        print(path.name)
        for ms in [160,180,200,220,240,280,320,380,460]:
            bounds = [segment(pcm, fps, t, ms) for t in [-46,-42,-38]]
            print(ms, [len(b) for b in bounds], bounds[1])
