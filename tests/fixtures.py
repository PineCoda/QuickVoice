"""Build tests from the production files, with isolated storage and no live client."""
from pathlib import Path
import re

SRC = Path(__file__).resolve().parent.parent / "src"
TESTS = SRC.parent / "tests"
HOME = "URL(fileURLWithPath: FileManager.default.currentDirectoryPath)"
REQUEST_FILES = "CommunityDirectory Vocabulary AppConfig ADPCMDecoder RemoteStream VoiceInput Timing Recognition SpeechEdits SpokenCorrection PolishGuard Transcriber"
UI_FILES = "ModelTransfer SenseRuntime SenseModel ModelMenu RecognitionRoute SenseWorker SenseFrames SenseReuse AudioInput RemoteF5 MiRemoteATVV RecentTranscripts FloatingHUD AppDelegate SetupGuide TurnState AppMenu TurnProcessing MenuBar SessionActions SessionPrivacy DesktopInput OptionTap KeyboardMode Keyboard CloudModel CloudSettings SettingsLayout Settings LearningForm"


def build_tag():
    manifest = (SRC / "build.sh").read_text()
    def field(key):
        return re.search(r"<key>" + key + r"</key>\s*<string>([0-9.]+)</string>", manifest).group(1)
    return field("CFBundleShortVersionString") + "-b" + field("CFBundleVersion")


def sandbox(source):
    result = source.replace("FileManager.default.homeDirectoryForCurrentUser", HOME)
    assert "homeDirectoryForCurrentUser" not in result
    return result


def module(name):
    return sandbox((SRC / (name + ".swift")).read_text())


def combine(names):
    return "\n".join(module(name) for name in names.split())


def closed_client():
    code = combine(REQUEST_FILES + " RecentTranscripts")
    if "URLSession.shared" in code or "URLSessionConfiguration.default" in code:
        raise RuntimeError("Live URLSession in test client")
    stub = (TESTS / "CloudFixture.swift").read_text()
    return "enum QVLogger { static func log(_ value: String) {} }\n" + code + "\n" + stub
