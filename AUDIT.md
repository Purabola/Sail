# Sail audit — 2026-10-21

Goal: the point where you never reach for another browser because Sail fails. Two parts:
**A** what Sail doesn't do yet (compared mainly to Arc), **B** bugs and annoyances in the code.

How this was made: four read-only passes over the whole codebase (feature gaps; browser core;
UI; storage/blocker/extensions), then I re-checked the top findings in the code myself
(marked ✅). Unmarked items were traced by reading the code but not re-checked; *plausible*
means the reasoning is sound but not proven. Nothing was changed.

One framing fact: **Safari can't be deleted** (it's part of macOS). For the few things Apple
only allows its own browser (passkeys, Apple Pay, Passwords-app AutoFill), Safari stays the
fallback. Realistic target: never need Arc or Chrome, open Safari rarely.

---

## Part A — What Sail doesn't do yet

### Top 15 by "would make me open another browser"

| # | Gap | Impact | Effort |
|---|-----|--------|--------|
| 1 | ✅ **Links like mailto:, zoommtg:, msteams:, slack:, facetime: do nothing** (should open Mail/Zoom/Teams) | High | S |
| 2 | **No error page**: offline, DNS failure, bad certificate → blank or stale page, only a log line. No Retry, no "proceed anyway" for routers/dev servers | High | S–M |
| 3 | ✅ **Address bar**: `localhost:3000` becomes a Google search (no dot); IPs and domains are forced to https with no http fallback (routers, http-only sites) | High | S |
| 4 | ✅ **No Inspect Element / Web Inspector** for pages (`isInspectable` only set for extensions) | High | S |
| 5 | **Passkeys / WebAuthn** — needs Apple's browser entitlement + paid developer account. Not fixable; use password + authenticator code, or Safari for passkey-only accounts | High | — |
| 6 | ✅ **Website notifications** (Gmail, Calendar, Slack, Discord) — done 2026-11-10 through private WebKit hooks (PLAN.md §53); Web Push (tab closed) isn't feasible | Med–High | M |
| 7 | ✅ **Screen sharing in Meet/Zoom web** (getDisplayMedia) — done 2026-11-10 (PLAN.md §53); real Meet "Present" still to try | Med–High | S–M |
| 8 | ✅ **A background tab with half-typed text can be put to sleep** (30 min or memory pressure) and lose the draft | Med–High | S |
| 9 | **Right-click on links/images is WebKit's stock menu**: no Open in Split View, Open in Space, Save Image As…, Inspect | Medium | M |
| 10 | **Site permissions forgotten on quit; no per-site panel** (permissions, clear site data, zoom, blocker in one place). Fixing one broken login today means deleting a whole profile | Medium | S–M |
| 11 | **No Move Tab to Space, Duplicate Tab, Close Tabs Below** | Medium | S |
| 12 | **Local files**: can't Open With Sail for .html/.pdf, can't drop files/links from Finder or other apps onto the sidebar, `file:` URLs ignored when opened from outside | Medium | S–M |
| 13 | **Only Google**: no DuckDuckGo/Kagi/Bing, custom engines or keyword shortcuts ("yt cats") | Medium | S |
| 14 | **Downloads**: always ~/Downloads, no Save Link As…, failed downloads restart from zero, list forgotten on relaunch | Medium | S |
| 15 | ✅ **Location access** (maps "find me", store finders) — done 2026-11-10 (PLAN.md §53) | Medium | S–M |

Next in line: private window/profile, history import from Arc/Chrome, AppleScript (what Raycast/Alfred use to read the current tab), page translation, address/card autofill.

### By area

