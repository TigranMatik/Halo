<img src="Resources/icon-1024.png" width="128" alt="Halo app icon">

# Halo

A small glass search bar for your Mac that takes the place of Spotlight on ⌘Space.

**[Download Halo](https://github.com/TigranMatik/Halo/releases/latest/download/Halo.dmg)** (macOS 15 or later)

1. Open the download and drag Halo into Applications.
2. Open Halo. It takes over ⌘Space by itself and opens when you log in.
3. Press ⌘Space.

Quit Halo from its menu bar icon and ⌘Space goes back to Spotlight. New versions are offered inside the
app; you can also pick Check for Updates in the menu.

## What it does

- Opens apps, and shows all of them in a grid
- Answers math, unit conversions, the weather and the time in other cities
- Keeps your recent clipboard (in memory only, never saved to disk)
- Asks Claude, which can also look at your screen and point things out or click for you
- Controls Spotify from a mini player

## What it asks for

macOS asks about these the first time Halo opens. Say no to any of them and the rest still works.

| Permission | Used for |
| --- | --- |
| Location | Weather where you are |
| Screen Recording | Letting Claude see your screen when it helps you |
| Accessibility | Pasting from the clipboard list, and Claude's clicks and typing |
| Finder and Spotify control | Moving an app you choose to the Trash, and the mini player |

Claude needs your own [Claude API key](https://platform.claude.com/), and Anthropic bills you for what
you use. Spotify needs your own free Spotify developer app and a Premium account. Both are optional,
and both sign-ins are kept in your Mac's Keychain.

## Build it yourself

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Put your own Apple team ID and
bundle identifier in `project.yml`, then run `./build.sh`. Weather uses Apple's WeatherKit, which needs
a paid Apple Developer account; without one, remove the `weatherkit` line and weather won't load.
If you share your own version, also replace the update address and key (`SUFeedURL`, `SUPublicEDKey`).

Bug reports and ideas are welcome: see [CONTRIBUTING](CONTRIBUTING.md).

## License

[MIT](LICENSE). Updates use [Sparkle](https://github.com/sparkle-project/Sparkle), also under the MIT license.
Halo is a personal project, not made by or connected to Apple, Anthropic or Spotify.
