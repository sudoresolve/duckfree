<p align="center"><img src="docs/logo.png" width="160" alt="DuckFree logo: a duck inside a red prohibition sign"></p>

# DuckFree

A small menu-bar app for macOS that gives every app its own volume slider, and can turn your music or video back up while a FaceTime call is lowering it.

Created by [sudoresolve](https://github.com/sudoresolve). MIT licensed.

## The problem

When you're on a FaceTime call, macOS lowers the volume of all other audio ("ducking"). There is no setting to turn that off, and the Accessibility "audio ducking" option doesn't affect FaceTime.

## What DuckFree does

DuckFree lists the apps that are playing sound right now, each with a slider from 0% to 200%. Moving a slider takes over that app's audio and replays it through your current speaker at the volume you chose. That gives you independent volume for each app, all through the same speaker.

During a FaceTime call it also compensates for the ducking (see below), so the apps you've adjusted stay close to their normal volume.

DuckFree leaves FaceTime's own call audio alone by default, so your call volume is never touched. If you do want a slider for FaceTime itself, turn on **Allow adjusting FaceTime's own volume** in the menu. This can change call audio, so it is off by default.

It has been tested on one Mac (macOS 27.2.1, MacBook Pro speakers) with FaceTime and Chrome. Results on other setups may differ. Feedback and bug reports are welcome.

## Known macOS issue DuckFree does not fix

After a FaceTime **screen share (we saw it with remote control)**, the volume of the call itself can drop and stay low. We confirmed it happens with DuckFree not running, so it is a macOS/FaceTime problem, and **DuckFree does not aim to fix it**.

**The only fix we know of is to end the FaceTime call and start it again.** An experiment that asked macOS to stop ducking through an Apple-internal call did not help and was removed.

If you run into this, please report it to Apple with Feedback Assistant (open the Feedback Assistant app, choose FaceTime, and describe the steps: start a call, share your screen, stop sharing, and the call volume drops). Reports from users are the most likely way for it to get fixed.

## Requirements

- macOS 14.2 or later (it uses Apple's Core Audio process taps)
- Apple silicon or Intel

## Install

1. Open `DuckFree.dmg` and drag DuckFree to Applications.
2. If macOS says it "could not verify" DuckFree is free of malware, that is because this build is not notarized by Apple (notarizing requires a paid Apple Developer membership). It is safe to open if you trust where you got it. Do one of the following:
   - **System Settings:** try to open DuckFree once, then go to System Settings > Privacy & Security, scroll down, click **Open Anyway** next to the DuckFree message, and confirm. (On recent macOS versions, right-click > Open no longer bypasses this.)
   - **Or Terminal:** run `xattr -dr com.apple.quarantine /Applications/DuckFree.app`. If the block appears on the downloaded DMG itself, first run `xattr -d com.apple.quarantine ~/Downloads/DuckFree.dmg`.
3. The first time you move a slider, macOS asks for permission to capture audio. Allow it. If you missed the prompt, allow DuckFree under System Settings > Privacy & Security > Screen & System Audio Recording.

## Use

Click the slider icon in the menu bar and drag an app's slider. The list updates while the menu is open, and apps that stop playing drop off it. An app you adjusted keeps its setting while it's running but quiet, such as paused music.

- **Reset all to 100%** hands every app's audio back to normal.
- **FaceTime duck compensation** sets the boost used during calls (see below).
- **Launch at Login** starts DuckFree when you log in. Run DuckFree from the Applications folder for this to work. macOS may ask you to approve it under System Settings > General > Login Items.

## FaceTime duck compensation

While a FaceTime call is active, macOS lowers other apps by a large amount, and that happens after an app (including DuckFree) has sent its audio, so turning a slider up alone cannot undo it. DuckFree compensates in advance:

1. It detects a call by watching whether FaceTime's microphone is in use.
2. For apps you have adjusted, it replays their audio louder by a fixed amount (the compensation).
3. macOS then applies its usual attenuation, and the audio lands back near its normal level.
4. A limiter that knows about the boost keeps loud audio from clipping, and the boost is released within a fraction of a second when the call ends.

Choose the amount under **FaceTime duck compensation** in the menu (Off, +5, +10, +15 or +20 dB). The default is +10 dB, which worked best in testing. The right amount can vary by Mac and macOS version, so if other apps sound too quiet or too loud during a call, change the setting.

**How to use it:** compensation applies to apps that DuckFree is already managing. Before your call, move an app's slider away from 100% once (then you can put it back to 100%). DuckFree keeps that app ready until you press **Reset all** or the app quits. Only apps you run are compensated (browsers, music, video and so on); macOS system sounds and the call's own audio are left alone.

**FaceTime itself (experimental):** if you turn on **Allow adjusting FaceTime's own volume** and move FaceTime's slider once before a call, the call audio is also replayed through DuckFree with the same compensation. Use headphones if the other person hears an echo, since this adds a small delay between the call audio and your speakers.

**Safety:** this boosts audio by a large factor. If the boost were ever active while macOS is *not* ducking, audio would be very loud. Keep your Mac's volume at a moderate level when you first try it, and press **Reset all to 100%** or set compensation to **Off** if anything sounds wrong.

**Experimental: "everything else".** DuckFree also has an option to compensate every app automatically during a call, without arming each one. It did not start working on the author's Mac, so it is off by default. To try it: `defaults write io.github.sudoresolve.duckfree everythingElse -bool true`, then restart DuckFree. To turn it off again: `defaults delete io.github.sudoresolve.duckfree everythingElse`.

## Known limits

- **Don't run it alongside other tools that reroute app audio** (other mixers, other "unduck" utilities, loopback drivers on the same apps). Two programs taking over the same audio conflict, and the result can be silence, doubled audio or a loud glitch when one lets go. DuckFree hides a tool called "unduck" from its list for this reason.
- DuckFree rebuilds its audio paths automatically when your output device or its sample rate changes. If something still sounds wrong after a change, press **Reset all** and set the slider again.
- Apps that play audio through several helper processes (browsers, for example) are grouped under the main app. Safari's audio comes through system processes and appears as "Safari / WebKit".
- Compensation needs FaceTime to be using the microphone to detect the call.

## Build from source

```
xcode-select --install     # once, if you don't have the command-line tools
./build.sh                 # produces DuckFree.dmg
./build.sh --diagnostics   # produces DuckFree-Diagnostics.dmg with a Diagnostics menu item
```

The app icon is original artwork (a duck in a prohibition sign) drawn for this project. Its source is `Resources/logo.svg`; `python3 tools/make_icons.py` regenerates the image files (it needs `rsvg-convert`).

The diagnostics build adds a menu item that copies a report (output device, audio processes, active taps, recent log) to the clipboard. It's useful when filing a bug report. The normal build leaves it out and doesn't log anything.

### Signed and notarized builds (optional)

With a paid Apple Developer membership you can produce a build that opens without any warning:

```
# once: store notarization credentials in your keychain
xcrun notarytool store-credentials duckfree-notary --apple-id <email> --team-id <TEAMID>

DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=duckfree-notary ./build.sh
```

`DEVELOPER_ID` alone signs with your certificate. Adding `NOTARY_PROFILE` also notarizes and staples the app and the DMG. Without either, the script makes an ad-hoc signed build.

## Credits

Written by sudoresolve. Built on Apple's Core Audio process tap API.
