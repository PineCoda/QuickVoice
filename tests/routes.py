"""Run with URLProtocol only. --native adds genuine on-device engines on a known synthetic WAV."""
from fixtures import SRC, TESTS, closed_client, module
from pathlib import Path
import os, subprocess, tempfile, sys, wave

def build(folder):
    source = closed_client() + "\n" + (TESTS/"Routes.swift").read_text()
    (folder/"main.swift").write_text((TESTS/"ExtensionFixture.swift").read_text() + "\n" + source)
    files=["main.swift"]
    for name in ["Correction","Product","LiveSpeech","SpeechPass","SenseModel","ModelTransfer","SenseRuntime","SenseWorker","SenseFrames","SenseReuse","RecognitionRoute"]:
        text=module(name)
        if name=="SenseWorker":
            assert text.count("Bundle.main.bundleURL")==1
            text=text.replace("Bundle.main.bundleURL", "URL(fileURLWithPath:CommandLine.arguments[1])")
        (folder/(name+".swift")).write_text(text)
        files.append(name+".swift")
    flags = ["-D", "QV_SENSE_REUSE"] if "--reuse" in sys.argv else []
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors",*flags,*files,"-o","routes"],cwd=folder,check=True)

def exercise(folder):
    app=Path(os.environ.get("QV_TEST_APP", str(folder / "Empty.app")))
    args=["./routes",str(app.resolve())]
    pcm=b""
    if "--native" in sys.argv:
        if not os.environ.get("QV_TEST_APP") or not os.environ.get("QV_SENSE_DIR"):
            raise SystemExit("Set QV_TEST_APP to a SenseVoice build, and QV_SENSE_DIR to the native dependencies")
        aiff, path = folder / "sample.aiff", folder / "sample.wav"
        subprocess.run(["/usr/bin/say", "-v", "Tingting", "-r", "185", "-o", str(aiff),
                        "明天下午三点开会。"], check=True, timeout=15)
        subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                        str(aiff), str(path)], check=True, timeout=15)
        model = Path(os.environ["QV_SENSE_DIR"]).resolve() / "model.int8.onnx"
        with wave.open(str(path)) as audio:
            assert (audio.getframerate(),audio.getnchannels(),audio.getsampwidth())==(16000,1,2)
            pcm=audio.readframes(audio.getnframes())
        args.extend(["--native",str(model)])
    subprocess.run(args,cwd=folder,check=True,timeout=55,input=pcm)
if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        build(root)
        exercise(root)
