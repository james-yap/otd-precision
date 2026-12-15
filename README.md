# otd-precision

Wacom-style precision mode for [OpenTabletDriver](https://opentabletdriver.net) on macOS: the pen's whole
tablet maps into a smaller rectangle on screen. Drag the rectangle with a pen or mouse.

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
- Hover any of the 4 corner brackets with the mouse to highlight the rectangle and drag it. At rest only the 4 tiny corner panels sit on screen, so clicks, scrolling, and pen input pass straight through to whatever is underneath.
- As the pen nears an edge of the precision rectangle while writing, a soft click-through edge spotlight progressively illuminates the approaching border and fades out when the pen retreats, leaves proximity, or sits idle. While dragging with the pen, the approaching border magnetically bows inward with a bright crest.
- Drag the rectangle to another screen to map the pen there. Turning precision mode off or holding the bypass button maps the pen to that whole screen.
- Quitting the overlay turns precision mode off and restores OTD's own display mapping.
- Bindings: in OTD's Bindings or Auxiliary Settings tab, set an express key (or pen button) to one of:
  - **Precision Mode: Hold to Bypass**: while held, the pen maps to the whole display; letting go returns to the rectangle.
  - **Precision Mode: Hold to Drag**: hover to point as usual. Touch down and move the pen to drag the rectangle at full-screen sensitivity. The cursor still tracks the pen's position inside the rectangle. Lift the tip or release the button to stop dragging. With a mouse, hold the button to drag from anywhere inside the rectangle.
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

During a pen drag, the plugin sends the proposed center of the rectangle:

```json
{"center":[x,y]}
```

`rect`, `screen` and `center` use macOS global display coordinates in points, with the origin at the top-left of the main display and y increasing downward.
