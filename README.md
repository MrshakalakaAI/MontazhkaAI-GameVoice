# MontazhkaAI GameVoice

Offline iOS 17+ game subtitle reader. Camera recognition and speech run locally. No API keys or subscriptions.

Build: standard macOS GitHub Actions runner, XcodeGen, unsigned IPA. Sign the IPA separately before installation.

Prototype: Russian recognition, camera orientation, voice availability and latency require device testing. Speaker labels are needed for distinct Jason and Lucia voices.

## Remote Play experiment 0.2

Requires iOS 27+. Uses system-approved full-display ScreenCaptureKit capture and local OCR/TTS, no network or frame storage. Separate bundle ID preserves the camera-only 0.1 install. Select landscape Remote Play after capture starts, adjust subtitle region, stop capture explicitly when finished. Screen permissions, protected video, background speech and frame orientation require device testing. Uses Apple system voices, sorted by quality; not a neural voice model. Standard public xcode-27 runner.

## GameVoice Neural 0.3

Experimental local Supertonic 3 voice engine via supertonic.swift 0.6.1 (MIT; model OpenRAIL-M, ONNX Runtime MIT). See https://github.com/onethreeeseven/supertonic.swift and https://huggingface.co/supertone-oss-archive/supertonic-3 for upstream terms. Model is downloaded only when requested (~400 MB), then cached. Ten voice presets, speed and fast/balanced synthesis, system fallback. Device testing required for latency, model download, playback and background capture. Separate bundle ID preserves previous installs.
