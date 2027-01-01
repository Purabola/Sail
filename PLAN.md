# Sail — Plan

**Motto: Radical Simplicity.** Everything you use daily in Arc, nothing you don't, and the smallest memory footprint WebKit allows.

Status (2026-11-10): **v1 done and the daily browser.** Everything through section 52 is on `main`. See "Current status" (section 40) for what works, what's left, and how to test.

---

## 1. Rules that keep scope in check

1. **A feature ships only if it's on the In list below.** New ideas go to "Later / maybe" at the bottom and wait until v1 ships.
2. **Every feature states its memory cost.** Anything that adds a resident process, a background timer, or a web view that isn't a visible tab needs a written reason.
3. **The memory budget is a test, not a hope.** A benchmark script (Phase 0) runs a fixed set of sites and fails if Sail goes over budget. Run it before merging each feature.
4. **No services.** No account, sync, telemetry, auto-updater daemon, or always-on background work.
5. **One way to do each thing.** One command bar, not a separate URL bar, search page and tab switcher.

## 2. Memory architecture (the core of the project)

| Cost | Typical size | Sail's approach |
|---|---|---|
| Each live tab's page process (WebContent) | 50–400 MB | **Only visible and recently used tabs are live** (see Tab lifecycle) |
| Tabs restored at launch | Same as above, × every tab | **Lazy restore**: nothing loads until you click it |
| Ads, trackers, and the iframes/scripts they pull in | Often 30–50% of a page's memory and CPU | **Built-in content blocker** (section 2b) |
| Extensions | 20–100 MB each (background page) | One-offs only, added when a specific need comes up (section 2c) |
| The app itself (UI) | Budget ≤ 100 MB, release build (Arc's main process alone: ~1 GB) | Plain SwiftUI/AppKit, flat colors (no blur), lazy lists, favicon cache only |
| Networking / GPU processes | Shared by all tabs | Nothing to do; WebKit already shares them |

### 2a. Tab lifecycle

```
 Live ──(not viewed for 30 min, or memory pressure)──▶ Asleep ──(Today tab unopened for 12 h)──▶ Archived
  ▲                                                     │
  └──────────────────────(clicked)──────────────────────┘
```

- **Live**: has a WKWebView and a page process.
- **Asleep**: web view destroyed, page process freed. Sail keeps URL, title, favicon and `interactionState` (WebKit's saved back/forward history and scroll position), a few KB. Clicking recreates the web view and restores state. Looks identical in the sidebar.
  - Never put to sleep: visible tab(s), tabs playing audio/video, tabs in a visible split.
  - macOS memory-pressure warnings put every non-visible tab to sleep immediately.
  - Sleep delay: 30 min default, adjustable in Settings.
- **Archived**: removed from the sidebar, kept in a searchable Archive for 30 days.
- **On launch**: every tab starts Asleep except the one you were looking at.

### 2b. Content blocker: how deep to go

Blocking is almost always a net win, because an ad costs far more than the check that stops it. Checking a request against a compiled rule list takes microseconds. A typical ad slot costs hundreds of KB to several MB of JavaScript, more network requests, and often an iframe, which in WebKit can mean another page process. Blocking only stops paying off when the blocker's **own per-page overhead** exceeds the bloat it removes, and that overhead depends on the kind of rule:

| Level | What it does | Sail's cost | Value | Decision |
|---|---|---|---|---|
| 1. Network blocking | Stops ad/tracker requests (EasyList, EasyPrivacy) | Near zero per page. Rules are compiled once into a file WebKit loads read-only and shares between tabs. | Biggest win: most of the ad bytes and scripts | **v1** |
| 2a. Site-specific element hiding | Hides leftover ad boxes on specific sites (`css-display-none` with `if-domain`) | Tiny: only applies on matching sites | Cleaner pages | **v1** |
| 2b. Generic element hiding | Hides ad-like elements on *every* site | A large stylesheet added to every page, a few MB and some layout work each time | Small extra gain, paid on every page, including clean ones | **Off by default**; measure before enabling |
| 3. Scriptlets | Small scripts that defuse ad code inside the page (what beats YouTube ads) | Small per matching page, but high upkeep: sites change these weekly | Needed for YouTube/Twitch-style ads | **Later**, as a one-off for named sites |
| 4. Redirects to stand-in scripts | Replaces scripts that sites depend on, like uBO's Google stubs | Not supported by Apple's public content-blocker format | Prevents breakage | **No**. Breaking sites go on a per-site allow-list instead |

Rules of operation:
- Compile once, keep the compiled file, recompile only when the downloaded lists actually change (checked weekly, in the background, once).
- Safari caps each content blocker at about 150k rules, so lists may need splitting into several rule lists. To verify in Phase 2.
- The benchmark measures each level on ad-heavy sites (news, recipes) and clean ones (docs, GitHub). A level ships only if it lowers total memory on ad-heavy sites without noticeably raising it on clean ones.

### 2c. Extensions: one-offs, but keep the tiny loader

Apple's extension controller costs essentially nothing with zero extensions loaded. The memory goes to each extension's background page and the scripts it injects. So:
- **Keep the existing minimal loader** (~250 lines from the proof of concept). Any one-off extension, such as a password manager, needs that same plumbing anyway.
- **No extension store, manager page or browsing UI.** Installing means dropping a folder in and adding it to a short list in code.
- **Native first:** if a need is simple, build it into Sail instead of adding an extension.
- uBO Lite is removed in favor of the built-in blocker (it recompiles 122 MB of rules on every launch).

## 3. Feature plan

Effort: **S** ≈ 1–2 sessions, **M** ≈ 3–5, **L** ≈ 6+.

### Phase 0: Foundation (nothing user-visible)

| # | Item | Implementation | Effort |
|---|---|---|---|
| 0.1 | Real `.app` bundle | Script: release build, `Info.plist` (bundle ID, http/https handlers), icon, ad-hoc signing (no developer account). | S |
| 0.2 | Data model + saving | `Codable` records (`Model/Records.swift`) for profiles, Spaces, pinned tree with folders, tabs, settings. One file, `~/Library/Application Support/Sail/state.json`, saved a second after changes and on quit. No database. | M |
| 0.3 | Tab lifecycle | `TabRuntime` owns the optional WKWebView; `Hibernator` handles sleep timers and memory pressure (`DispatchSource.makeMemoryPressureSource`). Lazy restore. | M |
| 0.4 | Memory benchmark | `scripts/bench.sh`: release app on 10 fixed sites, awake vs asleep, measures `phys_footprint` (the number Activity Monitor shows; not `ps` RSS, which counts memory WebKit has already freed), fails over budget. | S |
| 0.5 | Search engine setting | `SearchEngine { name, searchURL, suggestURL }`. Google now; Kagi is one more entry later. Kagi login lives in the profile's cookies like any site. | S |

### Phase 1: The Arc core

| # | Feature | Implementation | Effort |
|---|---|---|---|
| 1.1 | **Vertical tab bar** (Arc layout) | Top to bottom: window buttons + sidebar toggle + back/forward/reload; URL bar (domain, site-menu button, copy-link button); Pinned section (with folders); divider with "Clear"; "+ New Tab"; Today tabs; bottom bar with Space icons, "+" new Space, Archive/Downloads. Drag to reorder and move between sections. ⌘S hides the sidebar; hovering at the left edge reveals it as an overlay. Flat Space-color tint. | M |
| 1.2 | **Floating command bar** (Arc's look and positions) | ⌘T: centered floating panel over the page. ⌘L: same panel at the sidebar URL bar, prefilled. Results: open tabs, pinned tabs, history, search suggestions (Google), and a few commands ("Copy URL", "New Space", "Toggle blocking"). Arrow keys + Enter. Never a new-tab page. | M |
| 1.3 | **Pinned tabs** | Per Space, saved. Each remembers its home URL; if you navigate away, a "back to pinned URL" button appears. Closing a pinned tab only puts it to sleep. | S |
| 1.4 | **Folders** | In the Pinned section: create, rename, collapse, drag tabs in/out. Top level only (no folders inside folders). | S |
| 1.5 | **Rename tabs** | Double-click or right-click → Rename on any tab or folder. Stores `customTitle`; falls back to the page title. | S |
| 1.6 | **Spaces** | Name, emoji/icon, color. Switch via bottom-bar icons, ⌃1–9, or two-finger swipe on the sidebar. Each Space has its own Pinned + Today tabs and its own archive time. | M |
| 1.7 | **Profiles** | Profile = separate cookies, logins, history and site data (`WKWebsiteDataStore(forIdentifier:)`). Each Space belongs to one Profile; several Spaces can share one (Arc model). | S |
| 1.8 | **Keyboard shortcuts** | ⌘T, ⌘L, ⌘W, ⇧⌘T (reopen closed), ⌘1–9 tabs, ⌃1–9 Spaces, ⌘S, ⇧⌘C (copy URL), ⌘[ / ⌘], ⌘D (pin/unpin), ⇧⌘D (split). | S |

### Phase 2: Daily driver

| # | Feature | Implementation | Effort |
|---|---|---|---|
| 2.1 | **Auto-archive** | Today tabs unopened for the archive time (default **12 h**; options 12 h / 24 h / 7 days / 30 days / never, per Space in Settings) move to Archive. Checked on launch and hourly via one timer. Archive window: searchable list, click to restore. | S |
| 2.2 | **Split view, up to 4** | Select tabs + ⇧⌘D, or drag a tab onto the page edge. Layouts: 2 side by side; 3 in columns; 4 in columns or a 2×2 grid (toggle). Resizable dividers. Shows as one grouped item in the sidebar. Every pane in a visible split stays Live, so 4 panes cost 4 live tabs. | M |
| 2.3 | **Built-in content blocker** | Levels 1 + 2a from section 2b. Shield icon in the URL bar: blocked count + "disable on this site". | M |
| 2.4 | **Basics** | Find in page (⌘F), per-site zoom, downloads (WebKit download API + small list), history per profile (used by the command bar), reopen closed tab, print. | M |
| 2.5 | **Default browser + link handling** | Links from other apps open in the current Space's Today section. | S |

### Phase 2.9: UI shakedown (hands-on testing)

A dedicated pass where Alex uses Sail daily and we fix what feels wrong. Checklist:
- Gestures: two-finger swipe between Spaces, back/forward swipe in pages, hover reveal of the hidden sidebar, split-view dividers.
- Mouse: drag and drop (Pinned ↔ Today ↔ folders, into split groups), double-click rename, right-click menus, pane focus by click.
- Keyboard: every shortcut in the menus, command bar arrow keys and Escape, find bar.
- Glitches: animations, focus rings, flicker when switching tabs/Spaces, sleeping-tab wake time, window resizing, dark mode.
- Real sites: logins (Google, school sites), video, file downloads, pop-up sign-ins (OAuth windows).
Each issue becomes a small fix, re-checked with the self-test and benchmark.

### Phase 3: Finish

| # | Feature | Implementation | Effort |
|---|---|---|---|
| 3.1 | Settings window | One page: search engine, archive time per Space, sleep delay, blocker on/off + allow-list, profiles. | S |
| 3.2 | Media controls | When a background tab plays audio, a play/pause row appears at the bottom of the sidebar. | S |
| 3.3 | Polish | Space-switch slide, sidebar hover-reveal, command bar spring. Checked against the budget. | S |

**Rough total:** Phase 0 ≈ 1 week, Phase 1 ≈ 2–3 weeks, Phase 2 ≈ 2 weeks, Phase 3 ≈ 1 week (part-time). One session at a time; the pieces share the same model files.

### Phase 4: Import from Arc (one-off, at the end)

A one-time import so switching is painless. Read-only: never modifies Arc's files.
- Source: `~/Library/Application Support/Arc/StorableSidebar.json` (Spaces, their pinned and unpinned containers, folders, Top Apps) and the dated `StorableArchive.*.json` files.
- Maps to Sail: each Arc Space → a Sail Space (name, emoji, color); pinned items → Pinned (nested Arc folders flattened to one level); unpinned tabs → Today; Top Apps (favorites, which Sail doesn't have) → the top of Pinned; Arc profiles → Sail profiles; optionally recent archive entries → Archive.
- Not importable: logins and cookies (Arc encrypts them with its own keychain key; you'd sign in again), passwords (export from Arc/Passwords and use the Passwords app), extensions, Boosts, Easels.
- UI: a single "Import from Arc…" menu item showing a preview (Spaces and tab counts) before importing. Effort: S–M.

## 4. Explicitly out (not in v1, no debate)

(Peek and the shift-hover preview, which is Arc Max's "5-second previews", are now in: the owner asked for both on 2026-11-13, a deliberate change. See section 60.)

Easels, Arc Max / any AI, auto tab tidying, Peek, Boosts, Notes, Live Folders, Library/media gallery, sync / accounts, Air Traffic Control, calendar previews, mobile app, extension store/manager, **Favorites grid**, **Little Arc**, theming beyond one flat color per Space, multiple windows.

## 5. Later / maybe (only after v1 ships)

Kagi as a second search engine, scriptlet blocking for specific sites (YouTube), tab snapshots while asleep, import from Arc/Chrome, Picture-in-Picture automation.

(2026-11-10: all built except tab snapshots while asleep. Kagi: §19; YouTube scriptlets: §41; Arc import: Phase 4; PiP automation: §34/§39. Chrome import isn't built.)

## 6. Known risks

- **No developer account:** ad-hoc signed builds work on this Mac. Family/friends must allow the app once in System Settings → Privacy & Security, and updates are manual. Passkeys and Passwords-app AutoFill inside a third-party browser may require Apple-issued entitlements; test early in Phase 0.
- **iCloud:** `~/Documents` is synced by iCloud. Build output (hundreds of MB, rewritten every build) and `.git` don't belong in a synced folder.

## 7. Decisions log

| Date | Question | Decision |
|---|---|---|
| 2026-10-18 | Spaces belong to Profiles (Arc model)? | Yes |
| 2026-10-18 | Favorites grid | Removed |
| 2026-10-18 | Auto-archive default | 12 h, adjustable in Settings |
| 2026-10-18 | Sleep timer | 30 min + immediately under memory pressure |
| 2026-10-18 | Ad blocking | Built-in, levels 1 + 2a; uBO Lite removed |
| 2026-10-18 | Extensions | One-offs via the minimal loader; no manager UI |
| 2026-10-18 | Folders / Little Arc | Folders in v1 / Little Arc out |
| 2026-10-18 | Search | Google now, switchable engine model from the start; Kagi later |
| 2026-10-18 | Split view | Up to 4, columns or 2×2 grid |
| 2026-10-18 | Sidebar look | Flat tint, no blur |
| 2026-10-18 | Distribution | Personal (maybe family); no developer account |
| 2026-10-18 | Git | Yes |
| 2026-10-18 | App memory budget | Raised 60 → 100 MB for Sail's own process (Arc's main process measured ~1 GB); 10-site total stays ≤ 700 MB |
| 2026-10-18 | Window restoration | Off: Sail restores its own state; macOS's restore snapshot cost ~17 MB |
| 2026-10-18 | Import from Arc | One-off importer at the end (Phase 4) |
| 2026-10-18 | Picture-in-picture | Turn on WebKit's internal PiP preference (as Safari does); personal app, so the private-API risk is acceptable |

## 8. Phase 0 results

How to use:
- `scripts/bundle.sh` builds `build/Sail.app` (release, ad-hoc signed); `--install` copies it to /Applications.
- `scripts/bench.sh` runs the memory benchmark. Run before merging any feature.
- `SAIL_STATE_DIR=$(mktemp -d) SAIL_SELFTEST=1 build/Sail.app/Contents/MacOS/Sail` runs the sleep/wake/save self-test (14 checks).

Code layout: `Model/` (saved records, settings, store), `Browser/` (Tab, Space/Profile, Browser, Hibernator), `UI/`, `Extensions/` (minimal loader), `Dev/` (benchmark and test hooks), `App/`.

Benchmark baseline (2026-10-18, 10 sites, release build):

| | Sail app | Page processes | GPU + networking | Total |
|---|---|---|---|---|
| All 10 tabs awake | 64 MB | 1,663 MB (11) | 164 MB | **1,891 MB** |
| Background tabs asleep (1 awake) | 48 MB | 483 MB (4) | 87 MB | **618 MB** |

Sleep saves ~1.3 GB (67%) with 10 tabs. With only 1 tab awake, 4 page processes remained (285, 153, 30, 15 MB). Later verified (Phase 2): WebKit keeps a slept tab's page process for ~10–20 s, then ends it; the benchmark now measures after that (see section 10).

Sleep rules: a background tab stays awake if the camera/mic is in use or a video/audio element is playing with sound. Muted autoplay (ads, previews) doesn't count. Limitation: sound from a player embedded in another site's frame isn't detected.

**One-time setup: stable signing (stops repeated keychain prompts).** macOS ties keychain "Always Allow" answers to the app's signing identity. Ad-hoc signatures change with every build, so approvals don't stick. Fix, no developer account needed:
1. Run `scripts/make-signing-cert.sh`. It creates a self-signed certificate named `Sail Local Signing` (code signing only, valid 10 years) and adds it to your login keychain. macOS may ask for your login password once.
2. Rebuild with `scripts/bundle.sh`; it picks the certificate up automatically.
3. Open Sail and answer the next keychain prompt with **Always Allow**. Later builds keep the same identity, so it shouldn't ask again.
(macOS 27's Keychain Access no longer has the Certificate Assistant menu, so this is done with a script.)

Notes:
- Extensions now load from `~/Library/Application Support/Sail/Extensions` (none by default). The project's `Extensions/uBOLite` copy is no longer used and can be deleted (still on disk 2026-11-10, untracked, 43 MB).
- The packaged app stores website data under `~/Library/WebKit/io.github.purabola.sail`, so logins from the proof of concept (`~/Library/WebKit/Sail`) don't carry over.

## 9. Phase 1 results

Built: Arc sidebar layout (top bar, URL bar with copy-link, Pinned with folders, Today divider with Clear, New Tab, Today, Space bar), drag and drop between Pinned / folders / Today, inline rename (double-click), "back to pinned page" button, real site icons (cached as 32 px PNGs), floating ⌘T / ⌘L command bar (search, open tabs in any Space, Google suggestions, named commands, arrow keys), Space editor (name, emoji, color, profile), new/delete/reorder Spaces, profiles, two-finger swipe on the sidebar to switch Spaces, hidden-sidebar hover reveal, and Arc's shortcuts (⌘T ⌘L ⌘W ⇧⌘T ⌘1–9 ⌃1–9 ⌘S ⇧⌘C ⌘D ⌘[ ⌘] ⌘R).

Verified: self-test 27/27 (adds moving, folders, renaming, pinned-page return, Clear + reopen, Spaces, profiles, saving folders and names); screenshots of the sidebar and command bar via `SAIL_DEMO=1` (or `SAIL_DEMO=<text>` to open ⌘T with text).

Benchmark (2026-10-18): Sail app 51 MB, asleep total 670 MB (budget 700), all-awake 2,640 MB. The awake number moved a lot from Phase 0 (1,891 MB) because the live sites themselves changed; the sleeping total is close to budget and worth watching.

Not verified by automation (needs a person): drag and drop with the mouse, double-click rename, two-finger swipe, hover reveal, keyboard shortcuts.

Decisions made while building:
- "Clear" closes Today tabs (reopen with ⇧⌘T) until the Archive exists in Phase 2.
- Closing a pinned tab unloads it (minus icon) instead of removing it, as in Arc.
- Search suggestions use a cookie-less connection, so they aren't tied to your Google login.

## 10. Phase 2 results

Built: auto-archive (per-Space time, default 12 h) with a searchable Archive window (⌥⌘A, 30 days, `archive.json`); "Clear" archives; split view (2–4 panes, columns or 2×2 grid, ⇧⌘D, grouped in the sidebar, panes never sleep while shown); find in page (⌘F/⌘G), per-site zoom (⌘+/⌘−/⌘0), downloads to ~/Downloads with a progress list, history per profile (in ⌘T), print (⌘P); default-browser support (links from other apps open as a Today tab in the existing window); built-in ad and tracker blocker with a per-site off switch (shield in the URL bar).

Ad blocker (built by a parallel agent, verified here): EasyList + EasyPrivacy → 123,596 WebKit rules in 4 lists (network blocking + 10,157 site-specific hiding selectors; generic hiding, scriptlets, redirects and regex rules skipped by design). First run: ~3.6 MB download, 1.8 s convert, ~3 s compile. Later launches load the cached lists in ~150 ms with no recompile, and don't re-read the list text unless a weekly check downloaded new content. Probe: all 8 ad/tracker scripts and a tracker `fetch()` blocked, controls load.

Memory investigation: Sail's own process went 34 → 70 MB in Phase 2. Narrowed down by comparing builds; the cause was macOS's window-restoration snapshot (a full-size window bitmap, ~17 MB, kept by the allocator). Disabled it, since Sail restores its own state: now ~50 MB. The remaining ~10 MB over Phase 1 is the extra views and menus.

Benchmark (10 sites, measured after slept tabs' processes wind down):

| | Sail app | Pages | GPU + network | Total |
|---|---|---|---|---|
| All 10 awake | 38 MB | 1,666 MB | 36 MB | **1,740 MB** |
| Background asleep | 38 MB | 15 MB | 30 MB | **83 MB** |

For comparison, Arc's main process alone used ~1,004 MB on this Mac. Budgets now: app ≤ 100 MB, asleep total ≤ 200 MB. Earlier "asleep" figures (466–869 MB) were measured 8 s after sleeping, while WebKit was still winding processes down (all 10 at 8 s, 4 at 15 s, 1 at 30 s).

Verified: self-test 40/40; link from another app opens in the running window.

## 11. UI shakedown (in progress)

Code review (by a parallel agent, 20 findings, each checked against the code) and fixes:
- Split view: moving/pinning a pane no longer breaks the split; ⌘W or "Remove from Split View" on the focused pane keeps the rest of the split on screen; ⇧⌘D lists only tabs that can be added; panes are drawn in SwiftUI instead of NSSplitView (which left a gap under the hidden title bar and drew dividers through it), with draggable gaps and a 120 pt minimum so 3–4 columns fit narrow windows.
- Keyboard: a newly shown page gets keyboard focus (Space/arrows scroll it); ⌘W closes the Archive window or Space editor when they're in front; ⌘F refocuses an open find bar; switching tabs or Spaces closes it; duplicate "Zoom In" menu item removed.
- Command bar: rows shifting under a still mouse no longer change which row Enter opens; history results cached per query.
- Renaming: "New Folder" starts with its own name; a rename field only saves into its own row; renaming a tab in a collapsed folder or with the sidebar hidden reveals it first; single click toggles a folder, double click renames it.
- Hidden sidebar: window buttons hide with it (as in Arc); the peek stays open while you use it and closes shortly after; swipes must be clearly horizontal over the whole gesture and only count in the browser window.
- Other: "Delete Space…" asks first; no "No tab open" flash at launch or after Clear; selected tab is lighter (not darker) than the sidebar in dark mode; larger drop zone at the end of Pinned.

Found while testing: adding `.ignoresSafeArea()` to the split container stopped SwiftUI from creating the window at all (reverted). Starting the app binary directly from a shell can leave it without a window; the benchmark and screenshots now launch through LaunchServices (`open`) like the Dock does, and measure with a real window:

| | Sail app | Pages | GPU + network | Total |
|---|---|---|---|---|
| All 10 awake | 64 MB | 1,590 MB | 451 MB | **2,105 MB** |
| Background asleep | 49 MB | 30 MB | 43 MB | **122 MB** |

Self-test 43/43. Remaining: the hands-on pass in `SHAKEDOWN.md` (gestures, drag and drop, real sites).

Round 2 (from Alex's first hands-on pass):
- Enter in ⌘T opened the top row instead of the highlighted one (the submit handler read a stale list): fixed.
- Text boxes sometimes didn't get keyboard focus (race with pages taking focus when shown): fields now retry briefly, and a page never takes focus from a field being typed in.
- No resize cursor on split gaps: now uses SwiftUI's pointer style.
- Remaining pane went blank after closing a pane or leaving a split: the page was left detached during the layout change. Page holders now reclaim their page when another holder leaves or is destroyed, and re-check after changes.
- New: mute button and speaker indicator (script in every frame reports media and mutes; WebKit has no public mute API); picture-in-picture button, command and automatic PiP when leaving a tab with a playing video (setting `autoPictureInPicture`, on).
- PiP didn't work in round 2 testing: WKWebView ships with picture-in-picture switched off (`_allowsPictureInPictureMediaPlayback`, an internal preference Safari turns on). Sail now turns it on (and `_setWantsMediaPlaybackControlsView:`), looked up at run time and skipped if missing; then the page script's PiP request is honored. The self-test checks PiP from the button and on tab switch.
- Found: WKWebView's web fullscreen API is off by default, so video fullscreen buttons did nothing. Enabled.
- Testing no longer steals focus: test copies launch with `open -g`.

Self-test 50/50 (adds speaker, mute/unmute, PiP button and automatic PiP, sound keeps a tab awake). Fullscreen needs a hands-on check.

## 12. Phase 3 results

- **App icon:** redrawn in the style of the Vorssaint icon: a light rounded square with one solid black symbol (a sailboat seen at about 45°, coming toward you, with a gap between the sails), two minimalist wave lines and two birds. `scripts/make-icon.swift` draws it.
- **Settings window (⌘,):** search engine, automatic picture-in-picture, sleep delay (5 min to 2 h), archive time for new Spaces, ad blocker on/off with the list of sites where it's off ("Block Again"), and profiles (rename, clear history, delete once no Space uses it; deleting removes its cookies, logins and site data).
- **Media controls:** a row at the bottom of the sidebar for each tab you're not looking at that is playing (or was paused from the row): play/pause, mute, click to go there. Pause/resume is done by the page script and only resumes what Sail paused (WebKit's own "suspend" would block the page from playing again).
- **Split view:** drag a tab onto the left or right edge of the page to open it in split view on that side (drop zones appear only during a tab drag); drop a tab onto a split group in the sidebar to add it as a pane.
- **Sidebar:** folders can be dragged to reorder; the Space bar scrolls sideways when there are more Spaces than fit.
- **Animations:** switching Spaces slides the tab list in from the new Space's side and fades the Space color; the command bar fades and scales in; tabs ease in and out of the list.

Drag tracking: SwiftUI doesn't report when a drag starts or ends, so Sail notes the start when the drag preview is built and the end when the mouse button is released.

Verified: self-test 57/57 (adds folder reorder, profile delete, settings saving, left-edge split insert, media pause/resume). Benchmark (10 sites): all awake 1,743 MB; background asleep 149 MB total, Sail's own process 40–60 MB, within budget (≤ 100 / ≤ 200 MB). The Settings window, drop zones and animations need a hands-on check.

## 13. Phase 4 results: Import from Arc

File → **Import from Arc…** reads `~/Library/Application Support/Arc/StorableSidebar.json` (read-only), shows a preview (each Space with its pinned/Today/folder/split counts and profile), then imports.

Mapping:
- Arc Space → Sail Space: name, icon (Arc's icon names mapped to emoji, e.g. construction 🚧, book 📚, sunny ☀️; unknown → ✦), color (Arc's theme mid-tone).
- Arc's default profile → Sail's first profile; each other Arc profile → a new Sail profile "Arc <name>" (rename in Settings).
- Pinned tabs → Pinned (with their pinned URL), folders → folders (nested folders flattened), unpinned → Today, renamed tabs keep their names, split views stay split views (up to 4 panes), Top Apps (favorites) → top of Pinned in the first Space of that profile.
- Imported Today tabs count as just used, so auto-archive doesn't clear them on day one. Everything starts asleep except the tab shown.
- Sail's current Spaces are replaced only if they hold no tabs; otherwise Arc's are added after them.
- Not imported: logins/cookies (encrypted by Arc), passwords, easels, Boosts, extensions.

Verified on a copy of Alex's Arc data (deleted afterwards), counts only: 3 Spaces, 30 tabs (11/3, 10/0, 3/3 pinned/Today), 1 folder, 1 split view, 15 renamed tabs, 1 easel skipped; matches an independent count of the file. `SAIL_ARC_IMPORT=<copy of the file>` repeats the test.

## 14. Passwords

Sail keeps website passwords in the macOS Keychain (encrypted, unlocked by your Mac login); nothing is written to Sail's own files.
- **Import:** File → Import Passwords… takes the CSV that Arc (or Chrome, Safari, Bitwarden…) exports; columns are matched by name. Afterwards Sail offers to move the unencrypted file to the Trash.
- **Fill:** on a page with a login form, a key appears in the address bar; choose an account to fill it. Nothing is filled automatically.
- **Save:** after you sign in, a bar asks to save (or update) the password, with an editable username; "Never for This Site" is remembered (listed in Settings).
- **Manage:** Window → Passwords (also from Settings and the key menu): search, copy username, copy password (asks for Touch ID / your Mac password, then not again for 5 minutes), delete.
- **Security:** a script in Sail's own script world (invisible to pages) reports login forms and sign-ins and fills on request. The site a message comes from is taken from WebKit (`frameInfo.securityOrigin`), never from the page, and a password is only sent into a frame of its own site. Passwords are read from the Keychain only when filling or copying.
- Passwords are shared by all profiles (like the Mac's Keychain); profiles still separate cookies and logins in sites.

Verified with fake logins in a throwaway keychain file (`SAIL_TEST_KEYCHAIN` + `SAIL_PASSWORD_TEST=<csv>`; the test refuses to run without the throwaway keychain): import (incl. quoted fields and skipped rows), re-import unchanged, www/bare-domain merge, form detection, fill, save prompt, no prompt for an unchanged login, update prompt, never-save, delete: 13/13. The real Keychain was checked afterwards: no Sail items.

## 15. Daily-use basics and QOL (after the Arc audit)

Broken basics fixed:
- **File uploads** (`<input type=file>`): native file picker as a sheet.
- **Page dialogs** (alert, confirm, prompt): native sheets for the tab on screen, with "Don't show more dialogs from this page" (resets on navigation). Background tabs get the default answer.
- **Camera / microphone:** usage descriptions in Info.plist (macOS requires them) and a per-site "Allow …?" prompt, remembered until Sail quits.
- **Crashed pages:** the visible tab reloads by itself; a background tab is put to sleep and reloads when you return.
- **HTTP sign-in dialogs** (Basic/Digest/NTLM): username/password sheet, prefilled from saved passwords for that site.

Arc conveniences added:
- ⌘-click or middle-click a link: new tab right after the current one, **asleep** until you open it (no memory used); ⌘⇧-click opens and switches.
- Link preview: the hovered link's address at the bottom-left (a tiny script that messages Sail only when the link changes).
- History window (⌘Y): per profile, grouped by day, search, open, remove, Clear History.
- ⌘T completes visited sites ("yout" → youtube.com as the top row; Tab fills it in).
- Resizable sidebar (drag its right edge, 200–420 pt, remembered).
- "Link copied" confirmation for ⇧⌘C.
- ⇧⌘T also brings back tabs removed by Clear, and after a relaunch falls back to the newest archived tab.
- Double-click empty space at the top of the window: Fill (per System Settings), again to restore; drag there to move the window.

Benchmark (10 sites): background asleep 79 MB total, Sail's own process 38 MB, all awake 1,654 MB; no measurable cost from the new scripts.

Verified: self-test 68/68 in one foreground run (adds background link, reopen + archive fallback, completion, toast, sidebar width, dialogs answered, crash recovery by killing the page process). `SAIL_AUTO_DIALOGS` answers page dialogs automatically for the test; `SAIL_CRASH_TEST` checks crash recovery alone.


## 16. Split view redesign

- Layouts: side by side, stacked, and 2×2 grid (four panes only). The pane layout button cycles them; the choice is saved with the split.
- The sidebar draws a split the way it looks: side by side → compact tabs next to each other in one row (the focused pane highlighted, click to focus, right-click for rename/remove/switch layout/close); stacked → the boxed list of rows; grid → two rows of two.
- Making splits by dragging: drop a tab on another sidebar tab's "Side by side" or "Stacked" target, or on the page's left/right (side by side) or top/bottom (stacked) edges. Adding to an existing split (its "Add to split" zone or the matching page edges) keeps its layout.
- No extra cost: all of this is SwiftUI state shown only during a drag.

Verified: self-test all passed (adds stacked split creation, stacked → side by side, layout cycle rules). Visual checks: SHAKEDOWN.md split view section; demos `SAIL_DEMO=split-columns`, `split-rows`, `split` (grid).

## 17. Site icons and embeds

- **Wrong icons on one host** (a Docs tab showing the Sheets icon): icons were stored per host, so the first Google app opened on docs.google.com set the icon for all of them. Now each page's icon address is compared with its site's; when it differs, the icon is kept for that first path segment too (`docs.google.com@document.png`). Sites with one icon still store one file. Old cached icons are replaced the first time each site is visited.
- **Popups linked to their page:** window.open / target=_blank now give WebKit the new tab's web view instead of opening an unrelated tab, so `window.opener` and postMessage work (sign-in popups, LTI tools) and window.close() closes the tab and returns to the page that opened it.
- **Embedded sites get their cookies:** WebKit's cross-site tracking prevention gave embedded sites (Google Assignments inside Schoology) no cookies, so they couldn't see you were signed in. Off by default now, like Arc and Chrome; Settings → Ad Blocking → "Prevent cross-site tracking" turns it back on. Known trackers are still blocked by the content blocker.

- **Pixelated Google Docs:** a web view not yet in a window takes its pixel density from the *main* display. With a 1x external display as main and Sail on the Retina screen, a tab that starts loading before it's attached reports devicePixelRatio 1, and Docs draws its text canvas at 1x for good. Off-screen web views now use the sharpest connected display; once in the window, WebKit follows the window again. `SAIL_DPR_TEST=1` prints the ratio pages see (off-screen: 1 → 2 on this Mac).

- **Blurry Google Docs text (the real cause):** Sail's user agent said "Version/18.0 Safari", and Docs answers that by drawing its text canvas at half resolution (0.5 canvas pixels per CSS pixel; blurry on any screen). With the installed Safari's version (27.2 here) it draws at 2×. The user agent now uses the version of /Applications/Safari.app, so it can't go stale. `SAIL_DOCS_TEST=<doc url>` measures it.
- Test runs (`SAIL_STATE_DIR`) now use throwaway website data; before, they shared the real profiles' cookies because profile IDs are fixed.

Verified with `SAIL_EMBED_TEST=<port>` against a local two-site test server: framed site gets its cookies (none with `SAIL_EMBED_ITP=1`), popup reaches its opener and closes back to it, per-section icons. Self-test passes except the five window-only checks (background launch had no window).

## 18. Closing a playing tab stops it at once

WebKit keeps a released page's process running for 10–20 s, so a closed video tab kept playing. Putting a tab to sleep or closing it now pauses all media, closes picture-in-picture/fullscreen, and closes the page (WebKit's `_close`, as Safari does) before releasing it. Self-test: "closing a video tab stops the video right away".

## 19. Sign-in popups: tracing (school-portal.example → Schoology → ClassLink)

school-portal.example signs in with a popup: `school-portal.example/oauth` → `district.schoology.com/oauth/authorize` → Schoology's SAML login → ClassLink (`login.classlink.com/my/district`) → back through Schoology to `school-portal.example/callback`, which sets the session and tells the page via BroadcastChannel("auth"). In Sail, everything up to the ClassLink password form works, and the same round trip built locally (`SAIL_LOGIN_TEST`) works end to end. To find the failing step after real credentials, page loads, redirects, popups and load errors are now in the system log (subsystem `io.github.purabola.sail`, category `navigation`; site + path only, no query strings):

    /usr/bin/log show --predicate 'subsystem == "io.github.purabola.sail"' --last 10m --style compact

**Cause found:** Schoology returns to `http://school-portal.example/callback` (plain http), and macOS App Transport Security blocked it (`NSURLErrorDomain -1022`), so the popup stayed on the login page. Every plain-http page was blocked the same way. Info.plist now sets `NSAllowsArbitraryLoadsInWebContent` (web content only). `SAIL_HTTP_TEST=<url>` checks an http page loads.

## 20. Print and Export as PDF

- ⌘P: the macOS print sheet (its PDF menu also saves a PDF). File → Export as PDF…: pick a file, the page is saved as a paginated PDF through the same print system, no print sheet.
- window.print() from a page opens the print sheet (only for a tab on screen).
- WebKit's own pagination is left alone: setting `.fit` pagination gave blank pages. Printing only runs as a sheet on a web view in a window: outside a window, or with a blocking `run()`, WebKit paginates forever (a test produced a million-page PDF).
- `SAIL_PRINT_TEST=<dir>` exports several sites and checks window.print() (needs a foreground launch).

## 21. Appearance

Settings → Appearance: Sail (System / Light / Dark) and Websites (Match Sail / Light / Dark), plus View → Toggle Dark Mode and "Toggle Dark Mode" in the command bar. Websites get the choice as `prefers-color-scheme` (per web view `appearance`), so sites with a dark theme switch; sites without one aren't forced dark (that costs CPU on every page and breaks layouts). Self-test: "websites follow the dark/light setting".

## 22. Energy logging (real use, hours)

`scripts/energy-log.swift` (build: `swiftc -O scripts/energy-log.swift -o build/energy-log`; run: `build/energy-log <hours> <seconds> <out.jsonl>`) samples every process each interval and adds it to the browser responsible for it (Sail's WebKit page/network/GPU processes count as Sail; Arc, Chrome, Safari… likewise): kernel energy counter (`ri_energy_nj`, what Activity Monitor's Energy tab is based on), CPU time, memory footprint. Per-process deltas, so processes that exit between samples still count. Also the whole Mac's battery draw (voltage × current), charge and the frontmost app.

`python3 scripts/energy-report.py <log>`: per app overall / in front / background — average W, Wh, battery % per hour, share of the Mac's draw, CPU %, memory; plus a Sail-vs-other-browser line once each has been in front ≥ 10 min. Per-app energy covers the app's own processing; the screen and radios are shared and only in the whole-Mac figure.

## 23. Esc on a page doesn't leave full screen

When a page doesn't consume Esc (games often just listen for it), WebKit passes it on as `cancelOperation:`, which reached NSWindow — and a full-screen window leaves full screen on that. WebViewContainer now stops `cancelOperation:`, so one Esc stays with the page; Esc twice within 0.5 s leaves full screen (like Arc; caught in the key monitor before the page, so it works even when the page consumes Esc). ⌃⌘F / the green button still exit; video (element) full screen is WebKit's own and still exits on Esc. Self-test (with a window): "Esc on a page doesn't reach the window".

## 24. Audit batch 1: data safety and daily blockers (from AUDIT.md)

- **⌘W** closes the window it's pressed in (Settings, History, Passwords, Archive, Import), not your tab. The browser window is identified once (`NSWindow.browser`, set by TitleBarArea) instead of title lists; key monitors, the Space swipe and the traffic-light hiding use it too. Window tabbing is off (no second window fighting over pages). Double-clicking the top strip does nothing in full screen.
- **Saved state can't be wiped**: settings and saved enums decode leniently (unknown value → default); `state.previous.json` is the last file that loaded and is used if `state.json` can't be read; if neither can, Sail says so and where the unreadable copy is. Unreadable archive/history files are set aside before they'd be overwritten.
- **Saving can't be starved**: throttled (written ≤ 1 s after the first change, however many follow), compact JSON, encoded and written off the main thread; quit waits for it.
- **Sleep protection**: a page with an open sign-in popup (and the popup) stays awake; so does a tab with text you typed and haven't sent (trusted input events only, tracked in Sail's script world).
- **Passwords** only on https (or localhost), and a non-standard port is its own site.
- **Links for other apps** (mailto:, zoommtg:, msteams:, slack:…): "Open this link in Zoom?" for the tab on screen, with "always for this site" until quit; background tabs can't launch apps; target=_blank app links don't leave an empty tab.
- **Address bar**: localhost, IPs, `*.local` and `name:port` open over http; domains over https with one http retry if https can't connect; file paths open (spaces, quotes and file:// too, section 47); "3.14" or "note:this" search. Local files load with read access to their folder.
- **Web Inspector**: right-click → Inspect Element on every page, View → Web Inspector (⌥⌘I).

Self-test adds: address bar rules, password rules, unknown saved value, saving under a stream of changes, sign-in popup keeps its page awake.

## 25. Audit batch 2: annoyances (from AUDIT.md)

- **Split**: the divider no longer runs ahead of the mouse on a new split (drag starts from equal sizes); leaving a split marks every pane as just used, so the others don't fall asleep or archive right away.
- **Ad blocker** (converter v2, rules rebuild once, ~134k rules): rules without a type option block what pages load, not the page itself (only bare `||host^` rules block whole pages, like uBlock Origin's strict blocking); "turn blocking off for this site" covers subdomains; lists that did download are used even if another failed, and a failed download retries in 15 minutes; the first page at launch waits (≤ 1 s) for the rules.
- **Command bar**: search suggestions come last, so their late arrival can't move the row you arrowed to; stale suggestions only stay while you keep typing the same query.
- **Sidebar**: a split whose first tab is in a collapsed folder still shows; the backup drag monitor only counts drags that start on a sidebar row (no phantom split zones while selecting text); hover is cleared when the sidebar hides; the Space bar scrolls only when the Spaces don't fit.
- **Download links in a new tab** close that empty tab and return to the page (download continues). Self-closing popups and these don't go into ⇧⌘T; `close()` works for a tab in any Space (a popup can close itself after you switched Space).
- **Error page** over a tab that couldn't load (offline, unknown site, timeout, bad certificate, can't connect) with Try Again.
- **Tab actions**: Duplicate Tab (keeps history), Move to Space ▸ (rebuilt in that Space's profile, history kept), Close Tabs Below; Duplicate and "Move Tab to <Space>" in the command bar.
- **Search**: Google, DuckDuckGo, Bing, Brave Search, Ecosia, Kagi; keyword searches "yt", "w", "gh", "maps", "amz", "g", "ddg" ("yt lofi").

Self-test adds: keyword search, duplicate, move to Space, error page for an unknown site. Local probe `SAIL_DOWNLOAD_POPUP_TEST=<port>`.

## 26. Downloads that work every time

- **Right-click → Download Image / Download Linked File** never saved: WebKit reports those downloads through a separate navigation-delegate callback (`_webView:contextMenuDidCreateDownload:`) that wasn't implemented, so the download had no destination and silently went nowhere. Implemented.
- **Attachments in frames** (Drive and others download through a hidden frame) now download; only main-frame attachments did before.
- **Downloads button is always in the sidebar** (it disappeared whenever the session's list was empty, e.g. after relaunch or Clear). The last 50 downloads are remembered in `downloads.json`; the list shows when each finished, "Moved or deleted" for files no longer there, and a Downloads Folder button. Two downloads with the same name at once get different names.
- Probe `SAIL_DOWNLOAD_POPUP_TEST=<port>` also checks a frame attachment and the saved history.

## 27. YouTube signed out in new tabs; pages saved as .html

- **Cause** (found with a temporary trace of cookie names, never values): typing "youtube.com" went to `https://youtube.com/`, which YouTube redirects to www. With your signed-in session that redirected load sometimes stalled (white page), loaded signed out until YouTube re-checked your account and reloaded itself, or was even saved as `www.youtube.com.html`. `www.youtube.com` typed directly signed in at once. Cookies were fine (checked: a new tab's first load sends them, across an apex → www redirect too).
- **Fix**: a typed domain goes to the host you've actually been visiting ("youtube.com" → www.youtube.com, from history), like other browsers' address bars, so the redirect is skipped.
- **Never download a web page** unless the server marks it as an attachment: WebKit sometimes reported it couldn't show YouTube's HTML response, and Sail downloaded it. Main-frame responses that do become downloads are logged (type, whether marked attachment).

## 28. Auto picture-in-picture for Spaces and apps

A playing video you stop seeing floats in picture-in-picture whether you switch tab, Space or app (Settings toggle, on by default); coming back to the Space puts it back in the page, and returning to Sail puts back the ones Sail floated (not one you floated yourself). A video in full screen is left alone. Self-test (needs a window): "auto picture in picture on Space switch".

## 29. Leftover site data from deleted profiles and old test runs

- `~/Library/WebKit/io.github.purabola.sail/WebsiteDataStore/` had ~31 stores for 3 profiles: profiles deleted while their store was still in use (WebKit refuses to remove a store in use, and the error was ignored) and test runs from before they used `.nonPersistent()` stores.
- **Deleting a profile** now retries removing its site data (1 s, 2 s, 3 s… six tries) until the pages that used it have gone; a final failure is logged.
- **At launch** (10 s in), Sail removes stores whose identifier isn't a current profile (`WKWebsiteDataStore.allDataStoreIdentifiers`). Only when this launch read `state.json` itself: never in test runs (`SAIL_STATE_DIR`, `SAIL_TEST_STORE_ID`, benchmark), on first launch, from the `state.previous.json` fallback, or when state.json was unreadable, since the profile list could then be incomplete. A store still in use is left for next time.

Self-test adds: a throwaway on-disk store is found as leftover while live profiles are kept, and removing it while a page uses it is refused, then succeeds by retry once the page goes.

## 30. Split view across Spaces and profiles

A split can show tabs from other Spaces, even ones on a different profile. The tab stays in its home Space (still in that sidebar, with that profile's cookies, logins and site data: its web view is untouched) and is only drawn in this split. Add one with ⇧⌘D (Add Split View): the picker now lists tabs from every Space, labelled with their Space. In the sidebar, a borrowed pane shows its home Space's icon. Closing or archiving a tab takes it out of splits in every Space; a Space that was focused on it moves to the split's other pane. Saved splits are checked against all Spaces' tabs on launch. Self-test: "split view with a tab from another Space keeps that Space's profile", "closing the borrowed pane leaves the other pane".

Picking by clicking: ⇧⌘D stays in "pick a tab" mode after the command bar closes (a banner says so, with Cancel; Esc or ⇧⌘D again cancels). Switch Space any way you like and click a tab in the sidebar: Sail goes back to the first tab's Space and shows both. Typing a name in the ⇧⌘D bar still works. Self-test: "⇧⌘D then clicking a tab in another Space splits with it".

## 31. Space icons are symbols

Space icons are SF Symbols (simple line icons) drawn in the Space's color, picked from a grid of ~50 in the Space editor. Emoji icons (older saves, Arc import) convert once to the closest symbol, else a circle. Self-test: "Space icons are symbols (emoji converted)".

## 32. Split pane buttons show in the corner

A pane's layout and "remove from split" buttons stay hidden until the pointer is in that pane's top-right corner (120 × 60 pt), tracked from the pointer position so nothing covers the page.

## 33. Password vault and autofill

- **One Keychain approval, ever**: passwords live in `passwords.vault` (AES-GCM, CryptoKit) in Sail's folder; the 256-bit key is the only Keychain item ("Sail password vault", created on first use with Sail's stable signature). macOS asks once to use it ("Always Allow"), not once per site. The vault is decrypted in memory after first use. An unreadable vault is set aside, never overwritten; a key that can't be read (denied, locked) is never replaced.
- **Old per-site items** (each asked separately, and those saved by earlier builds asked every time): the Passwords window shows "N passwords still in the old format" with **Move** — macOS may ask once per item while moving; moved items are deleted from the Keychain. Re-importing the Arc CSV also works.
- **Autofill**: when a login form appears, the most recently used saved account for that exact site fills in (only into empty fields, never over what you typed, once per page, https or localhost only). Others stay in the key button. Settings → "Fill in saved passwords automatically".
- What a developer account would add is Apple's system features, not filling: passkeys, iCloud Keychain sync to iPhone, Messages codes, Apple Pay.
- **Matching and timing** (Onshape and others didn't fill): logins saved for another subdomain of the same site match (`onshape.com` ↔ `cad.onshape.com`; exact-host logins first; ports kept apart), and the fill is re-checked over the first ~6 s because React/Angular pages redraw their form right after it appears (only empty fields are ever filled). Each login form logs `login form on <site>: N saved login(s)` (counts only).
- Password test (throwaway keychain + fake CSV): 17/17, plus subdomain + redrawn form, adds encrypted vault file, old item moved, autofill on form appear.
- **UI (like Arc)**: clicking into a login field with 2+ saved accounts for the site opens a small account menu right at the field; picking one fills it. Every fill shows an "Auto-filled" pill (key icon in the Space's color, a little bounce) — the same pill as "Link copied", now with a spring animation and per-message icon.

## 34. Video full screen and PiP's "back to tab"

- **Full screen broke YouTube**: WebKit moves a full-screen video's page into its own window; any SwiftUI refresh meanwhile (a title change…) made the page holder claim the web view back, yanking it out of full screen. `WebViewContainer.claim()` now leaves a web view alone while `fullscreenState` isn't `.notInFullscreen`; WebKit puts it back itself.
- **PiP "back to tab"**: WebKit asks the browser to show the page first (`_webViewFullscreenMayReturnToInline:`, a private UI-delegate callback; Safari selects the tab there) and did nothing while it went unanswered. Sail now comes forward on that tab (switching Space if needed), and leaves picture in picture alone for 2 s meanwhile (its own "take the video out of PiP" on selecting the tab opened a second, empty PiP). As a backup, the media script reports a video returning from picture in picture; if Sail didn't do it itself (coming back to the tab or to Sail), Sail comes to the front and shows that tab, switching Space if needed.

## 35. Speed and drawing polish (audit)

Measured first (`SAIL_LOAD_TIMING=<urls>`): Sail's own setup is small (0.4 ms per page configuration; ~40–70 ms from open to the page process starting), and load times with and without the blocker were close. Fixed:
- **Blocker rules are only re-applied when the outcome changes** (on/off for the site, or new lists), not on every navigation and redirect; swapping them re-sent all lists to the page process on the load path. apple.com warm load: first response 0.31 → 0.14 s, loaded 0.93 → 0.48 s.
- **No white flash before a page paints**: a new web view starts invisible and appears on WebKit's first-paint signal (`_webView:renderingProgressDidChange:`, private navigation-delegate callback; also on finish/failure, 2 s fallback), over a page holder painted in the window color; `underPageBackgroundColor` is the window color too.
- **⌘T completion** is cached until history changes (it scanned all history on every keystroke/redraw); **history saves** sort/encode/write off the main thread (flushed on quit).
- Find bar and split pane buttons fade in/out instead of popping.
Considered, not done (more risk than gain right now): a pre-warmed spare web view + preconnect while typing (~40 ms + DNS/TLS), sharing one page host between single tab and split (rare blank frame on layout change), scoping root animations, per-row observation for hover.

## 36. Make Sail the default browser

Settings shows whether Sail is the default browser, with a "Make Default…" button (NSWorkspace setDefaultApplication for http and https; macOS asks you to confirm).

## 37. Verification codes from Messages and Mail

When a page's code field gets focus (`autocomplete="one-time-code"`, a field named like code/OTP/2FA, or a row of single-character boxes), Sail looks for a code in **Messages** (`~/Library/Messages/chat.db`: texts forwarded from the iPhone and iMessages; works with Messages closed) and **Apple Mail** (`~/Library/Mail/V*/MailData/Envelope Index`: subjects and Mail's short summaries, not bodies), received in the last 10 minutes, checking every 2 s for up to 2 minutes. A pill above the page shows it with **Fill** (also spreads digits over single boxes) and **Copy**. Mail only fetches while running, so Sail starts it hidden when a code is needed; Gmail must be added to Mail (Internet Accounts).
- Privacy: read-only SQLite, last 10 minutes only, only a code-shaped number next to words like "code"/"verification" is used, nothing stored, nothing leaves the Mac; a code once filled, copied or dismissed isn't offered again. The pill goes away by itself after a minute (sooner if the code is nearly 10 minutes old), when the page changes, or with Esc or its ✕.
- Needs **Full Disk Access** for Sail (macOS has no narrower permission for these files); without it the pill says so with an Open Settings button. Settings → "Offer verification codes from Messages and Mail".
- Self-test (sample texts only, never real messages): extraction (Google G-, bank, Microsoft 3-3, 8 digits; not years or phone numbers), decoding a Messages archived body, filling one field and six boxes.
- **Review 2026-11-13 (old codes, missed codes, slow).** Causes: the watch stopped at the first code it found in a 10-minute window, so an earlier attempt's unused code was shown and the real one arriving seconds later never was; the 60 s timeout counted as "used", so a pill you missed was gone for good; a text whose `text` column is empty or just an attachment mark (words only in `attributedBody`) was skipped; order numbers ("Order #48213 … Sign in") counted as codes. Slow: the chat.db query filtered on `date` (a full scan when chat.db has no date index: 50 ms a check on a 300,000-message made-up copy), and every recent email body was re-parsed on every check (30 HTML emails ≈ 430 ms). Not causes: date units (ns since 2001 / s since 1970 are right) and the WAL (a read-only open sees rows still in it).
  - Now: codes from up to 3 minutes before the focus; the watch keeps going while the pill is up and a newer code replaces it; checks every 1 s; only the newest 1,000 rows by ROWID (~0.3 ms); `attributedBody` tried whenever `text` has no code; each email parsed once per watch; a timed-out pill comes back on the next focus (✕, Esc and a new page still mean "used"); the page script scans every 1.5 s again after a sign-in submit.
  - Self-test `SAIL_CODES_TEST` (~10 s, also in `SAIL_SELFTEST`): made-up chat.db (100,000 rows, new rows only in the WAL) and Mail files in a temporary folder via `OneTimeCodes.home`, never the real ones, and Mail isn't started.
  - Open: whether macOS's own code AutoFill (all apps since macOS 26) appears in Sail's pages (needs a real code to check).
- **Instant reads and Gmail (2026-11-13).**
  - *Instant Messages and Mail reads.* While a code is being looked for (field focused or pill up), kqueue sources (DispatchSource) watch `chat.db`, `chat.db-wal`, Mail's `Envelope Index` (+ `-wal`) and their folders (to pick up a new WAL); a write wakes the watch and the new row is read at once. Self-test: offered 11 ms after the write (10 ms test granularity), against up to 1 s before. A check every 5 s covers missed changes (self-test drops all events: found after 5.0 s). Nothing runs between watches (sources closed on fill/copy/✕/timeout/new page/2 min). FSEvents was tried first and reports nothing for SQLite's in-place writes to a file it keeps open.
  - *Gmail API* (`GmailCodes.swift`). Settings › Passwords › "Email codes from Gmail": the owner's own OAuth client ID (Settings file) and secret, Connect Gmail… opens Google's sign-in in the default browser; Google answers to a one-time listener on `127.0.0.1:<random port>` (loopback redirect, PKCE S256, `state` checked); scope `gmail.readonly`; the client ID, secret, refresh token and address are kept in the login Keychain (`io.github.purabola.sail.gmail`), and `gmailAccount` in settings says "connected" without a Keychain read at launch. While a code field is focused: `users.messages.list` with `q=after:<epoch seconds>` (not `newer_than:10m`, which means ten months) every 2 s, each new message fetched once as `format=raw` and read by the same extraction as Mail (subject, snippet, then body), same 3-minute window by `internalDate`. Access tokens renewed with the refresh token (and once on a 401); `invalid_grant` says to connect again. Disconnect deletes the Keychain item and revokes the token. With Gmail connected Sail no longer starts Apple Mail; Mail's index is still read if present.
  - Owner setup (also under "How to make your OAuth client" in Settings): console.cloud.google.com → new project → APIs & Services › Library › Gmail API › Enable → Google Auth Platform: Get started (app name Sail, External, your email) → Audience › Publish app ("In production", or the sign-in expires every 7 days) → Data Access › add `…/auth/gmail.readonly` → Clients › Create client › Desktop app → paste Client ID and secret in Settings › Passwords → Connect Gmail… → in Google's tab: Advanced › Go to Sail (unsafe) (it's your own unverified app) → allow.
  - Self-test (`SAIL_CODES_TEST`, 19 checks): adds the database-change read and fallback, nothing running after ✕, and Gmail against a local mock of Google's auth/token/revoke and Gmail API (PKCE verified by the mock, refresh token in an in-memory store, an expired access token renewed, an older email's code not offered, a new one offered "from Gmail" in ~1.5 s, Disconnect revokes). Never the real Google, Gmail or Keychain.
  - Not checked by hand: the Settings section's look, and a real Google sign-in (needs the owner's OAuth client). The Keychain may ask once per new build of Sail (ad-hoc signed), as with the password vault.

## 38. Speedometer: Sail's page scripts no longer listen page-wide

Speedometer 3.1 (user's runs): Sail ~41 vs Safari ~54. Experiments with launch switches (`SAIL_NO_MASK`, `SAIL_NO_PAGE_SCRIPTS`, `SAIL_NO_BLOCKER`, `SAIL_NO_INSPECT`): corner clipping and Web Inspector cost nothing, the blocker ~2 points, **Sail's page scripts ~7 points**. Cause: the password/code script listened page-wide (capture) to every click, key, focus and mouse press in every frame, and watched every DOM change; Speedometer fires thousands of these inside frames.
- The script now checks the page every 1.5 s (then 4 s) with a plain query (no layout) and attaches listeners only to login fields, code fields and their forms; a page-wide click listener only on a formless login page. Pages without login or code fields have no Sail listeners.
- The page shadow is a fixed shape behind the page instead of a shadow modifier on it (redrawn from the page each frame). Earlier step: 41 → 46.3.
- Local DOM benchmark (`SAIL_DOM_BENCH`): with scripts 24 ms vs none 23 ms (was 26 vs 23). Password test 17/17.
- Final: Speedometer 3.1 Sail 53.3 vs Safari 55 (was 41). WebKit's macOS 27 `webView:willSubmitForm:` was tried for native sign-in detection but isn't called for third-party apps yet; removed.

## 39. PiP only for real videos; closing returns to the last tab

- **Picture in picture** (auto and the PiP button) only counts a video that's playing **with sound** and is at least 200×112 on the page. Muted autoplay — how ads (e.g. Amazon's) and GIF-style clips play — no longer floats. Sail's own tab mute doesn't count as muted.
- **Closing a tab** goes back to the tab you were last on in that Space (`Tab.lastShown`, stamped when you leave a tab or Space), not the next one in the list. Background-opened tabs you never looked at don't count; sleeping pinned tabs still never open by themselves; no other tab → the empty page. Self-test: "closing a tab goes back to the tab you were last on".


## 40. Current status (2026-10-26, updated 2026-11-10)

**Where it stands.** Sail is the daily browser (set as default). Release app ≈ 5.7 MB (system WebKit); Speedometer 3.1 ≈ 53 vs Safari 55 on this Mac; Sail's own process ~40 MB. Everything below is on `main`.

**Built since v1** (sections 14–39): passwords in an encrypted vault with one Keychain approval and Arc-style autofill (account menu, "Auto-filled" pill); verification codes from Messages and Mail; split view (side by side / stacked / grid, drag onto tabs or page edges, across Spaces and profiles, corner buttons); print and Export as PDF; light/dark for Sail and sites; Esc ×2 leaves full screen; downloads that always save, with history; error pages; tab actions (duplicate, move to Space, close below); search engines and keywords; app links (Zoom, Mail…); Web Inspector; data-safety work (state can't be wiped, throttled background saves); PiP only for videos with sound, PiP "back to tab", auto-PiP on Space/app switch; closing returns to the last tab; symbol Space icons; Make Default button; speed and flash fixes; leftover site data cleanup.

**Built since (sections 41–52, to 2026-11-10):** YouTube ads blocked signed out (§41; off while signed in, §48); Settings tabs, editable shortcuts and keywords, and Focus mode (§42); Screen Time (§43); uploads offer the clipboard and recent files first (§44); downloads written as .crdownload until done (§45), and unwanted downloads stopped: a page can download only soon after you click or type in it, Reddit's empty rate-limit reply shows an error page, Schoology's assignment PDFs open in the tab (commit b6d947f, noted in §45); local files in tabs (§47); classes on the bell schedule below Pinned, with the Classes drawer (§49); sign-ins inside embeds such as FRCDesignApp in Onshape (§50); PDF tools, including the viewer's download button (§51); video full screen that always comes back (§52).

**Known limits (need Apple entitlements; Safari stays the fallback):** passkeys/security keys, Apple Pay, iCloud Keychain / Passwords-app sync and its AutoFill.

**Still open** (details in AUDIT.md "Remaining"; website notifications, screen sharing and location were done later, §53): right-click menu additions, per-site permissions panel, Save As / resumable downloads, private window, history import, AppleScript, translation, multiple windows (deliberately out). Untested on real sites: DRM video (Netflix, Spotify), and the §53 features on Meet, Gmail and Maps.

**Also open (2026-11-10):**
- YouTube ads: the weekly-refreshed key/selector file and the "Block YouTube ads" switch from §41 aren't built, so a YouTube change needs a new build. Signed in, YouTube shows its ads (§48).
- The upload chooser can't pick several recent files at once (§44).
- Focus decisions waiting on the owner (§42): blocking embedded frames, a focus clock that ignores Mac time changes, remembering the pill's display.
- Hand checks: SHAKEDOWN.md is unticked, and its Round 6 covers sections 42–52 (not yet §53).

**How to test.** `SAIL_SELFTEST=1` with a throwaway `SAIL_STATE_DIR` (see Dev/Probes.swift header for every hook): foreground launches pass everything; background launches fail only the window-only checks (focus, PiP). Password test: throwaway keychain + fake CSV (`SAIL_TEST_KEYCHAIN`, `SAIL_PASSWORD_TEST`). Hand checks: SHAKEDOWN.md. Performance switches: `SAIL_NO_PAGE_SCRIPTS`, `SAIL_NO_BLOCKER`, `SAIL_NO_MASK`, `SAIL_NO_INSPECT`; timings `SAIL_LOAD_TIMING`, `SAIL_DOM_BENCH`; energy `scripts/energy-log.swift` + `scripts/energy-report.py`.

## 41. Plan: YouTube ads (researched 2026-10-26; the page script is built, the refreshed key file and Settings switch aren't)

**Why the current blocker can't do it.** WebKit content rules block requests by URL. YouTube
serves ads from the same hosts as the video (`youtube.com`, `googlevideo.com`), and is rolling out
server-side ad insertion (SSAI), where the ad is stitched into the same video stream. No URL rule
can separate them, and Safari-style rule lists have no scriptlets (uBlock's `json-prune`).

**What works today, cheapest first.** Each layer is a small page script that runs only on
`*.youtube.com`, so other sites pay nothing (keeping the Speedometer lesson of section 38: no
page-wide listeners anywhere else).

1. **Strip the ad schedule from the player data (main layer).** At document start, in the page's
   own world (`.page`, the player reads it there), wrap `JSON.parse` and `Response.prototype.json`
   / `fetch` for `/youtubei/v1/player` and `/next`. Delete `adPlacements`, `adSlots`,
   `playerAds` and `adBreakHeartbeatParams` from the result, and from `ytInitialPlayerResponse`
   on first load. This is what uBlock and AdGuard do. Cost: a key check per parse on YouTube only.
   With no schedule, the player shows no pre-roll or mid-roll.
2. **Skip what still gets through (SSAI fallback).** Watch the player element only (a
   MutationObserver on `#movie_player`'s class list, not the document) for `ad-showing`. While it's
   there: mute, set `playbackRate` to 16, seek to the end of the ad when the duration is known,
   and click the skip button as soon as it exists. Unmute and restore the rate when the class
   goes away. This shows at most a fraction of a second of ad and works against stitched ads.
3. **Hide leftover ad boxes.** One CSS rule list on `youtube.com` (`ytd-ad-slot-renderer`,
   `#player-ads`, `ytd-in-feed-ad-layout-renderer`, masthead ads), as a `css-display-none`
   content rule, which WebKit applies natively with no script.
4. **Anti-adblock dialog.** If the "ad blockers are not allowed" popup appears, remove it and
   resume playback. Keep the selectors in one place.

**Making it maintainable.** YouTube changes the key names every few months. Keep the key list,
selectors and endpoint paths in one JSON file next to the filter lists, refreshed on the same
weekly schedule from a small file we host (or from AdGuard's YouTube list, mapped to these
fields). Updating it then needs no new build. Add a Settings switch, "Block YouTube ads", on by
default, and make the per-site "Turn off blocking" switch apply to it too.

**Testing.** A probe (`SAIL_YT_TEST`) that feeds a recorded `/player` response with ad fields
through the wrapper and checks they're gone, plus a fake `#movie_player` that gains and loses
`ad-showing` to check mute, rate and restore. Then hand checks in SHAKEDOWN: pre-roll, mid-roll,
Shorts, embedded video on another site, and a signed-in Premium account (should be untouched).

**Verdict.** Layers 1 and 3 are reliable and nearly free today. Layer 2 holds when SSAI makes
layer 1 stop working, at the cost of a short muted flash. Nobody has a lasting answer to fully
stitched ads, so expect upkeep: an update to the JSON file every month or two. Roughly two
sessions of work.

## 42. Settings tabs, editable shortcuts and keywords, and Focus

**Settings.** The window is now a `TabView` with fixed 600×520 pages: General, Search, Shortcuts,
Focus, Privacy, Passwords, Profiles. Each page is its own grouped `Form` and scrolls. The old
single tall `Form` with `.fixedSize` was what pushed the bottom off screen.

**Search keywords** (Settings › Search). The built-ins (g, ddg, yt, w, gh, maps, amz) stay in
`SearchEngine.defaultKeywords`. Settings stores only the difference: `customKeywords` and
`removedKeywords`. `Settings.keywords` merges them, and the command bar, its pill and `resolve` all
read that merged table. A keyword is letters, digits, `-` or `_`, so `example.com` can't become one.

**Keyboard shortcuts** (Settings › Shortcuts). `Model/Shortcuts.swift` lists every menu command as
a `ShortcutID` with its default keys. `state.json` stores only overrides (`removed` or new keys).
Menu items go through `MenuButton`, so they read the live table. SwiftUI only copies new keys into
an `NSMenuItem` when AppKit updates the menu, so after any change Sail calls `menuNeedsUpdate` on
every submenu. The key monitor reads the same table for next/previous tab and Space.

The recorder:
- Shows a conflict as "Used by X" with Replace or Cancel.
- Refuses system and fixed keys: ⌘Q, ⌘W, ⌘1–9, ⌃1–9, ⌃arrows and ⇧⌘3/4/5.
- Stops if a key is typed in another window.

**Focus.** Start it from ⌘T ("focus", "focus 50 essay"), the Focus menu or ⇧⌘F. The setup
card offers:
- an emoji and a task name;
- a length of 25, 45, 60, 90 minutes or custom;
- breaks every 25, 45 or 60 minutes, each 5, 10 or 15 minutes long;
- a timeline preview and the list of sites to block.

The defaults are 45 minutes with no breaks. The card remembers the last choices.

- *Model.* `FocusMode/FocusSession.swift` is pure: segments, `phase(at:)`, pauses, and planned
  breaks ended early. `Browser+Focus.swift` runs a 1 s timer in `.common` run loop mode.
  `focus.json` is loaded before tabs wake and written immediately on every change. It is
  rewritten if deleted or garbled, and again at quit. Finished sessions go to `focus-log.json`,
  which feeds "Today: X focused".
- *Blocking.* `decidePolicyFor` refuses main-frame loads of a blocked host or any of its
  subdomains. Hosts are lowercased, trailing dots and `www.` are stripped, and youtube.com also
  covers youtube-nocookie.com. A refused tab shows the "is resting" page instead of a blank one.
  Popups to blocked sites are refused with a toast. Tabs already open are covered and their media
  suspended. They reload at a planned break and are covered again when it ends. Embedded frames
  are deliberately *not* blocked, so class videos inside Schoology keep working.
- *Timer.* A card in the sidebar sits between the tab list and the media controls, outside the
  scroll view, so tabs scroll under it. When Sail isn't frontmost, or its window is minimized or
  hidden, a floating pill `NSPanel` (`canHide = false`) shows instead. It snaps to the nearest
  corner, which is saved, and clicking it brings Sail back.
- *Strict.* Quitting and relaunching resumes the focus. Planned breaks are free. An unplanned
  break or ending early needs the challenge (`FocusMode/FocusGauntlet.swift` plus
  `UI/FocusChallenge.swift`), which has these stages:
  1. Type an intention sentence (no paste).
  2. Answer 3 SAT student-produced-response math problems, 5 when ending early. A miss adds one,
     up to 8, and two misses lock answers for 20 s.
  3. Answer 2 reading questions.
  4. Write a short answer. The offline grader checks it first, then Claude Haiku through the
     bundled CLI. An unreadable Claude reply is asked again and never passes. Claude not being
     found, timing out or failing falls back to the offline grade.
  5. Do 2 chores, 3 when ending early: dots, switches, letter count, sorting, a 30 s hold, typing
     a code, a maze or Stroop.
  6. Breathe for 60 s (monotonic clock), then choose "Take my N minutes" or "Back to focus".

  Esc throws progress away. ⌘T, ⌘L, ⌘F and ⌘W are inert under the setup sheet and the challenge.
- *Dev hooks.* `SAIL_FOCUS_TEST`, `SAIL_RENDER_FOCUS=<dir>` (light and dark PNGs of every screen),
  `SAIL_CLAUDE_PATH`, `SAIL_FOCUS_NOW_OFFSET` and `SAIL_FOCUS_SKIP_CHALLENGE`. The last two work
  only when `SAIL_STATE_DIR` is a test store (`Store.isTestStore`, checked against the account's
  real home by path and file identity), so they can never touch a real focus.

**Owner decisions left open.**
- Blocking embedded frames.
- A clock that ignores Mac time changes for the focus itself; the challenge timers already use one.
- Saving which display the pill sits on across relaunches.

## 43. Screen Time

Window › Screen Time (also "Screen Time" in the command bar). It counts the time you actually use
your Mac, per day:
- the time in Sail, by website (host without `www.`) and by Space;
- one flat total for other apps.

Days run 4 a.m. to 4 a.m. When a focus ends, its card also shows where the time went.

- *What counts.* Time counts up to your last input anywhere on the Mac (`CGEventSource.
  secondsSinceLastEventType`, no permission), or up to sound playing in a Sail tab on screen
  while Sail is in front. After `screenTimeIdleMinutes` (default 5) without either, the time
  since the last input is left out. Locking, sleep, the screensaver and a fast-user switch stop
  it at once, and it resumes on unlock or wake. With Sail in front, time goes to the tab you're
  working in (the focused pane of a split) and the current Space. A tab on a site resting during
  focus shows Sail's rest page, so it counts as Sail. With Sail in the background, time counts
  as other apps. Nothing is counted while Sail is quit.
- *Cost.* Nothing runs per second. Sail notes the moment what you're using changes: tab switch,
  Space switch, a page committing in a visible tab, sound starting or stopping, an app switch, a
  key window change. One 20 s timer (5 s tolerance) checks for idle, and it stops entirely while
  locked or asleep. `screentime.json` is written on Store's writer queue about every 2 minutes,
  on lock or sleep, and on quit. A day is a few dozen numbers. Per-site detail is dropped after
  90 days; totals are kept for good. The window recomputes on a 30 s `TimelineView`, only while
  it is open.
- *Focus.* While a focus runs, a `FocusTally` keyed by the session ID counts its active time:
  Sail by site, and other apps. It covers only the part inside the focus's start and end. It is
  saved with the log, so a relaunch carries on. The tracker is created before the saved focus is
  restored, so a focus that ended while Sail was closed still gets its summary. At the end the
  tally becomes `FocusLog.Entry.screenTime`: top 5 sites, time on the focus's resting sites (only
  possible during breaks), and away time (the focus's length minus its active time).
- *Rules from review.* A change of what you're using commits the old one only up to your last
  input, so a page redirecting or an app popping up while you're away keeps no idle minutes.
  Lock, sleep and screensaver are separate holds, so a display waking under a locked screen
  doesn't restart counting. A single span is capped at the idle limit + 2 min (an unannounced
  sleep or a clock jump). If the clock goes back, counting carries on from the new time.
- *Window.* The day's total as a hero figure, then:
  - Sail / Other apps / Focused tiles;
  - a 7-day stacked bar of Sail (blue) and other apps (orange), from the validated categorical
    palette, light and dark; a legend, a total on every bar, a hover split, and click to pick a
    day;
  - Spaces in their own colors;
  - websites (top 8, "Show all");
  - the day's focuses.
- *Settings › Privacy.* Count screen time on/off, the idle limit (2/5/10/15 min), Show, Clear.
- *Self-test.* The tracker gets a fake clock, fake input and a fake "what you're using":
  - the 4 a.m. split;
  - 90-day trimming and a save round trip;
  - active time, an idle tail removed, coming back, a tab switch, other apps and locking;
  - a quiet page stops counting;
  - the focus summary.

  Renders: `screen-time`, `screen-time-day` and `card-summary-time` (`SAIL_RENDER_FOCUS`).

## 44. Uploads: the clipboard and recent files first

A page's file button (`runOpenPanelWith`) opens Sail's chooser before Finder, like the
Copy'n'Paste extension. It's a sheet on the browser window, `UploadChooser` in
Browser/Uploads.swift and `UploadChooserView` in UI/UploadChooserView.swift. It lists:
- *Clipboard* (⌘V): an image (a screenshot, an image copied from a page), a PDF, or files copied
  in Finder.
- *Recent* (1, 2, 3): the 3 newest files you saved.
- *Choose File…* (Return): the usual Finder panel. Esc cancels.

Clicking a row uploads it. Folder pickers (`webkitdirectory`) go straight to Finder, and so does
a request with nothing to offer. Settings › General › Uploads turns the chooser off.

- *What a page accepts.* WebKit's public `WKOpenPanelParameters` doesn't expose `accept`; the
  `_acceptedMIMETypes` / `_acceptedFileExtensions` properties do, read with `responds(to:)`. A
  MIME wildcard is a type: `image/*` → `.image`, `video/*` → `.movie`, `audio/*` → `.audio`,
  `text/*` → `.text`. Rows and the clipboard are only offered when the page takes them.
- *Clipboard privacy.* macOS asks before an app reads the general pasteboard programmatically,
  unless the access is both user-originated and paste-related. The chooser decides what to
  offer from the pasteboard's *types* only, which doesn't ask. The contents are read when you
  pick the row. ⌘V reaches the sheet through Edit › Paste (`UploadChooserPanel.paste(_:)`), which
  macOS counts as pasting, so it never asks. The read happens synchronously inside that action,
  before the sheet ends; a later run-loop turn may no longer count. Clicking the Clipboard row
  isn't a paste, so macOS may ask once. The types are checked again on ⌘V, Edit › Paste and when
  the sheet becomes key, so something copied while it's open shows up. Names and a thumbnail are shown only when Sail is
  set to Always Allow. A pasted image is saved as PNG, or JPEG for a JPEG-only site. It goes in
  `$TMPDIR/Sail Uploads/` as "Pasted Image <date> at <time>.png"; files from earlier days are
  cleared when a new one is saved.
- *Recent files.* One synchronous `MDQuery` off the main thread (about 0.2 s; the sheet waits
  for it):
  - Spotlight: anything added to a folder in the last 7 days that is either a download
    (`kMDItemWhereFroms`) or a screenshot (`kMDItemIsScreenCapture`). Because Spotlight
    remembers where a download came from, this follows downloads after the download sorter
    files them.
  - A direct listing of ~/Downloads, its folders, and the Desktop, by date added.

  Never offered: Sail's own unfinished downloads (already at their final name), installers,
  partial downloads, hidden, empty, packages, and ~/Library (except
  iCloud Drive). iCloud placeholders get an icon, not a thumbnail, so they aren't downloaded just
  to draw one. (A plain "changed this week" search was 122k results and 6 s, mostly project
  files.)
- *Downloads* now set `com.apple.metadata:kMDItemWhereFroms` (download URL, page URL; http(s)
  only), as Safari does. Finder's Get Info shows it, and the search above relies on it.
- *Rules from review.* No window (a tab not on screen): Finder from WebKit's own call, never a
  modal run inside a Task (it would hold up the main queue). ⌘W with a sheet on the browser
  window ends the sheet (`closeFrontmost`), never closes the tab behind it.
- *Not done.* Picking several recent files at once (a multi-file input takes the clipboard's
  files, or Finder).

## 45. Downloads are .crdownload until complete

A running download is written to "name.ext.crdownload" in ~/Downloads (as in Chrome) and renamed
in `downloadDidFinish`, so an installer can't be opened half-written. The download sorter already
skips partial extensions (`PARTIAL_EXTS` in sorter.py), so it waits for the rename. The list shows
the real name throughout (`Item.filename`); `Item.destination` is the partial file while running.

- *Names.* A name is chosen once, when the download starts, so that neither "name" nor
  "name.crdownload" exists or belongs to another running download. On finish, the name is checked
  again ("name 2.ext" if something took it meanwhile); the download's own partial file doesn't
  count. A name too long for ".crdownload" within macOS's 255 bytes loses the end of its base,
  never its extension or " 2".
- *Cleanup.* A failed or cancelled download's partial file is deleted, and so is one still running
  when Sail quit (deleted at the next launch).
- *Self-test.* An in-process `NWListener` sends half the file and waits, so the check sees
  "Setup.dmg.crdownload" mid-way, then "Setup.dmg"; a second download goes to "Setup 2.dmg" and
  is cancelled half-way. Everything is in a temporary folder (`Downloads(folder:)`).

**Unwanted downloads stop (2026-11-09, commit b6d947f).** Some pages saved files on their own:
- *Reddit's rate limit* answers with an empty HTTP 429 sent as `application/octet-stream`, which
  WebKit can't show, so Sail saved a 0-byte file named after the post. An error status with
  nothing to show now gets an error page instead.
- *A page can start a download only soon after you use it:* within 5 minutes of a click or key
  press in it, or of Sail opening it. Otherwise a frame's attachment, an `<a download>` or a file
  page is cancelled quietly. A frame's other files that can't be shown are always dropped.
- *Schoology's assignment PDFs* (sent as attachments, or as octet-stream behind a signed redirect)
  open in the tab rather than saving a new copy on every click. `<a download>`, Google's
  Download → PDF and print PDFs work as before.
- *Self-test:* `SAIL_DOWNLOAD_POLICY_TEST=1` replays each case against a local server
  (Dev/DownloadPolicyProbes.swift).

## 47. Local files: the address bar, sidebar drops, Finder

PDFs and the other files WebKit shows itself open in a tab: pictures (PNG, JPEG, GIF, WebP,
HEIC/HEIF, AVIF, BMP, TIFF, ICO, SVG), web pages, plain text and JSON, audio and video (MP4,
MOV, MP3, M4A, WAV). The list is `Browser.viewableTypes`, used for drops and Finder. What a page
links to or you type may also be any other text (CSS, YAML, source code), XML, a web archive or
other audio and video (`canLoad`). The rest is refused with a toast before it loads: WebKit shows
a local .docx or .rtf as its raw bytes, and a kind it can't show at all would be copied into
Downloads (and then sorted away by the download sorter).

- *Address bar.* A path or file:// URL of a file that exists opens even with spaces (school files
  are "Alex Doe - ….pdf"), in quotes, with Terminal's backslash escapes ("a\\ b.pdf"), as
  "file://localhost/…", or with "#page=3". A path that doesn't exist is still a search. A typed
  path to a kind Sail can't show, or to a folder, opens no tab; the toast says why. A typed
  symlink or alias opens what it points to; a typed file:// URL to a missing file gets WebKit's
  error page.
- *Sidebar drops.* Files from Finder dropped on a row open there (above that tab, in Today or
  Pinned), on a folder inside it (a collapsed folder opens), anywhere else at the end of Today; several files keep their
  order, the last one selected. A file already open in the Space moves to where it was dropped
  and is shown (and reloaded) instead of opened twice. Symlinks and Finder aliases open what they
  point to. The drop type (`SidebarDrop`) takes a file URL before text, since Finder's drag
  also carries the file's name as text; a tab's own drag is text as before.
- *Finder.* Open With → Sail and dropping on the Dock icon (`CFBundleDocumentTypes`, role Viewer,
  rank Alternate: offered, never made the default for those files). SwiftUI's own delegate
  answered Finder's "open documents" event with "not handled" (a window app has no document scene),
  so `AppDelegate` installs its own handler at launch. A launch from Finder works too: the browser
  exists before the event arrives.
- *iCloud.* ~/Documents is in iCloud Drive with Optimize Mac Storage, so a file can be a dataless
  placeholder. Sail reads its first byte (which makes iCloud download it) before loading it in the
  page's process: on opening, and on waking or restoring a file tab whose file was evicted since.
  If you go somewhere else in the tab while a large file downloads, the file doesn't replace it;
  a tab that sleeps (or Sail quits) while it downloads keeps its back/forward history.
- *Rules from review.* Only file tabs count as "already open" (not a web page with the same
  path). An .m3u playlist is text but WebKit would play it as a stream, so it's refused. A page's
  target=_blank link to a refused file leaves no empty tab. A file dropped on a collapsed folder, or
  already open inside one, opens that folder: a tab there has no row, so once you switched away it
  was gone (found in use). Only a drag of files Sail opens
  lights the end-of-Today line (not a folder, a .docx or a page's text). A file from Finder brings a minimized window
  back.
- *Testing.* `SAIL_FILES_TEST=1` runs these checks alone (part of the self-test too): the address
  bar forms; which kinds open; the Info.plist list matches `viewableTypes`; drops at the end of
  Today, at a row, in Pinned, with a refused .docx; the PDF and picture shown, not downloaded; an
  open file shown again; a file tab asleep and woken; a loaded .docx neither shown nor downloaded;
  a typed .docx path and a folder opening no tab; a link to a .docx leaving no tab; a symlink, a
  playlist, an open file dropped in Pinned; a collapsed folder opening to show a file's tab; a local page's link to CSS (shown) and an RTF
  (refused); a typed symlink and a missing file:// URL; Finder's drag read as a file and a tab's as text; an
  "open documents" Apple event sent to Sail itself.
  `SAIL_FILES_ICLOUD=<file>` adds an evicted iCloud file; `SAIL_FILES_LAUNCHED=<name>` checks a cold
  launch (`open -n -a build/Sail.app --env SAIL_STATE_DIR=… --env SAIL_FILES_LAUNCHED=x.pdf x.pdf`).
  A test store now downloads into its own `Downloads` folder, never ~/Downloads.

## 48. YouTube wouldn't play while signed in

- **Symptom**: signed in to YouTube, videos never played (an empty player) until blocking was turned off for youtube.com. Signed out, everything worked.
- **Cause** (tested on the signed-in profile, one part at a time): the YouTube ad script (section 41). YouTube notices each of its three parts on its own: stripping the ad schedule (even with the hooks in place and nothing stripped), skipping a playing ad, and hiding ad boxes with CSS. Any one of them makes the player report `playabilityStatus: ERROR`. The filter-list rules alone are fine (the ad plays, then the video).
- **Fix**: the script does nothing while you're signed in (a `SAPISID` / `__Secure-3PAPISID` cookie is present; only the name is checked). Signed in, YouTube shows its ads; filter rules still block trackers there. Signed out, ad blocking works as before.

Self-test adds: the script runs signed out and stays off with a dummy sign-in cookie.

## 49. Classes: each class's sites below Pinned, on schedule

A Space can have classes (⌘T "classes", Edit Space › Classes…, or right-click below Pinned). Each
class has a name, an SF Symbol and a colour, when it meets, and its sites. While a class meets, a
section between Pinned and Today shows its sites as rows that look like pinned tabs. When the
period changes the section switches by itself.

- *Per Space.* Sites are tabs, and tabs belong to a Space, which has a profile (Schoology is
  signed in on the School profile). The schedule settings live with the classes
  (`SpaceRecord.classes`, optional, so older files load). `ClassesRecord` never throws while
  decoding: a bad class, meeting or site drops alone (`Lenient`), and odd values fall back.
- *Sites are tabs kept for good.* A class site has `pinnedURL` set, so it behaves like a pinned tab:
  it's asleep until clicked, ✕ unloads it, and the ↩ arrow goes back to the class's page. It is the
  same tab every time the class comes round, never a duplicate. `Space.allTabs` includes every
  class's sites, so close, find, sleep, focus blocking, splits and extensions all see them.
  `Space.orderedTabs` (⌘1–9, next/previous tab) has Pinned, the class section's rows, then Today.
- *Schedule* (`Model/Classes.swift`, pure). A meeting has days, a start and an end. Weekly
  schedules use weekdays. Rotating schedules use A/B (up to six letters), counted by school days
  (Monday to Friday, not days off) from "Today is A". Both day sets are stored, so switching
  between the two kinds loses nothing. The sidebar's choice:
  1. the class meeting now (if two overlap, the one that started later);
  2. else one you just left, while the passing period is 15 minutes or less, until the next class
     shows;
  3. else one starting within the lead time (0/2/5/10 min, default 5).

  The lead only fills free time; it never cuts into the class you're in.
- *Clock.* No 1 Hz timer: one `.common`-mode one-shot timer to the next start, end or lead in any
  Space, at most the next midnight. It refreshes on wake, screen wake, clock and time-zone
  changes, a new day, and Sail becoming active (timers don't run during sleep). Every edit
  refreshes too.
- *Between classes* a slim row says "Next: Chemistry · 10:05 AM", "Tomorrow: …" or "Mon: …". Click
  it to open that class early. Right-click it (or use its ••• menu) for:
  - Show Class ▸
  - No School Today/Tomorrow (the next school day once today's classes are over)
  - Off Schedule Today: for a minimum day or finals. Nothing switches by itself; the row offers
    today's classes in their usual order, and the header gets a → Next Class button.
  - Today is ▸ A/B
  - Edit Classes…
- *Showing another class* (a sub, studying early): it holds while the schedule would still show
  what it showed when you picked it, and only that day. So it ends when the next class starts, or
  at midnight. The header's ↩ goes back to the schedule.
- *Tabs moving.* Drag a tab onto the class (header, rows or the end) to move it in, or right-click
  › Add to Class ▸, or ⌘T "Add Tab to <class>". The same site twice is refused. Drag a site out to
  Today or Pinned, or Remove from <class>, to take it out. Pin/Unpin (⌘D) leaves class sites
  alone. Move to Space opens a copy in the other Space and keeps the class site. If the bell goes
  while you're on a class's site (or you pick one in ⌘T), it keeps a row in the section, with its
  class's badge, until you switch away. A split of class sites stays drawn the same way.
- *Editor* (`UI/ClassesEditor.swift`, a sheet like Edit Space; changes apply at once):
  - *Week page*: Same every week / Rotating; Today is A/B; how early sites show; a timetable of
    coloured blocks (click one to edit it, overlaps are flagged); days off as ranges ("Add Days
    Off…" for a break); Pause.
  - *Class page*: name, meeting rows, sites, icon and colour.
    - A meeting row is day chips plus start and end. One row covers "Mon, Wed, Fri 8:25–9:55";
      "Add Time" picks the days not covered yet. The 🕘 menu offers start–end pairs other classes
      already use (the bell schedule).
    - Times read as typed: "825", "8.25", "2:30p". Without am/pm, 1–6 o'clock is the afternoon,
      and an end before the start gets 12 hours added.
    - Sites: type an address, Add Open Tab ▸, or drag in the sidebar.

  Done isn't Return, so Return stays with the text fields.
- *Classes drawer.* Below the section (the class showing, or the Next line) a small "Classes ›"
  row opens to a folder per other class (`Space.drawerClasses`), each listing its sites as quick
  links. Clicking one (`openFromClassDrawer`) opens a new tab in Today at the page that site was
  last on; the class keeps its site. A site that was in a split hands its place in the split to
  the new tab, so the split comes along, and the site goes back to sleep. A tab already open on
  that page is reused. Opening from the drawer keeps it open (to open several); switching to any
  other tab packs it up (`Space.selectedTabID` didSet → `packUpClassDrawer`). Not saved: it
  starts packed up. A tab dropped on a folder joins that class; right-click a folder for Show Now
  and Edit, a link for Remove from Class.
- *Bell schedule* (`ClassSchedule.periods`, `BellPeriod`). Your school's periods and breaks,
  each with its own times on each kind of day. A new Space has none: add them on the Bell Schedule
  page, or give each class its own times. Add Period (`addPeriod`) starts Monday to Friday, right
  after the period before it.
  - A class picks its period (class page › Period) and meets whenever the period does, plus any
    "Also meets" times of its own (a lab after school). `Space.meetings(of:)` / `classTimes`
    combine the two, so the clock, ⌘T, the timetable and the overlap warnings all follow.
  - Add Class (same-every-week schedules) takes the next free period and is named for it
    ("Period 3") to rename; with no classes, "Add Period 1–N" makes one per period.
  - Setting a class to None keeps its period's times as its own; setting it back doesn't double
    them. Removing a period does the same for its class.
  - Breaks no class takes are named between classes ("Lunch · until 2:10 PM" above "Next: …"),
    but only once a class uses a period, so hand-timed classes never see them. They never show
    or hide anything; their start and end only wake the clock.
  - A file saved before bell schedules has no periods.
- *Rules from review* (a design review and an adversarial review of the code, each finding checked):
  - A class picked during the next class's lead gives way when that class starts.
  - A passing period is measured to the next class's start, not its lead, so a 25-minute lunch
    doesn't hold the morning class.
  - On a day off, "No School" and "Today is" move on to the next class day once that day's usual
    classes are over. "Saturday is A" anchors the rotation on Monday.
  - A typed end is read again when the start changes, and typed am/pm is taken as written. A
    meeting saved ending before it starts stays that way (it never meets) instead of becoming a
    one-minute class.
  - Off schedule, "next" still follows the clock.
  - Paused, a class site you have open keeps its row.
  - A split drawn with a Today or Pinned pane stays there.
  - Rename/reveal doesn't switch classes for a pane already on screen.
  - Pin/Unpin and Add to Class act on the tab's own Space (a split can show another Space's tab).
  - Moving a site out of a class resets its archive clock.
  - ⌘T rows use class ids, not titles, so two classes can share a name; new classes get an
    unused "Class N".
  - Timetable blocks take clicks where they're drawn.
- *Self-test.* `SAIL_CLASSES_TEST=1` runs these checks alone (also part of `SAIL_SELFTEST`), with
  a fake clock and Pacific time. The pure checks:
  - the lead, the passing period, lunch, a long lead not cutting in, the day after DST ends;
  - Friday to Monday, a day off, an off-schedule day;
  - A/B across a weekend and a day off, re-anchoring, three-day rotations, an anchor years ago;
  - typed times, and garbled saved data.

  The live checks run in a School Space:
  - sites asleep until clicked, the one timer's fire date;
  - the class switching with your page keeping its row, the same tabs reused;
  - "Show" holding and ending, an evening pick lasting until midnight, off-schedule picking;
  - No School, Pause;
  - drag in and out, Add to Class with a duplicate, Pin and ✕, Move to Space, removing a site;
  - ⌘T rows, the editor, a save round trip.

  `SAIL_CLASSES_RELAUNCH=1` on the same state dir then checks, after a real relaunch, that the
  classes, a split with a class site and the selected class site came back. Renders
  (`SAIL_RENDER_FOCUS`): `classes-section`, `-selected`, `-picked`, `classes-next`,
  `classes-tomorrow`, `classes-off-schedule`, `classes-editor-week`, `-class`, `-rotating`, and by
  period: `classes-advisory`, `classes-lunch`, `classes-drawer`, `classes-editor-week-bells`, `-bells`, `-period`.
  The bell checks: (on a made-up schedule) none at first, periods 4/5 on each day, Friday's
  5-minute passing, Advisory and Snack on Wednesday, Friday lunch, breaks only once used, saving;
  live, Add Period, Add Class by period, lunch on Tuesday, None and back, removing a period.

## 50. Sign-ins inside embeds (FRCDesignApp in Onshape)

- **Symptom**: the FRCDesignApp panel in Onshape showed "Failed to Authenticate in Safari … unless you manually disable 'Prevent cross-site tracking'", with that setting already off.
- **What the app checks** (its source, frcdesign/FRCDesignApp `onshape-oauth.ts`): the whole OAuth round trip runs inside Onshape's iframe. `/auth/sign-in` stores the OAuth state in a cookie (`__Host-frc-design-app-login`, `SameSite=None; Secure; Partitioned`) and redirects to oauth.onshape.com, which comes back to `/auth/callback`. If the cookie isn't there, the app shows that page to any browser whose user agent looks like Safari (others get a generic cookie error). No Storage Access API and no popup are involved, and the user agent only picks which error page to show.
- **Cause**: a third WebKit cookie switch. With tracking prevention and third-party cookie blocking both off, the store's *accept policy* was still "only from the main document's domain": a frame could send cookies it already had, but couldn't *set* one for a site never visited at the top level. The frame's Set-Cookie was dropped. Measured on the real server in a test store, before: no cookies stored in the frame at all; after: the login cookie is stored, then read and cleared by the callback.
- **Fix**: `Profile.setPreventsCrossSiteTracking` also sets the accept policy (private `_setCookieAcceptPolicy:`): Always when the setting is off, the WebKit default when it's on. Like the other two switches, it applies to every profile at launch and when the setting changes.

Self-test adds (`Dev/EmbedSignInProbes.swift`, alone with `SAIL_EMBED_SIGNIN_TEST=1`): a frame on localhost inside a 127.0.0.1 page signs in through a 127.0.0.1 "identity provider" and back. Under WebKit's default policy the callback finds no cookie (the failure); with Sail's setting it's signed in. `SAIL_FRAME_COOKIES=<url,…>` lists the cookies a test store holds after each page (names and attributes, never values).

## 51. PDF tools
WebKit's own viewer shows PDFs (local files and links). It already did find and printing, and
still does both. What was missing:
- *Go to Page* (Edit › Go to Page…, ⌥⌘G as in Preview, or "Go to Page" in ⌘T on a PDF tab): a
  bar where the find bar goes, "Page [  ] of N". Enter jumps, Escape closes, a page past the end
  says "No such page". It jumps by replacing the URL's fragment with `#page=N`, which the viewer
  follows within the page. `location.replace` adds no Back steps, and replacing it with `#` first
  makes the same page work again after you scroll away. The tab's URL keeps `#page=N`, so a
  restored tab opens at that page. Outside a PDF the shortcut only shows a toast.
- *Page count:* read from the file for a local PDF. A web PDF is fetched again with the tab's
  cookies, so a signed-in site's file works too. If it can't be read, the bar shows no count and
  takes any page.
- *Recognising a PDF:* WebKit's `_isDisplayingPDF`, checked at commit and finish, falling back to
  the main frame's response type. `Tab.isPDF`.
- *Export as PDF…* on a PDF tab saves the original file under its own name, not a re-print.
- *Zoom* (⌘+ / ⌘−) works on local files. It used to do nothing, because the level is remembered
  per site and a file has no site. Now it zooms and nothing is remembered.
- *A PDF loaded in a background tab* (two dropped at once, the first one) was laid out as a
  sliver and stayed that way. Resizing, zooming or jumping didn't fix it; only a reload did. So a
  PDF that finishes loading outside the window is reloaded once when it joins the window.
- *The viewer's download button* did nothing. WebKit's PDF button bar (`WKPDFHUDView`: zoom,
  Open in Preview, download) passes the file's bytes to the UI delegate's
  `_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:` and leaves saving to the
  app, as Safari does. Sail had no such method. Now it saves the PDF into Downloads under a free
  name (through a .crdownload, as with any download) and lists it in Downloads. If the save fails,
  a toast says so.
- *⌘+ on a PDF* sometimes did nothing: WebKit can report 100% as 0.9999999999999999, and the
  0.001 margin stepped "up" to 1.0. The margin is now 0.01 (the steps are at least 0.05 apart).
- *Find* and *Print* needed no change: `WKWebView.find` searches the PDF's text, and WebKit's print
  operation prints every page.
- *Not possible:* showing the page you're on. WebKit doesn't expose it.
- *Testing.* `SAIL_PDF_TEST=1` runs these checks alone. They're also part of `SAIL_FILES_TEST` and
  the full self-test. They cover: a web page isn't a PDF and a PDF is; Go to Page in a page only
  shows the toast; the bar opens with the page count; page 9 and page 0 are refused; a jump lands
  (snapshots differ, no Back steps); page 1 then page 3 again; the bar closes on a tab switch;
  find hits and misses; a print to file has every page and its text; Export's bytes and file name;
  zoom on a file isn't remembered; a background-loaded PDF is full size when shown; the download
  hook saves the original bytes into the test store's Downloads under the file's name; and when
  the button bar is there (not always in a test launch), pressing its download action does too.

## 52. Video full screen that always comes back

- **Symptom**: YouTube full screen was "very inconsistent": sometimes the page went gray and
  stayed gray until Sail was quit and reopened.
- **How WebKit does it** (macOS 27): for element full screen it moves the WKWebView into its own
  window (`WebCoreFullScreenWindow`, a Space of its own), leaves a placeholder where the web view
  was, and saves *that spot's* layout constraints. Leaving, it puts the web view back in the
  placeholder's place and re-activates the saved constraints.
- **Causes, reproduced with a local `<video>` page in a test store:**
  - The spot was Sail's `WebViewContainer`, a SwiftUI holder that comes and goes with the layout.
    A tab switch during full screen made the container show the other tab (removing the
    placeholder), so WebKit put the page back *nowhere*: no window, no superview. Since §34,
    `claim()` refused to take a web view back while `fullscreenState` wasn't `.notInFullscreen`,
    and nothing looked again when full screen ended: the gray holder background, for good.
  - A layout change during full screen that replaced the container (sidebar hidden, the tab
    joining or leaving a split) crashed Sail on the way out: WebKit re-activated constraints to
    the freed container (`EXC_BAD_ACCESS` in `-[WKFullScreenWindowController
    _continueExitingFullscreenAfterPostingNotificationAndExitImmediately:]`).
  - ⌘W in full screen took the "other window" branch of `closeFrontmost()` and asked WebKit's
    full-screen window to close itself, rather than closing the tab.
- **Fix**:
  - Each tab has a `PageHolder` (BrowserView.swift), a plain view made with its web view and kept
    as long as it lives (`Tab.pageHolder`). Containers on screen show the holder, never the web
    view itself, so WebKit's placeholder and saved constraints always belong to a live view that
    moves with the tab. The page comes back wherever the tab is shown, and `claim()` no longer
    needs the full-screen guard.
  - The holder watches `fullscreenState`: when full screen ends it makes sure the web view is back
    in it, pinned, with nothing left on top (WebKit's placeholder), in case WebKit didn't.
    Containers check the same thing whenever they update.
  - A tab or Space switch while a video on screen is full screen ends full screen first and
    switches once WebKit has put the page back (2 s at most; only the latest switch asked for
    meanwhile happens). Switching at once sent WebKit back to a spot no longer on screen. Full
    screen is ended the way Esc ends it (`Tab.leaveVideoFullScreen`: `cancelOperation:` to
    WebKit's window), not with `closeAllMediaPresentations`, which takes WebKit's teardown path:
    the page didn't come back and the browser window stayed covered (occluded, so the page was
    "hidden" and refused full screen again). Focus mode blocking a resting site that's full
    screen uses the same exit. Auto picture in picture then floats a still-playing video as for
    any switch.
  - ⌘W in WebKit's full-screen window closes that tab (as in Safari). That window is closable,
    so the old branch really closed WebKit's window out from under the page.
  - Closing a tab in full screen (⌘W, its close button) stops its sound at once, leaves full
    screen the Esc way, and closes the tab once WebKit is out (2 s at most). Putting one to sleep
    any other way (Unload, archive, a class switch) makes the tab asleep at once but keeps the
    page and its holder until WebKit is out, then closes it. Closing a page *in* full screen
    (`closeAllMediaPresentations` + `_close`, as before) left WebKit's empty full-screen Space up
    over the window. The hibernator never sleeps a page in full screen.
- **Self-test** (`Dev/FullscreenProbes.swift`; alone with `SAIL_FULLSCREEN_TEST=1`, also in the
  full self-test; needs a real window, which it floats above other apps while it runs): a player
  `<div>` with a `<video>` goes full screen with the Fullscreen API, and after each case the page
  must be in the browser window, in its holder, laid out at the holder's size, visible, painting
  (animation frames), out of full screen, with no WebKit full-screen window left. Cases: in and
  out 5 times; Esc; ⌃Tab during full screen (and full screen again after coming back); ⌘W (the
  next tab and the ⇧⌘T-reopened one whole); sleep during full screen and wake; the sidebar and a
  split changing meanwhile; in a split pane and the split ending meanwhile; inside a full-screen
  browser window (page exit, then Esc), window still full screen after. `SAIL_FULLSCREEN_YOUTUBE=<watch
  url>` adds YouTube itself (signed out, in a test store): in with its own button three times, out by
  the button, Esc and a tab switch. The runs need nobody using the Mac and no screensaver: a
  covered window makes the page "hidden", and WebKit then refuses full screen. The owner's
  Vorssaint app (`com.vorssaint.utils`) sends a test copy of Sail a Quit Apple Event partway
  through some runs (the test then stops with no summary). With SAIL_FULLSCREEN_VERBOSE=1 the
  test logs who sent a quit, and why the window didn't take full screen when it doesn't. `SAIL_FULLSCREEN_VERBOSE=1` prints what the page holder chain and
  windows look like when a check fails.

## 53. Screen sharing, website notifications, location

The three biggest everyday gaps left (AUDIT A#6, A#7, A#15). All three turned out possible on
macOS 27.2's system WebKit, through private hooks found by listing the Objective-C runtime and
WebKit's exported C functions, then tried end to end in a standalone prototype before Sail.

**What WebKit offers (and doesn't).**
- Prompts are private `WKUIDelegate` methods: `_webView:requestDisplayCapturePermissionForOrigin:
  initiatedByFrame:withSystemAudio:decisionHandler:` (answer 0 no, 1 screen picker, 2 window
  picker), `_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:`, and for
  location the private `_webView:requestGeolocationPermissionForOrigin:…` plus macOS 27's new
  public `webView(_:requestGeolocationPermissionFor:initiatedBy:decisionHandler:)`. With both
  implemented, WebKit 27.2 calls only the public one, once per request. The private one's answer
  is a `WKPermissionDecision` number (1 grant, 2 deny), not a yes/no: a `false` would arrive as 0,
  "prompt", and WebKit would ask again with its own alert (found in review; macOS 15.4–26 only).
- Showing notifications and supplying positions have no Objective-C API on macOS: WebKit's C API
  does it (`WKNotificationManagerSetProvider`, `WKGeolocationManagerSetProvider`, exported by
  WebKit.framework but not in the SDK), looked up at run time (`WebKitC.swift`); a missing
  function turns the feature off instead of crashing.
- **Every `WKWebViewConfiguration()` has a process pool of its own** on macOS 27 (none is
  `_sharedProcessPool`), each with its own notification and geolocation manager. So Sail attaches
  both providers to each tab's configuration in `Space.makeConfiguration`, before its web view
  exists; popups share their opener's pool. (A first try used one pool for everything: it was
  freed at once and crashed Sail at launch.)
- WebKit doesn't find positions itself on macOS (it doesn't link CoreLocation): without a
  provider, "find me" never answers.
- WebKit asks for location and capture only for a page on screen; a background tab's request
  waits until you look at it.
- In a non-persistent data store WebKit refuses notification permission without asking. Real
  profiles are persistent; the self-test uses a throwaway on-disk store.
- Web Push (notifications with the tab closed) still needs Apple's `webpushd` entitlement: not
  possible. Page and service-worker notifications while the tab is open work.

**Screen sharing** (Meet's Present, Zoom on the web). `getDisplayMedia` reaches a sheet on the
tab's window: "Allow meet.google.com to see your screen?" ("…and hear its sound?" when the page
asks for system audio) with Share Screen…, Share Window… and Don't Allow (Esc). macOS's own picker
then asks what to share; the first time, macOS asks to allow Sail under Privacy & Security →
Screen & System Audio Recording (`NSScreenCaptureUsageDescription` added). The answer is kept per
site until quit (`Browser.screenSharePermissions`, beside the camera/mic answers), so a remembered
Share goes straight to that picker. A framed site is asked for as itself ("zoom.us (in
example.com)"), like the camera. `_setScreenCaptureEnabled` is set explicitly (already the default).

**Website notifications** (Gmail, Calendar, Schoology, Slack; `SiteNotifications.swift`).
- Asking: "Allow mail.google.com to show notifications?" Allow / Don't Allow. Unlike camera/mic,
  answers are kept **on disk** (`Settings.notificationSites`, per origin as WebKit writes it,
  e.g. `https://mail.google.com`): WebKit seeds `Notification.permission` for every new page from
  this list and Gmail reads it at load, so forgetting at quit would mean Gmail asking every launch.
  Each answer reaches already-open pages (`DidUpdateNotificationPolicy`); WebKit asks again on each
  `requestPermission()`, which Sail answers from the list without a sheet. No window → no, not kept.
- Settings → Privacy → **Website Notifications** lists the answered sites, Allowed / Not allowed,
  each with Remove (the site asks again; open pages go back to "default").
- Delivery: UserNotifications. Title, the site as subtitle, the body; one thread per site; a
  re-sent tag replaces the old notification, as in other browsers. macOS is asked for permission
  the first time you click Allow for any site (never at launch); if macOS says no, a toast says so.
  Banners show while Sail is in front too. `close()`, the tab closing or sleeping, and dismissing
  in Notification Center all reach the page (onclose).
- Clicking one brings Sail forward, switches to the tab that sent it (its Space too), and runs the
  page's onclick (Gmail opens the message). That tab gone → another tab of the site, else the
  site in a new tab (also when that tab has since gone to another site); from an earlier launch →
  just Sail in front. In another Space, the tab becomes that Space's tab and only the Space switch
  runs, so a video full screen here still ends first and the switch isn't lost. Service-worker notifications
  (`registration.showNotification`) work too; their click reaches the worker.
- During Focus, sites Focus is resting don't notify.
- **Tabs on sites allowed to notify don't fall asleep on the timer** (`Hibernator.sweep`):
  sleeping closes the page, which takes its notifications out of Notification Center and stops
  new ones, so a background Gmail went quiet after 30 minutes. Memory pressure still sleeps them.
- `navigator.permissions.query({name: 'notifications'})` said "prompt" even when allowed: a tiny
  page script answers it from `Notification.permission`, notifications only (WebKit's
  `_webView:queryPermission:` would have to answer camera, microphone and location too).
- Test copies (`SAIL_STATE_DIR`) never touch Notification Center.

**Location** (Maps' "find me", store finders; `Location.swift`). "Allow maps.google.com to use
your location?" Allow / Don't Allow, kept per site until quit like the camera. Positions come from
CoreLocation through WebKit's geolocation provider: macOS is asked for "when in use" the first
time a site you allowed starts looking; accuracy follows `enableHighAccuracy`; altitude, heading
and speed pass through when valid; updates stop when no page in a pool is watching. If macOS says
no, pages get error 2 and Sail says once per run where to allow it (Privacy & Security → Location
Services, with an Open System Settings button). `NSLocationUsageDescription` and
`NSLocationWhenInUseUsageDescription` added.

**How it was built.** Research and the shared base here; then the two parts in parallel, each in
its own worktree (notifications; screen sharing + location), merged, and a read-only review
(three reviewers, each checked by a skeptic) whose four confirmed findings are fixed above.

**Self-tests** (also in the full self-test; local loopback server, `localhost` and `127.0.0.1` as
two sites; the macOS side is stubbed: WebKit's mock screens/windows, a fake position source, a
recording Notification Center, so nothing real is captured, located or posted):
- `SAIL_SITE_PERMISSIONS_TEST=1` (`Dev/SitePermissionProbes.swift`, 15 checks): usage strings in
  the bundle; Share Screen / Share Window / Don't Allow / remembered / a framed site; location
  Allow with every field, remembered, watch + clearWatch start/stop, high accuracy, Don't Allow
  (error 1), the private callback answering 1 or 2 (called directly), a framed site and two frames asking at once (one sheet), two watchers in one tab,
  macOS saying no (error 2, one sheet).
- `SAIL_NOTIFICATIONS_TEST=1` (`Dev/NotificationProbes.swift`, 16 checks): starts at default;
  sheet → Allow → granted, kept, macOS asked once; permissions.query agrees; delivery with title,
  body, site, tab and onshow; a click switches tab and Space and runs onclick; close(); a new tab
  (new process) sees granted at load; a re-sent tag replaces; closing the tab clears; Don't Allow
  remembered with no second sheet and nothing delivered; Remove in Settings; encode/decode;
  Focus drops; a service worker's notification and click; the timed sleep skips an allowed
  site's tab; a click after its tab went to another site opens the notification's site.
- Sheets need the window on screen; without it those checks print SKIP.
- Full self-test after all of it (2026-11-10, installed build): 448 checks pass; the only skips
  are two older checks that need the window in front. A run while the screen was locked failed
  only the window checks (focus, PiP, full screen, downloads, PDF), as expected.

**Not verified** (needs the real thing, not a test): macOS's real screen/window picker and the
Screen Recording prompt; real CoreLocation fixes and the Location Services prompt; real banners in
Notification Center and the macOS notification prompt for a self-signed Sail (the owner's notes
say macOS 26+ silently drops notifications from apps it doesn't trust, so check Gmail once on the
installed app); a click that launches Sail from quit; Meet, Zoom, Gmail, Calendar, Schoology,
Slack and Maps themselves (no sign-ins by rule). Notification icons aren't shown (Notification
Center needs a file attachment) and `silent` is ignored. Extension pages get neither provider.

## 54. Video full screen going black

**Status: fixed (2026-11-10).** The owner reported YouTube full screen "blacking out randomly"
even with section 52 in.

**Cause:** pausing a video in full screen (you, or YouTube buffering) makes WebKit start Live
Text on the paused frame: VisionKit's `VKCImageAnalysisOverlayView` goes into the web view, and
as it does WebKit's layer host (`WKFlippedView`, the view that shows the page's layers) shrinks
to 0×0. It never grows back, so the full-screen Space stays black even after the video plays
again, until you leave full screen. The page itself is fine the whole time (frames keep being
presented). Found with the diagnostics below: the owner's mark showed the 0×0 layer host and the
overlay; a YouTube test (pause, resume) reproduced it and real screenshots showed black.

**Fix:** PageHolder watches the layer host while its page is full screen (frame-change
notification, plus a 0.5 s check in case WebKit swaps the view) and puts it back to the web
view's size, logged as `[repair]` in the full-screen log. Turning Live Text in videos off
instead (WebKit's `TextRecognitionInVideosEnabled` feature flag) does not work: WebKit then ends
the page's process the moment a video pauses (the page still sends the analysis message, and
the app treats it as invalid). Self-tests: check 9 collapses the layer host by hand and expects it
back at once; the YouTube check (`SAIL_FULLSCREEN_YOUTUBE`) pauses and resumes in full screen and
expects the layers to fill the screen.

### How it was found

What was checked (2026-11-10):
- Crash reports and the unified log: no WebContent or GPU process crash or jetsam kill in the
  owner's own Sail for as far back as the log goes (the four `reason=Crash` page terminations
  that day were test copies). So a crashed page isn't the usual cause.
- The owner's session at 17:14–17:17: one 2-minute full screen, then quick out/in cycles at
  17:16:21–17:16:40 (5 s, 6 s, 1 s), after the video's renderer was swapped and playback paused
  at 17:16:19. WebKit's own log shows nothing wrong (no visibility change, no process event).
- An experiment probe (`SAIL_FULLSCREEN_EXPERIMENT`, Dev/FullscreenBlackProbes.swift) put a local
  video in full screen and tried each suspect: re-activating the tab, app switch notifications,
  Sail's picture-in-picture call, killing the GPU process, killing the page process. None broke
  it. Killing the page process ends full screen cleanly (WebKit takes the page back, no window is
  left) and Sail reloads it; that's now a self-test (check 9 of `SAIL_FULLSCREEN_TEST`).
- Window captures (`CGWindowListCreateImage`) of WebKit's full-screen window are always black:
  the video layer isn't in them. A real screenshot showed the video playing. So "black" can't be
  detected from inside Sail by looking at pixels.

Diagnostics (Browser/FullscreenDiagnostics.swift), on by default for now:
- `~/Library/Logs/Sail/fullscreen.log` (`SAIL_STATE_DIR/fullscreen.log` for test copies; rotates
  at 20 MB): full-screen state changes with where the page is; once a second during full screen
  and for 10 s after, the page's window, WebKit's full-screen windows, the browser window
  (occluded, other Space, key); every 2 s the video as the page sees it (playing, frames reaching
  the screen in 0.5 s, dropped frames, what element covers its center, YouTube's player classes
  and error text); app, Space, display sleep, lock, screen and memory-pressure events; and Sail's
  own actions that could touch the page (tab switch, sleep/wake, picture in picture, leaving full
  screen, the page holder moving the page, content blocker reloads, focus blocks, page process
  ending with the reason via `_webView:webContentProcessDidTerminateWithReason:`).
- Help › Mark Full-Screen Problem (⌃⌥⌘M, works from inside full screen): a dump of every window,
  the view chain, the page, and a picture of Sail's windows on screen (in `fullscreen-shots/`).
- Off with `defaults write io.github.purabola.sail SailFullscreenDiagnostics -bool NO`.

For a future problem: press ⌃⌥⌘M when it happens, then read the log plus WebKit's unified log
for that minute (`log show --start … --predicate 'process == "Sail" OR process CONTAINS "WebKit"'`).
Samples now include the web view's own subviews (layer host size, overlays).

## 55. Auto picture in picture only when the window is out of sight

**Status: done (2026-11-10).** Auto picture in picture floated the playing video whenever Sail
stopped being the active app, so clicking an app on another display popped the video out of a
window you could still see. Now it follows the window: a video floats when Sail isn't in front
*and* its window can't be seen (entirely covered, minimized, or in another Space; checked 0.4 s
after the app switch, when the other app's window has come forward, and on every occlusion
change of the browser window). It comes back into the page when the window shows again or Sail
comes back in front. Tab and Space switches inside Sail still float as before. Self-test:
`SAIL_PIP_FOCUS_TEST` (another app in front with the window visible: stays; minimized: floats;
restored: back).

## 56. Picture in picture crashing Sail

**Status: fixed (2026-11-10).** Sail aborted (Sail-2026-11-10-211952.ips: an uncaught
`NSInternalInconsistencyException`, "dismissViewController:: Error: maybe this view controller
was not presented?") inside `-[WebVideoPresentationInterfaceMacObjC exitPIP]`, called by WebKit
when the page's process tells it to leave picture in picture. The fullscreen log just before
shows Sail toggling the YouTube tab's PiP on, off and on within 330 ms (app switches through
Vorssaint and 1.1.1.1 at 21:19:24, before section 55's change), then off again at 21:19:41;
the page's next exit came 8 s later. WebKit's `exitPIP` dismisses its video view whenever its
own PiP state says "entered" (2), even when that view is no longer presented by the PiP view
controller, and AppKit's assertion throws.

Fixes:
- **One PiP change at a time** (`Tab.pictureInPicture`): after Sail turns PiP on or off, a new
  request waits until that change has finished (1 s, plus up to 1 s more for WebKit to reach
  it), and only the latest request asked for meanwhile happens. On/off/on in 400 ms is just "on".
- **Exit guard** (`Browser/PiPGuard.swift`): `exitPIP` is wrapped. When the state says entered but
  the video view isn't presented by the PiP view controller (the crash's case), it marks the PiP
  as closing and calls WebKit's own `pipDidClose:` instead of dismissing (the page gets its
  video back inline). All other exits go to WebKit unchanged. If the class, method or ivars
  change in a later WebKit, the guard isn't installed.
- Auto PiP on a window occlusion change waits 0.3 s and floats only if the window is still
  hidden (occlusion flickers while windows move); the videos that were playing when it was
  hidden are the ones that float (a hidden page can stop reporting playback).
- The hibernator never sleeps a tab whose video is in PiP.

Self-test `SAIL_PIP_CRASH_TEST` (~30 s, needs the network for MDN's sample video): rapid
on/off/on/off/on settles on "on" with WebKit's PiP whole; the crash's half-open PiP (WebKit's
video-view controller swapped for one the PiP never presented) followed by the page leaving
PiP while its tab is hidden, which the guard catches (with `SAIL_PIP_NO_GUARD=1` the same run
aborts with the owner's exception in `exitPIP`); and closing, sleeping and navigating a tab
whose video is in PiP.

## 57. Video full screen black: the web view itself at 0×0

**Status: fixed (2026-11-10), cause partly inferred.** The owner's second mark (21:30:30, on a
build that already had section 54's fix) is a different failure from section 54. From the entry at 21:30:17 on,
every full-screen entry left the **web view** 0×0 inside WebKit's full-screen window (WebKit's
layer host was 0×0 too), while YouTube kept playing (`frames 15 paints 30 in 0.5 s`). Section
54's repair skipped it because it only resizes the layer host inside a web view that still has
its size. Full screen had worked at 21:26–21:29 (four Live Text collapses, each repaired); in
between, the inline page grew from 1014×804 to 1204×907 and YouTube moved on to the next video.

What is known: in WebKit's full-screen window the web view keeps Sail's
`translatesAutoresizingMaskIntoConstraints = false` (set in `PageHolder.attach`) and has no
constraints to the window (measured: 0, with 4 to the holder inline). So its size holds only
while nothing makes Auto Layout solve it. Once something does, the web view becomes 0×0 and the whole Space
is black. The trigger wasn't reproduced; the likely candidate is VisionKit's Live Text overlay
(`VKCImageAnalysisOverlayView`, present in the 0×0 entries) bringing Auto Layout into the web view.

Fix: `PageHolder.keepLayerHostFilling` (the same frame-change watch and 0.5 s timer as section 54)
also keeps the web view filling WebKit's full-screen window once full screen is fully entered
(not during WebKit's entry animation), logged as `[repair] the web view was 0×0 in WebKit's
…full-screen window: resized`. Self-test: full-screen suite check 9b (an overlay pinned to the web view with constraints, the web view
forced to 0×0, a layout pass: back to the window's size at once, and the page whole afterwards).
The suite also showed the web view collapsing by itself when the page's process ended during full screen (check 10), caught by the same repair. If the black screen comes back, the log will show whether this repair fired.

## 58. Memory window: what each page uses, and freeing it

**Status: done (2026-11-11).** The owner saw Sail at about 2.3 GB with 4 live page processes, one
of them near 1 GB (a heavy site like YouTube or Docs), and asked for "a small list of running
processes and memory usage, as well as quick items like 'free up space' by pruning the x amount
of oldest processes".

**Where:** a compact window, **Window › Memory** (rebindable in Settings › Shortcuts, no default
key), also ⌘T "Memory". Kept small on purpose (the owner: "a small, lightweight 'task manager'"):
one window, the list, and a few buttons. A window rather than a popover, like Screen Time and History, so it can stay open beside the
page while you free things. Time in it counts as Sail's own in Screen Time.

**What it shows** (`Browser/ProcessMemory.swift`, `UI/MemoryView.swift`):
- The total at the top, with a bar split by process (pages blue, an unusually large one orange,
  Sail, graphics, networking, the rest), and "N awake · M asleep".
- **Pages:** one row per page process, largest first: its tab's title (and "and 1 more" when a
  popup shares its opener's process), Space, when it was last used ("used 50 min ago", "on
  screen"), and its memory, with a bar behind the row comparing it with the biggest page. A page
  over 1 GB, or over 600 MB and three times the middle page, is orange, says "unusually large"
  and offers **Reload** up front. Page processes no tab owns (one closing, prewarmed, an
  extension's page) are one row.
- **Sail and WebKit:** Sail itself, Graphics (WebKit's GPU process), Networking, and other
  helpers macOS counts as Sail's (Metal's shader compiler, Safari's platform helper).
- **Asleep:** tabs without a process, collapsed by default, each "asleep, 0 MB".

How it's measured: every process whose *responsible* process is Sail
(`responsibility_get_pid_responsible_for_pid`, looked up with dlsym; WebKit's XPC services are
launchd's children, not Sail's, but Activity Monitor groups them the same way), each read with
`proc_pid_rusage` → `ri_phys_footprint`, the number Activity Monitor shows (the self-test checks it
against `TASK_VM_INFO.phys_footprint` for Sail itself). Tabs map to processes with WKWebView's
private `_webProcessIdentifier`; if a WebKit update drops it (`ProcessMemory.canMapTabs`), the
window lists page processes without tabs and says so. Reading everything takes a few ms.

**Refresh:** every 2 s while the window is on screen, nothing otherwise. The loop starts when the
window appears and ends when it closes; while it's minimized, covered or in another Space it
waits for the window's occlusion to change (no timer). Sail itself has no new timers.

**Quick actions** (each says what it freed, measured from the footprints of the page processes
that actually ended, waiting up to 3 s for WebKit to close them; usually well under a second):
- **Sleep oldest 3 / 5 / 10:** the background tabs last on screen longest ago. Pinned tabs and
  class sites sleep like any other. Never the current tab or a split pane on screen, nor a tab
  playing sound, in picture in picture, in full screen, on a call, with text you typed and
  haven't sent, or in a sign-in popup and its opener: the Hibernator's own checks, now one
  function (`Hibernator.reasonToKeepAwake`) that the timer, memory pressure and this window
  share. A protected tab is skipped and the next oldest taken; the result lists what was kept
  awake and why ("Kept awake: Spotify (playing sound)"). Each button's tooltip names the tabs it
  would sleep and about how much that frees.
- **Sleep All Background:** every background tab that may sleep.
- A row's **sleep** button (never for a tab on screen).
- **Reload**, only on a row marked unusually large: reloads the page in a *fresh* process (the
  tab sleeps and wakes at once, keeping its history and scroll place) and the old process's
  memory is given back. A plain reload stays in the same process and keeps most of what it had
  grown to. Double-click a row (or its menu's Show Tab) to go to the tab.

Self-test `SAIL_MEMORY_TEST` (~15 s, local pages only, also part of `SAIL_SELFTEST`;
`Dev/MemoryProbes.swift`): eight local pages in a scratch Space each get their own process and
row with a footprint; Sail, GPU and Networking are listed and the total adds up; Sail's footprint
matches `TASK_VM_INFO`; rows give the Space and "used 50 min ago"; with the oldest tab "playing
sound" and the second oldest a split pane on screen, Sleep oldest 3 sleeps tabs 3–5, their
processes end, the freed memory is reported and the protected tabs and the current one stay
awake; a row's Sleep refuses the tab on screen; Reload gives a new process on the same page;
Sleep All Background leaves only the protected tabs; the window refreshes while visible and not
while minimized or covered by another app, and stops when closed. Not covered by this test: picture in picture and full
screen as reasons to stay awake (they come from the same Hibernator check, exercised by the PiP
crash and full-screen suites). Renders: `memory` and `memory-after` (`SAIL_RENDER_FOCUS`, a
made-up 2.3 GB Sail with a 1 GB YouTube page). Full `SAIL_SELFTEST` on 2026-11-11: 21 memory checks
passed; 2 failures overall, both because the Mac was in use: the uploads Spotlight timing (7.1 s) and this window's refresh check, which
assumed the window was uncovered (fixed: it now expects no refreshes while covered; passes alone).

## 59. Tab names for links you open (first piece of "air traffic control")

*The model and engine described here were replaced in section 61 (Ollama, no OpenWhispr).*

**Status: done (2026-11-13).** The owner: "I want new tabs that open from links (such as pdfs or
other attachments im viewing) to be auto renamed to what the tab contains, instead of
'schoology'. Im thinking of making a quick local qwen0.8 - 4b call." This is the first piece of
the owner's Arc "Air Traffic Control" idea, which section 4 lists as out, as it does Arc Max / any
AI. **A deliberate exception the owner asked for:** local only (nothing is sent off the Mac),
nothing resident while unused, and off in one switch.

**Which tabs:** only tabs opened from a link in another tab (target=_blank/window.open popups,
⌘-click, ⌘⇧-click: `Browser.noteOpenedFromLink` from `openPopup`/`openLink`), and only when the
first page they load has a title that says nothing: empty, the site's name or address
("Schoology", "app.schoology.com"), a generic or id-like file name ("document.pdf",
"8f3a9c21e0b7"), "Viewer", "Untitled", or a raw file name ("Unit_4 Notes.pdf"), which reads
better tidied. A PDF is always checked. A tab you renamed (`customTitle`) is never touched, also
if you rename it while it loads. The name belongs to that page (`autoTitleURL`, without the
fragment, so "#page=3" is the same file): going to another page in the tab shows that page's own
title. Saved with the tab (`TabRecord.autoTitle/autoTitleSource/autoTitleURL`).

**Cheap rules first** (`Browser/TabNaming.swift`), the first that says something wins:
1. The PDF's Title metadata (PDFKit; "Microsoft Word - x.docx" labels stripped), then its first
   heading (first line of page 1 that reads like one: not "Name ____ Date ____", not a page
   number). The bytes come from the fetch Sail already does for attachment PDFs
   (`PDFViewDownload`, §45), else `pdfData(of:)` (§51).
2. The Content-Disposition file name (`filename*=` decoded first), tidied: extension, "(1)",
   underscores dropped; generic or id names rejected.
3. The link text you clicked: the existing link-preview script now also reports the hovered
   link's text (`textContent`, no layout, only when the link changes); used only when the tab
   opened at that link's address. "Download", "View", "Open" say nothing.
4. The Schoology assignment or material it came from: the opener page's `h2.page-title`, read
   once when the link opens, else the opener's title without " | Schoology".
5. The page title itself, tidied, if it was a file name; else the address's file name.

**The model, only when those find nothing** (`Browser/LocalModel.swift`). Checked on this Mac
(2026-11-13): no Ollama models (Ollama.app is on the external drive; `~/.ollama` has only a TTS
model), no LM Studio or MLX models. But **OpenWhispr** already keeps Qwen3.5 0.8B/2B/4B GGUFs in
`~/.cache/openwhispr/models` and ships llama.cpp's `llama-server` in its bundle. The owner asked to
use those (or install Ollama/llama.cpp with a 2–4B Qwen), so nothing is downloaded. Sail starts
its own `llama-server` (Homebrew's if installed, else OpenWhispr's) on 127.0.0.1 and a free port,
`--ctx-size 2048 --parallel 1 --no-webui`, only when a tab needs it, and stops it after 5
minutes unused and when Sail quits; a small `/bin/sh` watchdog ends it if Sail crashes (checked).
OpenWhispr's own server can't be shared: it starts it on demand and it's gone between uses.
- **Model:** Qwen3.5 2B by default (Settings can pick another). Measured with the real title
  prompt: 2B answered in 1.6–2.6 s cold, 0.3–1 s warm, with good names ("AP Physics 1 Unit 4
  Review Packet", "Lab: Conservation of Momentum"); 4B took 2.7–6 s, past the time limit; 0.8B
  names worse. Loading the 2B takes ~3–10 s the first time; the page has long loaded by then.
  The server's footprint was ~230 MB (the model file is mapped, not copied); none of it is
  Sail's own memory.
- **The call:** OpenAI chat format (`/v1/chat/completions`, so Ollama/LM Studio-style servers
  work as a test endpoint too), thinking off (`chat_template_kwargs.enable_thinking=false`),
  `max_tokens` 24, the site and the first 1,500 characters of the PDF's text or the page's
  `innerText`. Async, after the page has finished; waits at most 3 s for the answer and gives up
  quietly. Asked once per address per session (cached, failures too), only on loopback over
  plain http (`LocalModel.isLocal`), never through a proxy. The reply is cut to its first line,
  quotes/"Title:"/thinking/trailing punctuation removed, at most 8 words.

**UI:** the name shows in the sidebar row with a small sparkle after it; its tooltip says where
the name came from and what the page calls itself. Right-click → **Use Page Title** goes back to
the page's title (also undoes a hand rename) and the tab isn't named again. Confirming an
automatic name unchanged in Rename keeps it automatic. **Settings › General › Tab Names:** "Name
tabs opened from links after what they show" (all of it), "When the page doesn't say, let a model
on this Mac read it", the model picker (4B marked "slower than 3 s") and what's in use ("Qwen3.5
2B (OpenWhispr's copy), run with llama.cpp on this Mac", running or not, names this session).

**If OpenWhispr goes:** with no `llama-server` or no Qwen GGUF, the rules still work and Settings
says what's missing. `brew install llama.cpp` (small) plus any Qwen GGUF in
`~/.cache/llama.cpp` brings the model back.

Self-test `SAIL_TAB_NAMING_TEST` (~25 s, also part of `SAIL_SELFTEST`; `Dev/TabNamingProbes.swift`):
the rules on their own (useless vs real titles, file names, PDF titles, headings, link text,
Content-Disposition, model replies; loopback only; 2B picked); then a local stand-in for
Schoology (a materials page titled "Schoology" with the assignment heading) whose links open: a
PDF with an id for a name and Title metadata → "Momentum Review Packet"; an attachment PDF named
only by Content-Disposition → "Unit 4 Lab Instructions", shown in the tab; a "Schoology" page →
the link text; a "document.pdf" page from a "Download" link → "Unit 4: Momentum"; a page with a
real title keeps it; a tab renamed while loading keeps your name; Use Page Title; another page
drops the name; saved with the tab; a "Viewer" page off Schoology → the mock model's answer,
asked once and never for rule-named tabs; the switch off; a model that never answers given up on
in 3.0 s. `SAIL_TAB_NAMING_REAL=1` also asks the real model twice (2026-11-13: "AP Physics 1 Unit 4
Review Packet" 2.7 s including start-up, "Lab: Conservation of Momentum" 0.3 s) and checks the
server is stopped after. All 17 passed.

## 60. Peek and the shift-hover preview

*The preview's model and engine were replaced in section 61.*

**Status: done (2026-11-13).** The owner asked for two things: "Shift-Clicking on a url should
open a temporary window, floating over the screen like arc does in peek", and "Shift-hovering on a
URL should give me a very brief 3-5 point summary of the webpage. If it's a product, focus on the
price, full name of product, discount, etc." **This is a deliberate change.** Section 4 lists Peek
(and Arc Max / any AI) as explicitly out, and the owner now wants both. The preview is local only,
like §59: the page goes straight from the site to Sail and the model runs on this Mac.

**What Arc does** (researched 2026-11-13: Arc's release notes, its help-center snippets (the pages
answer 403 to fetches), TidBITS, warrenweb.net, hails.info's teardown of the preview prompt):
- *Peek triggers:* Shift-click on any link (on by default since July 2023). Cmd-Shift-click also
  opens one. Links from a Pinned tab or a Favorite to another site open in Peek automatically,
  and so does another subdomain (docs.google.com from google.com). Same-site links stay in the
  tab. Both triggers have switches (Settings › Links). Meeting links open a tab instead.
- *Look:* a card over the current tab, like Quick Look: no title bar, tabs or sidebar. Split
  View, Expand and × sit at the top right. A dimmed backdrop and the exact size: unconfirmed.
- *Closing:* click outside, ×, ⌘W (⌘Z / ⇧⌘T bring it back). Esc: unconfirmed.
- *Into a tab:* Expand or ⌘O. Where the tab lands: undocumented. Links inside a Peek: you
  "click around" in it (navigation stays there). A page's own shift-click handling: undocumented.
- *5-second previews (Arc Max):* hold Shift and hover a link (hover alone on Google, Hacker News
  and a few other sites). A small card near the link fills in as the model streams: a short
  summary plus 2–4 details with an icon each (first paragraphs, later bullets). Takes about
  5 s. The model flags pages that need JavaScript or a security check. No special product
  handling was found.

**Sail's Peek** (`Browser/Peek.swift`, `UI/PeekViews.swift`):
- **Shift-click** a link (only Shift held) opens it in a card over the window, which is dimmed
  behind it. The card is most of the window (60 pt margins), with the page under it still in
  view. A shift-clicked target=_blank link opens there too, using the web view WebKit set up.
- **Arc's pinned-tab trigger** is in Settings but **off**: it changes what a plain click does,
  and the owner didn't ask for it. On, a pinned tab's link to another host (www. ignored)
  opens in a Peek.
- **It's a real `Tab` in no Space.** It uses the current Space's profile (signed in), but nothing
  about it is saved, it isn't in the sidebar, extensions aren't told about it and its pages
  aren't added to History. Closing it closes its page at once; ⇧⌘T doesn't bring it back
  (the owner: nothing saved).
- **Closing:** Esc (video full screen inside it keeps its Esc), ⌘W or File › Close Tab (never
  the tab under it), a click on the dimmed part, ×, or switching tab or Space.
- **Open as Tab:** ⌘↩ (the owner's key), ⌘O (Arc's) or the button. This very tab, with its web
  view (nothing reloads) and back/forward history, moves into Today right after the tab it came
  from and is shown.
- **The bar:** back/forward, favicon, title, host, a loading spinner, then Open as Tab and × at
  the top right (where Arc has them). Arc's split-view button is left out.
- **Links inside the Peek** open in the Peek. A shift-click there just goes there.
- **A page's own shift-click** (Gmail selecting a range, sheets) wins. Sail only acts on a
  navigation the page let through, so a handler that calls preventDefault keeps its click.
- **Memory:** one extra page process while a Peek is open, none after.

**Sail's preview** (`Browser/LinkPreviews.swift`, the card in `UI/PeekViews.swift`):
- **Trigger:** hold Shift alone, with the mouse over a link in the page you're looking at, for
  0.3 s (or move onto another link with Shift held). A key typed while Shift is down (a capital
  letter) cancels it. Letting go of Shift, leaving the link (the link script now also reports
  leaving the page), a click, a scroll, a tab or Space switch, or Sail losing focus closes the
  card and cancels its work.
- **Fetch:** one plain GET with the Space profile's cookies for that address (so it sees what you
  would), Safari's user agent, a 4 s limit, HTML only, at most 2 MB, read in chunks. Cookies the
  answer sets are not kept. No web view and no page process. Sign-out, unsubscribe, delete and
  cancel links are never fetched, and the card says why. A PDF or other file shows what it is.
- **Hidden web view, only when needed:** if the site refuses the plain request (401/403/405/406/
  418/429/503, or a small "Pardon our interruption"/captcha page), or the page is drawn by its
  scripts (no price, next to no text), Sail loads it once in a hidden web view with the
  profile's data. It reads the HTML as soon as there's structured data and text (not when every
  image has loaded), waits out a bot check, gives up after 6 s, and closes the view.
- **The fix after the owner's first try (2026-11-13):** "site didn't answer in time" on eBay, Best
  Buy and Apple, while Micro Center worked. The first version read the body one byte at a time
  through URLSession's async bytes, about 7 µs a byte: Best Buy's 1.2 MB page took 9.5 s and
  Apple's 766 KB 5.5 s, both past the limit; Micro Center's 400 KB took 3.5 s, just inside. Read
  in chunks it's 0.2 s and 0.04 s. eBay answers a plain request with 403 (its bot check), hence
  the hidden web view. Apple's Buy iPhone page is drawn by script inside a `<form>` (the text
  reader skipped forms; it no longer does). Measured with `SAIL_PREVIEW_FETCH` in a throwaway
  profile: eBay 2.1–3.1 s (hidden view; the listing has ended, so "Out of stock", no price),
  Best Buy 0.5–1.1 s ($245, in stock, 4.8★), Apple Buy iPhone 0.7–1.6 s (hidden view; seven
  models, so no single price), Micro Center 0.3–0.9 s ($319.99, in stores only, 4.9★), Apple
  AirPods Pro 0.2 s (no price anywhere in its HTML; the bullets summarize it).
- **The page's own data first, shown at once:** JSON-LD Product / Offer / AggregateOffer
  (name, brand, price, list or strikethrough price, availability, rating) and Article
  (headline, author, date). Then OpenGraph product tags (`product:price:amount`,
  `product:original_price:amount`, availability), microdata `itemprop="price"`, and Amazon's
  title and price spans (Amazon has no JSON-LD). Then og:title / og:description / meta
  description. A product with no price in its data takes the one price its text labels
  ("From $249"; monthly and lease prices aside), and none if several models are listed.
  Discount = list − price, as "20% off".
- **Then the model:** the same local server and model as §59 (Qwen3.5 2B through llama-server
  on 127.0.0.1, started on demand, 5-minute idle stop). It gets up to 2,500 characters of the
  page's readable text (its `<article>`/`<main>` if there's one), streams its answer (SSE), and
  the bullets appear line by line. The 2B model repeated the price lines whatever the prompt
  said, so for a product with a known price Sail drops bullets that only restate name, price,
  discount or stock. It stops reading at 5 bullets. Measured on real pages: given the site's
  name, the 2B made claims about the site ("offers a free online lab"), so the prompt has the
  title and text only, and says "use only what the page text says". A model that doesn't
  answer (6 s between pieces) leaves just the page's own data.
- **Pages that aren't products get a summary (the owner, 2026-11-13: "it should still briefly
  summarize and/or explain the main point of non shopping websites").** The first version gave
  every page the shop prompt, and the 2B wrote "Price not listed" and "Most important specs"
  about AP News's front page. Now a product with a price gets the product prompt, and every
  other page gets one asking for "Summary:" (one sentence: what the page is and its main point)
  then 2–4 key points. The card shows that sentence under the title, in place of the page's
  own description, with the points below. The 2B marks lines loosely ("Summary:", "Key
  point:", "- A key point:", or nothing), so the first line is the summary and the rest are
  points. Real pages, warm 2B (2026-11-13): AP News 5.8 s, Wikipedia "Momentum" 1.8 s, the
  llama.cpp GitHub page 3.4 s, Physics Classroom 2.6 s, Hacker News 3.2 s, all on topic. One
  2B slip: Physics Classroom's unit came out as "kilograms per meter per second" (kg·m/s).
- **Cache:** facts and bullets per address (no fragment) for the session, 150 entries. Failures
  are cached too, except timeouts.
- **Card:** 330 pt wide, below-right of the mouse (flipped to stay in the window), never takes
  clicks. It shows the site, the title or product name, then for products the price (big), the
  struck-out list price, a green "20% off", stock (green, or orange when out) · rating · brand.
  Then the bullets, then a status line: "Reading the page…", "Summarizing on this Mac…",
  "Summarized on this Mac", "From the page's own details", or why it gave up.
- **Settings › General › Links:** "Shift-click a link to Peek at it", "Peek at other sites' links
  from pinned tabs" (off), "Hold Shift over a link to preview it", "Summarize previews with the
  model on this Mac". The model is the one picked under Tab Names (one server, one model).

**2B vs 4B for previews** (measured 2026-11-13 with the final prompt on a product page and an
article, OpenWhispr's Q4_K_M GGUFs, llama-server with every layer on the GPU, the Mac in use):

| | Qwen3.5 2B (default) | Qwen3.5 4B |
|---|---|---|
| File | 1.4 GB | 3.0 GB |
| Load (warm disk) | 0.8 s (9 s cold) | 3.3 s |
| First words | 0.3–0.9 s | 1.4–5 s |
| Whole answer | 1.8–8 s (13–36 words/s) | 10–15 s (6–8 words/s) |
| CPU | ≤ 0.3 CPU-s per answer (3–8 %): it runs on the GPU | the same, ≤ 0.3 CPU-s |
| GPU | ~95 % while answering, for 2–8 s | ~95–100 % for 10–15 s (about 4× the GPU time and energy per preview) |
| Memory | resident 1.5–1.6 GB (the model file mapped: shared, reclaimable), own footprint 180–340 MB | resident 3.1–3.3 GB, footprint 240–440 MB |
| Output | faithful after the prompt fix; repeats the card's facts (filtered); runs on past 5 bullets (cut) | follows the prompt: 5 faithful bullets, no repeats |

The 4B writes the better bullets but can't make a "5-second" preview: the card would sit on
"Summarizing…" for 10–15 s, and the GPU stays busy that long. The 2B is the default; the Tab
Names picker can switch both features to the 4B. Neither model is resident while unused.

**Self-test `SAIL_PEEK_TEST`** (~25 s, also part of `SAIL_SELFTEST`; `Dev/PeekProbes.swift`) uses a
local server: a page of links that sets a "signed in" cookie, an article, a JSON-LD product, a
page with no metadata, one that never answers, a sign-out link, and a stand-in for llama-server
that streams. It checks:
- the parser on its own: JSON-LD, OpenGraph-only products, articles, bare pages, streamed
  bullets, the real 2B reply's repeats dropped, action links;
- Peek: a real shift-click opens it with the page under it unchanged; it uses the Space's
  profile, is on screen, is signed in and isn't saved; a link inside goes there;
- closing: Esc, a click outside, ⌘W (the tab stays); a shift-click right after Esc works (the
  fading backdrop no longer takes clicks: a bug this test found);
- a page's own preventDefault handler; a target=_blank link; ⌘↩ and ⌘O into a tab (same web
  view, history, next to its opener, then saved); the pinned-tab switch; Peek off;
- the preview: facts in 0.13 s, then 3 streamed bullets, fetched with the profile's cookie;
  letting go of Shift; the cache (no second fetch); a 1.5 MB page in 0.3 s; a site that refuses
  plain requests read in the hidden web view; a bare page; leaving the link cancels; a page
  that never answers is given up on in 1.6 s; the sign-out link is never fetched; typing; the
  model off; previews off.

All 36 passed with real mouse and key events while the window was in front. After the fetch fix,
all 38 (the 1.5 MB page, the hidden web view, labelled prices) passed. With page summaries, 40
(the summary parser on real 2B replies, the page prompt for a non-product). The Peek code didn't
change. The last runs used `open -g` with `SAIL_NO_ACTIVATE=1` and `SAIL_PEEK_BACKGROUND`, while
the owner used the Mac. Sail normally brings itself to the front at launch, even under `open -g`;
the switch stops that. With no window, Peek's clicks and keys go to Sail's handlers and the
on-screen check is skipped; the test prints both. When Sail isn't in
front (the Mac in use), WebKit ignores clicks into its window, so the test sends those clicks and
keys straight to Sail's handlers and prints which ones. `SAIL_PREVIEW_FETCH=<url,…>` prints what a preview reads from real pages, with
times. `SAIL_RENDER_PEEK=<dir>` draws the Peek
(with a stand-in page) and the preview card (product, streaming, article, loading, failed), light
and dark.

## 61. Local models on the M5 Pro: Ollama and Nemotron 3.5 Bolt E4B

*Superseded for the engine by section 62: Ollama is gone. The comparison below was run in nvfp4.*

**Status: done (2026-11-17).** The owner, on a new Mac (M5 Pro, 20-core GPU, 48 GB): update the
tab-naming and summarizing models "for better answers and much faster token generation", compare
them, and run them separately from OpenWhispr. This Mac had no OpenWhispr model files, so the
model half of both features had nothing to run.

**Decision:** `nemotron-3.5-bolt:e4b-nvfp4` for both jobs, through Ollama (its MLX runner). One
model means no swapping between jobs. The owner chose nvfp4 as the 4-bit format for this chip, so
other formats weren't compared. `LocalModel` now only talks to Ollama on 127.0.0.1 (`/api/chat`,
`think:false`, `num_ctx` 4096, `keep_alive` 5 minutes, NDJSON streaming). Sail no longer starts
llama.cpp or reads OpenWhispr's files. Leaving a link closes the connection and generation stops.

**Test:** 10 made-up school and everyday documents to title (twice), 8 real non-shopping pages and
2 real product pages to preview (twice), with Sail's prompts. Warm times unless noted; "right"
titles use strict keyword checks, so the answers were also read by hand. "Backed" is the median
share of an answer's words found in the page; "invented" counts numbers not in the page, of 20
previews.

| Model | Load s | Title s | Tokens/s | Preview s | Titles right | Backed | Invented | GPU memory |
|---|---|---|---|---|---|---|---|---|
| Qwen3.5 0.8B | 1.1 | 0.05 | 220 | 0.4 | 8/20 | 67% | 21 | 2.6 GB |
| LFM3 1.7B | 1.6 | 0.16 | 125 | 0.8 | 16/20 (8/20 well-formed) | 76% | 0 | 2.0 GB |
| Bonsai 2 4B (q2) | 1.8 | 0.18 | 105 | 0.8 | 15/20 | 82% | 0 | 1.7 GB |
| Qwen3.5 2B | 0.7 | 0.12 | 109 | 0.6 | 15/20 | 71% | 8 | 3.9 GB |
| Qwen3.5 4B | 1.0 | 0.16 | 67 | 1.2 | 13/20 | 81% | 1 | 7.9 GB |
| Bonsai 2 9B (q2) | 1.3 | 0.30 | 69 | 1.5 | 16/20 | 84% | 0 | 2.5 GB |
| Gemma 4 E2B | 3.1 | 0.08 | 152 | 0.3 | 14/20 | 88% | 0 | 7.7 GB |
| Gemma 4 E4B | 1.9 | 0.11 | 113 | 0.6 | 16/20 | 84% | 0 | 10.6 GB |
| **Nemotron 3.5 Bolt E4B** | 1.5 | 0.10 | 115 | 0.5 | 16/20 | 89% | 0 | 8.9 GB |
| Qwen3.5 9B | 1.3 | 0.26 | 45 | 1.9 | 15/20 | 88% | 0 | 11.2 GB |
| Gemma 4 12B | 1.8 | 0.26 | 52 | 1.6 | 14/20 | 79% | 0 | 16.2 GB |

**Why Nemotron:** the best-grounded answers, none invented, at twice the 4B Qwen's speed, with the
most specific titles ("Gatsby Chapter 5 Annotation Guide" where Qwen 4B wrote "Chapter 5 Annotation
Guide"). The names and figures spot-checked in its answers were all in the pages. Gemma E2B is
faster but vaguer ("List methods are described"). Bonsai 2 4B is the smallest good option, but it
isn't nvfp4 and titled the hovercraft rules a "DBQ". While answering, Nemotron used about 0.2 CPU-s
a preview (it runs on the GPU). Loaded it takes ~8.9 GB, returned 5 minutes after the last use.

**Prompt:** product bullets now skip part numbers and SKUs, and plain-sentence repeats of the
price and stock ("Price is $245") are dropped.

**Settings › General › Tab Names:** a picker of Ollama's installed text models, what's in use, and
Download when the default is missing. A saved `.gguf` choice from before is ignored. Without Ollama
or the model, the naming rules and the page's own facts still work.

**Self-tests** (`open -g`, `SAIL_NO_ACTIVATE=1`, no window, so Peek's clicks and keys go to the
handlers): `SAIL_PEEK_TEST` 41 passed; `SAIL_TAB_NAMING_TEST` with `SAIL_TAB_NAMING_REAL=1` 17
passed. The real model named two documents in 1.2 s from unloaded and 0.2 s loaded.

## 62. Local models move to Rapid-MLX

*Ollama is back as a second engine, for Macs without the gateway: section 68.*

**Status: built 2026-11-18.** The owner replaced Ollama with an always-on local gateway for
Rapid-MLX on `http://127.0.0.1:8000`, so `LocalModel` now talks to that. Sail still starts nothing:
the gateway starts a model on the first request and stops it after 15 idle minutes.

- **Model:** `nemotron-3.5-bolt-e4b` (4-bit MLX) by default; `qwen3.5-4b-4bit` can be picked in
  Settings. The gateway's two large Qwen models are never offered. An old saved choice falls back
  to the default.
- **API:** `GET /v1/models`; `POST /v1/chat/completions` with `max_tokens`, `temperature`,
  `chat_template_kwargs.enable_thinking=false` and Content-Length. Previews read OpenAI-style SSE
  (`data:` lines, `: keepalive` comments, `[DONE]`), and only the answer's `content`, never a
  reasoning field. Pulling, `keep_alive` and the Download button are gone.
- **Time limits:** 15 s for a title and between preview pieces, because starting the model takes
  about 5–6 s (it was 5 s and 6 s).

**Measured (M5 Pro, model already running):** 8 made-up documents titled in 0.28–0.49 s, median
0.40 s, plus one at 1.87 s (the first); all 8 titles were sensible. Four real page previews took
0.6–1.1 s. A first streamed request with the model stopped took 5.2 s by `curl`; a cold start
through Sail wasn't timed. Facts in the summaries weren't checked against the pages. This is not
the section 61 comparison, so no ranking against other models is claimed.

**Self-tests** (`open -g`, `SAIL_NO_ACTIVATE=1`): `SAIL_TAB_NAMING_TEST` with
`SAIL_TAB_NAMING_REAL=1` 18 passed; `SAIL_PEEK_TEST` with `SAIL_PEEK_BACKGROUND=1` 41 passed. The
full self-test wasn't run.

## 63. Tabs refusing to sleep as "signing in"

**Status: fixed (2026-11-20).** The owner found that more than 90% of tabs wouldn't sleep (the
Memory window's buttons, section 58, and the timer), kept awake as "signing in" with no sign-in
anywhere.

Cause: the Hibernator kept a tab awake while any awake tab had it as `opener`, or while its own
`opener` was awake. `opener` is set by `openPopup`, which WebKit calls for every new window: a
real `window.open` popup, but also **every link with target=_blank** (Schoology, Gmail, Drive,
Docs and most school sites open links that way). So a tab opened from a link and the page it came
from kept each other awake for as long as both were awake, which was forever, since neither could
go first. One page that opens many links pinned all of them.

Fix (`Hibernator.isSigningIn`): a pair counts as signing in only when the popup was opened, or
last clicked or typed in, in the last **10 minutes** (`Tab.openedAsPopupAt`, set in `openPopup`;
`SailWebView.lastUserInput`) **and** the popup page still has a `window.opener` (asked in Sail's
own script world, with a 1 s limit: a popup page that doesn't answer, say with an alert open,
counts as signing in, and can't hold up the Memory window's buttons). A target=_blank link gives the new page no
`window.opener` (WebKit treats it as noopener), and a real sign-in popup closes itself within a
minute or two. `opener` itself is unchanged: closing a tab still goes back to the page it came
from, and downloads still count clicks in the opener.

Self-test (in `SAIL_MEMORY_TEST`, local pages): a target=_blank link and a `window.open` popup from
the same page both record it as `opener`; the link's page has no `window.opener` and may sleep;
the fresh popup and its page stay awake as signing in; an 11-minute-old popup clicked a minute
ago still counts; with no recent click both may sleep; a popup page busy in a script counts as
signing in, decided in 1.0 s; then all three go to sleep. The old full-suite check that faked a
popup by setting `opener` by hand is removed (it can't pass the new rule and the real path is
tested here). Run 2026-11-20 with `open -g`: all 7 sign-in checks passed (the Memory window's two
window checks failed in that run only because the background launch came up without a browser
window; they passed in the run before).

Adversarial review (one subagent) found nothing serious in the rule; its points taken: the stale
full-suite check, the 1 s limit, and counting recent input in the popup. Left as is: popups that
cut their own opener (`noopener`, `window.opener = null`, COOP) get no protection, but those can't
report back through the opener anyway; script-opened tabs that keep `window.opener` (some
"open in new tab" buttons) stay awake for at most 10 minutes.

## 64. Download to the clipboard

**Status: built (2026-11-25), on branch `clipboard-downloads`.** For files needed only for a moment
(a PDF to attach, an image to paste): the download goes to the clipboard and never to ~/Downloads,
without a question on every download.

Triggers (the owner's choices): right-click a link → **Download to Clipboard** (right after WebKit's
Download Linked File); **⌥-click** a link; and the **clipboard button on a row of the Downloads list**,
for downloads with no link (a script's button, a form, Google Docs › Download). On a running row it
sends the download to the clipboard when complete (its .crdownload leaves ~/Downloads then; the download
sorter ignores .crdownload files); on a finished row it takes the file out of wherever it is now, even
after the sorter has filed it: each finished download keeps a file bookmark, saved in `downloads.json`,
that follows it through moves on the same disk.

How: an ordinary download (`Downloads.Item`) with `toClipboard`, so progress, cancel and names
(Content-Disposition, `fitting`) are shared. It's written to `<temp>/Sail Clipboard/<id>/<name>` (its
own folder, so it keeps its real name) and put on the clipboard as a file, as Finder does (Finder, Mail,
Messages and upload fields paste the file; Sail's own upload offer sees it), plus, up to 25 MB, the PDF
itself or the picture in its own type (and TIFF for non-PNG images) so Notes and Preview paste the
content. Never as text. A toast says "Copied <name>"; the Downloads list doesn't open, and the row reads
"On the clipboard". An error response, an empty file, a failure or a cancel copies nothing and leaves
nothing behind ("Couldn't copy <name>"). Folders older than a day are deleted when Sail starts and with
each new clipboard download. A test store uses its own `Clipboard` folder.

⌥-click (`TabDelegate.wantsClipboardDownload`: exactly ⌥, a link, not the middle button; http(s),
blob:, data:), only after a click or key press of yours in that page and never for a resting site,
so a page can't fill your clipboard by itself. An `<a download>` link is answered with a download at
once. Any other link loads as usual and is decided with its response (`isClipboardFile`): a file
(anything but HTML, or any attachment, with a 2xx status and a body) goes to the clipboard before the
PDF viewer or a normal download could take it; **a web page or an error just opens, and nothing is
copied** (the owner's choice, 2026-11-25: "Do nothing instead"). On a target=_blank link the request
moves to the new tab, where the response arrives; that tab closes again if it was only a file. The right-click item fetches a web link with
`startDownload` (the page's cookies); a blob: or data: link lives only inside the page, so it runs
WebKit's own Download Linked File after asking (`Tab.sendNextDownloadToClipboard`) for the next
download to go to the clipboard (valid 10 s, used by one download).

Self-test `SAIL_CLIPBOARD_DOWNLOAD_TEST` (Dev/ClipboardDownloadProbes.swift; a local server, temp
folders, a private pasteboard, never ~/Downloads or your clipboard): PDF, PNG and zip contents on the
pasteboard; 404 and empty files copy nothing; a cancel half-way leaves nothing; the running-row switch;
a finished file moved and renamed by a stand-in sorter is found by its bookmark (also from a saved
record) and taken; a deleted one isn't; the ⌥-click truth table; ⌥-click on a PDF link and an
`<a download>` link through the navigation and response policies (stand-in navigation actions and
responses: WebKit gives a script's fake click no modifier keys, and a real click doesn't reach a
page whose window isn't in front; the stand-in responses are never freed, as WebKit's dealloc
crashes on them); ⌥-click on a web page or an error copies nothing, an HTML attachment is copied; a
target=_blank link hands its request to the new tab; no clipboard without your click; the context-menu route; a new file that took a deleted download's name isn't
taken; a locked file that can't be moved stays a finished download, in place; the one-day sweep.
Run 2026-11-25 with `open -g`: all 14 passed, ~/Downloads untouched; after the web-page change
(branch `clipboard-html`), all 16 passed. `SAIL_DOWNLOAD_POLICY_TEST` gave the same 3 window-dependent failures
on this branch as on main's build (no window in a background launch), the rest passed. Not tested by
a self-test: the menu item itself, a real ⌥-click, WebKit's item for blob: links (SHAKEDOWN).

Independent review (one subagent, read-only) found, all fixed: a failure on the finished-row path could
delete the user's own (filed) file, so only Sail's .crdownload or its own clipboard folder is ever
deleted; a failed move marked a good download as failed for good, so it now stays as it was; the
bookmark could pull a file back out of the Trash or, through the old path, take another download
that reused the name, so a file is taken only if its file number matches and it isn't in a Trash
(downloads from before this have no bookmark and get no button); the "next download" request could
be used by a download the page started itself, so ⌥-click and the right-click item each have their
own request, used only by their own route; a huge image was converted to TIFF on the main thread, now
only up to 12 MP; a download cancelled before it began writing now goes nowhere; the sweep skips a
running download's folder. The review found the delegate callbacks (no double toast, nothing stuck
running), downloads.json compatibility, the ⌥-click branch order and the test's isolation fine.

## 65. `sail://` control URLs for the voice assistant

**Status: built (2026-11-29), on a worktree branch, not merged.** The owner's voice assistant
controls Sail by running `open -g 'sail://…'` (and reads `~/Library/Application Support/Sail/state.json`
read-only to list Spaces and tabs). Nothing comes back from Sail: a command either happens or doesn't.

Commands (names, keys and the words matched are case- and accent-insensitive; values URL-encoded):

| URL | Does |
| --- | --- |
| `sail://open?url=<http(s)>[&space=<name>]` | Opens the page as a new Today tab (in that Space) |
| `sail://new-tab[?space=<name>]` | The new-tab bar (⌘T), in that Space |
| `sail://close-tab` | Closes the selected tab, only a Today tab (a Peek over it closes first, as ⌘W) |
| `sail://reopen-tab` | ⇧⌘T |
| `sail://space?name=<name>` · `sail://space?number=<1-9>` | Switches Space (number = order in the Space bar) |
| `sail://tab?title=<words>[&space=<name>]` | Selects the best-matching pinned or Today tab, in any Space |
| `sail://pinned?name=<words>[&space=<name>]` | The same over pinned tabs only (selecting wakes it) |

Every command but close-tab and reopen-tab takes `background=1`: Sail does it without coming to the
front. Without it, Sail comes forward (and un-minimizes), but only when the command did something.
Close-tab and reopen-tab never bring Sail forward. `open` without `-g` brings Sail to the front by
itself (Launch Services, before Sail sees the URL), so the backend always uses `open -g`.

Matching (`ControlCommand.match`/`best`): words are lowercased, accents dropped, punctuation is a
space. A name matches, best first: with the same words; when every spoken word is one of its words;
when every spoken word starts one of its words ("math" → "Mathematics"). Never the middle of a word
("art" doesn't find "Start"). For tabs, closeness comes first, and at the same closeness the custom
title (the name you typed), then the page's title (or Sail's own tab name, §59), then the site's
host. The best rank wins; a tie is **ambiguous and does nothing**, unless exactly one of the tied
tabs is in the Space you're in. A Space name works the same (no tie-break). Class sites (§49) aren't
searched.

While a video on screen is full screen, a command (except close-tab, which handles it itself, as ⌘W
does) first ends full screen and runs once WebKit has put the page back (`afterLeavingVideoFullScreen`),
as a Space or tab switch already did; otherwise the switch was put off and an open landed in the old
Space.

Safety (any app, or a page in another browser, can open a `sail://` URL, so assume a hostile caller):
- Sail's own pages can't send them: a `sail://` navigation from a web view (a link, `location`, an
  iframe, `window.open`) is refused in `TabDelegate.openInApp` (where `decidePolicyFor` and the popup
  path send non-web schemes), and never handed to NSWorkspace, which would send it straight back.
- `open` takes http and https only (no file:, javascript:, data: or sail:).
- close-tab closes only a Today tab (never a pinned tab or a class site, not even unloading it), at most
  one every 0.5 s and 10 in any minute (`ControlRate`), and not under the Start Focus sheet or the
  challenge; new-tab neither. Each tab it closes also goes into the Archive (30 days), so a caller
  looping close-tab loses nothing for good once it falls off ⇧⌘T's last 20; reopen-tab takes it out
  of the Archive again.
- Accepted: open and reopen-tab have no limit (a flood of tabs costs memory, deletes nothing).
- Every build that runs registers the scheme (rank Owner), so Launch Services could send the assistant's
  commands to a stale copy (a worktree build, a test copy). Test copies are unregistered after their
  run (`lsregister -u <app>`); only /Applications/Sail.app should stay registered.
- No command runs JavaScript, reads a page, history, passwords or settings, or deletes anything.
- Unknown commands, missing or bad arguments, no match and ambiguous names do nothing; the reason is
  logged (`log stream --predicate 'subsystem == "io.github.purabola.sail" && category == "control"'`).

Where: `Browser/ControlURL.swift` (parser and dispatcher, reusing `open`, `close`, `activate`,
`switchSpace`, `reopenClosedTab`), routed from `.onOpenURL` in `SailApp.swift`; the scheme is in
`CFBundleURLTypes` (`scripts/bundle.sh`, rank Owner).

Self-test `SAIL_CONTROL_URL_TEST` (Dev/ControlURLProbes.swift): parsing (encoded URLs, any case,
`sail:open` form, background, non-http refused, unknown commands and bad numbers refused); the
dispatcher on Spaces and tabs made for the test (Space by name and number, ambiguous Space, tab by
custom title across Spaces, ambiguous tab, the current-Space tie-break, custom title beating a page
title, whole words before word starts and never mid-word, pinned-only, close refusing a pinned tab,
the 0.5 s limit, closed tabs in the Archive, reopen taking them out, 10 a minute, open into a Space,
new-tab); and a local page in the window whose link click, iframe and `location` change to `sail://`
are each refused, with no app prompt and no change. It needs SAIL_STATE_DIR. It never runs `open sail://…` (that reaches the Sail in use). Not tested by
the self-test: a real `open 'sail://…'` from Terminal, the activation, and a command during video full
screen (SHAKEDOWN).

Independent review (one subagent, read-only) found no way for a page to reach the dispatcher or
NSWorkspace (link, location, iframe, redirect, window.open, target=_blank, Peek, ⌘/middle-click,
context menu, drag and drop, address bar, extensions, link previews). Fixed from it: a looping
close-tab could empty Today past ⇧⌘T's 20 (now 10 a minute, and into the Archive); commands during
video full screen were put off or landed in the wrong Space; matching was by substring ("art" found
"Start"); the self-test could save into real state without SAIL_STATE_DIR, and its page check could
pass on fewer refusals than it claimed.


## 66. Visual redesign: "Keys" in Still's colours (draft, branch only)

Made for fun on a worktree branch; nothing changes until the owner decides to keep or merge it. A
visual redesign only: same sidebar (Spaces, Pinned, classes, Today, tasks), same command bar, every
feature and shortcut where it was. Motto unchanged.

- **Direction** (owner's pick from three mockups): "Keys", the page is a sheet lying on a desk and
  the chrome is the desk; the selected tab stands up as a key (lit top edge, small shadow), a pressed
  button sinks, fields are set into the surface. Colours from "Still": neutral desk (#19191A dark,
  #F2F2F1 light), no Space tint on any ground; a Space's colour is only a mark (Space-bar icon,
  toggles, class dot, toast icons, focus rings, drop targets).
- **Token layer**: `UI/Theme.swift` holds every colour (dynamic NSColors, so AppKit layers follow
  light/dark), type (SF Pro; SF Pro Expanded semibold for titles and big numbers; small wide capitals
  for section labels; SF Mono keycaps), icon sizes, radii (4/6/7/10/12), spacing (4 pt grid), motion
  (90–220 ms ease-out, no springs, nothing slides under Reduce Motion) and the surfaces (KeySurface,
  WellSurface, PanelSurface, TraySurface, Keycap, KeyButtonStyle). `UI/MarkContrast.swift` turns a
  Space colour into a text colour (4.5:1) or a prominent key fill under white text.
- **Cost**: still flat fills, no blur materials anywhere (the toasts' and pills' `.regularMaterial`
  became panels); shadows sit on background shapes only, never on content.
- **Contrast**: text 14.6:1 (dark) / 15.5:1 (light) on the desk; secondary 6.4:1 / 6.1:1, ≥5:1 on a key.
- **Icon** (owner's concept): `scripts/make-icon.swift` draws a flat off-white mainsail with a gently
  convex leech and a grey triangular jib past a mast gap, a grey horizon bar with round ends, on a
  charcoal plate with a thin lighter rim. No shadows or gradients on the sails.
- **Side-by-side copy**: `scripts/bundle-redesign.sh --install` makes `~/Applications/Sail Redesign.app`
  (bundle id io.github.purabola.sail.redesign, no http/https/sail schemes or document types, ad-hoc signed,
  `SAIL_STATE_DIR` set through LSEnvironment to its own folder in ~/Library/Caches, so no Keychain,
  in-memory web data, downloads in that folder; `Browser.init` also gives that bundle id
  an in-memory Gmail sign-in and keeps the code reader off Messages and Mail).
- **Design renders**: `SAIL_RENDER_REDESIGN=<dir>` (Dev/RedesignRenders.swift) draws ~50 surfaces in
  light and dark from fake data in a throwaway state dir, through offscreen windows, then quits.
- **Space tint** (owner, after trying it): a little of the "Dyed" direction. `SpaceDye` gives the
  browser window's desk, keys, wells, panels and trays a faint wash of the current Space's hue at the
  neutral tokens' own brightness (so contrast holds); it fades on a Space switch. Settings › General ›
  Space tint: Off / Soft / Medium (default) / Strong. Settings and other windows stay neutral.
- **Your own colours**: Settings › General › Colours edits Background, Keys and selection, Fields,
  Lines, Text, Secondary text and Accent, each for dark and light (`Settings.palette`, `ThemeStore`).
  Pressed keys, panels, trays and hover follow Background and Keys at Sail's own spacing; Accent, when
  set, replaces Space colours as marks; warning/error/success keep theirs. A warning shows when text
  would fall under 4.5:1; Reset Colours returns to Sail's palette.
- **Focus in the School Space's colours** (owner: "at all times"): every Focus colour comes from the
  School Space (named "School", else the first Space with classes): tasks take its colour at text-grade
  contrast (Theme.markText), breaks and unplanned breaks a calmer version; Focus surfaces (sidebar card,
  setup sheet, challenge, resting page, floating pill) take its dye whatever Space you're in
  (`.focusPalette()`, FocusStyle.schoolColor). With no School Space, Focus keeps its task palette.
- **Not checked by hand yet**: hover states, system popovers (Downloads list, task editor), the
  real Dock icon, the Arc import window. See SHAKEDOWN.md "Redesign".


## 67. A DMG for friends and family

Owner's choices: free signing (the self-made "Sail Local Signing" certificate, no Developer ID or
notarization; testers use Open Anyway once), manual DMG updates (replaced by in-app updates, §72), and
an in-app report item when a build has an address.

- **Friends edition**: `scripts/release.sh` writes `SailEdition` = `friends` into the DMG build's
  Info.plist; `scripts/bundle.sh` writes nothing and is unchanged. `App/Edition.swift` reads it once
  (`SAIL_FRIENDS_EDITION_TEST` forces it). Gated at entry points, no code deleted:
  - *Gmail codes*: Settings › Passwords › Gmail hidden; `gmailConnected` is always false, so Gmail is
    never polled and its Keychain item never read. Codes from Messages and Mail stay (generic; they
    need Full Disk Access, which the tester grants or not).
  - *Claude in Focus*: the Challenge section's "Use Claude" row is hidden and Claude never grades
    unless `ClaudeCLI.locate()` finds a CLI on the tester's Mac (then it's theirs to use).
  - *`sail://` commands* (the owner's voice assistant, §65): `handleControlURL` does nothing and the
    scheme is left out of the plist.
  - Looked at and left alone: Schoology/Drive tab naming and embeds (any student's sites), classes
    (typed by the user), the local model at 127.0.0.1:8000 (tab names, link previews; the onboarding
    session owns it, and it falls back when no server answers), downloads to ~/Downloads (the download
    sorter is the owner's, Sail never calls it), fullscreen diagnostics (generic; feeds the report),
    Arc import, extensions.
- **`scripts/release.sh`** (universal by default: an Intel slice built with `--triple x86_64-apple-macosx15.4`
  in `.build-x86`, ~1 m 45 s more with the Command Line Tools, joined with `lipo`; `--apple-silicon` skips it): runs `bundle.sh`, copies the app to `build/release/`, sets version 0.1.0
  with the commit count as build number (`SAIL_BUILD` overrides), adds `SailEdition`, drops the sail
  scheme, adds `SailReportAddress` from `SAIL_REPORT_ADDRESS` (environment or the gitignored
  `scripts/release.local`; never printed), signs with "Sail Local Signing" (refuses to build without
  it, so every DMG has the same identity), and makes `build/Sail-0.1.0.dmg`
  (Sail.app, an Applications link, "First open.txt": Open Anyway steps, a note that each new DMG needs Open Anyway again and that the Keychain may ask once more, the minimum macOS and chip read from `lipo -archs`), then `hdiutil verify`.
- **Help › Report a Problem…** (`App/ProblemReport.swift`): a mailto draft to `SailReportAddress` with
  Sail's version and build, edition, macOS, Mac model (`hw.model`), chip (`machdep.cpu.brand_string`,
  Rosetta noted), memory, and the last 300 lines of Sail's own log (this run's unified log for
  `io.github.purabola.sail`, then the tail of `fullscreen.log`). Every line is scrubbed: email addresses, URLs
  with any scheme, query strings, host names, `/Users/<name>`, secret-shaped `key=value` pairs, Bearer
  tokens and 24+ character key-like runs. No page content, passwords or history. The full report goes
  on the clipboard too, and the link keeps only as many of the newest lines as fit (~24 KB). No mail
  app: an alert says the report is on the clipboard. Without an address
  (the published build) the item isn't in the menu.
- **Self-test** `SAIL_FRIENDS_EDITION_TEST=1` (Dev/FriendsEditionProbes.swift): the edition forced,
  Gmail off with an account saved, Claude row hidden without a CLI and shown with a
  stub, sail:// does nothing, report details and scrubbing. Hand checks: SHAKEDOWN "Friends DMG".
- **Checked (2026-11-30, background `open -g`)**: `SAIL_FRIENDS_EDITION_TEST` 15/15 on the release
  app, arm64 and the x86_64 slice under Rosetta; `SAIL_TAB_NAMING_TEST` 18/18 and
  `SAIL_DOWNLOAD_POLICY_TEST` the same 3 window-dependent failures as main 16bbba4 (no new ones). DMG:
  `hdiutil verify` VALID; `codesign --verify --deep --strict` valid, designated requirement
  `identifier "io.github.purabola.sail" and certificate leaf = H"3e0e…7433"` (the same as bundle.sh); `lipo`
  x86_64 arm64; `spctl` rejects it, as expected without notarization (hence Open Anyway).
  A review round (3 lenses + skeptics) found: Bearer tokens kept by the key=value rule, a TLD
  allowlist missing hosts and IPs, full-screen lines counted twice, and the guide wrongly calling
  Open Anyway one-time. All fixed before these runs. Not checked: a real clean install, a real email.

## 68. First-run onboarding and the Ollama engine (friends-and-family)

**Status: built (2026-11-30), on a worktree branch, not merged.** For installs on friends' and
family's Macs: a fresh copy of Sail had no way to bring over Arc, become the default browser, get
macOS's prompts out of the way, or run the local model (§62's gateway exists only on the owner's
Mac). Now a brand-new install gets a short setup once, and Ollama is back as a second engine.

**When it shows.** A brand-new install (no `state.json`) opens a plain "Set Up Sail" window about
0.6 s after the browser window (`Browser/Onboarding.swift`, `UI/OnboardingView.swift`). It is a
`Window` beside the browser, never a sheet or a modal: the browser works the whole time.
- **Never twice:** `Settings.onboardingDone` is set and saved the moment the window appears, so it
  never comes back by itself, whether it was finished, skipped or closed. A save file from before
  this existed (no key) decodes as done, and so does a state file that couldn't be read
  (`Browser.init`), so the owner and existing users never see it.
- **Never in tests:** not by itself under `SAIL_STATE_DIR` (self-tests, the Redesign copy) or
  `SAIL_BENCH_URLS`. `SAIL_ONBOARDING=1` forces it, `=0` never.
- **Again:** Settings › General › Setup › Run Setup Again… opens it, back at step 1.

**The five steps** (each has Skip; Back from step 2; Skip Setup, Done or the close button ends it,
once; Skip asks macOS nothing):
1. **Welcome:** Import from Arc… (section 13's preview window) when Arc's data is on this Mac, else a note
   that File › Import from Arc works later.
2. **Default Browser:** asks macOS (which confirms) to make Sail the default for http and https,
   then shows what it is now; a refusal says macOS kept the current browser.
3. **Permissions:** Allow Notifications… and Allow Location… each ask macOS once for Sail; each site
   still asks first (§53). With Location Services off for the whole Mac it says Not allowed at once
   (macOS would never answer). Camera, microphone and screen are left until a site needs them.
4. **Saved Passwords:** Unlock the Password Vault… reads the vault key now
   (`PasswordStore.openVault`, off the main thread, so the browser keeps working while macOS asks),
   so macOS's one "Always Allow" comes here and not in the middle of saving or filling a password. A
   missing key is created (that asks nothing); a denied or locked one says Sail will ask again when
   it first fills, and isn't retried.
5. **Local Model (optional):** looks for an engine with the model (below). Ready says which engine.
   Ollama missing: Get Ollama… (ollama.com/download in a tab) and Check Again. Installed but not
   running: open it, Check Again. Running without the model: Download Nemotron 3.5 Bolt (about 7 GB)
   with a progress bar and Cancel; a finished download (here or in Settings) turns into Ready.
   Engine set to Gateway: it says the gateway isn't answering and never offers Ollama. Intel Mac:
   "needs a Mac with Apple silicon", no download.

**Engines** (Settings › General › Tab Names › Engine, `localModelEngine`, both on 127.0.0.1 and
both started by something other than Sail):
- **Automatic** (default): the Rapid-MLX gateway on :8000 if `/v1/models` lists a model Sail uses
  (§62), else Ollama on :11434 if `/api/tags` has the chosen model or `nemotron-3.5-bolt:e4b-nvfp4`.
  So the owner's Mac keeps using the gateway and never asks Ollama for a model.
- **Rapid-MLX gateway** only (never asks Ollama), or **Ollama** only (never asks the gateway).
- Ollama is asked through `/api/chat` (`think:false`, `keep_alive` 5 minutes, NDJSON streaming; a
  `thinking` piece is ignored), the same prompts as §59–§60. The check is reused for 30 s; a request
  that got no answer checks again next time; a check cut short (a preview left, a step closed)
  changes nothing.
- **Model:** `nemotron-3.5-bolt:e4b-nvfp4`, §61's model under Ollama's name (confirmed in Ollama's
  registry, 7.2 GB). Apple silicon only: nvfp4 runs on Ollama's MLX engine (`hw.optional.arm64`, so
  a Rosetta copy on Apple silicon counts).
- **Download** (setup's step and Settings' Download button): `POST /api/pull` streaming, progress,
  Cancel closes the connection, 2 minutes without a piece fails. After `success` Sail asks the model
  for one token (3-minute limit) before calling it ready; one Ollama can't run fails with "A newer
  Ollama may help." Sail never installs or starts Ollama and never pulls anything unasked.
- **Off quietly:** with no engine, tab names use the rules (§59) and previews show the page's own
  facts (§60) with no error and no model request; a preview an engine didn't answer is still a
  failure. Settings says "Tab names use the rules only; previews show page facts only".

**Self-test** `SAIL_ONBOARDING_TEST=1` (Dev/OnboardingProbes.swift; needs `SAIL_STATE_DIR`): when it
shows and when not (fresh, done, test folder, benchmark, forced, old save file), the steps on
stand-ins for every macOS call (default browser, Notification Center, CoreLocation, Keychain: none
is reached), Skip, Back, Done and Skip Setup finishing once, done saved and not shown on the next
load, the browser still opening tabs; every Local Model status (missing, not running, download,
ready by either engine, gateway-only, Intel); engine order and each setting, a cancelled check, a
gateway with only too-large models, naming and previews off without an engine (no requests, under
5 s), Ollama's chat path, and the download's progress, Cancel, error line, Ollama down, a model that
won't run, and the one-token check. Engines are a stand-in on loopback ports, never the real :11434;
the probe refuses to pull if Ollama isn't the stand-in. `SAIL_ONBOARDING=1` adds the window itself
(foreground only); `SAIL_TEST_KEYCHAIN` adds the real vault read against a throwaway keychain (not
run: creating one touches the user's Keychain search list). Run 2026-11-30 with `open -g`: 49
passed; `SAIL_TAB_NAMING_TEST` 17 and `SAIL_PEEK_TEST` 41, the same as `main`. Not tested by the
self-test: an unreadable state file, the real macOS prompts, the Keychain, a real 7 GB download, a fresh macOS account
(SHAKEDOWN.md "Onboarding (§68)").

## 69. Links from other apps open in the browser window, not History

**Bug** (reported on the friends DMG, reproduced on the owner's build): with Sail as the default
browser, a link clicked in another app opened Sail's History window and the link was lost. When
the link launched Sail there was no browser window at all; while Sail was running, every link went
to History until History was opened and closed once (⌘Y). Cause: SwiftUI chose the window for
macOS's link event. The browser `WindowGroup` has `handlesExternalEvents(matching: [])` and only
its view had `.onOpenURL`; the other `Window` scenes didn't opt out, and History is the first of
them. §10 only checked a link reaching a window that was already taking links.

**Fix** (App/SailApp.swift): `AppDelegate` takes macOS's link event (`kInternetEventClass` /
`kAEGetURL`) itself, set in `applicationWillFinishLaunching` (so the link that launches Sail
arrives) and again once launched, as it already did for Finder's files. The link goes to
`AppDelegate.openURL` → `SailApp.openLink`: `sail://` to the voice commands (off in the friends
build, §67), http/https to a new tab in the current Space with the browser window brought forward
(not under `SAIL_NO_ACTIVATE`), anything else ignored. SwiftUI never sees the event, so it never
picks a window. As a backstop every `Window` scene (History, Screen Time, Memory, Passwords, Import
from Arc, Set Up Sail, Archive) has `handlesExternalEvents(matching: [])`, and `.onOpenURL` stays on
the browser window, calling the same `openLink`.

**Self-test** `SAIL_LINK_ROUTING_TEST=1` (Dev/LinkRoutingProbes.swift; needs `SAIL_STATE_DIR`): the
link event is sent to the test process only, by pid (never `open <url>`, which would reach the
Sail in use), once from `applicationWillFinishLaunching` as a stand-in for the launching link and
twice while running; each must become the selected tab with no other window up; file, javascript,
ftp and junk links open nothing. A background launch has no browser window, so the window's own
visibility is checked only with plain `open`. Run 2026-12-02 with `open -g`: before the fix 5 of 5
failed (History open, no tab, no browser window); after, all passed. `SAIL_CONTROL_URL_TEST` and
`SAIL_FRIENDS_EDITION_TEST` still pass. Not tested: a real click in another app, a real cold launch
by a link with the window in front, and the friends DMG itself (SHAKEDOWN.md "Links from other
apps (§69)").

**Follow-up, closed browser window** (2026-12-03): with the browser window closed and another Sail
window (History, Settings…) keeping Sail running, a link opened a tab with no window to show it.
Now `openLink` and Finder's files call `BrowserWindow.show` (App/BrowserWindow.swift): it fronts the
browser window, brings it back from the Dock, or opens a new one through SwiftUI's `openWindow`
(the `WindowGroup` now has the id `browser`). Only views can reach `openWindow`, so the Window
menu's items and every Sail window leave it in `BrowserWindow.open`; the menu bar lives as long as
Sail does, so this works even when no window ever opened. Under `SAIL_NO_ACTIVATE` a closed window
still comes back, but nothing is brought forward. The self-test adds: one browser window up after
the links (a background launch has none, so this also covers "no window at all"), then History
open, browser window closed, a link, twice: each opens exactly one new browser window with the
link selected and Sail still in the background; a link with the window up opens no second window.
Run with `open -g`: before the fix it failed at the first new check (no browser window); after,
17/17 passed. Not tested: a real click in another app, and the window coming to the front.


## 70. Focus beyond Sail: the app gate, the time bank and the friction ladder (draft, branch only)

**Why.** Focus (§42) rests sites inside Sail, but Messages, games or another browser are one ⌘-Tab
away. This extends a running focus to the whole Mac without taking other apps away: every app
stays reachable, each step just costs a little more than the one before.

**Out:** Apple Screen Time / FamilyControls (owner decision), a hosts-file or Network Extension
web filter (other browsers are gated as apps instead), and a login item (the watcher below runs
only while a focus does).

**App gate** (`FocusMode/AppGate.swift`, pure; `Browser+AppGate.swift`; `UI/AppGateView.swift`).
- Sail watches `NSWorkspace.didActivateApplicationNotification`. No timer, no permission: the
  notification says which app came to the front.
- Every app falls into a group, decided by bundle ID, then by the app's own
  `LSApplicationCategoryType`, then by a default. Overrides live in Settings › Focus.
  - *Free*: Sail, Finder, System Settings, Activity Monitor, Calendar, Notes, Reminders,
    Preview, Xcode, Terminal, iTerm, VS Code, Claude, Pages/Numbers/Keynote, Word/Excel/PowerPoint,
    and any app in the developer-tools, productivity, education, utilities or reference categories.
  - *Soft*: messaging and mail (Messages, Discord, Slack, WhatsApp, Mail, Telegram, FaceTime).
    The bank drains at 1×.
  - *Hard*: games (Steam, any `public.app-category.*-games`), entertainment, social networking,
    Music/Spotify/TV, video. The bank drains at 2×.
  - *Browsers* (Safari, Chrome, Arc, Firefox, Edge, Brave, Opera, Orion, Zen, Vivaldi,
    DuckDuckGo, Chromium, Dia): **blocked outright** during focus blocks. No bank, no agent;
    only the appeal can open one, for 5 minutes.
  - *Unknown* (no known bundle ID, no category): soft.
- Only during focus blocks. Planned and unplanned breaks gate nothing.
- When a gated app comes forward, Sail hides it (`NSRunningApplication.hide()`) and shows the
  gate: a small panel centered on the screen, which takes the keyboard so you can type a reason.
  A pass unhides and activates the app. "Back" leaves it hidden and returns to the last free app.
- An app already in front when a focus starts, or when a break ends, is gated at that moment.
- *Memory cost*: one notification observer and one lazily created panel. The 1 s focus timer
  that already runs checks pass expiry. No new process, no new timer.

**Time bank** (`FocusAllowance`, saved inside `FocusSession`, so a relaunch keeps it).
- You earn **15 %** of focus time that has passed, and a focus starts with **2 minutes** that count
  against it (the bank is `max(2 min, 15 % of focus so far)`, never more than 15 % of the whole
  focus). A 60-minute focus earns 9 minutes in all.
- Earned time is worked out from the session's own dates, so it never ticks in the saved state.
  Spending is stored as spans (`app`, `start`, `end`, `rate`).
- The bank drains only while a soft or hard app with a bank pass is in front, at that app's rate.
- At 0 the app is hidden again and the gate comes back at step 2.
- No carry-over between focuses (prototype).

**Friction ladder** (what the gate offers, in order):
1. *Bank has time*: a 5-second pause ("Opening Discord uses your bank: 4:30 left") with a ring
   counting down, then the app opens and drains the bank. Back is always offered.
2. *Bank empty*: **Ask**. You type why you need the app; the agent answers with a pass of 1–5
   minutes for that one app, or a no with a short reason.
3. *Agent says no*: **Appeal** through the existing challenge (§42, the unplanned-break length
   of stages), which grants a 5-minute pass for that app. Passes don't stack; one app at a time.
- Every pause, request, verdict and appeal is kept in `FocusSession.gateLog` and shown in the
  focus summary ("Discord 6 min from bank · 2 asks, 1 yes · 1 appeal").

**The agent** (`FocusMode/GateAgent.swift`). OpenAI **`gpt-6-luna`** through
`POST https://api.openai.com/v1/chat/completions` with a strict JSON schema
(`verdict: allow|deny`, `minutes: 0–5`, `reason`).
- It is told: the focus task, the app and its group, time left in the
  focus, what you typed, and this focus's earlier asks with their verdicts.
- Its rules: the reason must be specific and plausibly about the task or a real obligation.
  Vague wants get a no. A repeat of an earlier reason gets a no. Each yes this focus halves the
  next one's ceiling (5, 3, 2, 1). It never grants more than 5 minutes.
- *Key*: an OpenAI API key that the owner pastes into Settings › Focus (SecureField). Sail stores
  it in the Keychain (`io.github.purabola.sail.openai`) and never logs it. No key means no Ask step:
  the ladder goes straight from the pause to the appeal.
- *Failure*: a timeout (12 s), network error or unreadable reply is never a yes. The gate says
  so and offers the appeal.
- *Privacy*: only the task names, app name and your typed reason leave the Mac, and only when
  you press Ask. Rule 4 ("no services") holds: nothing runs in the background.
- *Friends edition*: hidden unless a key is set.

**Settings › Focus › Other apps**: Gate other apps (on), bank % (15), the OpenAI key, and per-app
group overrides (apps seen so far).

**Self-test** `SAIL_APP_GATE_TEST` (fake clock, fake front app, fake agent, no Keychain, no
network): grouping, bank earn and drain at 1× and 2×, relaunch keeps the bank, breaks gate
nothing, browsers never pass, the ladder order, agent failure is a no, appeal grants 5 minutes,
and a pass expiring hides the app.

**The watcher** (`Sources/SailWatch`, a second executable in `Sail.app/Contents/MacOS`).
Closes the "just quit Sail" hole without a login item.
- Sail starts it when a focus starts or resumes, and stops it when the focus ends. No focus means
  no watcher process.
- It waits on Sail's process with a kqueue exit source, so nothing polls. If Sail exits while
  focus.json still holds a focus that hasn't ended, it runs `open` on Sail's bundle. The new Sail
  starts a new watcher, and the old one exits.
- Sail watches the watcher the same way (`Process.terminationHandler`) and starts it again if it
  is killed, at most 5 times a focus.
- It stands down on logout, restart and shutdown (Sail stops it on
  `NSWorkspace.willPowerOffNotification`), so it never fights a shutdown.
- After 3 relaunches in 5 minutes it gives up and logs it, so a crash at launch can't loop.
- It is never started against a test store, except in its own self-test, where `--dry-run`
  writes "would relaunch" to a file instead of opening anything.
- *Memory cost*: one Foundation-only process (a few MB), alive only during a focus. That is
  rule 2's written reason: it exists only so that quitting Sail isn't a free way out.
- Force Quit of both Sail and the watcher still works. The focus log notes the time Sail was
  closed.

### 70.1 Stress test (owner answers, 2026-12-02)
- *Quitting Sail turns the gate off.* The fix is a watcher that runs only while focusing, with
  no login item (above).
- *Starting bank.* 2 minutes upfront, counted against the 15 %.
- *Getting into a browser.* Appeal only.
- *Unknown apps.* Soft gate. Mark them Free in Settings.
- *Decided without asking* (owner can overturn):
  - A no from the agent can be appealed. A yes from the appeal is 5 minutes.
  - Coming back to the same app within 60 s of leaving it skips the 5 s pause.
  - A failed agent call is a no, never a yes.
  - The bank doesn't carry over between focuses.

### 70.2 Review fixes (independent review, 2026-12-02)
- *Leaving an app on the bank hides it.* Otherwise a video kept playing behind the next app for
  free. ⌘-Tab back unhides it within the 60 s grace. A pass that runs out hides its app whether
  or not it's in front. When a focus block starts, every gated app without a pass is hidden.
- *Groups are copied at the start* (`FocusGate.overrides`), like the percent, so Settings
  changes mid-focus can't let an app through. They apply from the next focus.
- *Logout safety for every focus*, gate or not. Sail stands the watcher down on
  `willPowerOff` and on a quit event whose reason is logout, restart or shutdown. A cancelled
  logout re-arms it 90 s later.
- *A plain ⌘Q always reopens.* Sail leaves `focus-watch-quit` and the watcher reads it, so only
  exits without it (crashes) count toward the 3-in-5-minutes limit. Quitting 4 times is no longer
  a way out. Plain quits are capped at 20 in 5 minutes as a sanity limit.
- *The meter starts when the app is really in front*, not when Sail asks it to open. Quitting
  or hiding the app on the meter stops it, and a span left open by a crash is charged only up
  to focus.json's last write.
- *Menu-bar and background apps are never gated*, and never become "Back".
- *Apps without a bundle ID* are keyed by executable path, hidden by pid, and not remembered in
  Settings. Sail recognises itself by pid.
- *Any app registered for https links is a browser*, so an unlisted browser can't pass as Free.
- *OpenAI's error text is never kept.* A 401 quotes part of the key. Only Sail's own wording
  goes in the log.
- *Other self-tests leave real apps alone.* The gate is inert in a test store unless
  `SAIL_APP_GATE_TEST` is set: it hides nothing, opens nothing and never reads the Keychain.
- *Self-test* `SAIL_APP_GATE_TEST`: 74 checks, all pass. `SAIL_FOCUS_TEST` still passes.
- *Accepted*:
  - Force-quitting both Sail and the watcher, or killing the watcher 6 times from Terminal,
    turns the gate off until Sail opens again.
  - The agent can be talked into a yes. The 5, 3, 2, 1 minute ceiling limits that.
  - A game in exclusive full screen hasn't been tested.

### 70.3 Owner feedback, round 1 (2026-12-02)
- *Safari came back with a Dock click.* Clicking a hidden app's Dock icon unhides and activates
  it in one step. macOS can drop a hide made in the middle of that, and it refused Sail's
  polite `activate()` right after the click. Now:
  - Sail takes the front with `activate(ignoringOtherApps:)`.
  - Each gate checks again at 0.3 s and 1 s and hides again if needed.
  - The focus's 1 s tick checks the app really in front, and gates any gated app that has no
    pass, no meter and no pending opening.
- *The floating timer shows the bank* while a gated app is in front: an hourglass, the bank
  counting down at that app's rate ("Bank · Discord", "2×" for games), turning amber under 30 s.
  On a pass it shows the pass's time left ("Discord pass").
- *The sidebar card shows the bank* under the timeline: "Bank 3:12", a bar, and "of 9:00",
  filling as you focus.
- *Settings › Focus › Other Apps is locked while a focus runs.* The gate already used the groups
  copied at the start (§70.2); the locked menus stop it looking like a way out.
- *Add App…* (Settings › Focus › Other Apps) picks apps from /Applications to gate before a
  focus. One Sail would let through starts as Soft; others start at their default. Each row has a
  remove button, which sends the app back to Sail's default. The menus now show each app's real
  default (category and web links read from its bundle). Locked during a focus like the rest.
  There's deliberately no list of every installed app, since most are irrelevant to focus.
- *Self-test*: 80 checks, adding Dock re-entry, Add App, the pill's bank and pass meters, and the
  card's bank.

## 71. Performance audit fixes (2026-12-03)

From the CPU/memory audit and a bmon measurement (state.json, 8.8 MB, was written every 2–8 s while in use).
1. Password/code scan: every 1.5 s for the first 30 s only while the page is shown; later on input focus (max every 500 ms) and when the page is shown again (Passwords.swift).
2. Full-screen diagnostics off by default; Help › Mark Full-Screen Problem turns them on for the session (FullscreenDiagnostics.swift).
3. A title change alone no longer saves state.json; the save delay is 5 s (was 1 s). Tab histories (99% of state.json) moved to TabHistory/<tab id>.state, written at sleep, every 5 min for awake tabs when changed, and at quit (TabHistories.swift).
4. Download progress is published in 1% steps (Downloads.swift).
5. Sidebar hover is per tab (Tab.isHovered), so a hover redraws two rows, not all (Browser.hoveredTabID is no longer observed).
6. Focus card and pill redraw from one per-second value (Browser.focusNow) instead of their own timers; focus.json is checked every 60 s (was 5 s).
7. YouTube: the look-for-player timer stops after 10 s.
8. Favicons: read on first use, not all at launch; each icon observed on its own; files older than 180 days removed at launch.
9. Diagnostics unwatch a sleeping tab; History trims memory to 5,000 entries and writes at most once a minute; a memory pressure warning spares tabs used in the last 5 min (critical still sleeps all). The screen time 20 s check is kept: stopping it would change what is counted.
10. Sidebar: a tab still loading after 10 s shows a still hourglass instead of the spinner (the spinner animated for as long as a page never finished loading).

## 72. In-app updates for the friends build (2027-01-01)

Owner's request: friends get new versions inside Sail, not as a DMG each time. Replaces §67's manual updates.

- **Sparkle 2.11.2** (pinned in Package.swift; a prebuilt framework, so no Xcode), with its standard windows. The
  files are on GitHub Releases: the feed is `releases/latest/download/appcast.xml`, the download the versioned zip.
- **Who updates**: only a friends build with `SUFeedURL` and `SUPublicEDKey` in Info.plist (`App/Updates.swift`).
  The owner's build links the framework but never creates the updater: a friends update would remove its features.
- **UI**: Sail › Check for Updates…, and two toggles in Settings › General. Daily checks are on. No system profile is sent.
- **Focus (§70)**: scheduled checks wait for the end of a focus, and so does Install and Relaunch. If Sail quits
  during a focus with an update ready, SailWatch waits (20 s at most) until the new build is in place.
- **Keys**: an EdDSA signature on every update. The private key is in the owner's login Keychain (account
  `sail-updates`); the public one is `scripts/update-public-key.txt`. Every release also keeps the "Sail Local
  Signing" certificate. `SUVerifyUpdateBeforeExtraction` and `SURequireSignedFeed` stay off on purpose: with them, a
  lost EdDSA key means a manual reinstall for everyone; without them, the same certificate can introduce a new key.
- **Release**: raise VERSION in `scripts/app-info.sh`, commit, `scripts/release.sh`, then `scripts/appcast.sh <notes>`,
  then the `gh` command it prints. Nothing is published by the scripts. Every release needs an `appcast.xml`, and a
  higher build number than the last (`check-release-version.sh` refuses otherwise).
- **Bundle id**: `appcast.sh` refuses an app whose id is not `PUBLISHED_BUNDLE_ID` (`scripts/app-info.sh`), because
  macOS would treat the update as another app.
- **Found while testing**: macOS can ask for the Keychain again after any new build, by DMG or update. Without an Apple
  team, it lists approved apps by code hash. §67 said the approval carries over, which is wrong. Sparkle refuses to
  update a Sail that runs from the DMG or outside Applications while quarantined (it says to move the app).
- **Self-test** `SAIL_UPDATE_TEST=1` (Dev/UpdateProbes.swift): 27/27 on the owner's build, 30/30 on a friends build.
- **Checked with real installs** (a patched copy of Sail, a feed on 127.0.0.1, background): install on quit, install and
  relaunch, a relaunch held until a focus ended, and a quit during a focus that SailWatch reopened. Each ended on the
  new build with its tab kept. Not checked: Sparkle's windows on screen, the real feed, a second Mac. Hand checks:
  SHAKEDOWN "In-app updates".
