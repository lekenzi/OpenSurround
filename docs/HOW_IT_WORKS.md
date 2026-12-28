# How OpenSurround works and how it was built

- [What it does](#what-it-does)
- [The idea behind it](#the-idea-behind-it)
- [The two modes](#the-two-modes)
- [The path sound takes](#the-path-sound-takes)
- [Inside the renderer](#inside-the-renderer)
- [Capturing and playing audio](#capturing-and-playing-audio)
- [The app](#the-app)
- [How it was built](#how-it-was-built)
- [How it is tested](#how-it-is-tested)
- [Permissions and privacy](#permissions-and-privacy)
- [Limits](#limits)
- [Changing the code](#changing-the-code)

## What it does

OpenSurround makes ordinary stereo headphones sound as if seven speakers and a subwoofer were placed around you. It is a
macOS menu bar app, and it works with whatever headphones the Mac can play through.

It exists because Razer's 7.1 Surround Sound software is for Windows only. OpenSurround does a similar job but is a
separate project: it is not affiliated with Razer and contains none of their code.

From the menu you can:

- turn surround on or off, and compare it with plain stereo
- click any speaker on the map to hear where it sits, or test them all in turn
- see which channels are receiving sound
- adjust volume, bass, centre level, room effect, and the front, side and back speaker angles
- choose the source and the headphones
- open the app at login

## The idea behind it

You have two ears, yet you can tell whether a sound is in front of you, behind you or to one side. Your brain uses three
main clues:

1. **Level:** a sound on your left is louder in your left ear, because your head blocks part of it.
2. **Time:** it also reaches your left ear slightly earlier.
3. **Tone:** your outer ears boost some frequencies and cut others, depending on the direction.

The combined effect is called a head-related transfer function, or HRTF. If software applies the right HRTF to a sound
before it reaches your headphones, the sound seems to come from that direction. OpenSurround does this for each speaker
in a 7.1 layout and adds the results together into one stereo signal.

The tone clue matters most for front and back. A speaker 30° in front and one 30° behind on the same side give almost the
same level and time differences, so tone is what separates them. Everyone's ears differ, so a general HRTF suits some
people better than others. The angle sliders can help.

## The two modes

| | All Mac audio (stereo) | True 7.1 (virtual device) |
|---|---|---|
| Works with | Anything that plays sound | Games and players that output 7.1 |
| Surround channels | Estimated from the stereo signal | Sent separately by the game or player |
| Positioning | A wider, more spacious sound, not exact positions | Follows the source's own channels |
| Extra software | None | A virtual device with 8 or more channels, such as BlackHole 16ch |
| macOS permission | System audio capture | Microphone |

True 7.1 needs a virtual device because of how macOS reports outputs. Headphones appear as a two-channel device, so a game
that sees them has no reason to send eight channels. A virtual device offers enough channels, and OpenSurround reads back
what the game plays into it.

## The path sound takes

```mermaid
flowchart TD
    A[Other apps] -->|Stereo mode| B[System audio tap<br/>2 channels]
    A -->|True 7.1 mode| C[Virtual device<br/>first 8 channels]
    B --> D[Stereo to 7.1 upmix]
    D --> E[7 speaker channels]
    C --> E
    D --> F[Subwoofer channel]
    C --> F
    E --> G[Apple spatial mixer<br/>HRTF for each speaker]
    F --> H[120 Hz low-pass]
    G --> I[Mix]
    H --> I
    I --> J[Volume and limiter]
    J --> K[Headphones]
```

## Inside the renderer

The renderer is written in C, in [`SurroundDSP.c`](../Sources/SurroundDSP/SurroundDSP.c). It works on blocks of up to 512
samples and keeps its channels in this order, starting from 0:

| 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
|---|---|---|---|---|---|---|---|
| Front left | Front right | Centre | Subwoofer (LFE) | Back left | Back right | Side left | Side right |

Some programs send the sides before the backs. **Swap side and back speakers** exchanges those two pairs.

### 1. Stereo to 7.1

In stereo mode, the upmix splits the signal into what both channels share (*mid*) and what differs between them (*side*).
Shared sound is usually voices and lead instruments. Differences are usually width, echo and ambience.

| Virtual speakers | What they receive |
|---|---|
| Front left and right | The original channel, minus 30% of mid |
| Centre | 50% of mid |
| Side left and right | 75% of side, delayed 11 ms and 13 ms, with opposite polarity |
| Back left and right | 60% of side, delayed 19 ms and 23 ms, with opposite polarity |
| Subwoofer | 35% of mid |

The surround feed is limited to roughly 150 Hz to 7 kHz, so it stays soft and in the background. The short delays help
your ears place the main sound at the front. With **Spread stereo to all speakers** off, only the two front speakers play.

### 2. Placing the speakers

Each of the seven speakers is a separate mono input to `AUSpatialMixer`, the spatial audio unit built into macOS, using its
high-quality HRTF setting. Default positions are measured from straight ahead:

| Speakers | Default angle | Slider range |
|---|---|---|
| Centre | 0° | Fixed |
| Front | 30° | 15° to 60° |
| Side | 100° | 70° to 115° |
| Back | 145° | 120° to 170° |

The **Room** slider blends in the mixer's small-room reverb. A little reverb helps sound feel outside your head; too much
blurs positions.

### 3. Subwoofer

Very low sound has almost no direction, so the subwoofer channel skips the HRTF. It passes through a 120 Hz low-pass filter
and goes equally to both ears.

### 4. Volume and limiter

Adding eight channels together can exceed the maximum level. The limiter turns the sound down immediately when a peak would
pass 97% of full scale, then recovers over about a tenth of a second. Volume changes are smoothed to avoid clicks.

### Real-time safety

macOS asks for the next piece of audio on a tight schedule, and a late answer is heard as a click. The project's own audio
code therefore allocates no memory, takes no locks and does no file or network access while playing. The interface passes
settings to it, and reads the meters back, through atomic variables.

## Capturing and playing audio

This part is in [`Engine.swift`](../Sources/OpenSurround/Engine.swift), with Core Audio helpers in
[`HAL.swift`](../Sources/OpenSurround/HAL.swift).

**Stereo mode** uses a Core Audio *process tap*, which delivers a stereo mix of what every other app is playing. Two details
matter:

- OpenSurround excludes itself. Otherwise it would capture its own output and feed back.
- The tap mutes the original sound only while it is being read. When surround stops, normal sound returns.

**True 7.1 mode** makes the virtual device the Mac's sound output, so other apps play into it. The previous output is saved
and restored when surround stops. If the app did not close cleanly, it is restored the next time the app opens.

**In both modes,** the source and the headphones are joined in a private *aggregate device*. They then run in a single
callback, and macOS corrects any drift between their clocks. Without that, the two could slowly move apart and cause
clicks or gaps.

If the headphones have their own microphone, the app tells Core Audio not to read it.

**When devices change:**

- In stereo mode, the app restarts its audio if the headphones disappear, or if it follows the Mac's output and that changes.
- In True 7.1 mode, it stops if the headphones disappear or you pick another output, and tells you why.
- If it was running, it restarts after the Mac wakes from sleep.

## The app

The interface is SwiftUI. [`Model.swift`](../Sources/OpenSurround/Model.swift) holds the settings and starts and stops the
audio, and [`ContentView.swift`](../Sources/OpenSurround/ContentView.swift) draws the menu window. Settings are saved
between launches, except the comparison switch. If no sound arrives for about six seconds, the app suggests what to check.

**Keeping processor use low.** The meters change 20 times a second, so they live in their own object, `Meters`, and only the
glow behind each speaker redraws with them. The menu bar icon observes only `IconState`. In version 0.1.0 the icon was
redrawn with every meter update, which used most of a processor core. While the menu is closed, the meters pause and the app
only checks once a second that sound is arriving.

| Whole app, surround on, muted test signal | 0.1.0 | 0.1.1 |
|---|---|---|
| Menu closed | 93.4% of one core | 1.9% |
| Menu open | 82.7% | 5.4% |

| File | Job |
|---|---|
| `Sources/SurroundDSP/SurroundDSP.c` | Upmix, spatial mixer, subwoofer, limiter, audio callback |
| `Sources/SurroundDSP/include/SurroundDSP.h` | The interface between C and Swift |
| `Sources/OpenSurround/Engine.swift` | Audio capture, aggregate device, starting and stopping |
| `Sources/OpenSurround/HAL.swift` | Device lists and other Core Audio lookups |
| `Sources/OpenSurround/Model.swift` | Settings, permissions, device changes, meters, open at login |
| `Sources/OpenSurround/ContentView.swift` | Menu window and speaker map |
| `Sources/OpenSurround/Main.swift` | App start and command-line checks |
| `Sources/OpenSurround/SelfTest.swift` | Offline sound checks |
| `build.sh` | Builds, packages and signs the app |
| `release.sh` | Makes the downloadable disk image for Apple silicon and Intel |

## How it was built

OpenSurround was written with the help of Claude Code. It uses Apple's Command Line Tools and has no third-party code.

| Decision | Reason |
|---|---|
| Use Apple's spatial mixer | It is built into macOS and already includes a high-quality HRTF, so none had to be sourced or licensed |
| Use a system audio tap for stereo | It needs no driver or administrator password |
| Use an existing virtual device for 7.1 | It avoids writing, signing and maintaining a separate audio driver |
| Write the audio code in C | Its timing is predictable, and Apple's low-level audio interfaces are C |
| Avoid SwiftUI's `@State` | In the SDK used, it needs a compiler plug-in missing from the Command Line Tools, so the interface state lives in one model object |

The work went in this order:

1. **Renderer.** It was built and tested offline first, so its positions could be checked without sound hardware.
2. **A better front/back check.** The first version compared overall brightness and failed: front and back differed by only
   0.4 dB. That single number hid differences in individual frequency bands. The check now compares mirrored positions,
   30° and 150°, band by band.
3. **Live audio.** Capture, the aggregate device and playback were added around the renderer.
4. **Menu bar app.** The speaker map, meters, settings and device handling followed.
5. **True 7.1 trial.** A separate test program sent sound through BlackHole on each of eight channels. A listener confirmed
   that each one lit up and was heard moving around the head.
6. **Open at login,** using Apple's `SMAppService`.

## How it is tested

```bash
OpenSurround.app/Contents/MacOS/OpenSurround --selftest
OpenSurround.app/Contents/MacOS/OpenSurround --devicetest
```

`--selftest` runs 18 checks without playing anything. These results are from an Apple silicon MacBook Air:

| Check | Result |
|---|---|
| Front, side and back speakers are louder in the correct ear | 9.8 to 16.4 dB difference |
| Centre and subwoofer are centred | 0.5 dB and 0.0 dB |
| Front and back differ in tone | Up to 6 dB in a single band |
| Swapping side and back works | Identical output |
| Very loud input does not clip | Peak 0.970 of full scale |
| Comparison mode leaves stereo unchanged apart from volume | No measurable error |
| Stereo upmix stays balanced and close in loudness | 0.6 dB and 2.3 dB |
| Silence stays silent | Pass |
| Runs at 44.1 and 96 kHz | Pass |
| Processor use, rendering only | 0.3% of one core |

`--devicetest` runs the real output path on the current output for about two seconds with the sound muted. It confirms that
macOS is calling the audio code, that left and right are correct, and that there are no errors.

These checks measure the signal. They cannot tell you how convincing it sounds to you.

## Permissions and privacy

- **System audio capture** is needed for stereo mode.
- **Microphone** is needed for True 7.1, because macOS treats reading from a virtual device as microphone use. The app reads
  the virtual device, not your real microphone.

Audio is processed in memory and sent to your headphones. The app does not record it, save it or use the network.

The app is signed locally rather than with an Apple Developer certificate. macOS treats each new build as a different app,
so it may ask for permission again after a rebuild.

## Limits

- **Delay is not measured.** On the test Mac each audio buffer was about 11 ms, but the total delay will be higher.
- **Real games are not yet tested.** True 7.1 was confirmed with a test program.
- **Stereo cannot become true surround.** The upmix adds space, but cannot recover positions that are not in the recording.
- **One general HRTF is used.** It is not personalised to your ears.
- **There is no head tracking.**
- **7.1 is the maximum.** Height channels, as in Dolby Atmos, are not supported.
- **Sample rate changes during use are not handled.** Turn surround off and on after changing the headphones' rate.
- **Limited hardware testing.** It has been checked on one Mac running macOS 27.3 with wired headphones. The minimum version,
  14.4, comes from the features used and has not been tested.

## Changing the code

Run `./build.sh` to build the app here, or `./build.sh /some/folder` to build it elsewhere without replacing the copy you
are using. Run `--selftest` after any change to the renderer.

Run `./release.sh /some/folder` to make the disk image. It is not notarised, because that needs a paid Apple Developer
account, so macOS asks people to approve the app the first time they open it.

| To change | Look at |
|---|---|
| How stereo is spread | `upmix()` in `SurroundDSP.c` |
| Default levels and angles | `register(defaults:)` and `resetSound()` in `Model.swift`, and the defaults in `rs_create()` |
| Slider ranges | The `row(...)` lines in `ContentView.swift` |
| Reverb type | `kReverbRoomType_SmallRoom` in `rs_create()` |
| Subwoofer cutoff or limiter | The end of `process_block()` in `SurroundDSP.c` |
