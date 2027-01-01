# Sail UI shakedown checklist

Open Sail normally (double-click `build/Sail.app`, or `open build/Sail.app`). Tick what works; note anything odd next to it (what you did, what you saw). Everything here was fixed or built but **can only be confirmed by hand**.

## Friends DMG (PLAN.md §67)
Do this in a **fresh macOS user account** (System Settings › Users & Groups › Add User), never your own: the DMG's Sail uses the same bundle id as yours.
- [ ] Copy `build/Sail-0.2.0.dmg` to the new account (AirDrop or a shared folder, so it gets quarantined like a download); it mounts and shows Sail, Applications and "First open.txt".
- [ ] Drag Sail to Applications, double-click: macOS blocks it; System Settings › Privacy & Security › Open Anyway opens it, as the guide says.
- [ ] Settings › Passwords has no Gmail section; Settings › Focus has no "Use Claude" row (unless that account has a Claude CLI).
- [ ] `open 'sail://new-tab'` in Terminal does nothing (macOS may say no app opens it).
- [ ] Save a password once: one keychain prompt; Always Allow. After installing a later version over it, macOS may ask once more (PLAN.md §72).
- [ ] The Help menu has no Report a Problem item (the published build has no address).
- [ ] About Sail shows the version and build number of the release.

## In-app updates (PLAN.md §72)
In a **fresh macOS user account** or on a friend's Mac, with a friends build that has the updater, and a newer one published.
- [ ] Your own Sail has no "Check for Updates…" in the Sail menu and no Updates section in Settings › General.
- [ ] Install the older one from the DMG with Open Anyway. Sail › Check for Updates… shows the new version and its notes.
- [ ] Install, then Install and Relaunch: Sail reopens as the new version (About Sail) with the same tabs. No Open Anyway.
- [ ] Open a saved password: macOS asks for the Keychain at most once; Always Allow.
- [ ] During a focus, Install and Relaunch waits, a message says so, and Sail relaunches when the focus ends.
- [ ] Close the browser window while the update window is open, then Install: the download still finishes.
- [ ] Settings › General › Updates: both toggles keep their state after a relaunch.

## Links from other apps (PLAN.md §69)
On your own Mac with Sail as the default browser, and again in the friends DMG's test account.
- [ ] Quit Sail. Click a link in another app (Messages, Notes, Mail): Sail opens with its browser window and the link as the selected tab. No History window.
- [ ] With Sail running, click two more links: each opens as a new tab in the browser window; History never appears, and no ⌘Y toggle is needed first.
- [ ] Sail minimized or behind another app: a link brings the browser window forward with the new tab.
- [ ] Close the browser window (red button) with History (⌘Y) or Settings (⌘,) still open. Click a link in another app: a browser window opens in front with the link as the selected tab. Only one browser window. History stays open.
- [ ] Same with a file from Finder (Open With › Sail) instead of a link: the browser window comes back with the file.
- [ ] Owner build only: `open 'sail://new-tab'` still opens a new tab.