**Navigation**
- External schemes (#1): every navigation is allowed through; WebKit can't load `zoommtg:` and fails silently. Fix: hand non-web schemes to `NSWorkspace.open` after a one-line "Open in Zoom?" prompt.
- Error pages (#2), address resolution (#3), search engines (#13) as above.
- No hard reload (⇧⌘R) or Stop (⌘.). Find has no "3 of 12" count.

**Tabs, Spaces, sidebar** — Arc's core is there (Spaces, profiles, Pinned + folders, Today, archive, rename, split view, command bar, peek sidebar, media, PiP, Arc import). Missing:
- Move to Space / Duplicate / Close Below / Archive Tab (#11).
- Nested folders (flattened on Arc import).
- Dropping a link or URL text from another app or from a page onto the sidebar.
- Copy URL as Markdown, keyboard-shortcut cheat sheet.
- No "Leave site? Changes may not be saved" when closing a tab (WebKit asks through a private hook; unverified).

**Web capabilities**
- Inspector (#4), notifications (#6), screen sharing (#7), location (#15), site permissions (#10), context menu (#9).
- **DRM video (Netflix, Spotify web, Disney+)**: should work (WKWebView has FairPlay and Sail identifies as Safari) — **test before deleting Chrome**; if it fails it's High.
- No reader mode, no translation (Safari's aren't available to other apps). Cheapest: a "Translate page" command that opens the page through Google Translate.
- Lock icon is just "https"; no certificate viewer. Client-certificate logins likely fail (unverified).

**Passwords and identity** — Sail's own Keychain store with fill/save/import works. Not possible without Apple entitlements: passkeys/security keys, Apple Pay, Passwords-app / iCloud Keychain AutoFill, Messages one-time codes (unverified). Missing but doable: password generation, address/card fill. Password-manager extensions: 1Password's needs its app link (likely won't work); Bitwarden's standalone extension is the best bet (unverified).

**Files, downloads, PDF, sharing** — downloads (#14); no "save this PDF" (Export re-renders the page instead of saving the original file); no Save Page As (web archive); no Share menu / AirDrop; no screenshot/capture tool.

**System integration** — no private window; no AppleScript/Shortcuts; no history import; no "Make Sail default" button; VoiceOver untested; English only; Handoff and Now Playing unverified.

**Deliberately out (PLAN §4/§5), only those that could send you elsewhere**: multiple windows (second display, separate window for a call — Medium); YouTube/Twitch ad scriptlets (if YouTube ads bother you, the likeliest reason to go back to a uBlock browser — Medium); sync (only if you rely on Arc on iPhone). Little Arc, Peek, Air Traffic Control, Boosts, Easels/Notes, Library, AI — Low.

---

## Part B — Bugs, inconsistencies, annoyances

### High

1. ✅ **⌘W in History, Passwords, Settings or Import from Arc closes your current browser tab** (the window stays open). `Browser+Organize.swift:141` only special-cases "Archive". Fix: close the key window unless it's the browser window.
2. ✅ **A corrupt/unreadable state.json resets Sail to two empty Spaces, and the next save writes the empty state over it.** A copy is kept as `state.unreadable-*.json`, but nothing tells you. One unknown setting value (e.g. after running an older build) is enough, because enum settings throw. `Store.swift:23`, `Browser.swift:113`. Fix: decode settings leniently, alert and don't save until you confirm, keep a `state.previous.json`.
3. ✅ **Split divider runs ahead of the mouse** on the first drag after creating a split or adding/removing a pane (movement compounds and snaps to the minimum). `BrowserView.swift:378`. Fix: snapshot equal fractions when the drag starts.

### Medium–High

4. ✅ **Memory pressure (or the 30-min timer) can put a sign-in popup's opener to sleep**, so the sign-in completes into nothing and you come back signed out. `Hibernator.swift:34`. Fix: a tab with an open popup (and the popup) count as in use.
5. ✅ **Typed text in a background tab is lost when it sleeps** (same as A#8). Fix: skip tabs with edited inputs / a `beforeunload` handler.
6. ✅ **Saves can be starved**: every title/URL change restarts the 1 s save timer, so a page whose title ticks every second (chat counters, players) means nothing is saved until it stops — a crash or power loss loses everything since. Each save also re-encodes ~1 MB (pretty-printed, every awake tab's history blob) on the main thread. `Store.swift:38`, `Tab.swift:180-213`. Fix: max 5 s wait; compact encoding off the main thread; store tab history only on sleep/quit.

### Medium

7. ✅ **Passwords are filled and captured on plain-http pages** (site is always built as `https://host`; port ignored, so all localhost dev servers share logins). `Passwords.swift:85`. Fix: only https, include the port.
8. ✅ **Split panes you weren't focused on fall asleep (and can auto-archive) right after you leave the split** — only the focused pane gets its "last used" time updated. `Browser.swift:193`. Fix: stamp every visible pane when leaving.
9. **Ad-blocker rules with no type option can block whole pages** (top-level navigations), e.g. `||google.com/pagead/landing?`, `||instagram.com/paid_ads/` → WebKit "blocked" page with no way through. ~50 such rules for sites you visit. `FilterConverter.swift:267`. Fix: emit the normal subresource types for those rules; only bare `||host^` rules block pages.
10. **"Turn blocking off for this site" doesn't cover subdomains** — your allow list has `google.com`, which does nothing on docs/mail/accounts.google.com. `ContentBlocker.swift:100`. Fix: match parent domains.
11. **Blocking stays off for up to 24 h if a filter list download fails on first run** (one missing list disables both; retry is the daily loop). `ContentBlocker.swift:146`.
12. **The first page at launch loads before blocker rules (and extensions) are ready.** `Browser.swift:137-150`.
13. **Other saved files** (archive, history, allow list) fall back to empty when unreadable and are then overwritten, with no backup copy. `Store.swift:55`, `History.swift:27`.
14. **Hiding the sidebar (⌘S) removes the traffic-light buttons from Passwords/History/Settings windows.** `Browser+Organize.swift:131`.
15. **Menus, key monitors and the Space swipe act on the browser from other windows** (window checks are hard-coded title lists): ⌃2 in Settings switches Space, ⌘F in History opens find in the browser behind, swipe in Settings switches Space. Fix: identify the browser window once and check it everywhere.
16. **Command bar: late Google suggestions shift rows, so Enter can run the wrong one** (you arrow to "Pin Tab", suggestions arrive above it, Enter searches instead); old suggestions linger while typing. `CommandBar.swift:35`. Fix: keep the highlight by result id, put suggestions last, clear them on each keystroke.
17. **A split disappears from the sidebar when its first tab is inside a collapsed folder.** `Sidebar.swift:323`.
18. **Drag-select text in the rename field (or the page, with a stale hover) starts a phantom tab drag** — split drop zones appear over the page and "Add to split" boxes reflow the sidebar. `Browser+Split.swift:97`.
19. **A target=_blank download link leaves an empty selected tab behind** (Drive/Schoology/Canvas attachments). Fix: close a popup whose first load became a download.
20. **The Space bar overflows a narrow sidebar** with 4–5 Spaces (icons + buttons don't fit 200 pt). `Sidebar.swift:258`.
21. *Plausible*: **a second window can be created** (View → Show Tab Bar → "+") and both windows fight over the same web views (one goes blank). Fix: turn off automatic window tabbing.
22. *Plausible*: **a tab that failed its first load sleeps into a blank page that never reloads** (saved history with no entries). `Tab.swift:112`.

### Low

- ✅ Esc twice leaves full screen even when the first Esc closed Sail's own command bar/find/rename.
- Double-clicking the top strip in full screen resizes the full-screen window. `TitleBarArea.swift`.
- *Plausible*: double-clicking ✕ can select a just-closed tab (wakes it invisibly; "No tab open" while tabs exist). Fix: `activate` ignores tabs not in the Space.
- ⇧⌘T can create a duplicate after restoring the same tab from the Archive; self-closing sign-in popups land in ⇧⌘T's list.
- A sign-in popup can't close itself if you switched Space meanwhile.
- *Plausible*: a stale "playing" flag keeps a tab from ever sleeping (speaker icon stuck) after an embedded player is removed.
- *Plausible*: ghost split if you ⌘W or switch Space while the ⇧⌘D picker is open.
- History stores full URLs including sign-in tokens (`?code=`, magic links) and shows them as completions; restores count as visits.
- Saved passwords match the exact host only (login.example.com ≠ example.com).
- Going back to a sleeping pinned tab's pinned page wipes its back history.
- Two same-named downloads at once can collide (*plausible*).
- Deleting a profile may leave its cookies on disk (*plausible*).
- A hung background page piles up sleep checks every minute (*plausible*).
- Importing from Arc twice duplicates profiles and Spaces.
- Keychain read failures are treated as "new login", then fail silently.
- Favicon cache grows (cache-busting icon URLs make new entries, never pruned); GitHub's CI-status icon can stick.
- Settings → Clear History has no confirmation and doesn't refresh an open History window.
- In a split, the find bar sits over the right-most pane, not the one being searched.
- Peek sidebar closes at a fixed 262 pt, not the actual sidebar width.
- *Plausible*: the save-password bar's Save takes plain Return anywhere in the window.
- Performance: every tab row redraws on any hover/drag change; every favicon download redraws all icons.
- Info.plist: no document types (Open With), version never bumps. (Location and screen-recording usage strings added in §53.)
- Extensions: load errors only in the log; renaming an extension folder loses its data.

---

## Done

- **Batch 1 (2026-10-21)**: B1 ⌘W, B2 state reset, B4/B5 sleep protection, B6 save starvation, B7 http passwords, B15 window checks (key monitors, swipe, traffic lights), B21 second window, full-screen double-click, A#1 app links, A#3 address bar, A#4 Inspector. See PLAN.md §24.
- **Batch 2 (2026-10-21)**: B3 divider, B8 split sleep, B9–B12 blocker, B16 command bar, B17 collapsed-folder split, B18 phantom drag, B19 download links, B20 Space bar, A#2 error pages, A#11 tab actions, A#13 search engines, popup ⇧⌘T/other-Space closing. See PLAN.md §25.

- **After batch 2 (2026-10-21 → 26)**: A#14 downloads (right-click Download Image, frame attachments, persistent list; Save As/resume still open), A#5 passwords made workable without Apple's entitlement (encrypted vault, one Keychain approval, autofill, account menu; passkeys still impossible), verification codes from Messages/Mail, B6/B13 data safety follow-ups, PiP fixes, YouTube redirect sign-in, pages saved as .html, Speedometer 41 → 53 (page scripts listen only on login/code fields), white flash, blocker re-apply, "Make Default" button (A: default browser), cross-Space split view, closing returns to the last tab. See PLAN.md §26–39.
- **Site permissions (2026-11-10)**: A#7 screen sharing, A#6 website notifications (kept on disk, Settings → Privacy list), A#15 location (CoreLocation through WebKit's provider). Untested on the real sites. See PLAN.md §53.

- **After 2026-10-26** (PLAN.md §41–52): A#12 local files done (§47: address-bar paths, Finder drops, Open With); downloads no longer save on their own (§45 note: a page downloads only soon after you use it; Reddit's empty 429 shows an error page; Schoology PDFs open in the tab); the PDF viewer's download button works (§51); sign-ins inside embeds (§50); video full screen recovers after tab switches and closes (§52).

## Remaining (2026-10-26, updated 2026-11-10)

| From | Item | Impact |
|---|---|---|
| A#5 | Passkeys / security keys, Apple Pay, Passwords-app AutoFill — need Apple's entitlement; keep Safari for these | High (not fixable here) |
| A#9 | Right-click menu: Open in Split View / Space, Save Image As… | Medium |
| A#10 | Per-site panel: remembered permissions, clear site data | Medium |
| A#14 | Downloads: Save As / ask where, resume failed downloads | Medium |
| — | Private window, history import, AppleScript, translation | Low–Med |
| B | Low items still open: ⇧⌘T duplicate after Archive restore, history keeps sign-in tokens in URLs, favicon cache pruning, Arc import twice duplicates, sidebar re-render on hover (perf), Settings › Clear History has no confirmation, peek sidebar closes at a fixed 262 pt, VERSION fixed at 0.1.0 | Low |
| Test | DRM video (Netflix/Spotify); on real sites, the §53 features: Meet "Present" (macOS picker + Screen Recording prompt), Gmail notifications (banners from a self-signed Sail), Maps location — check before deleting Chrome/Arc | — |

Measured notes: Speedometer 3.1 Sail 53.3 vs Safari 55 (blocker ≈ 2 points; corner clipping and inspector 0). Load times match Safari within network noise. WebKit's macOS 27 `webView:willSubmitForm:` isn't called for third-party apps yet.

## Suggested order

1. **Data safety + daily blockers (small):** B1 ⌘W, B2 state reset, B6 save starvation, B4/B5 sleep protection, B7 http passwords, A#1 external apps, A#3 address bar, A#4 inspector.
2. **Annoyances:** B3 divider, B8 split sleep, B9–B12 blocker, B14–B19 UI/window issues, A#2 error pages, A#11 tab actions, A#13 search engines.
3. **Test on real sites before deleting Chrome/Arc:** Netflix/Spotify (DRM), Meet "Present" (screen share), Gmail notifications, a maps "find me".
4. **Bigger features:** context menu, site panel, downloads (Save As, resume), private window, history import, AppleScript.
5. **Accept, keep Safari for:** passkeys, Apple Pay, Passwords-app AutoFill.
