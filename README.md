# otd-precision

Wacom-style precision mode for [OpenTabletDriver](https://opentabletdriver.net) on macOS: the pen's whole
tablet maps into a smaller rectangle on screen, shown by an always-on-top overlay you can drag with the mouse.

- `plugin/`: OTD filter (C#). Remaps pen positions into the rectangle.
- `overlay/`: menu bar app (Swift). Draws the rectangle, lets you drag it, and turns precision mode on and off.

## Setup

1. Install OpenTabletDriver 0.6.8.1 (the plugin is built against that version) and uninstall the Wacom driver.
2. In OTD, use Absolute Mode and map the tablet to a whole display.
3. `scripts/dev-install.sh`, restart OTD, enable the **Precision Mode** filter, then Apply and Save.
4. `scripts/build-app.sh` installs **Precision Overlay.app** into `/Applications` (pass another folder to install elsewhere), then launch it like any app.
   To run it without installing: `swift run -c release --package-path overlay`.

The plugin starts listening once the pen first moves, and the overlay reconnects every second until it can.

## Using it

- Menu bar icon: turn precision mode on and off, pick the area (1/2, 1/3 or 1/4 of the screen), or re-center it.
- Drag the rectangle with the mouse from anywhere within 16 pt of its border, inside or outside; after a brief hover
  delay the border highlights when you can. Scroll events pass through to whatever is underneath, and the pen draws there
  as usual. Otherwise the overlay passes clicks through.
- Dragging the rectangle onto another screen switches the pen to that screen—including when precision mode is off, bypassed, or while holding Hold to Drag.
- Quitting the overlay turns precision mode off and restores OTD's own display mapping.
- Bindings: in OTD's Bindings or Auxiliary Settings tab, set an express key (or pen button) to one of:
  - **Precision Mode: Hold to Bypass**: while held, the pen maps to the whole display; letting go returns to the rectangle.
  - **Precision Mode: Hold to Drag**: while held, the pen maps to the whole display and the rectangle can be dragged from anywhere inside it with the pen or mouse. Hovering over it highlights its border, and dragging thickens it further in orange.
- Give Precision Overlay Accessibility permission (it asks on launch). It keeps the overlay transparent to scrolling
  while intercepting drags, and works around an OTD 0.6.8.1 bug where drags started with a pen button (e.g.
  middle-button panning in PDF Expert) lose their button; see `overlay/Sources/PrecisionOverlay/DragButtonFix.swift`,
  which is meant to be deleted once OTD fixes it.
- Appearance lives in `OverlayStyle` in `overlay/Sources/PrecisionOverlay/RectView.swift`.

## Overlay and plugin protocol

The overlay connects to `~/Library/Application Support/otd-precision/bridge.sock`. Both sides send one JSON object per line.
The overlay sends the rectangle and its containing screen:

```json
{"active":true,"rect":[x,y,width,height],"screen":[sx,sy,sw,sh]}
```

The plugin sends whether Hold to Drag is held, on connect and whenever it changes:

```json
{"drag":true}
```

`rect` and `screen` are in macOS global display coordinates: points, origin at the top-left of the main display, y down.
