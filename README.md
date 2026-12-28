# OpenSurround

<img src="docs/screenshot.png" width="360" alt="OpenSurround menu bar window with a map of the virtual speakers">

Virtual 7.1 surround for any headphones on macOS 14.4 or later. Not affiliated with Razer; it contains none of their code.

## Build and run
    ./build.sh
    open OpenSurround.app

You need the Xcode Command Line Tools (`xcode-select --install`), not Xcode itself.

It lives in the menu bar (speaker icon). Turn it on and allow access when macOS asks: audio capture for stereo mode,
microphone for True 7.1, because macOS treats a virtual audio device as a microphone. Nothing is recorded or sent anywhere.
Each rebuild is a new app to macOS, so it may ask again. Tick **Open at login** to start it with your Mac; if you move
the app afterwards, turn that off and on again.

## Sources
- **All Mac audio (stereo):** no driver needed. Apps deliver stereo, so the surround channels are derived from it.
- **True 7.1:** needs a virtual device with 8+ channels, such as BlackHole 16ch (`brew install blackhole-16ch`).
  Set your game or player to 7.1. If side and back are reversed, use "Swap side and back speakers".

### Setting up True 7.1
1. Install BlackHole 16ch and restart your Mac.
2. In Audio MIDI Setup, use **Configure Speakers** to give BlackHole 16ch a 7.1 layout.
3. Select your headphones as the Mac's output, then turn surround on. The app switches the output to BlackHole while it
   is on and switches back afterwards.

## Built with
Swift and SwiftUI for the app, C for the real-time audio code, and Apple's Core Audio and Audio Toolbox. No third-party code.

## How it works
Each channel is placed around you by Apple's AUSpatialMixer (head-related filtering), then summed with the
subwoofer channel and passed through a limiter. Source and headphones share one private aggregate device.

## Checks
    OpenSurround.app/Contents/MacOS/OpenSurround --selftest     # renderer, offline
    OpenSurround.app/Contents/MacOS/OpenSurround --devicetest   # real output path, muted

## Known limits
- Audio delay has not been measured.
- Checked on one Mac (Apple silicon, macOS 27.3) with wired headphones. Reports from other setups are welcome.

## License
[MIT](LICENSE). BlackHole is a separate project with its own licence and is not included.
