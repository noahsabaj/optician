<div align="center">

<img src="Crisp/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt="Optician icon">

# Optician

**Tells you what is wrong with your monitor's picture, and fixes it.**

</div>

Optician is a free, open-source menu bar app for Macs with an external monitor. Its Checkup looks at the picture your Mac is sending and says in plain words what could be better: a color signal meant for TVs, text that is blurry or oversized, a refresh rate set too low, brightness control that doesn't work.

If your Mac can fix it, the suggestion has a **Try It** button. The change shows for 15 seconds, and unless you click **Keep**, it goes back by itself. If your screen turns black, just wait. If the app crashes, macOS undoes the change. A small eye chart shows you what to look for, and you can hide a suggestion you don't want.

Optician also keeps watch. When your monitor comes back from sleep or a replug with a worse picture than before, a red dot appears on the glasses in your menu bar.

Everything else comes from [Crisp](https://github.com/didriksg/Crisp), which Optician is a fork of: sharp scaling, real brightness and volume control, presets, virtual displays, brightness keys, Shortcuts actions and more.

## What Optician adds to Crisp

| | Crisp 1.8.2 | Optician |
|---|---|---|
| Says what could look better, and why | No | Yes |
| Color format changes | Apply at once | 15-second trial, undone if you don't keep them |
| Sizes and refresh rates from the Checkup | | 15-second trial |
| A kept color format | The app sets it again after each reconnect | macOS saves it, so it stays with the app closed |
| Notices when the picture got worse after sleep or a replug | No | Yes, with a dot in the menu bar |
| Brightness keys on macOS 27.3 and later | Need System & App Protection Override, which lets an app control the whole Mac | Work with no permission |
| Checkup from the command line | No | `opticianctl display checkup <display>` |

## Install

There is no download yet: macOS blocks apps from developers without a paid Apple membership, so for now you build it yourself. You need a Mac with Xcode and [Homebrew](https://brew.sh).

```sh
brew install xcodegen
git clone https://github.com/noahsabaj/optician.git
cd optician
make install
```

That puts Optician in your Applications folder and opens it. Look for the glasses in the menu bar.

Two apps controlling the same monitor get in each other's way, so quit Crisp, BetterDisplay, MonitorControl, Lunar or DisplayBuddy. The Checkup tells you if one is running.

## Good to know

- **It needs macOS 14 or later.** The trial and the saved color format are tested on macOS 27.4 with one Dell monitor over HDMI, not yet through sleep, a restart or a replug. If your macOS lacks the calls they use, color changes still get a 15-second trial, but macOS won't undo them after a crash.
- **RGB is not always a visible improvement.** On many monitors the difference is too small to see. That is why you get to look before you keep it.
- **The brightness keys have limits.** Optician has macOS turn them into F19 and F20 and catches those. That does not reach the lock screen or keyboards managed by a tool such as Karabiner, and a real F19 key changes the brightness too. Volume keys still need the permission.
- **Optician uses private parts of macOS**, as every app of this kind does. A macOS update can break a feature.

## Development

See [docs/BUILDING.md](docs/BUILDING.md).

## Credits and license

[MIT](LICENSE). Optician is built on [Crisp](https://github.com/didriksg/Crisp) by Didrik Galteland, who did most of the work here. Crisp began as a fork of [FreeDisplay](https://github.com/huberdf/FreeDisplay). If Optician is useful to you, consider [supporting Crisp](https://github.com/sponsors/didriksg). Full credits are in [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md).