## Onboarding (PLAN.md §68)
On another Mac, or a new macOS user account on this one (System Settings › Users & Groups), with Arc installed there for the first step if you can. Copy the build to /Applications and open it. Don't use the owner's account for the first checks: it must never show setup there.
- [ ] First launch: the browser window opens, then "Set Up Sail" beside it (not a sheet); the browser can be clicked and used while it's open.
- [ ] Step 1, Welcome: with Arc there, Import from Arc… opens the import preview and imports; without Arc, the note about File › Import from Arc.
- [ ] Step 2, Default Browser: the button brings macOS's confirmation; after Use "Sail", it says Sail is the default and a link clicked in Mail or Notes opens in Sail. Refusing says macOS kept the current browser.
- [ ] Step 3, Permissions: Allow Notifications… and Allow Location… each show macOS's prompt once and then the answer; Sail appears in System Settings › Notifications and › Location Services. A site (Gmail notifications, Google Maps location) still asks in Sail first.
- [ ] Step 4, Saved Passwords: Unlock the Password Vault… brings the Keychain prompt once; choose Always Allow; it says unlocked. Then save a password on a site and fill it on the next visit: no Keychain prompt either time, and none after quitting and reopening Sail.
- [ ] Step 5 with no Ollama: it offers Get Ollama… (opens ollama.com/download in a tab) and Check Again; Sail still works.
- [ ] Install Ollama and open it, then Settings › General › Run Setup Again… › step 5: it offers Download Nemotron 3.5 Bolt (about 7 GB). Start it: the bar and status move; Cancel stops it ("Download cancelled.").
- [ ] Download Again and let it finish: "Checking that it runs", then Ready: Sail uses Ollama. `ollama list` in Terminal shows nemotron-3.5-bolt:e4b-nvfp4.
- [ ] Skip on every step, Skip Setup and the close button each end it at once, and the browser carries on.
- [ ] Quit and reopen Sail (twice): no setup window. Settings › General › Run Setup Again… opens it again at step 1.
- [ ] Afterwards, through Ollama: open a Schoology or Drive PDF and the tab gets a sensible name; shift-hover a link and the preview shows bullets. Settings › General › Tab Names shows "Ollama: … ready".
- [ ] Quit Ollama: tab names fall back to the rules and previews show the page's facts, no error; Settings says Ollama isn't running.
- [ ] On the owner's Mac, with the Rapid-MLX gateway running: the build never shows setup by itself; Tab Names shows "Rapid-MLX: … ready" with Engine on Automatic, and names and previews still come from the gateway.

## Redesign: "Keys" in Still's colours (PLAN.md §66, branch only)
Open `~/Applications/Sail Redesign.app` next to the real Sail (it has its own empty state; sign-ins end when it quits). Check dark mode first, then System Settings › Appearance › Light.
- [ ] Both run at once; the Dock shows two icons; clicking a link in another app, and `open -g 'sail://space?number=1'`, still go to the real Sail.
- [ ] Sidebar: the selected tab stands up as a key (lit top edge in dark, white key in light); other rows are flat and get a faint key on hover; a pressed button sinks.
- [ ] The URL bar looks set into the sidebar; the lock, shield and copy-link buttons still work.
- [ ] No Space colour on the sidebar ground; the current Space's icon in the Space bar is in its colour on a raised key; switching Spaces (⌃1/⌃2, swipe) still slides.
- [ ] ⌘T: the command bar floats; the highlighted result is a raised key on a darker list; arrow keys and Return work; ⌘L opens it in place.
- [ ] Settings (⌘,): all seven tabs; section labels are small wide capitals; pickers are compact on the right; toggles take the Space's colour; Shortcuts shows keycaps and still records a new shortcut.
- [ ] Memory, History, Archive, Screen Time, Passwords windows: titles and big numbers in the wide font, readable in light and dark.
- [ ] Toasts ("Link copied"), the code pill, the save-password bar, the find bar (⌘F) and the Downloads list look like the rest (panels, no blur).
- [ ] Peek (shift-click a link) and the hover preview.
- [ ] Focus: Start a focus, the floating pill, a break, the resting page, the challenge; calm, no harsh red.
- [ ] The new Dock icon (flat off-white mainsail, grey jib, grey horizon bar, thin rim) reads at small size (Dock magnification off).
- [ ] System Settings › Accessibility › Display › Reduce motion on: nothing slides, things only fade.
- [ ] Each Space tints the sidebar and window faintly in its colour, fading when you switch; web pages stay neutral.
- [ ] Settings › General › Space tint: Off (neutral grey), Soft, Medium, Strong change it at once.
- [ ] Focus uses the School Space's colour in every Space: the sidebar card, the setup sheet, the floating pill, a break (a calmer shade), the resting page and the challenge; changing the School Space's colour changes Focus too.
- [ ] Settings › General › Colours: change Background, Keys, Fields, Lines, Text, Secondary text and Accent for dark and light; the window, sidebar and other windows follow right away; a hard-to-read text colour shows a warning; Reset Colours brings Sail's own back; it all survives a restart.

