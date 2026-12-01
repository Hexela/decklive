# Contributing to DeckLive

Build with `./build-app.sh` on macOS 15 or newer using Swift 6.2 or newer. Run the generated app with `open dist/DeckLive.app`.

For changes to the driver, display, or input handling, test on a Live S over USB when available.

1. Check that the app connects and restores the active set after disconnecting and reconnecting the deck.
2. Switch between General and Focus with the Home button. Check that the Finder tile disappears and returns with the set.
3. For display changes, try a label and icon tile and an analogue clock tile. Check that the second hand moves and the tile's action still runs.

For bug reports, include your macOS version, the device model and firmware version if known, the connection status, and steps to reproduce the issue.
