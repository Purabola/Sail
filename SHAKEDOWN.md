# Sail UI shakedown checklist

Open Sail normally (double-click `build/Sail.app`, or `open build/Sail.app`). Tick what works; note anything odd next to it (what you did, what you saw). Everything here was fixed or built but **can only be confirmed by hand**.

## Sidebar and tabs
- [ ] Drag a Today tab into Pinned, into a folder, and back to Today. The blue line shows where it lands.
- [ ] Double-click a tab to rename it. Enter saves, Escape cancels, clicking elsewhere saves.
- [ ] Right-click → New Folder: the name field starts as "New Folder" (not leftover text).
- [ ] Double-click a folder renames it without collapsing/expanding it; single click collapses/expands.
- [ ] A pinned tab you navigate away from shows the ↩ button; it goes back to the pinned page.
- [ ] Clear (above Today): tabs move to the Archive (⌥⌘A); click one there to reopen it.
- [ ] ⌘1–⌘9, ⌥⌘↑/↓ switch tabs; **then press Space or the arrow keys: the page scrolls** (it should have keyboard focus).

## Hidden sidebar (⌘S)
- [ ] With the sidebar hidden, the red/yellow/green window buttons are hidden too.
- [ ] Move the mouse to the left edge: the sidebar slides in. It stays while you right-click a tab or rename, and slides away shortly after you leave it.

## Spaces
- [ ] Two-finger swipe left/right **on the sidebar** switches Spaces; scrolling the tab list up/down never does.
- [ ] Horizontal scrolling **on pages** (carousels, maps) and back/forward swipes in pages still work.
- [ ] ⌃1–⌃9 switch Spaces. (If macOS's "Switch to Desktop N" shortcuts are on, they may clash.)
- [ ] Right-click a Space icon → Delete Space… asks for confirmation first.

## Command bar
- [ ] ⌘T: type, use ↑/↓ and Enter. Nudging the mouse while typing doesn't change which row Enter opens.
- [ ] ⌘L opens it at the sidebar's URL bar with the current address.
- [ ] Escape and clicking outside close it.

## Split view
- [ ] ⇧⌘D opens a page next to the current one; repeat up to 4 panes. Only tabs that can be added are listed.
- [ ] Drag the gaps between panes to resize them; with 4 panes, switch columns ↔ 2×2 grid (hover a pane → button).
- [ ] Click a pane: it gets the colored outline and ⌘L/⌘W act on it.
- [ ] ⌘W on a pane: another pane of the split stays in focus.
- [ ] ⌘D (pin) on a pane: the split stays together.

## Other windows and basics
- [ ] In the Archive window, ⌘W closes the Archive window (not a browser tab). Same for the Space editor.
- [ ] ⌘F, type, ⌘G / ⇧⌘G; switching tabs closes the find bar; ⌘F again refocuses it.
- [ ] ⌘+ / ⌘− / ⌘0 zoom; the zoom is remembered next time you visit that site.
- [ ] Download a file: it goes to Downloads and the ↓ button at the bottom of the sidebar shows progress.
- [ ] Shield in the URL bar → "Turn Off Blocking for…" reloads the page with ads allowed; turn it back on.

## Real-world sites
- [ ] Sign in to Google / a school site; sign-in pop-up windows open as tabs and still complete.
- [ ] Video plays (YouTube); a tab playing audio isn't put to sleep while in the background.
- [ ] Dark and light mode both look right (System Settings → Appearance).

## Not built yet (known)
- Dragging a tab onto the page edge to start a split, and dropping a tab into a split from the sidebar.
- Reordering folders.
