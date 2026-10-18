# English Coach

A personal iOS app that listens while you record yourself and shows live fixes for your English. See `docs/PLAN.md`.

## Run

```sh
brew install xcodegen
xcodegen generate
open EnglishAssistant.xcodeproj
```

- Pick your team under Signing, then run it on an iPhone with iOS 26+. The simulator has no real microphone input.
- Paste your Vercel AI Gateway key when the app asks for it, or add it under Settings.
- Debug builds accept the launch arguments `-demo` and `-demoHelp`. They fill the screen with sample feedback for checking the layout.
