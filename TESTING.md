# Testing Sail

Read this sheet before you run a Sail self-test. It holds for the owner and for every AI builder.

Sail is a macOS browser written in Swift. The owner uses this Mac while tests run. A test must never take the keyboard focus or put a window in front. A background test that respects these rules is safe to run at any time.

## 1. Never in the foreground

Launch every test with exactly this shape:

```bash
S=$(mktemp -d /tmp/sailtest.XXXX); mkdir -p "$S/state"
open -g -n -W -a "$PWD/build/Sail.app" --env SAIL_NO_ACTIVATE=1 --env SAIL_STATE_DIR="$S/state" --env <TEST_VAR>=1 --stdout "$S/out.txt" --stderr "$S/err.txt"
```

- Always pass `-g` and `SAIL_NO_ACTIVATE=1`.
- Never activate Sail, never make a window key, and never call `orderFrontRegardless` in a new test. A foreground run takes the owner's keyboard focus, so it needs the owner's OK in chat first.
- Without that OK, do not write the foreground test. List the item as a hand check in SHAKEDOWN.md for the owner instead.
- Use an absolute app path, as above. `open -a` with a relative path fails.
- A direct shell launch of the binary gets no usable window. Go through `open`.
- Fullscreen tests are paused until the owner asks for them again.

## 2. Pages are hidden under `open -g`

Under `open -g` Sail opens no visible window. Test pages then have no size and `document.hidden` is true.

Sail's page script (`Passwords.script`) skips its scan on hidden pages. Login, code and card fields are never found on such a page.

Any test that needs Sail's page scripts must call `makeTestPagesVisible(tab)` (`Sources/Sail/Dev/TestPages.swift`) after the tab exists and before its first page load. The helper works only in a test store, so `SAIL_STATE_DIR` must be set. It changes Sail's own script world only.

The symptom to recognise: every page check fails at once while the store checks around it pass.

## 3. No real data, ever

- Never read the real Keychain, the real passwords CSV, Messages, Mail or Gmail.
- Never touch the running Sail in /Applications or its profiles (Personal, Work, Arc Profile 1).
- Never leave files in ~/Downloads. A test store downloads into its own folder.
- Mock network services locally, the way `SAIL_CODES_TEST` mocks Gmail.

## 4. Secrets tests use a throwaway keychain

Create a keychain for the run, pass it in, then delete it:

```bash
security create-keychain -p test "$S/test.keychain-db"
open -g -n -W -a "$PWD/build/Sail.app" --env SAIL_NO_ACTIVATE=1 --env SAIL_STATE_DIR="$S/state" --env SAIL_TEST_KEYCHAIN="$S/test.keychain-db" --env <TEST_VAR>=1 --stdout "$S/out.txt" --stderr "$S/err.txt"
security delete-keychain "$S/test.keychain-db"; rm -rf "$S"
```

`SAIL_PASSWORD_TEST` and `SAIL_CARD_TEST` refuse to run without `SAIL_TEST_KEYCHAIN`. Both need Sail's page scripts, so read section 2 as well.

Use only fake logins and the public card test numbers:

- 4242 4242 4242 4242
- 5555 5555 5555 4444
- 3782 822463 10005

Never print a card number or a password in test output. The last 4 digits of a test number are the only part you may print.

## 5. Builds are slow, so plan the runs

- `scripts/bundle.sh` is a full release build. It takes about 1.5 minutes or more.
- Fix compile errors with `swift build` first. Bundle and run only when the code compiles.
- Add every diagnostic you need in one go. Do not spend one run per guess.
- Allow at most 3 app runs per task. After that, stop and report the failing lines with your best guess at the cause.
- Never pass `--install`. Only the owner's main session installs the app.

## 6. Keep tests short

Poll for a condition every 100 ms for up to about 3 s. Do not use fixed long sleeps and do not sit in an idle waiting loop. A whole test should finish in under about 30 s.

## 7. Output contract

Print one line per check, then a final line:

```
[tag] PASS <name>
[tag] FAIL <name> (<why>)
[tag] ALL PASSED
[tag] N FAILED
```

Flush with `fflush(stdout)` and finish with `exit(failures == 0 ? 0 : 1)`. Read the results with:

```bash
grep '\[tag\]' "$S/out.txt"
```

## 8. Git

