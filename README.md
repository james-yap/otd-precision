# otd-precision

Wacom-style precision mode for [OpenTabletDriver](https://opentabletdriver.net) on macOS: the pen's whole
tablet maps into a smaller rectangle on screen, shown by an always-on-top overlay you can drag with the mouse.

- `plugin/`: OTD filter (C#). Remaps pen positions into the rectangle.
- `overlay/`: menu bar app (Swift). Draws the rectangle, lets you drag it by its label tab, and turns precision mode on and off.

## Setup

1. Install OpenTabletDriver 0.6.8.1 (the plugin is built against that version) and uninstall the Wacom driver.
2. In OTD, use Absolute Mode and map the tablet to a whole display.
3. `scripts/dev-install.sh`, restart OTD, enable the **Precision Mode** filter, then Apply and Save.
4. `scripts/build-app.sh` installs **Precision Overlay.app** into `/Applications` (pass another folder to install elsewhere), then launch it like any app.
   To run it without installing: `swift run -c release --package-path overlay`.

The plugin starts listening once the pen first moves, and the overlay reconnects every second until it can.

## Using it

- Menu bar icon: turn precision mode on and off, pick the area (1/2, 1/3 or 1/4 of the screen), or re-center it.
- Drag the "Precision mode" tab, or Cmd-drag anywhere inside the rectangle, to move it. Holding Cmd over the rectangle highlights its border, and a Cmd-drag thickens it further in orange. Otherwise the overlay passes clicks through.
- Holding Cmd also bypasses precision mode: the pen maps to the whole display, so you can hover the rectangle and Cmd-drag it 1:1. This applies to every Cmd press, including shortcuts and Cmd-clicks in other apps.
- Quitting the overlay turns precision mode off.
- Hold to bypass: in OTD's Bindings tab, set an express key (or pen button) to **Precision Mode: Hold to Bypass**. While it's held, the pen maps to the whole display; letting go returns to the rectangle.
- Appearance lives in `OverlayStyle` in `overlay/Sources/PrecisionOverlay/RectView.swift`.

## Overlay to plugin protocol

The overlay connects to `~/Library/Application Support/otd-precision/bridge.sock` and sends one JSON object per line:

```json
{"active":true,"rect":[x,y,width,height]}
```

`rect` is in macOS global display coordinates: points, origin at the top-left of the main display, y down.
