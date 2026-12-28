# OpenSurround: 7.1 surround sound for Mac headphones

**OpenSurround is a free, open-source macOS app that adds virtual 7.1 surround sound to any headphones.** It is an
alternative to Razer 7.1 Surround Sound, which does not support Mac. Use it for games, films and music, with a wired,
USB or Bluetooth headset.

<img src="docs/screenshot.png" width="360" alt="OpenSurround, a virtual 7.1 surround sound app for macOS, showing a map of eight virtual speakers around a pair of headphones">

## Features

- **Virtual 7.1 surround on ordinary stereo headphones,** using the spatial audio (HRTF) built into macOS
- **Works with all Mac audio,** with no driver needed for stereo sources
- **True 7.1 input** for games and players that output it, through the free BlackHole audio driver
- **Speaker test and live meters,** so you can hear and see each channel
- **Adjustable** speaker angles, bass, centre, room effect and volume
- **One-click comparison** with plain stereo
- **Private:** nothing is recorded, and the app does not use the network

## Install

You need macOS 14.4 or later. There is no ready-made download yet, so you build the app with three commands. You need
Apple's Command Line Tools (`xcode-select --install`), but not Xcode.

```bash
git clone https://github.com/lekenzi/OpenSurround.git
cd OpenSurround
./build.sh && open OpenSurround.app
```

Click the speaker icon in the menu bar, turn on the switch and allow access when macOS asks. Then click **Test all
speakers** to hear the sound move around you. Tick **Open at login** to start the app with your Mac.

## Set up true 7.1 surround for games on Mac

Stereo sources work straight away. For games that output real 7.1:

1. Install BlackHole with `brew install blackhole-16ch`, then restart your Mac.
2. Open **Audio MIDI Setup**, select **BlackHole 16ch**, click **Configure Speakers** and choose a 7.1 layout.
3. Select your headphones as the Mac's sound output.
4. In OpenSurround, set **Source** to **True 7.1 (virtual device)** and turn surround on.
5. Start the game and choose 7.1 or surround in its audio settings.

If the side and back circles light up, the game is sending surround. If sounds behind you seem to come from the side, tick
**Swap side and back speakers**.

## Questions

### Does Razer 7.1 Surround Sound work on Mac?
No. [Razer's support page](https://mysupport.razer.com/app/answers/detail/a_id/3770) lists Windows 10 64-bit as a
requirement. OpenSurround is an independent alternative for macOS.

### Do I need a Razer headset?
No. OpenSurround works with the headphones your Mac plays through, whatever the brand. It has been tested with wired
headphones so far.

### Can stereo headphones play 7.1 surround sound?
They can play *virtual* surround. OpenSurround filters each channel so that it seems to come from its own direction, then
mixes everything into the two channels your headphones play.

### Does it turn stereo into real 7.1?
No. Stereo sources sound wider and more spacious, but exact positions need a game or film that outputs 7.1.

### Which Mac games support 7.1?
It depends on the game, and many may output only stereo. Look for 7.1, surround or home theatre in the game's audio
settings, then watch the side and back circles in OpenSurround.

### Does it add audio delay?
Yes, some. The total has not been measured yet.

### Why is there no sound?
Allow OpenSurround in **System Settings > Privacy & Security**, under **Screen & System Audio Recording** for stereo mode
or **Microphone** for True 7.1. macOS treats a virtual audio device as a microphone; the app does not listen to your real
one. Then turn surround off and on. macOS may ask again after each rebuild.

## How it works

Seven virtual speakers are placed around you with Apple's spatial mixer, then combined with the subwoofer channel and a
limiter. The app is written in Swift, SwiftUI and C, using Core Audio, with no third-party code.

Read [How OpenSurround works and how it was built](docs/HOW_IT_WORKS.md) for the full explanation, test results and limits.

## Help improve it

OpenSurround is new and has been tested on one Apple silicon Mac running macOS 27.3. Please
[open an issue](https://github.com/lekenzi/OpenSurround/issues) to report a problem, or to say which games and headphones
work for you.

## License

[MIT](LICENSE). BlackHole is a separate project with its own licence and is not included.

OpenSurround is not affiliated with or endorsed by Razer. Razer is a trademark of Razer Inc.