Never push. Never commit to main. Work on a branch or in a worktree. Delete the temp folder after each run.

## 9. Existing test switches

These come from `Sources/Sail/Dev/Probes.swift`. Most switches turn on with `--env <VAR>=1`. One takes a value instead, as the table says. The header comment of that file lists every switch with one line each.

A switch marked with the owner's OK needs a window in front. Ask in chat before you run it, or make it a hand check in SHAKEDOWN.md.

| Variable | What it checks | Also needs |
| --- | --- | --- |
| `SAIL_SELFTEST` | the whole self-test | the owner's OK (foreground launch) |
| `SAIL_PASSWORD_TEST` | the password vault: import, fill, save, update, never-save, delete, on fake logins | `SAIL_TEST_KEYCHAIN`; the switch takes the CSV path, not `1` |
| `SAIL_CARD_TEST` | the card store, vault encryption, field detection, fill with and without Touch ID, split card frames, save/update/never prompts | `SAIL_TEST_KEYCHAIN` |
| `SAIL_CODES_TEST` | verification codes on made-up Messages and Mail files, and Gmail against a local mock of Google | the owner's OK (window in front), about 25 s |
| `SAIL_FOCUS_TEST` | the focus checks | `SAIL_STATE_DIR` |
| `SAIL_APP_GATE_TEST` | the app gate, time bank, ladder, agent and watcher | `SAIL_STATE_DIR` |
| `SAIL_CLASSES_TEST` | the classes checks on a fake clock | `SAIL_CLASSES_RELAUNCH=1` checks the state after a relaunch |
| `SAIL_TAB_NAMING_TEST` | tab auto-naming against a local stand-in for Schoology and a mock model | `SAIL_TAB_NAMING_REAL`, `SAIL_TAB_NAMER_ENDPOINT` |
| `SAIL_PEEK_TEST` | Peek and the shift-hover previews on a local site | the owner's OK for real clicks; `SAIL_PEEK_BACKGROUND=1` keeps it in the background instead |
| `SAIL_FILES_TEST` | address bar paths, drops, Finder's open event | none |
| `SAIL_PDF_TEST` | Go to Page, find, print, Export as PDF, zoom | none |
| `SAIL_DOWNLOAD_POLICY_TEST` | which responses may become downloads | `SAIL_STATE_DIR` |
| `SAIL_CLIPBOARD_DOWNLOAD_TEST` | download to the clipboard, on local servers and temp folders | none |
| `SAIL_CONTROL_URL_TEST` | the `sail://` URLs, on test Spaces | `SAIL_STATE_DIR` |
| `SAIL_LINK_ROUTING_TEST` | links from other apps reach the window, never History | `SAIL_STATE_DIR` |
| `SAIL_NOTIFICATIONS_TEST` | website notifications, their sheet, clicks and Settings | none |
| `SAIL_EMBED_SIGNIN_TEST` | a sign-in inside an embedded frame | none |
| `SAIL_ONBOARDING_TEST` | first-run setup, with stand-ins for every macOS step | `SAIL_STATE_DIR` |
| `SAIL_FRIENDS_EDITION_TEST` | the friends build: Gmail and `sail://` off, report scrubbing | none |
| `SAIL_UPDATE_TEST` | in-app updates: off in the owner's build, menu item, waiting for a focus to end, SailWatch during an install; never starts Sparkle | `SAIL_STATE_DIR`; run it on a friends bundle with a feed and key too |
| `SAIL_SITE_PERMISSIONS_TEST` | screen sharing and location, with mock screens and a fake position | the window on screen, the owner's OK |
| `SAIL_PIP_CRASH_TEST` | picture in picture cannot crash Sail | none |
| `SAIL_PIP_FOCUS_TEST` | when auto picture-in-picture follows the window | the window on screen, the owner's OK |
| `SAIL_MEMORY_TEST` | the Memory window: rows, footprints, sleep, reload | the window on screen, the owner's OK |
| `SAIL_FULLSCREEN_TEST` | video full screen, enter and exit, Esc, tab switch | paused; do not run it |

## 10. Hand checks

A background test cannot see looks, menus, Touch ID prompts or real sites. Anything in that list goes in SHAKEDOWN.md for the owner, as a tick box with the step and what to expect. Never fake a hand check with a test that quietly skips it.
