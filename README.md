# Arc Track

**Hunter tracking alert for WoW Forever.** When your tracking does not match what
you are fighting, Arc Track tells you, and one key switches it.

Improved Tracking gives +1% damage per rank (up to 5%) against the creature type
you are tracking. Arc Track keeps that bonus pointed at the thing in front of you.

- Alerts only when you need to switch; silent when your tracking is right.
- One key, macro, or `/arctrack switch` to change tracking.
- **Tracking wheel**: hold a key, point at a tracking, let go. Works in dungeons
  too, and you choose where each tracking sits on the wheel.
- **Between fights**: Find Herbs or Find Minerals goes on by itself once a fight
  is over and no enemy is targeted (off until you pick one).
- Inside dungeons and raids, a readout of your target's type and the tracking
  you are on, worded and laid out your way.
- Only alerts for tracking you have actually learned, and (by default) only once
  you have a point in Improved Tracking.
- Alert or "target vs tracking" style, your colors, pulse, size, and drag-to-place.

## Install

Drop the `ArcTrack` folder into `World of Warcraft\_forever_\Interface\AddOns`.
Available on [CurseForge](https://www.curseforge.com/wow/addons/arc-track).

## Commands

| Command | What it does |
|---|---|
| `/arctrack` or `/atr` | Open the options |
| `/arctrack switch` | Switch tracking to your target |

Minimap button: left-click for options, right-click to toggle the alert.

Key bindings (in the options, or Key Bindings > AddOns > Arc Track): the switch
key, and the tracking wheel key.

## Notes

- **Inside instances** the game hides creature types from addons, so Arc Track
  shows the type but cannot pick for you there. The tracking wheel lets you pick
  by hand.
- **Switching is a real spell cast** on Forever, so the alert reads "Switching..."
  until it lands.
- **WoW Forever does not always load addon settings** after a restart. That is a
  Blizzard client bug affecting all addons, not this one. Arc Track's defaults are
  the recommended setup.

## Releases

Tagging a version (for example `1.4.0`) runs the BigWigs packager, which builds
the zip per `.pkgmeta` and uploads it to CurseForge and Wago. The packager is
pinned to **v2.6.1**, the first line that maps toc interface 16xxx to the WoW
Forever flavor.

## Help

Questions or ideas? [Arc UI Discord](https://discord.gg/yMZmnFjUTd)
