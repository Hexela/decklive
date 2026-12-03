# DeckLive

DeckLive is a native macOS editor and user-space USB serial driver for the Loupedeck Live S (USB ID `2ec2:0006`). It uses macOS's built-in serial support and runs as a single Swift/AppKit process. DeckLive has no third-party runtime dependencies and can run without Logitech's software. Only one application can control the deck at a time.

## Build and run

On macOS 15 or newer, with a Swift 6.2 or newer toolchain:

```sh
./build-app.sh
open dist/DeckLive.app
```

The build is ad-hoc signed for local use. If DeckLive reports that the device is in use, quit the Logitech/Loupedeck software and its background service (`LogiPluginService`), then choose **Reconnect Device** in the DeckLive menu. DeckLive also retries periodically when disconnected.

On first launch, press **Home** on the deck to switch between the included **General** and **Focus** sets. The Finder tile should disappear in Focus and return in General.

## Configure the deck

- Select a set and click a control to edit its assignment. Each of the 15 touch keys can show a label and icon or a square analogue clock. Choose **Display → Analogue clock** and set the dial color. The clock uses local time and refreshes once per second when its set is active and the deck is connected. The Home and numbered buttons can have their own LED colors.
- Assign actions to touch keys, physical buttons, and each dial's press, left turn, and right turn. Actions include keyboard shortcuts, launching apps, opening HTTP(S) links, and switching sets. Choose **Action → Open application** and pick an app to launch it from a control. Choosing an app for a blank touch key fills it with the app’s icon and name. Existing displays stay in place. Choose **Display → App icon and name** to show an app on any touch key independently of its action. Grant DeckLive Accessibility access in System Settings to enable keyboard shortcuts.
- To set up automatic switching, click **New** and name the set. Then click **Link set to app…** in the Set inspector and choose an app such as **Logic Pro**. You can also link a set you’ve already created. With **Follow active app** checked, bringing Logic Pro to the foreground shows its set on the Loupedeck. Apps without a linked set use the most recently activated manual set.
- On a touch key, choose **Display → Logic Pro → Play** to set the play icon and assign Logic Pro’s Keypad Enter playback command. The preset replaces the key’s current action. It runs while Logic Pro is in front and requires DeckLive’s Accessibility permission. If you’ve customized Logic’s Play key command, record your shortcut under **Action**.
- Choose **Display → Apple Music → Now Playing** to show the current track’s artwork and assign Apple Music Play/Pause to the key. The tile overlays a pause icon when playback is paused. Open Music and allow DeckLive to control it when macOS prompts.
- Use **Activate**, the menu bar menu, or a mapped set action to switch layouts manually.
- Close the editor to keep the driver running in the menu bar. Click the DeckLive menu bar icon to reopen the editor. Right-click it and choose **Quit DeckLive** to release the deck. Settings are saved in `~/Library/Application Support/DeckLive/profiles.json`.

The driver listens for serial reads and app-activation notifications and sends only changed tiles and lights. This build targets the Live S's USB serial transport.

## Protocol references

 [foxxyz/loupedeck](https://github.com/foxxyz/loupedeck) and [RadiatorTwo/LoupixDeck](https://github.com/RadiatorTwo/LoupixDeck).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the build and hardware smoke-test steps.

## License

DeckLive is licensed under the [GNU General Public License, version 3](LICENSE) (`GPL-3.0-only`).

## Weather tiles

Choose **Display → Rainfall** or **Temperature** on a touch key, then choose **Weather location…** to enter decimal coordinates for your area. All weather tiles share that location. DeckLive sends the coordinates to [Open-Meteo](https://open-meteo.com/en/docs) when a weather tile is visible on a connected deck. The hosted free API is for [non-commercial use](https://open-meteo.com/en/terms).

Rainfall shows modelled wet or dry conditions and an estimated time until the next change when the forecast contains one. The rain graphic animates once per second when wet. Temperature shows the current reading and today's expected low and high in Celsius. Forecasts refresh about every ten minutes while in use.

## Moon phase tile

Choose **Display → Moon phase** on a touch key to see the illuminated part of the Moon and its phase name. DeckLive estimates the phase from the date and time, without a network connection. The illustration lights the right side during waxing and the left during waning. See the [NASA Moon phase catalog](https://eclipse.gsfc.nasa.gov/phase/phasecat.html) for exact phase times.

## Tile packs

Open **Tile Packs…** in the editor or right-click the menu bar icon to install or uninstall a `.decklivetiles` file. Installed tiles appear under **Display** when editing a touch key. See the [developer guide](TILE_DEVELOPERS.md) and [example pack](Examples/Studio.decklivetiles).

## Date tile

Choose **Display → Date** on a touch key to show the weekday, day of the month and month name. The tile uses your Mac’s language and local time zone, and changes at midnight.

## Next calendar event tile

Choose **Display → Next calendar event** on a touch key, then click **Allow Calendar Access…**. The tile shows the title, date, and local start time of the next event starting in the next 30 days across the calendars available on your Mac. It marks all-day events and skips canceled events and invitations you declined. DeckLive reads Calendar locally and keeps event details out of your saved sets. You can still assign a separate action to the key.

## Sunrise & sunset tile

Choose **Display → Sunrise & sunset** on a touch key. The tile marks the current solar elevation relative to the horizon and shows estimated sunrise and sunset times for today. It shares the saved weather coordinates, which you can change from **Location…**, and shows times in your Mac’s time zone. The solar calculation runs offline and shows a dash when no rise or set occurs that day. See the [NOAA solar position equations](https://gml.noaa.gov/grad/solcalc/solareqns.PDF).

## System volume actions

Select a dial turn or press in the editor and choose **Decrease System Volume**, **Increase System Volume**, or **Toggle System Mute** under **Action**. These actions use the Mac’s current audio output. Some outputs, such as fixed-volume digital devices, don’t expose a software volume or mute control.

## Deck lights

Use the editor’s **Brightness** slider to set the screen and button LEDs anywhere from **Off** to maximum. Right-click the DeckLive menu bar icon and choose **Turn Deck Lights Off** or **Turn Deck Lights On** to restore the last nonzero brightness. Enable **Turn Off Deck Lights When Main Display Sleeps** to darken the touch screen and button LEDs when macOS puts the main display to sleep. The current set lights up again when the display wakes, unless you turned the lights off manually. Manual lights-off lasts until you turn the lights on or quit DeckLive.