## sail:// control URLs (PLAN.md §65)
Run these in Terminal with Sail open and another app (Terminal) in front.
- [ ] `open -g 'sail://open?url=https://example.com'`: a new tab with example.com, and Sail comes to the front.
- [ ] `open -g 'sail://open?url=https://example.com&background=1'`: the tab opens, Terminal stays in front.
- [ ] `open -g 'sail://close-tab'`: the selected Today tab closes, Terminal stays in front. On a pinned tab: nothing.
- [ ] `open -g 'sail://close-tab'; open -g 'sail://close-tab'` in one line: only one tab closes.
- [ ] `open -g 'sail://reopen-tab'`: the tab comes back, Terminal stays in front.
- [ ] `open -g 'sail://space?number=2'` and `open -g 'sail://space?name=<a Space name in any case>'`: that Space, Sail in front.
- [ ] `open -g 'sail://tab?title=<words from a tab name>'` and `open -g 'sail://pinned?name=<a pinned tab>'`: that tab (a sleeping pinned tab wakes).
- [ ] `open -g 'sail://open?url=file:///etc/hosts'` and `open -g 'sail://nonsense'`: nothing happens.
- [ ] Play a video full screen in Sail, then `open -g 'sail://space?number=2'`: full screen ends, then Space 2 shows (the page isn't lost).
- [ ] With Sail minimized, `open -g 'sail://space?number=1'` brings the window back.
- [ ] Type `sail://close-tab` in Sail's own address bar (⌘L): nothing closes, no "Open in…" prompt.
- [ ] Quit Sail, then `open -g 'sail://open?url=https://example.com'`: Sail launches (behind) and opens it.

## Download to the clipboard (PLAN.md §64)
- [ ] Right-click a Schoology or Drive file link → Download to Clipboard (right under Download Linked File): a "Copied …" toast, nothing new in ~/Downloads, and the Downloads list doesn't pop open.
- [ ] ⌥-click a file link (a PDF that would open in the tab, a target=_blank one): the same, with no viewer; a target=_blank one may flash a tab that closes again. (The self-test can't send a real ⌥-click; this is the check that it works.)
- [ ] Paste it: in Finder a file appears; in Messages and Mail it attaches; a Schoology upload's clipboard offer shows it.
- [ ] A PDF copied this way pastes as the PDF in Notes or Preview (File › New from Clipboard); an image link pastes as the picture in Notes.
- [ ] A download with no link (Google Docs › File › Download › PDF): the Downloads list's clipboard button on its row while it runs puts it on the clipboard, not in Downloads.
- [ ] Same button on a finished row, after the download sorter has already filed it: the file leaves its filed folder and is on the clipboard ("On the clipboard" under its name).
- [ ] Right-click a blob: link (a page's "export" link made by a script, e.g. a CSV export) → Download to Clipboard works too (it runs WebKit's own Download Linked File).
- [ ] A failed one (Wi-Fi off half-way) says "Couldn't copy …" and leaves the clipboard as it was.
- [ ] ⌥-click on an ordinary page link just opens the page, as a plain click does: nothing on the clipboard, no toast.

## Round 6: since November (PLAN.md §42–52)
- [ ] Focus: Start Focus (sidebar card or ⌘T "focus") with a task and minutes; resting sites show the resting page; a planned break opens them; the summary shows where the time went.
- [ ] Closing Start Focus never freezes clicks: open it, type a task, set the time and break, press Esc; tabs and sidebar buttons respond straight away. Repeat a few times, and once closing by a click outside the card.
- [ ] Screen Time (Window › Screen Time): today's time by site and Space looks right.
- [ ] Uploads: a page's file button first offers the clipboard and the newest files (1–3), and Return opens Finder.
- [ ] Downloads: a file shows as "name.crdownload" until done; Reddit and other pages no longer save files when you open them; a Schoology assignment PDF opens in the tab (no new copy in Downloads).
- [ ] Classes: during a class its sites show below Pinned and switch at the bell; between classes the "Next:" row; the Classes › drawer lists the other classes' sites; Edit Space › Classes… edits periods and sites. A new Space has no periods; Add Period and Add Break make them, and their names, days and times can be changed.
- [ ] Local files: dragging a PDF from Finder onto the sidebar opens it as a tab; Finder › Open With › Sail works.
- [ ] PDF: ⌥⌘G goes to a page; the viewer's download button saves the PDF; ⌘+ / ⌘− zoom a local PDF.
- [ ] YouTube full screen: in and out several times; switching tabs, ⌘W or Esc during full screen never leaves a gray page.

## Round 5: since the audit
- [ ] Passwords: Settings → Passwords shows no "old format" bar (all moved). A login page fills by itself (pill "Auto-filled"); with two accounts, clicking the field shows the account menu.
- [ ] Verification codes: with Full Disk Access on, focusing a code field shows a pill with the code from Messages/Mail; Fill and Copy work; it disappears after a minute, on a new page, or with Esc.
- [ ] Downloads: right-click an image → Download Image saves it; the Downloads button is always in the sidebar and remembers recent files after relaunch.
- [ ] Split view: ⇧⌘D, switch Space, click a tab there → both side by side (the borrowed tab shows its Space icon). Pane buttons appear only in a pane's top-right corner.
- [ ] Picture in picture: switching tab, Space or app floats a video with sound; Amazon's muted ads don't. PiP's "back to tab" returns to the tab with no empty second window.
- [ ] Full-screen YouTube stays full screen; Esc once stays with the page, twice leaves Sail's full screen.
- [ ] Closing a tab goes back to the tab you were last on.
- [ ] Offline or a mistyped site shows an error page with Try Again. "localhost:3000" and "192.168.1.1" open; "yt lofi" searches YouTube.
- [ ] mailto: / Zoom links ask "Open in …?"; right-click → Inspect Element works.
- [ ] ⌘P prints; File → Export as PDF saves a readable PDF.
- [ ] View → Toggle Dark Mode; Settings → Appearance for Sail and websites. No white flash when opening pages.
- [ ] Settings shows "Sail is your default browser".

## Round 4: basics after the Arc audit
- [ ] Upload a file on a site (Gmail attachment, Classroom, a form): a file picker opens.
- [ ] A site's "Are you sure?" / alert pop-ups appear as sheets, and OK/Cancel work.
- [ ] A video call site (Meet, Zoom web): Sail asks "Allow … to use your camera/microphone?", then macOS asks once.
- [ ] ⌘-click a link: it appears below the current tab without switching; middle-click does the same; ⌘⇧-click switches to it.
- [ ] Hover a link: its address shows at the bottom-left of the page.
- [ ] ⌘Y opens History; search, click to open, right-click → Remove, Clear History.
- [ ] ⌘T: type the start of a site you've visited ("yout"): it's the top row; Enter opens it, Tab fills it in.
- [ ] Drag the sidebar's right edge to resize it; the width stays after relaunch.
- [ ] ⇧⌘C shows "Link copied".
- [ ] ⇧⌘T after closing a tab, and after Clear, brings tabs back.
- [ ] Double-click empty space at the top of the window: it fills the screen; again restores it.
- [ ] A site asking for a username/password in a system dialog (some school/router pages) shows a sign-in sheet.

## Round 3: Phase 3 (new)
- [ ] ⌘, opens Settings. Changing the sleep delay, archive time or search engine sticks after relaunch.
- [ ] Settings → turn ad blocking off and on; a site turned off from the shield shows in the list, "Block Again" removes it.
- [ ] Settings → Profiles: rename one, New Profile, Delete (only possible when no Space uses it).
- [ ] Play music/video in a tab, switch to another tab: a row appears at the bottom of the sidebar; pause/play and mute work; clicking the row goes to that tab.
- [ ] Drag a tab from the sidebar onto the left or right edge of the page: a "Split" zone appears; dropping opens it on that side.
- [ ] Drag a tab onto a split group in the sidebar ("Add to split").
- [ ] Drag a folder up/down in Pinned to reorder it.
- [ ] Create 6+ Spaces: the Space bar scrolls sideways; + stays visible.
- [ ] Switching Spaces slides the tab list; ⌘T fades in; tabs animate when added/closed. Nothing feels slow.
- [ ] The new app icon shows in the Dock (after reinstalling to /Applications).

## Round 2: your first-pass reports (please re-check)
- [ ] ⌘T: arrow down to a row, press Enter: it opens **that** row.
- [ ] ⌘T, ⌘L, ⌘F and renaming: the text box always takes your typing.
- [ ] Hovering the gap between split panes shows the resize cursor; dragging resizes.
- [ ] Close a split pane (⌘W), or "Remove from Split View": the remaining pane stays visible (not blank).
- [ ] A tab playing sound shows a speaker; click it to mute (slashed speaker), click again to unmute. A muted tab stays muted when it goes to another page.
- [ ] YouTube: play a video, then hover its tab → picture-in-picture button. Also switch to another tab while it plays: it should float in picture-in-picture automatically, and go back into the page when you return. (Fixed in round 3: WebKit had picture-in-picture switched off.)
- [ ] YouTube fullscreen button works (it didn't before).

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
- [ ] Drag the gaps between panes to resize them. Hover a pane → layout button cycles side by side → stacked (→ 2×2 grid with 4 panes).
- [ ] Sidebar mirrors the layout: side by side = the tabs next to each other in one row; stacked = boxed list; grid = two rows of two.
- [ ] Drag a tab onto another sidebar tab: "Side by side" / "Stacked" targets appear on it; dropping on one makes that split. Dropping on the rest of the row still reorders.
- [ ] Drag a tab onto "Add to split" under a split group: it joins, keeping the layout (max 4).
- [ ] Drag a tab onto the page: left/right edge → side by side, top/bottom edge → stacked. With a split shown, only its layout's edges appear.
- [ ] Click a pane: it gets the colored outline and ⌘L/⌘W act on it.
- [ ] ⌘W on a pane: another pane of the split stays in focus.
- [ ] ⌘D (pin) on a pane: the split stays together.

## Other windows and basics
- [ ] Docs, Sheets, Slides tabs each show their own icon (after visiting each once).
- [ ] Google Assignments (and other embeds) inside Schoology load and you're signed in.
- [ ] FRCDesignApp inside an Onshape document signs in (no "Failed to Authenticate in Safari").
- [ ] A "Sign in with Google" popup signs you in and closes back to the page.
- [ ] In the Archive window, ⌘W closes the Archive window (not a browser tab). Same for the Space editor.
- [ ] ⌘F, type, ⌘G / ⇧⌘G; switching tabs closes the find bar; ⌘F again refocuses it.
- [ ] ⌘+ / ⌘− / ⌘0 zoom; the zoom is remembered next time you visit that site.
- [ ] Download a file: it goes to Downloads and the ↓ button at the bottom of the sidebar shows progress.
- [ ] Shield in the URL bar → "Turn Off Blocking for…" reloads the page with ads allowed; turn it back on.

## Real-world sites
- [ ] Sign in to Google / a school site; sign-in pop-up windows open as tabs and still complete.
- [ ] Video plays (YouTube); a tab playing audio isn't put to sleep while in the background.
- [ ] Dark and light mode both look right (System Settings → Appearance).

## Focus beyond Sail (§70)
- [ ] Settings › Focus › Other Apps: "Gate other apps" is on and the time bank is 15 %. Paste the OpenAI key and press Save: it shows "Saved in the Keychain" and the field empties.
- [ ] Start a 25-minute focus, then ⌘-Tab to Messages or Discord. It hides, and Sail comes forward with "… is resting", a 5-second ring and the bank at 2:00. After 5 s the app opens.
- [ ] Stay in it past the bank: it hides again, and the card asks why you need it.
- [ ] Type a vague reason ("just checking"): the agent says no and quotes its reason. Type a specific one: it opens for a few minutes, with a toast.
- [ ] After a no, "Take the challenge…" opens the challenge titled "Before you open …". Finishing it opens the app for 5 minutes.
- [ ] ⌘-Tab to Safari or Chrome: "Safari stays closed", with only Back and the challenge.
- [ ] Xcode, Finder, Terminal and Notes open with no gate. A game (Steam) drains the bank at 2×.
- [ ] Open an app in full screen on its own Space, then switch to it during a focus: it hides and you land in Sail.
- [ ] During a planned break nothing is gated. When the break ends, the app in front is gated.
- [ ] Quit Sail (⌘Q) during a focus: it reopens within a couple of seconds. Quit again twice more: the third reopening is the last one within 5 minutes.
- [ ] End the focus, then quit Sail: it stays closed. `pgrep SailWatch` shows nothing.
- [ ] Log out or restart during a focus: nothing reopens Sail mid-logout, and the restart isn't held up.
- [ ] The focus summary card shows "Other apps: … from the bank · N asks, N yes · N appeals".
- [ ] Turn off Wi-Fi and press Ask: "That's not a yes" appears, and only the challenge remains.
- [ ] Safari refused, press Back, then click Safari in the Dock (several times): it's hidden again within a second, every time.
- [ ] In Discord with bank time, the floating timer shows an hourglass and "Bank · Discord" counting down (amber under 30 s). On an agent or appeal pass it shows "Discord pass".
- [ ] The sidebar card shows "Bank m:ss" with a bar filling as you focus.
- [ ] With no focus running, Settings › Focus › Other Apps › Add App… opens /Applications. Pick a couple of apps (a work app like Xcode too): they're listed, the work app as Soft. The minus button removes one. Start a focus: the added apps are gated as set.
- [ ] During a focus, Settings › Focus › Other Apps says "Locked until this focus ends" and its menus are greyed out.

## Performance fixes (audit 2026-12-03, PLAN.md §71)
- [ ] Open a login page more than 30 s after the tab opened (or click Sign In on a page you have read for a while): the password offer still appears when you click the field.
- [ ] Open a login page in a background tab, wait a minute, then bring it forward: the password offer still appears.
- [ ] A site that sends a code (bank, school sign-in): the one-time-code offer still appears when you click the code field.
- [ ] Full-screen YouTube video plays normally for a few minutes (diagnostics are now off). Help › Mark Full-Screen Problem does not crash and turns the log on; Show Full-Screen Log opens Finder.
- [ ] Move the pointer up and down the sidebar: the hover highlight follows the row under the pointer, also on the New Tab row and in a split row. No row stays highlighted.
- [ ] During a focus, the sidebar card and the floating pill count down every second.
- [ ] Download a large file: the progress bar moves smoothly and the item shows done at the end.
- [ ] Favicons still show in the sidebar, the command bar and History. A site you have never opened gets its icon after the page loads.
- [ ] Quit and reopen Sail: tabs come back with their back/forward history (press Back in a tab that had history). state.json is now small; tab histories are in the TabHistory folder.
- [ ] A page that keeps loading (a slow or stuck site): the sidebar spinner turns into a still hourglass after 10 s. A normal load still shows the spinner. When the page finishes, its icon comes back.
- [ ] YouTube: a video page opened from the home page still skips/mutes ads as before (signed out).

## Dark website loads

- [ ] With View → Prevent White Flashes on, compare Instagram and Reddit in new tabs, follow a link, reload, and use Back and Forward. Compare the same pages with it off.
- [ ] Check that a light page becomes visible promptly, with no stuck blank tab. In a new tab, stop a slow load after 2 seconds, then navigate again. Try a failed request and two quick navigations.
- [ ] Try waking a tab and switching panes in a split. Check typing and clicking after each load. Repeat with Reduce Motion on and with Websites set to Light. Check a PDF, a background tab and swipe Back. History navigation keeps WebKit’s own transition. A page that has to reload from the network can still flash.

## Not built yet (known)
- See AUDIT.md "Remaining".
