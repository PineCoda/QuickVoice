# QuickVoice Community

[简体中文](README.md) · [Contributing](CONTRIBUTING.md) · [Privacy](SECURITY.md)

Dictate Mandarin into the active Mac text field with right Option or a compatible Xiaomi Bluetooth voice remote. QuickVoice lives in the menu bar. A fresh profile uses Apple on-device recognition. Network recognition and automatic correction learning are opt-in.

**2.5.21, build 59 · MIT source preview candidate**
Apple Silicon, macOS 26+. Building from source requires Xcode with Swift 6.2+ and macOS 26+ SDK. The app UI and detailed guides are in Chinese.

## Install from a disk image

Open the DMG, drag QuickVoice Community to the Applications shortcut and launch it from Applications. First-time setup checks microphone access, Accessibility and Simplified Chinese dictation resources. Existing community profiles skip automatic setup. Reopen the guide from Settings → Advanced. For upgrades, quit and back up the old app before replacing it. [Download the lightweight DMG](https://github.com/PineCoda/QuickVoice/releases/download/v2.5.21-rc.2/QuickVoice-2.5.21-b59-Lite.dmg). For SenseVoice, choose a model source in Settings. The app installs both signed libraries and the model on demand (about 248 MB total, or 9.2 MB with an existing verified model). No separate archive download is required. Distribution builds require Developer ID signing and Apple notarization.

## Build the basic app

From the extracted source root, check the original files before making changes.

```sh
shasum -a 256 -c SHA256SUMS &&
  (cd ThirdParty && shasum -a 256 -c SHA256SUMS) &&
  APP="$(sh src/build.sh --basic)" &&
  codesign --verify --deep --strict "$APP" &&
  "$APP/Contents/MacOS/QuickVoice" --version &&
  open -R "$APP"
```

The last command reveals the application in Finder. Quit any previous instance and back it up before moving the new one to Applications. Local builds use ad hoc signing. They are not notarized. macOS may ask for permissions again after rebuilding. Keep system protections enabled.

Follow the menu’s permission prompts for the input method you use. Keyboard dictation uses the microphone and Accessibility. Apple recognition may require speech recognition permission and an installed Simplified Chinese language resource. For a first test, focus an empty note, hold right Option, speak a short phrase, and release. You can switch to tap-to-toggle in Settings. Hold the remote microphone button for Bluetooth audio.

## Optional engines

The basic build needs no third-party model or API key. Both optional builds require the [documented inputs](Docs/SenseVoice.md) in QV_SENSE_DIR at build time. Use `sh src/build.sh --lite` to offer an on-demand runtime and model, or `sh src/build.sh --sense` to bundle the runtime with a separately installed main model. The source archive includes neither the libraries nor the model weights.

## What can leave the Mac?

Enabling cloud recognition sends audio to the selected provider. Cloud editing can also send text. Local fallback cannot retract a request already sent. API keys you enter are stored in a local, unencrypted settings file. Review [data handling](SECURITY.md) before enabling network features.

QuickVoice uses the clipboard to paste. A posted shortcut does not guarantee that the application inserted the text. Check the field before pasting manually. When focus, role or window information is missing, QuickVoice may try one paste if the foreground app remained active and no conflicting window, interaction, clipboard change or known unsafe target was detected. This fallback never retries or learns from the result. Terminal keeps its target and single-line restrictions. Application-driven changes within a window can go undetected. If paste is blocked, safe automatic copy can replace clipboard contents. Enable clipboard restoration to disable that fallback.

See the [developer guide](Docs/Development.md), [release checklist](Docs/Release.md), [MIT license](LICENSE) and [third-party terms](ThirdParty/README.md).
