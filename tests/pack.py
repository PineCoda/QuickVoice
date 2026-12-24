"""No live requests. Optionally exercise real binaries on a synthetic sample in an isolated home."""
import os, subprocess, sys, tempfile, wave
from pathlib import Path
from fixtures import module,TESTS
with tempfile.TemporaryDirectory() as tmp:
    root=Path(tmp).resolve()
    code=module("LiveSpeech").split("struct NativeResult")[0]
    for part in ["SenseModel","ModelTransfer","SenseRuntime","SenseWorker"]:
        code+="\n"+module(part).replace("Bundle.main.bundleURL","URL(fileURLWithPath:CommandLine.arguments[1])")
    (root/"Pack.swift").write_text(code)
    flags = ["-D", "QV_SIGNED_RUNTIME"] if os.environ.get("QV_SIGNED_RUNTIME") == "1" else []
    subprocess.run(["swiftc",*flags,"-swift-version","6","-warnings-as-errors","-parse-as-library","Pack.swift",TESTS/"PackFixture.swift","-o","check"],cwd=root,check=True)
    if "--native" in sys.argv:
        app=Path(os.environ["QV_TEST_APP"]).resolve()
        pack=Path(os.environ["QV_TEST_PACK"]).resolve()
        subprocess.run(["/usr/bin/say","-v","Tingting","-r","185","-o","test.aiff","明天下午三点开会。"],cwd=root,check=True)
        subprocess.run(["/usr/bin/afconvert","-f","WAVE","-d","LEI16@16000","-c","1","test.aiff","test.wav"],cwd=root,check=True)
        with wave.open(str(root/"test.wav")) as audio:
            pcm=audio.readframes(audio.getnframes())
        for mode in ["offline","reuse","download"]:
            (root/mode).mkdir()
            subprocess.run([root/"check",app,pack,mode],cwd=root/mode,input=pcm,check=True,timeout=60)
    else:
        app=root/"empty.app"
        helper=app/"Contents/Helpers/QuickVoiceSense"
        helper.parent.mkdir(parents=True)
        helper.write_bytes(b"fixture")
        subprocess.run([root/"check",app],cwd=root,check=True,timeout=20)
