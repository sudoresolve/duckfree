# DuckFree 1.7

A menu-bar app for macOS 14.2+ that gives every app its own volume slider and compensates for FaceTime's audio ducking during calls.

## What's in this release

- New app icon: a duck inside a "no" sign

- Per-app volume sliders (0% to 200%) for apps that are playing audio, with a live-updating list
- FaceTime duck compensation for apps you've adjusted (default +10 dB, adjustable in the menu), with a limiter and a fast release when the call ends
- FaceTime's own call audio is left alone by default (an experimental option can route it through DuckFree with the same compensation)
- Launch at Login
- Audio paths rebuild automatically when your output device or sample rate changes

## Known issue (macOS, not fixed by DuckFree)

After a FaceTime screen share (seen with remote control), the call's volume can drop and stay low. It happens with DuckFree not running too. The only fix we know of is ending the call and starting it again. Please report it to Apple through Feedback Assistant. DuckFree does not aim to fix it.

## Install

1. Download `DuckFree.dmg` below and drag DuckFree to Applications.
2. This build is not notarized by Apple, so macOS will say it "could not verify" the app. Open System Settings > Privacy & Security and click **Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/DuckFree.app`.
3. Allow the audio-capture permission when macOS asks.

## Notes

- Tested on one Mac (macOS 27.2.1, MacBook Pro speakers) with FaceTime and Chrome. Other setups may behave differently.
- Compensation boosts audio by a large factor. Keep your volume moderate the first time you try it.
- An experimental "everything else" mode is included but off by default. See the README.
- Don't run it alongside other audio-rerouting tools.

MIT licensed. Created by sudoresolve.
