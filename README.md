# Kiln

A small menu bar equalizer for Mac, made for the Marshall Kilburn II.

The Kilburn II isn't supported by Marshall's app, so there's no way to adjust its sound from a computer. Kiln adjusts everything your Mac plays before it reaches the speaker. It works with other speakers and headphones too.

![Kiln in light and dark mode](docs/preview.png)

## What it does

- **10-band EQ on one curve.** Drag any point up or down. The line shows the EQ's real effect on the sound.
- **Volume, Bass and Treble sliders.** Volume is the Mac's own volume for that speaker.
- **Presets:** Flat, Music, Movies, Night and Vocals. Your own changes are saved as Mine.
- **Turns on with your speaker.** Kiln works only while your chosen speaker is the Mac's sound output.
- **Peak limiter.** Boosts can't push the sound into digital clipping.
- **No audio driver.** Quit Kiln and your normal sound comes back.
- **Light and dark mode.** It follows your Mac's appearance.

## Requirements

- macOS 14.4 or later
- Apple's Command Line Tools. If they're missing, the build script opens the installer.

## Install

There's no ready-made download yet. You build it on your Mac with one command:

```bash
git clone https://github.com/sayyka/kiln.git
cd kiln
bash build.sh
```

This puts Kiln in the `Applications` folder inside your home folder and opens it. Look for the sliders icon in the menu bar.

When macOS asks about audio, click **Allow**. Kiln can't adjust the sound without it.

## Use it with your speaker

1. Select your speaker as the Mac's sound output.
2. If the speaker has bass and treble knobs, set them to neutral. On the Kilburn II, that's 5.
3. Click the sliders icon. A Kilburn is recognized by its name. For anything else, click **Use Kiln with…** at the bottom of the panel.
4. Pick a preset, then drag the curve to taste.

Start with the volume low, especially on headphones.

## Privacy

Kiln handles sound on your Mac as it plays. It doesn't record it, and the app has no networking code.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| No sound while Kiln is on | Open System Settings > Privacy & Security > Screen & System Audio Recording and allow Kiln. Then turn Kiln off and on. |
| It says "Waiting for your speaker" | Select the speaker as your sound output, or click **Use Kiln with…**. |
| The volume slider says "Use knob" | macOS can't control that device's volume. Use the control on the device. |
| It asks for permission again after a rebuild | This is expected. macOS ties the permission to each build. |
| The build fails | Open an issue with the full Terminal output and your macOS version. |

## Remove it

```bash
bash build.sh --remove
```

## How it works

Kiln uses Apple's Core Audio process taps to capture what other apps are playing, mutes the original, and plays the adjusted sound on your speaker.

| File | What's in it |
| --- | --- |
| `KilnCore.c`, `KilnCore.h` | Sound engine: filters, automatic headroom and limiter |
| `AudioEngine.swift` | Capturing and playing sound with Core Audio |
| `Model.swift` | Settings, presets and speaker detection |
| `Panel.swift` | The interface |
| `main.swift` | The menu bar item |

The EQ bands run from 60 Hz to 16 kHz, because a portable speaker can't do much with the lowest notes.

## Known limits

- Mac only. iOS doesn't let one app change another app's sound.
- It can't change the settings inside the speaker. It only changes the sound sent to it.
- The presets are starting points and haven't been measured with a microphone.

## Contributing

Issues and pull requests are welcome, especially presets for other speakers. To suggest one, share your Bass and Treble values and the 10 band values.

## Credits

Made by sayyka, with code written by Claude.

Kiln is an independent project. It isn't made by, affiliated with or endorsed by Marshall.

## License

[MIT](LICENSE)
