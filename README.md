# DyveIOS

Prototype voice control for iPhone by GhostMox + Dotzy. Free, no Pro sub, no jailbreak.

## What works in v0.1
- tap mic, on-device speech recognition when iOS supports it
- open youtube / spotify / instagram / tiktok / roblox / settings / camera / maps / notes / clock / app store and more by URL scheme
- `search cats`
- `run shortcut <name>` (your Shortcuts do the real automation)
- `torch on/off`, `brightness up/down`, `what time`, `say ...`, `copy ...`
- typed commands too, spoken replies

## Honest limits
iOS sandbox blocks a normal app from reading another app screen or injecting taps/typing into other apps. That is why Skydive-like tools use tricks: XCUITest/WebDriverAgent-style test runners, a paired computer, an ESP32 bluetooth mouse/keyboard (MuseDive), Developer Mode pairing, or paid cloud agents. DyveIOS v0.1 does none of that and does not fake it. Next real steps: Shortcuts/App Intents pack, then optionally a bluetooth HID companion or a test-runner companion you install yourself.

## Build unsigned IPA
GitHub Actions: create repo, push this folder, paste `.github/workflows/build-ipa.yml` if the GitHub app cannot push workflows, run workflow, download DyveIOS-unsigned-ipa artifact, sign/install with AltStore/LiveContainer/AppStart. Runner is macos-26. Free Apple ID signing lasts 7 days in AltStore-style sideloading.

Local Mac: `bash ci/build.sh`
