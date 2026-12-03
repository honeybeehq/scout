# Drawing on the screen

Press `⌃⌥D` in any app to draw over whatever is on screen, on every display, including full-screen apps. Press `↩` to send the drawing with a screenshot. Press `⌃⌥⇧D` for a whiteboard window when you want to sketch an idea from scratch.

Scout shows nothing until you press the shortcut. Leaving puts you back in the app you were using.

## Draw

Every tool has one key. Hold a tool's key while you drag to use it once; Scout then returns to the tool you had.

| Key | Tool |
|---|---|
| `P` | Pen. Pressure works with a tablet or Apple Pencil through Sidecar |
| `H` | Highlighter |
| `A` | Arrow |
| `R` | Box |
| `O` | Ellipse |
| `T` | Text label (`↩` finishes it) |
| `V` | Select: drag to move, `⇧`-click to add to the selection, arrow keys to nudge, `⌫` to delete |
| `E` | Eraser: removes whatever you drag over |
| `1`–`7` | Colour: red, amber, green, blue, violet, black, white. It also recolours the selection |
| `[` `]` | Thinner or thicker |
| `⇧` | Straight lines at 45° steps, squares and circles |
| `⌘Z` / `⇧⌘Z` | Undo and redo |
| `⌫` | Delete the selected mark, or the one under the pointer |
| `⌘⌫` | Clear the drawing (`⌘Z` brings it back) |
| `⌘C` | Copy the annotated screenshot |

## Point at elements

Arrows, boxes, ellipses and labels know what they point at. While you aim one, Scout outlines the button, field or other element under the pointer, the same way `⌥` does while you record:

- Drag an arrow onto an element and its tip lands on the element's edge.
- Click an element with the box or ellipse tool to outline it exactly.
- Click an element with the arrow tool to point at it.

The agent gets each element's role, name and position, plus its component and source file when the app uses the [web SDK](../integrations.md). This is the same information it gets for an `⌥`-click pin.

## Keep it on screen, clear it, or put it away

- `⌃⌥D` again keeps the drawing on screen and gives the mouse and keyboard back to your app. A small bar shows **Edit** (`⌃⌥D` draws on it again) and **Clear**. Hovering the drawing also shows an × at its corner. One click on either clears it, and the toast's **Undo** brings it back.
- `⇥` does the same as `⌃⌥D`.
- While drawing, the trash button or `⌘⌫` clears everything, and `⌘Z` restores it.
- `Esc` first finishes a label or clears the selection. Pressed again, it puts the drawing away without clearing it. The next `⌃⌥D` shows it again, even after Scout quits or crashes, with a **Clear** button in case you're done with it.

Cleared drawings are kept under `Canvas/Cleared` in Scout's folder, so nothing you drew is lost until you delete it there.

## Send

`↩` takes a screenshot of each display you drew on and opens the destination sheet, with its undo window, the same as a walkthrough ([Sending](sending.md)). The agent gets:

- the screenshot with your drawing on it, plus a close-up when the drawing covers a small part of the screen;
- every mark as data in `canvas.json`: its shape, colour, points and text, and the element it points at;
- your labels as the ask.

Scout puts the drawing away as it sends and clears it once it is delivered, keeping a copy under `Canvas/Sent`. If you close the sheet without sending, the drawing waits for you on the next `⌃⌥D`.

## While you record

During a recording, everything you draw becomes part of the walkthrough or task. Marks that point at elements count as pins, and the drawing shows in the clip. `↩` here means *Keep*: the drawing stays on screen while you keep talking and using the app. When the recording ends, Scout clears the drawing.

## Whiteboard

`⌃⌥⇧D` opens a blank board with the same tools. Hold `Space` and drag, or scroll, to move around; pinch or `⌘`-scroll to zoom. `↩` sends the sketch, cropped to what you drew. `Esc` closes the board and keeps the sketch for next time.

## Change the shortcuts

Settings → General → Canvas. Scout won't let you choose a shortcut that it already uses elsewhere.
