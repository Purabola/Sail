import Foundation
import AppKit
import WebKit
import PDFKit

// Developer-only hooks, switched on with environment variables. None run in normal use.
//   SAIL_NO_ACTIVATE=1     don't bring Sail to the front at launch (test runs with `open -g` while the Mac is in use)
//   SAIL_BENCH_URLS=a,b,c  open these sites one by one (benchmark mode; uses a fresh, unsaved state)
//   SAIL_BENCH_SLEEP=1     ...then put every background tab to sleep
//   SAIL_SELFTEST=1        run the self-test, print PASS/FAIL, quit. Launch with `open` (not `open -g`):
//                          focus and picture-in-picture checks need a real window, and a background
//                          launch can come up without one.
//   SAIL_PROBE=<seconds>   test which ad/tracker scripts load in the current page
//   SAIL_EMBED_TEST=<port> third-party iframe cookies + window.open popups against a local test server
//                          (SAIL_EMBED_ITP=1: with cross-site tracking prevention on)
//   SAIL_DOCS_TEST=<doc url>  Google Docs text resolution (canvas pixels per CSS pixel; 2 on Retina)
//   SAIL_DPR_TEST=1        pixel ratio pages see off-screen and on screen
//   SAIL_LOGIN_TEST=<port> popup sign-in round trip (other site → callback → BroadcastChannel) on a local server
//   SAIL_DOWNLOAD_POLICY_TEST=1  only the download policy checks (which responses may become downloads;
//                          Dev/DownloadPolicyProbes.swift; needs SAIL_STATE_DIR), then quit
//   SAIL_CLIPBOARD_DOWNLOAD_TEST=1  only the download-to-clipboard checks (a local server, temp folders, a private
//                          pasteboard: never ~/Downloads or your clipboard; Dev/ClipboardDownloadProbes.swift), then quit
//   SAIL_CONTROL_URL_TEST=1  only the sail:// control URL checks (parsing, the dispatcher on test Spaces, a page's
//                          sail:// refused; never `open sail://…`; needs SAIL_STATE_DIR; Dev/ControlURLProbes.swift), then quit
//   SAIL_LINK_ROUTING_TEST=1  links from other apps reach the browser window, never History (macOS's link event sent
//                          to this process only; needs SAIL_STATE_DIR; Dev/LinkRoutingProbes.swift), then quit
//   SAIL_FRIENDS_EDITION_TEST=1  the friends build (PLAN.md §67) forced: Gmail codes, Claude without a CLI
//                          and sail:// off, report scrubbing (Dev/FriendsEditionProbes.swift), then quit
//   SAIL_UPDATE_TEST=1     in-app updates (PLAN.md §72): who gets them, the menu item, the wait for a focus to end, SailWatch
//                          during an install; the updater is never started, no network (needs SAIL_STATE_DIR;
//                          Dev/UpdateProbes.swift), then quit. =start: no checks, really start it in a friends build
//                          (a hand test with a feed on 127.0.0.1)
//   SAIL_ONBOARDING_TEST=1  only the first-run setup checks (stand-ins for every macOS step, a stand-in Ollama on a
//                          loopback port; needs SAIL_STATE_DIR; with SAIL_ONBOARDING=1 also the window; Dev/OnboardingProbes.swift)
//   SAIL_FULLSCREEN_TEST=1 only the video full-screen checks (enter/exit loops, Esc, tab switch, ⌘W,
//                          sleep, splits, a full-screen window; Dev/FullscreenProbes.swift), then quit.
//                          Needs the window in front. SAIL_FULLSCREEN_VERBOSE=1 prints more;
//                          SAIL_FULLSCREEN_YOUTUBE=<watch url> also YouTube's own button (network)
//   SAIL_SITE_PERMISSIONS_TEST=1  only the screen sharing and location checks (a local server, mock
//                          screens and a fake position source: no real capture or CoreLocation;
//                          Dev/SitePermissionProbes.swift), then quit. Needs the window on screen
//   SAIL_PIP_CRASH_TEST=1  picture in picture can't crash Sail: rapid on/off, a half-open PiP the page leaves,
//                          closing/sleeping/navigating a tab in PiP (Dev/PiPCrashProbes.swift), then quit
//   SAIL_PIP_FOCUS_TEST=1  only the auto picture-in-picture checks (follows whether the window can be seen,
//                          not which app is active; Dev/PiPFocusProbes.swift), then quit. Needs the window on screen
//   SAIL_FULLSCREEN_EXPERIMENT=1  what each suspect does to a video in full screen (app switch, picture in
//                          picture, GPU or page process killed; Dev/FullscreenBlackProbes.swift), printed, then quit.
//                          SAIL_FSX_HOLD=<s>: only enter, press ⌃⌥⌘M (Mark Full-Screen Problem), hold, leave
//   SAIL_MEMORY_TEST=1     only the Memory window checks (local pages: rows, footprints, sleep the oldest N and
//                          what stays awake, Reload in a fresh process, refresh only while visible;
//                          Dev/MemoryProbes.swift), then quit. Needs the window on screen
//   SAIL_TAB_NAMING_TEST=1  only the tab auto-naming checks (a local stand-in for Schoology: a PDF with a title, an
//                          attachment, link text, the assignment name; the model against a mock endpoint;
//                          Dev/TabNamingProbes.swift), then quit. SAIL_TAB_NAMING_REAL=1 also asks the real local model once
//   SAIL_PEEK_TEST=1       only the Peek and shift-hover preview checks (a local site: links, an article, a JSON-LD
//                          product, a page with no metadata, one that never answers, a streaming stand-in for the
//                          local model; Dev/PeekProbes.swift), then quit. ~20 s, needs the window in front for real
//                          clicks; SAIL_PEEK_BACKGROUND=1 (with `open -g -j`) never takes focus and calls the handlers
//   SAIL_PREVIEW_FETCH=<url,url…>  what the shift-hover preview reads from each page (plain fetch, else a hidden web
//                          view), with times, printed, then quit. Use a throwaway SAIL_STATE_DIR (a fresh profile)
//   SAIL_RENDER_PEEK=<dir> draw the Peek (with a stand-in page) and the preview card, light and dark, as PNGs, then quit
//   SAIL_TAB_NAMER_ENDPOINT=<http://127.0.0.1:port>  name tabs with this local server instead of the model gateway
//   SAIL_EMBED_SIGNIN_TEST=1  only the sign-in inside an embedded frame check (FRCDesignApp in Onshape;
//                          Dev/EmbedSignInProbes.swift), then quit
//   SAIL_NOTIFICATIONS_TEST=1  only the website notifications checks (permission sheet, delivery to a stand-in
//                          for Notification Center, clicks, Settings; Dev/NotificationProbes.swift), then quit
//   SAIL_FRAME_COOKIES=<url,url…>  open each page in turn and list the cookies stored (names, never values)
//   SAIL_PORTAL_TEST=1       how far school-portal.example's Schoology sign-in popup gets (no credentials entered)
//   SAIL_HTTP_TEST=<url>   a plain-http page loads (App Transport Security)
//   SAIL_PRINT_TEST=<dir>  Export as PDF (pages, text) and window.print() reaching Sail
//   SAIL_COOKIE_TEST=<port> a cookie set in one tab is sent by a new tab's first load (SAIL_COOKIE_HOST=lvh.me:
//                          across an apex → www redirect); SAIL_TEST_STORE_ID=<uuid> uses an on-disk store
//   SAIL_CODES_TEST=1      only the verification-code checks, on made-up Messages and Mail files in a temporary
//                          folder (never the real ones): archived bodies, WAL rows, the lookback window, speed,
//                          the pill in a page, instant reads on database changes and the 5 s fallback, and Gmail
//                          against a local mock of Google's sign-in and API with an in-memory store (never the
//                          Keychain or Google) (Dev/CodeProbes.swift), then quit. ~25 s, needs the window in front
//   SAIL_MAIL_CHECK=1      counts only: recent Mail messages, summaries, message files found, codes found
//   SAIL_EVAL=<js>         run JavaScript in the current page a few times and print the result
//                          (SAIL_EVAL_URL=<url> opens that page first)
//   SAIL_RENDER_FOCUS=<dir> draw the focus UI (setup sheet, sidebar card in focus and breaks, floating
//                          timer, resting page, challenge) into <dir> as PNGs, light and dark, then quit.
//                          Use with SAIL_STATE_DIR. More focus hooks: Dev/FocusProbes.swift
//   SAIL_RENDER_REDESIGN=<dir> draw every UI surface from made-up data into <dir> as PNGs, light and dark, 2×, then
//                          quit (for redesign before/after; needs SAIL_STATE_DIR; Dev/RedesignRenders.swift)
//   SAIL_FOCUS_TEST=1      only the focus part of the self-test (quicker), then quit
//   SAIL_APP_GATE_TEST=1   only the app gate, time bank, ladder, agent and watcher checks (PLAN.md 70)
//   SAIL_FILES_TEST=1      only the local files checks (address bar paths, drops, Finder's open event;
//                          SAIL_FILES_ICLOUD=<file>: also a file iCloud moved off the Mac)
//   SAIL_PDF_TEST=1        only the PDF checks (Go to Page, find, print, Export as PDF, zoom; also run
//                          by SAIL_FILES_TEST and the full self-test)
//   SAIL_FILES_LAUNCHED=<name> after a launch with a file (`open -n -a build/Sail.app --env … file`):
//                          check a tab shows a file of that name, then quit
//   SAIL_CLASSES_TEST=1    only the classes checks (fake clock; Dev/ClassProbes.swift), then quit;
//                          SAIL_CLASSES_RELAUNCH=1 on the same state dir checks what it left after a relaunch
//   SAIL_FOCUS_NOW_OFFSET=<seconds>  shift focus time (try a break without waiting)
//   SAIL_FOCUS_SKIP_CHALLENGE=1      a "Skip" button on the focus challenge
//                          (these two, and the focus self-test, only with SAIL_STATE_DIR set elsewhere)
//   SAIL_CLAUDE_PATH=<file>          use this as the Claude CLI for the challenge (tests: a stub script)
//   SAIL_DEMO=1            set up a sample sidebar for screenshots (=split: 4-pane grid, =split-columns / =split-rows: two panes; =find: find bar;
//                          =<text>: ⌘T with text). Add SAIL_DARK=1 for dark mode.

extension Browser {
    func runDevHooks(_ env: [String: String]) {
        // Print each line as it happens, even when output goes to a file.
        setvbuf(stdout, nil, _IOLBF, 0)
        if let urls = env["SAIL_BENCH_URLS"] {
            runBenchmark(urls: urls.split(separator: ",").compactMap { URL(string: String($0)) },
                         sleepAfter: env["SAIL_BENCH_SLEEP"] != nil)
        }
        if env["SAIL_SELFTEST"] != nil {
            runSelfTest()
        }
        if env["SAIL_DOWNLOAD_POLICY_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runDownloadPolicySelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_CLIPBOARD_DOWNLOAD_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runClipboardDownloadSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_ONBOARDING_TEST"] != nil {  // first-run setup (Dev/OnboardingProbes.swift)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runOnboardingSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_CONTROL_URL_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runControlURLSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_LINK_ROUTING_TEST"] != nil {  // links from other apps (Dev/LinkRoutingProbes.swift)
            Task { @MainActor in
                var failures = 0
                await runLinkRoutingSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_FRIENDS_EDITION_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runFriendsEditionSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_UPDATE_TEST"] == "1" {  // in-app updates (Dev/UpdateProbes.swift)
            Task { @MainActor in
                var failures = 0
                await runUpdateSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_FULLSCREEN_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runFullscreenSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_SITE_PERMISSIONS_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runSitePermissionsSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_PIP_CRASH_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runPiPCrashSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_PIP_FOCUS_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runPiPFocusSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_MEMORY_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runMemorySelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_PEEK_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runPeekSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if let list = env["SAIL_PREVIEW_FETCH"] {
            runPreviewFetch(list)
        }
        if let directory = env["SAIL_RENDER_PEEK"] {
            runPeekRender(into: directory)
        }
        if env["SAIL_TAB_NAMING_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runTabNamingSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_FULLSCREEN_EXPERIMENT"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                await runFullscreenExperiment()
                fflush(stdout)
                exit(0)
            }
        }
        if env["SAIL_EMBED_SIGNIN_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runEmbedSignInSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_CODES_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runCodesSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_NOTIFICATIONS_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runNotificationSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if let directory = env["SAIL_RENDER_FOCUS"] {
            runFocusRender(into: directory)
        }
        if let directory = env["SAIL_RENDER_REDESIGN"] {
            runRedesignRender(into: directory)
        }
        if env["SAIL_PDF_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runPDFSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_FILES_TEST"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                await runFileSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if let name = env["SAIL_FILES_LAUNCHED"] {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                let tab = space.allTabs.first { $0.url?.lastPathComponent == name }
                let ok = tab != nil && selectedTab === tab && tab?.webView?.url?.lastPathComponent == name
                print("[selftest] \(ok ? "PASS" : "FAIL") launched from Finder with \(name): it's the selected tab")
                fflush(stdout)
                exit(ok ? 0 : 1)
            }
        }
        if env["SAIL_CLASSES_TEST"] != nil || env["SAIL_CLASSES_RELAUNCH"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                var failures = 0
                func check(_ ok: Bool, _ name: String) {
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                if env["SAIL_CLASSES_RELAUNCH"] != nil { runClassesRelaunchCheck(check) }
                else { await runClassesSelfTest(check, keepForRelaunch: true) }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_APP_GATE_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runAppGateSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if env["SAIL_FOCUS_TEST"] != nil {
            Task { @MainActor in
                var failures = 0
                await runFocusSelfTest { ok, name in
                    print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                    if !ok { failures += 1 }
                }
                print("[selftest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
        }
        if let csv = env["SAIL_PASSWORD_TEST"] {
            // Only ever against a throwaway keychain file, never the real Keychain.
            guard env["SAIL_TEST_KEYCHAIN"] != nil else {
                print("[pwtest] refusing to run without SAIL_TEST_KEYCHAIN")
                exit(1)
            }
            runPasswordTest(csvPath: csv)
        }
        if env["SAIL_CARD_TEST"] != nil {
            // Saved cards end to end, in a throwaway keychain and state folder only.
            guard env["SAIL_TEST_KEYCHAIN"] != nil else {
                print("[cardtest] refusing to run without SAIL_TEST_KEYCHAIN")
                exit(1)
            }
            runCardTest()
        }
        if env["SAIL_CRASH_TEST"] != nil {
            Task { @MainActor in
                let tab = open(URL(string: "https://example.com")!)
                try? await Task.sleep(for: .seconds(4))
                let pid = (tab.webView?.value(forKey: "_webProcessIdentifier") as? Int32) ?? 0
                print("[crash] before: awake=\(tab.isAwake) page process=\(pid)")
                if pid > 0 { kill(pid, SIGKILL) }
                for second in 1...6 {
                    try? await Task.sleep(for: .seconds(1))
                    print("[crash] +\(second)s: awake=\(tab.isAwake) loading=\(tab.isLoading) url=\(tab.url?.host() ?? "-")")
                }
                fflush(stdout)
                exit(0)
            }
        }
        if let port = env["SAIL_EMBED_TEST"] {
            // Third-party iframe cookies and window.open popups, against a local test server on two
            // sites (localhost frames inside 127.0.0.1).
            Task { @MainActor in
                if env["SAIL_EMBED_ITP"] != nil { space.profile.setPreventsCrossSiteTracking(true) }
                let tab = open(URL(string: "http://localhost:\(port)/set")!)
                try? await Task.sleep(for: .seconds(2))
                print("[embed] tracking prevention: \(space.profile.preventsCrossSiteTracking.map(String.init) ?? "?")")
                tab.load(URL(string: "http://127.0.0.1:\(port)/top.html")!)
                try? await Task.sleep(for: .seconds(3))
                let tabsBefore = space.today.count
                _ = try? await tab.webView?.evaluateJavaScript("window.open('http://localhost:\(port)/popup.html'); 1")
                try? await Task.sleep(for: .seconds(1))
                let opened = space.today.count - tabsBefore
                try? await Task.sleep(for: .seconds(2))
                print("[embed] popup tabs opened: \(opened), now \(space.today.count - tabsBefore), selected is opener: \(selectedTab === tab)")
                print("[embed] \(tab.title)")
                // Icons: two sections of one site with different icons, a third sharing the site's.
                let base = "http://127.0.0.1:\(port)"
                for path in ["/sheets/x", "/docs/x", "/other/x"] {
                    tab.load(URL(string: base + path)!)
                    try? await Task.sleep(for: .seconds(2))
                }
                let icon = { (path: String) in self.favicons.image(for: URL(string: base + path)!)?.tiffRepresentation }
                print("[embed] icons: sheets \(icon("/sheets/y") != nil), docs differs \(icon("/docs/y") != icon("/sheets/y")), "
                      + "other shares site icon \(icon("/other/y") == icon("/sheets/y")), unseen section uses site icon \(icon("/new/y") == icon("/sheets/y"))")
                fflush(stdout)
                exit(0)
            }
        }
        if env["SAIL_DPR_TEST"] != nil {
            // Pixel ratio a page sees when it loads in the background vs. on screen (Docs sizes its
            // text canvas from it once, so a 1 there means blurry text).
            Task { @MainActor in
                let shown = open(URL(string: "https://example.com")!)
                let background = makeTab(url: URL(string: "https://example.org")!, in: space)
                space.today.append(background)
                background.wake()
                try? await Task.sleep(for: .seconds(4))
                let js = "devicePixelRatio"
                let a = try? await shown.webView?.evaluateJavaScript(js)
                let b = try? await background.webView?.evaluateJavaScript(js)
                print("[dpr] main screen \(NSScreen.main?.backingScaleFactor ?? 0), sharpest \(NSScreen.screens.map(\.backingScaleFactor).max() ?? 0), window \(shown.webView?.window?.backingScaleFactor ?? 0)")
                print("[dpr] shown tab \(a ?? "-"), background tab \(b ?? "-") (in window: \(background.webView?.window != nil))")
                select(background)
                try? await Task.sleep(for: .seconds(2))
                let c = try? await background.webView?.evaluateJavaScript(js)
                print("[dpr] background tab after showing it: \(c ?? "-")")
                fflush(stdout)
                exit(0)
            }
        }
        if let doc = env["SAIL_DOCS_TEST"].flatMap(URL.init(string:)) {
            // Google Docs text resolution: canvas pixels per CSS pixel of its page tiles, under a few
            // conditions, in a real window (launch with plain `open`).
            Task { @MainActor in
                let js = """
                const c = document.querySelector('canvas.kix-canvas-tile-content');
                const t = document.createElement('canvas'); t.width = 1632; t.height = 2112;
                const g = t.getContext('2d'); g.fillStyle = '#f00'; g.fillRect(0, 0, 4, 4);
                const gl = document.createElement('canvas').getContext('webgl2');
                return JSON.stringify({ratio: c ? c.width / c.getBoundingClientRect().width : null,
                  tiles: document.querySelectorAll('canvas.kix-canvas-tile-content').length,
                  dpr: devicePixelRatio, mem: navigator.deviceMemory, cores: navigator.hardwareConcurrency,
                  bigCanvasWorks: g.getImageData(0, 0, 1, 1).data[0] === 255, webgl2: !!gl,
                  gpu: gl ? gl.getParameter(gl.RENDERER) : null, ua: navigator.userAgent.slice(-60)})
                """
                let tab = open(doc)
                func measure(_ label: String) async {
                    try? await Task.sleep(for: .seconds(12))
                    let result = try? await tab.webView?.callAsyncJavaScript(js, contentWorld: .page)
                    print("[docs] \(label): \(result ?? "nil")")
                }
                await measure("Sail's user agent")
                fflush(stdout)
                exit(0)
            }
        }
        if let port = env["SAIL_LOGIN_TEST"] {
            // A popup sign-in like school-portal.example's Schoology login: the popup visits another site, comes
            // back to a callback that sets the session cookie and tells the page via BroadcastChannel.
            Task { @MainActor in
                let tab = open(URL(string: "http://127.0.0.1:\(port)/login-top.html")!)
                try? await Task.sleep(for: .seconds(2))
                _ = try? await tab.webView?.evaluateJavaScript("document.querySelector('button').click(); 1")
                for second in [1, 3, 6] {
                    try? await Task.sleep(for: .seconds(second == 1 ? 1 : 3))
                    let popup = space.today.first { $0.opener === tab }
                    print("[login] +\(second)s page: \(tab.title) | popup: \(popup.map { "\($0.url?.absoluteString ?? "-") (\($0.title))" } ?? "none") | selected: \(selectedTab === tab ? "page" : selectedTab === popup ? "popup" : "other")")
                }
                fflush(stdout)
                exit(0)
            }
        }
        if let port = env["SAIL_DOWNLOAD_POPUP_TEST"] {
            // A target=_blank link that's a download: no empty tab left behind, download completes.
            Task { @MainActor in
                let tab = open(URL(string: "http://127.0.0.1:\(port)/dl-top.html")!)
                try? await Task.sleep(for: .seconds(2))
                let before = space.today.count
                _ = try? await tab.webView?.evaluateJavaScript("document.getElementById('l').click(); 1")
                try? await Task.sleep(for: .seconds(3))
                let finished = downloads.items.contains { $0.destination?.lastPathComponent.hasPrefix("sail-download-test") == true && $0.state == .finished }
                print("[dlpopup] tabs before \(before), after \(space.today.count), selected is page: \(selectedTab === tab), download finished: \(finished)")
                // An attachment loaded in a frame downloads too.
                tab.load(URL(string: "http://127.0.0.1:\(port)/dl-frame.html")!)
                try? await Task.sleep(for: .seconds(3))
                let frameDownloads = downloads.items.filter { $0.filename.hasPrefix("sail-download-test") && $0.state == .finished }.count
                let saved = (try? Data(contentsOf: store.directory.appendingPathComponent("downloads.json"))).map { String(decoding: $0, as: UTF8.self) } ?? ""
                print("[dlpopup] finished test downloads: \(frameDownloads) (expect 2), history saved: \(saved.contains("sail-download-test"))")
                for item in downloads.items { if let file = item.destination { try? FileManager.default.removeItem(at: file) } }
                fflush(stdout)
                exit(0)
            }
        }
        if let port = env["SAIL_COOKIE_TEST"] {
            // A cookie set in one tab is sent by the very first load of a new tab.
            Task { @MainActor in
                let base = env["SAIL_COOKIE_HOST"] ?? "127.0.0.1"
                let first = open(URL(string: "http://\(base):\(port)/\(base == "127.0.0.1" ? "setlong" : "setdomain")")!)
                try? await Task.sleep(for: .seconds(2))
                for attempt in 1...3 {
                    let fresh = open(URL(string: base == "127.0.0.1" ? "http://127.0.0.1:\(port)/me" : "http://\(base):\(port)/apex")!)
                    try? await Task.sleep(for: .seconds(2))
                    print("[cookie] new tab \(attempt): \(fresh.title)")
                    if attempt == 2 { first.sleep() }
                }
                fflush(stdout)
                exit(0)
            }
        }
        if let list = env["SAIL_LOAD_TIMING"] {
            // How long Sail's own work takes before the network starts, and total load time.
            Task { @MainActor in
                await blocker.waitUntilReady()
                try? await Task.sleep(for: .seconds(2))
                let clock = ContinuousClock()
                let configTime = clock.measure { for _ in 0..<20 { _ = space.makeConfiguration(extensions: extensions.controller) } }
                print("[timing] make configuration: \(configTime / 20)")
                for site in list.split(separator: ",").compactMap({ URL(string: String($0)) }) {
                    for pass in 1...2 {  // pass 2: warm caches/connection
                        let start = clock.now
                        let tab = open(site)
                        let opened = clock.now - start
                        var committed: Duration?
                        while clock.now - start < .seconds(20) {
                            if committed == nil, (tab.webView?.estimatedProgress ?? 0) > 0.1 { committed = clock.now - start }
                            if let webView = tab.webView, !webView.isLoading, webView.estimatedProgress >= 1 { break }
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                        print("[timing] \(site.host() ?? "") pass \(pass): open() \(opened), first progress \(committed.map { "\($0)" } ?? "-"), loaded \(clock.now - start)")
                        close(tab)
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                fflush(stdout)
                exit(0)
            }
        }
        if env["SAIL_DOM_BENCH"] != nil {
            // A Speedometer-like DOM workload in an iframe (todo items added, toggled, removed).
            Task { @MainActor in
                let tab = open(URL(string: "https://example.com/")!)
                try? await Task.sleep(for: .seconds(2))
                tab.webView?.loadHTMLString("<iframe id=f style='width:800px;height:600px'></iframe>", baseURL: URL(string: "https://example.com/bench"))
                try? await Task.sleep(for: .seconds(1))
                let js = """
                const doc = document.getElementById('f').contentDocument;
                doc.body.innerHTML = '<ul id=list></ul>';
                const list = doc.getElementById('list');
                const frame = () => Promise.resolve();
                const start = performance.now();
                for (let round = 0; round < 20; round++) {
                  for (let i = 0; i < 100; i++) {
                    const li = doc.createElement('li');
                    li.innerHTML = '<input type=checkbox><label>Item ' + i + '</label><button>x</button>';
                    list.appendChild(li);
                    if (i % 10 === 0) await frame();
                  }
                  for (const li of list.children) li.querySelector('input').checked = !li.querySelector('input').checked;
                  list.getBoundingClientRect();
                  await frame();
                  list.innerHTML = '';
                  await frame();
                }
                return performance.now() - start;
                """
                var times: [Double] = []
                for _ in 0..<5 {
                    if let ms = try? await tab.webView?.callAsyncJavaScript(js, contentWorld: .page) as? Double { times.append(ms) }
                }
                print("[dombench] ms per run: \(times.map { Int($0) }), median \(Int(times.sorted()[times.count / 2]))")
                fflush(stdout)
                exit(0)
            }
        }
        if env["SAIL_PORTAL_TEST"] != nil {
            // How far school-portal.example's "Continue with Schoology" popup gets (no sign-in is attempted).
            Task { @MainActor in
                let tab = open(URL(string: "https://school-portal.example/grades")!)
                try? await Task.sleep(for: .seconds(5))
                _ = try? await tab.webView?.evaluateJavaScript(
                    "[...document.querySelectorAll('button')].find(b => b.innerText.includes('Continue with Schoology'))?.click(); 1")
                for step in 0..<5 {
                    try? await Task.sleep(for: .seconds(4))
                    let popup = space.today.first { $0.opener === tab }
                    if step == 0, let popup {
                        _ = try? await popup.webView?.evaluateJavaScript(
                            "[...document.querySelectorAll('a,button')].find(b => b.innerText.includes('DISTRICT Login'))?.click(); 1")
                        var seen: [String] = []
                        for _ in 0..<40 {
                            try? await Task.sleep(for: .milliseconds(150))
                            if let url = popup.webView?.url?.absoluteString, url != seen.last { seen.append(url) }
                        }
                        for url in seen { print("[portal] chain: \(url.prefix(160))") }
                        try? await Task.sleep(for: .seconds(3))
                        let options = try? await popup.webView?.callAsyncJavaScript(
                            "return [...document.querySelectorAll('a,button,[role=button]')].map(e => (e.innerText || e.getAttribute('aria-label') || e.title || '').trim().slice(0, 40) + ' -> ' + (e.href || '')).filter(s => s.length > 5).slice(0, 15).join(' ;; ')",
                            contentWorld: .page) as? String
                        print("[portal] classlink options: \(options ?? "-")")
                        _ = try? await popup.webView?.evaluateJavaScript(
                            "[...document.querySelectorAll('a,button,[role=button]')].find(e => /google/i.test(e.innerText + (e.getAttribute('aria-label') || '') + (e.title || '') + (e.className || '')))?.click(); 1")
                        try? await Task.sleep(for: .seconds(4))
                        for candidate in space.today where candidate !== tab {
                            let text = try? await candidate.webView?.callAsyncJavaScript(
                                "return document.body.innerText.replace(/\\s+/g, ' ').slice(0, 200)", contentWorld: .page) as? String
                            print("[portal] after Google: tab \(candidate.url?.absoluteString.prefix(120) ?? "-") | \(text ?? "-")")
                        }
                    }
                    let text = try? await popup?.webView?.callAsyncJavaScript(
                        "return document.body.innerText.replace(/\\s+/g, ' ').slice(0, 300)", contentWorld: .page) as? String
                    print("[portal] popup: \(popup?.url?.absoluteString ?? "none") | \(text ?? "-")")
                }
                fflush(stdout)
                exit(0)
            }
        }
        if let address = env["SAIL_HTTP_TEST"].flatMap(URL.init(string:)) {
            // A plain-http page loads (App Transport Security must allow web content).
            Task { @MainActor in
                let tab = open(address)
                try? await Task.sleep(for: .seconds(6))
                let title = try? await tab.webView?.evaluateJavaScript("document.title")
                print("[http] \(tab.webView?.url?.absoluteString ?? "-") page title: \(title ?? "none")")
                fflush(stdout)
                exit(0)
            }
        }
        if let directory = env["SAIL_PRINT_TEST"] {
            // Export as PDF on several kinds of site (text count per PDF), and window.print() reaching Sail.
            Task { @MainActor in
                let sites = ["https://en.wikipedia.org/wiki/Sailing", "https://example.com", "https://github.com/apple/swift",
                             "https://www.apple.com/macbook-air/", "https://news.ycombinator.com", "https://developer.mozilla.org/en-US/docs/Web/CSS"]
                var tab: Tab?
                for (index, site) in sites.enumerated() {
                    let current = open(URL(string: site)!)
                    tab = current
                    try? await Task.sleep(for: .seconds(6))
                    let file = URL(fileURLWithPath: directory).appendingPathComponent("site\(index).pdf")
                    if let webView = current.webView, let window = webView.window {
                        savePDF(of: webView, to: file, window: window)
                    } else {
                        print("[print] no window (launch with plain `open`); export refused")
                    }
                    try? await Task.sleep(for: .seconds(4))
                    let pdf = PDFDocument(url: file)
                    print("[print] \(site): pages \(pdf?.pageCount ?? 0), text \((pdf?.string ?? "").count) chars, \((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) bytes")
                }
                var asked = false
                printRequestHook = { asked = $0 === tab }
                _ = try? await tab?.webView?.evaluateJavaScript("window.print(); 1")
                try? await Task.sleep(for: .seconds(1))
                print("[print] window.print() reached Sail: \(asked)")
                fflush(stdout)
                exit(0)
            }
        }
        if env["SAIL_KEY_TEST"] != nil {
            Task { @MainActor in
                // A page in each of the first two Spaces, like real use.
                _ = open(URL(string: "https://example.com")!)
                if spaces.count >= 2 {
                    switchSpace(to: spaces[1])
                    _ = open(URL(string: "https://example.org")!)
                    switchSpace(to: spaces[0])
                }
                try? await Task.sleep(for: .seconds(3))
                print("[keys] \(await pressSpaceShortcuts())/4 Space switches with the page focused")
                fflush(stdout)
                exit(0)
            }
        }
        if let path = env["SAIL_ARC_IMPORT"] {
            runArcImportTest(path: path)
        }
        if let mode = env["SAIL_DEMO"] {
            if env["SAIL_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
            runDemo(commandBarText: mode == "1" ? nil : mode)
        }
        if env["SAIL_PROBE"] != nil {
            runAdBlockProbe()
        }
        if env["SAIL_MAIL_CHECK"] != nil {
            // Counts only, never subjects, senders or codes: whether Sail can see recent mail.
            Task.detached { print("[mailcheck] \(OneTimeCodes.mailCounts())"); fflush(stdout) }
        }
        if let script = env["SAIL_EVAL"] {
            if let url = env["SAIL_EVAL_URL"].flatMap(URL.init(string:)) { open(url) }
            runEvalProbe(script)
        }
        if let pages = env["SAIL_FRAME_COOKIES"] {
            // Opens each page (comma-separated) in turn and lists the cookies the store then holds:
            // names, domains and attributes, never values. Test stores only (SAIL_STATE_DIR).
            Task { @MainActor in
                let tab = open(URL(string: "about:blank")!)
                for page in pages.split(separator: ",").compactMap({ URL(string: String($0)) }) {
                    tab.load(page)
                    try? await Task.sleep(for: .seconds(8))
                    let cookies = await space.profile.dataStore.httpCookieStore.allCookies()
                    print("[frame] after \(page.absoluteString): \(cookies.count) cookies")
                    for cookie in cookies.sorted(by: { $0.name < $1.name }) {
                        let extra = (cookie.properties ?? [:]).keys.map(\.rawValue).sorted().joined(separator: ",")
                        print("[frame]   \(cookie.name) @\(cookie.domain) secure=\(cookie.isSecure) httpOnly=\(cookie.isHTTPOnly) sameSite=\(cookie.sameSitePolicy?.rawValue ?? "-") keys=\(extra)")
                    }
                }
                fflush(stdout)
                exit(0)
            }
        }
    }

    /// Opens each site in its own tab (each becomes the visible tab in turn, so all end up awake),
    /// optionally puts the background ones to sleep, then prints "[bench] ready" for the script.
    func runBenchmark(urls: [URL], sleepAfter: Bool) {
        Task { @MainActor in
            for url in urls {
                open(url)
                try? await Task.sleep(for: .seconds(5))
            }
            try? await Task.sleep(for: .seconds(15))
            if sleepAfter {
                hibernator.sleepAllBackground(reason: "benchmark")
                // WebKit keeps a slept tab's page process for ~10–20 s before ending it; measure after.
                try? await Task.sleep(for: .seconds(35))
            }
            let awake = allTabs.filter(\.isAwake).count
            print("[bench] ready tabs=\(allTabs.count) awake=\(awake)")
            fflush(stdout)
        }
    }

    /// Sets up a realistic sidebar for screenshots. SAIL_DEMO=<text> also opens ⌘T with that text typed.
    func runDemo(commandBarText: String?) {
        Task { @MainActor in
            let sites = ["https://github.com/apple/swift", "https://mail.google.com", "https://calendar.google.com",
                         "https://en.wikipedia.org/wiki/Sailing", "https://www.theverge.com", "https://news.ycombinator.com"]
            for site in sites {
                open(URL(string: site)!)
                try? await Task.sleep(for: .seconds(2.5))
            }
            let tabs = space.today
            move(tabs[1], to: .pinned(folder: nil, index: 0))
            move(tabs[2], to: .pinned(folder: nil, index: 1))
            let folder = newFolder()
            rename(folder, to: "Projects")
            move(tabs[0], to: .pinned(folder: folder, index: 0))
            rename(tabs[3], to: "Sailing notes")
            select(tabs[3])
            try? await Task.sleep(for: .seconds(4))
            if commandBarText == "find" {
                findText = "sail"
                isFinding = true
                try? await Task.sleep(for: .seconds(1))
                find()
            } else if ["split", "split-close", "split-remove", "split-columns", "split-rows"].contains(commandBarText) {
                let today = space.today
                if commandBarText == "split" {
                    for tab in [today[1], today[2]] { addToSplit(tab, alongside: tabs[3]) }
                    addToSplit(space.pinnedTabs[0], alongside: tabs[3])
                    toggleSplitLayout()
                    toggleSplitLayout()  // side by side → stacked → grid
                } else if commandBarText == "split-rows" {
                    addToSplit(today[1], alongside: tabs[3], layout: .rows)
                } else {
                    addToSplit(today[1], alongside: tabs[3])
                }
                select(tabs[3])
                try? await Task.sleep(for: .seconds(4))
                // Reproduce the "pane goes blank" reports: close the focused pane, or take it out.
                if commandBarText == "split-close" { close(tabs[3]) }
                if commandBarText == "split-remove" { removeFromSplit(tabs[3]) }
                try? await Task.sleep(for: .seconds(2))
                if let webView = selectedTab?.webView {
                    let visibility = try? await webView.evaluateJavaScript("document.visibilityState")
                    print("[demo] shown tab: \(selectedTab?.title ?? "-"), in window: \(webView.window != nil), "
                          + "holder: \(webView.superview.map { String(describing: type(of: $0)) } ?? "none"), "
                          + "holder in window: \(webView.superview?.window != nil), frame: \(webView.frame), page: \(visibility ?? "?")")
                }
            } else if let text = commandBarText {
                commandBar = .newTab
                commandModel.text = text
            }
            print("[demo] ready")
            fflush(stdout)
        }
    }

    /// Passwords end to end, with fake logins in a throwaway keychain: import, detect a login form,
    /// fill it, notice a sign-in and save it. Prints results only (never the fake passwords).
    func runPasswordTest(csvPath: String) {
        Task { @MainActor in
            var failures = 0
            func check(_ ok: Bool, _ name: String) {
                print("[pwtest] \(ok ? "PASS" : "FAIL") \(name)")
                if !ok { failures += 1 }
            }
            func value(_ tab: Tab, _ selector: String) async -> String {
                let script = "return document.querySelector(s).value"
                return (try? await tab.webView?.callAsyncJavaScript(script, arguments: ["s": selector], contentWorld: .page) as? String) ?? "?"
            }

            let first = try? passwords.importCSV(at: URL(fileURLWithPath: csvPath))
            check(first?.added == 3 && first?.skipped == 1, "import CSV (3 added, 1 skipped)")
            let again = try? passwords.importCSV(at: URL(fileURLWithPath: csvPath))
            check(again?.unchanged == 3 && again?.added == 0, "re-import changes nothing")
            check(passwords.logins(for: "example.com").count == 2, "two logins for example.com (www merged)")
            check(passwords.password(for: .init(site: "example.org", username: "sam")) == "a,b\"c", "quoted CSV field with comma and quote")
            let vault = store.directory.appendingPathComponent("passwords.vault")
            let sealed = (try? Data(contentsOf: vault)) ?? Data()
            check(!sealed.isEmpty && sealed.range(of: Data("alex@example.com".utf8)) == nil, "vault file is encrypted (no plain usernames)")
            // An item in the old per-site format moves into the vault.
            var legacyKeychain: SecKeychain?
            SecKeychainOpen(ProcessInfo.processInfo.environment["SAIL_TEST_KEYCHAIN"] ?? "", &legacyKeychain)
            if let legacyKeychain {
                let old: [String: Any] = [kSecClass as String: kSecClassInternetPassword, kSecUseKeychain as String: legacyKeychain,
                                          kSecAttrDescription as String: "Sail web login", kSecAttrServer as String: "legacy.example",
                                          kSecAttrAccount as String: "old-user", kSecValueData as String: Data("old-pass".utf8)]
                SecItemAdd(old as CFDictionary, nil)
            }
            let legacyBefore = passwords.legacyCount()
            let moved = passwords.moveLegacyIntoVault()
            check(legacyBefore == 1 && moved.moved == 1 && moved.left == 0
                  && passwords.password(for: .init(site: "legacy.example", username: "old-user")) == "old-pass",
                  "old per-site Keychain item moves into the vault")
            passwordsChanged()

            let tab = open(URL(string: "https://example.com/")!)
            makeTestPagesVisible(tab)
            try? await Task.sleep(for: .seconds(2))
            let page = """
            <form id="f" onsubmit="event.preventDefault()">
              <input id="u" type="email"><input id="p" type="password"><button id="b">Sign in</button>
            </form>
            """
            tab.webView?.loadHTMLString(page, baseURL: URL(string: "https://www.example.com/login"))
            try? await Task.sleep(for: .seconds(2))
            check(tab.loginSites.contains("example.com"), "login form noticed, site from WebKit")
            let autoUser = await value(tab, "#u")
            let autoPassword = await value(tab, "#p")
            check(!autoUser.isEmpty && autoUser != "?" && autoPassword == passwords.password(for: .init(site: "example.com", username: autoUser)),
                  "saved login filled in automatically when the form appears")
            // A form on another subdomain of a saved site, redrawn by the page right after it appears.
            let spa = open(URL(string: "https://example.org/")!)
            makeTestPagesVisible(spa)
            try? await Task.sleep(for: .seconds(2))
            spa.webView?.loadHTMLString("""
                <div id="root"></div>
                <script>
                  const draw = () => document.getElementById('root').innerHTML =
                    '<form><input id="u" type="text" autocomplete="username"><input id="p" type="password"></form>';
                  draw(); setTimeout(draw, 600);  // like a framework re-rendering after hydration
                </script>
                """, baseURL: URL(string: "https://login.example.org/signin"))
            try? await Task.sleep(for: .seconds(4))
            let spaUser = await value(spa, "#u")
            let spaPassword = await value(spa, "#p")
            check(spaUser == "sam" && spaPassword == "a,b\"c", "fills on a subdomain of the saved site, and after the page redraws its form")
            close(spa)
            let logins = savedLogins(for: tab)
            check(logins.count == 2, "key menu offers the 2 saved logins")

            if let login = logins.first(where: { $0.username == "alex@example.com" }) {
                fill(login, in: tab)
                try? await Task.sleep(for: .seconds(1))
                let filledUser = await value(tab, "#u")
                let filledPassword = await value(tab, "#p")
                check(filledUser == "alex@example.com" && filledPassword == passwords.password(for: login), "fill puts the login into the form")
            } else {
                check(false, "fill puts the login into the form")
            }

            _ = try? await tab.webView?.callAsyncJavaScript("""
                document.querySelector('#u').value = 'new@example.com';
                document.querySelector('#p').value = 'fresh-pass-1';
                document.querySelector('#b').click();
                """, contentWorld: .page)
            try? await Task.sleep(for: .seconds(1))
            check(pendingSave?.site == "example.com" && pendingSave?.username == "new@example.com" && pendingSave?.isUpdate == false,
                  "sign-in noticed, asks to save")
            savePending()
            check(passwords.password(for: .init(site: "example.com", username: "new@example.com")) == "fresh-pass-1", "save stores it in the vault")

            _ = try? await tab.webView?.callAsyncJavaScript("document.querySelector('#b').click()", contentWorld: .page)
            try? await Task.sleep(for: .seconds(1))
            check(pendingSave == nil, "same login again: no prompt")

            _ = try? await tab.webView?.callAsyncJavaScript("""
                document.querySelector('#p').value = 'changed-pass-2';
                document.querySelector('#b').click();
                """, contentWorld: .page)
            try? await Task.sleep(for: .seconds(1))
            check(pendingSave?.isUpdate == true, "changed password: asks to update")
            neverSaveForPendingSite()
            check(settings.neverSavePasswordSites.contains("example.com") && pendingSave == nil, "never save for this site")

            for login in passwords.allLogins() { passwords.delete(login) }
            check(passwords.allLogins().isEmpty, "delete")

            print("[pwtest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    /// Sends real ⌃2, ⌃1, ⌃2, ⌃1 key presses through the app with the page holding keyboard focus
    /// each time, and counts how many switched Spaces. (They used to be swallowed after the first.)
    func pressSpaceShortcuts() async -> Int {
        guard spaces.count >= 2 else { return 0 }
        var switched = 0
        for number in [2, 1, 2, 1] {
            try? await Task.sleep(for: .milliseconds(700))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title != "Archive" }) else { continue }
            if let page = selectedTab?.webView { window.makeFirstResponder(page) }
            let key = "\(number)"
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .control,
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil,
                                                characters: key, charactersIgnoringModifiers: key,
                                                isARepeat: false, keyCode: number == 1 ? 18 : 19) {
                    NSApp.sendEvent(event)
                }
            }
            try? await Task.sleep(for: .milliseconds(700))
            if space === spaces[number - 1] { switched += 1 }
        }
        return switched
    }

    /// Imports an Arc sidebar file (a copy) and prints counts only, never titles or URLs. Then quits.
    func runArcImportTest(path: String) {
        Task { @MainActor in
            do {
                let plan = try ArcImport.load(from: URL(fileURLWithPath: path))
                let result = importFromArc(plan)
                print("[arcimport] imported spaces=\(result.spaces) tabs=\(result.tabs) easelsSkipped=\(plan.skippedEasels)")
                for (index, space) in spaces.enumerated() {
                    let folders = space.pinned.filter { if case .folder = $0 { true } else { false } }.count
                    let renamed = space.allTabs.filter { $0.customTitle != nil }.count
                    print("[arcimport] space \(index): icon \(space.icon) color \(space.colorHex) profile \(space.profile.name == profiles[0].name ? "first" : "other") "
                          + "pinned=\(space.pinnedTabs.count) folders=\(folders) today=\(space.today.count) splits=\(space.splits.count) renamed=\(renamed)")
                }
                let saved = store.load()
                print("[arcimport] saved spaces=\(saved?.spaces.count ?? -1) profiles=\(saved?.profiles.count ?? -1) awake=\(allTabs.filter(\.isAwake).count)")
            } catch {
                print("[arcimport] failed: \(error.localizedDescription)")
            }
            fflush(stdout)
            exit(0)
        }
    }


    /// Exercises sleep → wake → save → reload of the save file, without touching the UI.
    func runSelfTest() {
        Task { @MainActor in
            var failures: [String] = []
            func check(_ ok: Bool, _ name: String) {
                print("[selftest] \(ok ? "PASS" : "FAIL") \(name)")
                if !ok { failures.append(name) }
            }

            let first = open(URL(string: "https://en.wikipedia.org/wiki/Sailing")!)
            try? await Task.sleep(for: .seconds(6))
            // Navigate within the tab so there is history to restore.
            first.load(URL(string: "https://en.wikipedia.org/wiki/Sail")!)
            try? await Task.sleep(for: .seconds(6))
            let second = open(URL(string: "https://example.com")!)
            try? await Task.sleep(for: .seconds(4))

            check(first.isAwake && second.isAwake, "both tabs awake after opening")
            hibernator.sleepAllBackground(reason: "selftest")
            try? await Task.sleep(for: .seconds(2))
            check(!first.isAwake, "background tab asleep")
            check(second.isAwake, "visible tab stays awake")
            check(first.url?.lastPathComponent == "Sail", "asleep tab keeps its URL")

            select(first)
            try? await Task.sleep(for: .seconds(6))
            check(first.isAwake, "tab wakes when selected")
            check(first.url?.lastPathComponent == "Sail", "woken tab is back on the same page")
            check(first.canGoBack, "woken tab kept its back history")

            pin(second)
            check(space.pinnedTabs.contains { $0 === second }, "pin moves tab to Pinned")
            close(second)
            check(space.pinnedTabs.contains { $0 === second } && !second.isAwake, "closing a pinned tab only sleeps it")

            // Keyboard focus: a page opened from the command bar gets the keyboard, and so does
            // the page you switch to.
            commandBar = .newTab
            submit("example.net")
            try? await Task.sleep(for: .seconds(2))
            let typed = selectedTab
            check(typed?.webView?.window?.firstResponder === typed?.webView, "page opened from ⌘T has keyboard focus")
            select(first)
            try? await Task.sleep(for: .seconds(2))
            check(first.webView?.window?.firstResponder === first.webView, "switched-to tab has keyboard focus")
            if let typed { close(typed) }

            // ⌃1/⌃2 several times in a row while a page has keyboard focus.
            let switched = await pressSpaceShortcuts()
            check(switched == 4, "⌃2/⌃1 four times in a row with the page focused (\(switched)/4 switched)")
            switchSpace(to: spaces[0])
            select(first)

            // Closing the last Today tab doesn't open a pinned tab; the empty page shows instead.
            do {
                let scratch = newSpace()
                editingSpaceID = nil
                let pinnedOne = open(URL(string: "https://example.com/p")!)
                pin(pinnedOne)
                close(pinnedOne)  // unload it: asleep
                let only = open(URL(string: "https://example.com/t")!)
                close(only)
                check(selectedTab == nil && !pinnedOne.isAwake, "closing the last Today tab shows the empty page")
                select(pinnedOne)
                close(pinnedOne)
                check(selectedTab == nil && !pinnedOne.isAwake, "unloading the only open pinned tab shows the empty page")
                let a = open(URL(string: "https://example.com/a")!)
                let b = open(URL(string: "https://example.com/b")!)
                let c = open(URL(string: "https://example.com/c")!)
                select(a)
                close(a)
                check(selectedTab === c && selectedTab !== b, "closing a tab goes back to the tab you were last on (not the next in the list)")
                switchSpace(to: spaces[0])
                deleteSpace(scratch)
            }

            // Phase 1: organizing.
            let third = open(URL(string: "https://example.org")!)
            try? await Task.sleep(for: .seconds(3))
            move(third, to: .pinned(folder: nil, index: 0))
            check(space.pinned.first?.id == third.id && third.pinnedURL != nil, "drag Today → Pinned pins at position")
            let folder = newFolder()
            rename(folder, to: "Reading")
            move(third, to: .pinned(folder: folder, index: 0))
            check(folder.items.first?.id == third.id && !space.pinned.contains { $0.id == third.id }, "drag into folder")
            rename(third, to: "My Example")
            check(third.displayTitle == "My Example", "rename tab")
            third.load(URL(string: "https://example.org/other")!)
            try? await Task.sleep(for: .seconds(3))
            check(third.isAwayFromPinnedURL, "pinned tab knows it navigated away")
            returnToPinnedURL(third)
            try? await Task.sleep(for: .seconds(3))
            check(!third.isAwayFromPinnedURL, "back to pinned page")

            saveNow()
            let afterOrganize = store.load()?.spaces.first { $0.id == currentSpaceID }
            let savedFolder = afterOrganize?.pinned.compactMap { node -> FolderRecord? in
                if case .folder(let f) = node { f } else { nil }
            }.first
            check(savedFolder?.name == "Reading", "folder saved")
            if case .tab(let savedTab)? = savedFolder?.items.first {
                check(savedTab.customTitle == "My Example", "custom tab name saved")
            } else {
                check(false, "custom tab name saved")
            }
            deleteFolder(folder)
            check(space.pinned.contains { $0.id == third.id }, "deleting folder keeps its tabs")

            close(first)
            check(!space.today.contains { $0.id == first.id }, "close Today tab")
            reopenClosedTab()
            check(space.today.contains { $0.id == first.id }, "⇧⌘T reopens a closed tab")
            let reopened = space.today.first { $0.id == first.id }!

            // Phase 2: split view, history, zoom.
            addToSplit(second, alongside: reopened)
            check(visibleTabs.count == 2 && second.isAwake && reopened.isAwake, "split shows and wakes both panes")
            hibernator.sleepAllBackground(reason: "selftest")
            try? await Task.sleep(for: .seconds(2))
            check(second.isAwake && reopened.isAwake, "split panes never sleep")
            check(currentSplit?.tabIDs.count == 2, "split recorded")
            togglePin(reopened)
            check(currentSplit?.tabIDs.count == 2, "pinning a pane keeps the split")
            togglePin(reopened)
            let thirdPane = open(URL(string: "https://example.org/pane")!)
            addToSplit(thirdPane, alongside: reopened)
            check(currentSplit?.tabIDs.count == 3, "third pane added")
            close(thirdPane)
            check(currentSplit?.tabIDs.count == 2 && visibleTabs.contains { $0 === reopened },
                  "closing a pane focuses another pane of the split")
            let leftPane = open(URL(string: "https://example.org/left")!)
            select(reopened)
            addToSplit(leftPane, alongside: reopened, first: true)
            check(currentSplit?.tabIDs.first == leftPane.id, "drop on the page's left edge adds the pane first")
            removeFromSplit(leftPane)
            // reopened is still in a split with `second`, so stack leftPane with a tab on its own.
            let stackBase = open(URL(string: "https://example.org/stacked")!)
            addToSplit(leftPane, alongside: stackBase, layout: .rows)
            check(currentSplit?.layout == .rows && currentSplit?.tabIDs.count == 2,
                  "drop on a sidebar tab's Stacked target makes a stacked split")
            toggleSplitLayout()
            check(currentSplit?.layout == .columns, "two panes switch stacked → side by side")
            removeFromSplit(leftPane)
            close(stackBase)
            close(leftPane)
            select(reopened)
            check(SplitLayout.columns.next(paneCount: 4) == .rows && SplitLayout.rows.next(paneCount: 4) == .grid
                  && SplitLayout.grid.next(paneCount: 4) == .columns && SplitLayout.grid.effective(paneCount: 3) == .columns,
                  "layout cycles side by side → stacked → grid with four panes")
            check(history(for: space.profile).search("wikipedia", limit: 5).isEmpty == false, "history records visits")
            select(reopened)
            try? await Task.sleep(for: .seconds(4))
            zoom(step: 1)
            check(settings.zoomLevels["en.wikipedia.org"] == 1.1 && reopened.webView?.pageZoom == 1.1, "zoom remembered per site")
            zoom(step: 0)
            check(settings.zoomLevels["en.wikipedia.org"] == nil, "zoom reset")
            let darkQuery = "return matchMedia('(prefers-color-scheme: dark)').matches"
            settings.siteAppearance = .dark
            applyAppearance()
            try? await Task.sleep(for: .milliseconds(500))
            let sawDark = try? await reopened.webView?.callAsyncJavaScript(darkQuery, contentWorld: .page) as? Bool
            settings.siteAppearance = .light
            applyAppearance()
            try? await Task.sleep(for: .milliseconds(500))
            let sawLight = try? await reopened.webView?.callAsyncJavaScript(darkQuery, contentWorld: .page) as? Bool
            settings.siteAppearance = .matchSail
            applyAppearance()
            check(sawDark == true && sawLight == false, "websites follow the dark/light setting")
            // Esc from a page ("cancel") must stop before the window, which would leave full screen.
            if let webView = reopened.webView, webView.window != nil {
                let base = class_getInstanceMethod(NSResponder.self, #selector(NSResponder.cancelOperation(_:)))
                var responder = webView.nextResponder
                while let current = responder,
                      class_getInstanceMethod(type(of: current), #selector(NSResponder.cancelOperation(_:))) == base {
                    responder = current.nextResponder
                }
                check(responder is WebViewContainer, "Esc on a page doesn't reach the window (stops at \(responder.map { "\(type(of: $0))" } ?? "nil"))")
            }

            let original = space
            let created = newSpace()
            editingSpaceID = nil
            check(space === created && spaces.count == 3, "new Space becomes current")
            let profile = newProfile(named: "Test Profile")
            setProfile(profile, for: created)
            check(created.profile === profile && original.profile !== profile, "Space uses its own profile")
            check(profiles.allSatisfy { WebKitInternals.get($0.dataStore, "_thirdPartyCookieBlockingModeForTesting") == false },
                  "third-party cookies allowed (embeds like Google Assignments in Schoology)")

            // Archive, in this throwaway Space so the original Space's tabs stay for the save checks.
            _ = open(URL(string: "https://example.com/a")!)
            _ = open(URL(string: "https://example.com/b")!)
            try? await Task.sleep(for: .seconds(3))
            let archivedBefore = archive.count
            clearToday()
            check(created.today.isEmpty && archive.count == archivedBefore + 2, "Clear moves Today tabs to the Archive")
            if let entry = archive.last { restore(entry) }
            check(created.today.count == 1 && archive.count == archivedBefore + 1, "restore from Archive")
            let restored = created.today[0]
            let newer = open(URL(string: "https://example.com/c")!)
            restored.lastActive = Date.now.addingTimeInterval(-13 * 3600)
            archiveStaleTabs()
            check(!created.today.contains { $0 === restored } && created.today.contains { $0 === newer },
                  "auto-archive after 12 h, visible tab kept")
            // Phase 3: folders reorder, profiles can be deleted once unused, settings save.
            let folderA = newFolder(); rename(folderA, to: "A")
            let folderB = newFolder(); rename(folderB, to: "B")
            moveFolder(folderB, to: 0)
            check(created.pinned.first?.id == folderB.id, "reorder folders")
            setProfile(original.profile, for: created)
            check(canDelete(profile), "unused profile can be deleted")
            deleteProfile(profile)
            check(!profiles.contains { $0 === profile }, "delete profile")
            settings.sleepAfterMinutes = 15
            settings.blockerEnabled = false
            saveNow()
            check(store.load()?.settings.sleepAfterMinutes == 15 && store.load()?.settings.blockerEnabled == false, "settings saved")
            settings.sleepAfterMinutes = 30
            settings.blockerEnabled = true

            switchSpace(to: original)
            deleteSpace(created)
            check(spaces.count == 2 && space === original, "delete Space")
            check(resolve("example.com")?.absoluteString == "https://example.com", "bare domain opens as a site")

            // Basics and QOL batch.
            let source = selectedTab
            let before = space.today.count
            if let source { openLink(URL(string: "https://example.com/bg")!, from: source, inBackground: true) }
            let opened = space.today.first { $0.url?.path() == "/bg" }
            check(space.today.count == before + 1 && opened?.isAwake == false && selectedTab === source,
                  "⌘-click opens a background tab, asleep")
            if let source, let opened, source.isPinned == false {
                check(space.today.firstIndex { $0 === opened } == (space.today.firstIndex { $0 === source } ?? -9) + 1,
                      "background tab goes right after the source tab")
            }
            if let opened { close(opened) }
            reopenClosedTab()
            check(space.today.contains { $0.url?.path() == "/bg" }, "⇧⌘T reopens the closed tab")
            recentlyClosed.removeAll()
            let archiveCount = archive.count
            if let back = space.today.first(where: { $0.url?.path() == "/bg" }) { archive(back, from: space); saveArchive() }
            reopenClosedTab()
            check(archive.count == archiveCount && space.today.contains { $0.url?.path() == "/bg" },
                  "⇧⌘T falls back to the newest archived tab")

            check(history(for: space.profile).completion(for: "en.wiki") == "en.wikipedia.org", "⌘T completes visited sites")
            copyCurrentURL()
            check(toast == "Link copied", "copy URL shows a confirmation")
            settings.sidebarWidth = 300
            saveNow()
            check(store.load()?.settings.sidebarWidth == 300, "sidebar width saved")
            settings.sidebarWidth = 250

            if let webView = selectedTab?.webView {
                let answers = try? await webView.callAsyncJavaScript(
                    "return [confirm('Delete?'), prompt('Name?', 'Sail')].join('|')", contentWorld: .page) as? String
                check(answers == "true|Sail", "page dialogs answered (got \(answers ?? "nil"))")
            }
            if let crashed = selectedTab, let webView = crashed.webView,
               let pid = webView.value(forKey: "_webProcessIdentifier") as? Int32, pid > 0 {
                kill(pid, SIGKILL)  // what a real page crash looks like to Sail
                try? await Task.sleep(for: .seconds(4))
                let alive = try? await crashed.webView?.evaluateJavaScript("1 + 1") as? Int
                check(alive == 2, "crashed page reloads by itself")
            }

            // Media: a short sample video (no soundtrack, volume 5%) to test the speaker, mute, PiP and sleep.
            let videoTab = open(URL(string: "https://example.com/video")!)
            try? await Task.sleep(for: .seconds(4))
            _ = try? await videoTab.webView?.callAsyncJavaScript("""
                const v = document.createElement('video');
                v.src = 'https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4';
                v.loop = true; v.volume = 0.05; v.style.width = '480px';
                document.body.appendChild(v);
                // Don't wait forever if the page refuses to start playback.
                await Promise.race([v.play(), new Promise(r => setTimeout(r, 3000))]);
                """, contentWorld: .page)
            print("[selftest] video started: \(videoTab.isPlayingVideo)")
            try? await Task.sleep(for: .seconds(3))
            check(videoTab.isAudible && videoTab.isPlayingVideo, "playing tab shows the speaker")
            videoTab.setMuted(true)
            try? await Task.sleep(for: .seconds(1))
            check(videoTab.isMuted && !videoTab.isAudible, "mute tab")
            check(videoTab.webView.flatMap { WebKitInternals.get($0, "_mediaMutedState") } == true,
                  "mute covers the whole page (Web Audio too)")
            let unmuteCheck = makeTab(record: videoTab.record, in: space)
            check(videoTab.record.muted == true && unmuteCheck.isMuted, "a muted tab is still muted when reopened")
            videoTab.setMuted(false)
            try? await Task.sleep(for: .seconds(1))
            check(!videoTab.isMuted && videoTab.isAudible, "unmute tab")
            videoTab.setPaused(true)
            try? await Task.sleep(for: .seconds(1))
            check(videoTab.isMediaPaused && !videoTab.isAudible, "pause from media controls")
            videoTab.setPaused(false)
            try? await Task.sleep(for: .seconds(1))
            check(!videoTab.isMediaPaused && videoTab.isAudible, "resume from media controls")
            let presentation = "return document.querySelector('video').webkitPresentationMode"
            if let webView = videoTab.webView {
                print("[selftest] PiP allowed: \(WebKitInternals.get(webView.configuration.preferences, "_allowsPictureInPictureMediaPlayback") ?? false), available: \(WebKitInternals.get(webView, "_canTogglePictureInPicture") ?? false)")
            }
            videoTab.pictureInPicture(true)
            try? await Task.sleep(for: .seconds(2))
            let mode = try? await videoTab.webView?.callAsyncJavaScript(presentation, contentWorld: .page) as? String
            check(mode == "picture-in-picture", "picture in picture button (got \(mode ?? "nil"))")
            videoTab.pictureInPicture(false)
            try? await Task.sleep(for: .seconds(2))
            select(reopened)  // switching away from a playing video should float it
            try? await Task.sleep(for: .seconds(2))
            let autoMode = try? await videoTab.webView?.callAsyncJavaScript(presentation, contentWorld: .page) as? String
            check(autoMode == "picture-in-picture", "auto picture in picture on tab switch (got \(autoMode ?? "nil"))")
            // Same for switching Space: back to the video, then to another Space.
            select(videoTab)
            try? await Task.sleep(for: .seconds(2))
            if let otherSpace = spaces.first(where: { $0 !== space }) {
                let home = space
                switchSpace(to: otherSpace)
                try? await Task.sleep(for: .seconds(2))
                let spaceMode = try? await videoTab.webView?.callAsyncJavaScript(presentation, contentWorld: .page) as? String
                check(spaceMode == "picture-in-picture", "auto picture in picture on Space switch (got \(spaceMode ?? "nil"))")
                switchSpace(to: home)
                try? await Task.sleep(for: .seconds(2))
            }
            select(reopened)
            hibernator.sleepAllBackground(reason: "selftest")
            try? await Task.sleep(for: .seconds(2))
            check(videoTab.isAwake, "tab playing sound isn't put to sleep")
            // Closing a playing tab stops it at once (the page is closed, not left to wind down).
            let closedPage = videoTab.webView
            close(videoTab)
            try? await Task.sleep(for: .milliseconds(300))
            let stillPlaying = try? await closedPage?.callAsyncJavaScript(
                "return !document.querySelector('video').paused", contentWorld: .page) as? Bool
            check(stillPlaying != true, "closing a video tab stops the video right away")

            saveNow()
            let reloaded = store.load()
            let savedSpace = reloaded?.spaces.first { $0.id == currentSpaceID }
            check(savedSpace?.today.contains { $0.id == first.id } == true, "Today tab saved (reopened with same identity)")
            check((savedSpace?.pinned.count ?? 0) >= 1, "pinned tab saved")
            check(savedSpace?.splits?.first?.tabIDs.count == 2, "split view saved")
            check(store.loadArchive().count == archive.count && !archive.isEmpty, "archive saved")
            // Tab histories have their own files, not state.json (TabHistories.swift, PLAN.md §71).
            check(savedSpace?.today.first { $0.id == first.id }?.interactionState == nil
                  && store.tabHistories.load(first.id) != nil, "tab history saved (in its own file, not state.json)")
            check(resolve("sail boats")?.host() == "www.google.com", "search goes to Google")
            check(resolve("localhost:3000")?.absoluteString == "http://localhost:3000"
                  && resolve("192.168.1.1")?.absoluteString == "http://192.168.1.1"
                  && resolve("myserver:8080/x")?.absoluteString == "http://myserver:8080/x"
                  && resolve("example.com/a")?.absoluteString == "https://example.com/a"
                  && resolve("3.14")?.host() == "www.google.com" && resolve("note:this")?.host() == "www.google.com"
                  && resolve("~")?.host() == "www.google.com" && resolve("/tmp")?.isFileURL == true,
                  "address bar: localhost/IPs over http, domains over https, everything else searches")
            history(for: space.profile).record(URL(string: "https://www.sail-www-test.com/")!, title: "test")
            check(resolve("sail-www-test.com")?.host() == "www.sail-www-test.com",
                  "a typed domain goes to the www host you've been visiting (no redirect)")
            // Verification codes: extraction from sample messages (never real ones).
            let samples: [(String, String?)] = [
                ("G-482913 is your Google verification code.", "482913"),
                ("Your Chase security code is 739125. Do not share it.", "739125"),
                ("Use 120-554 to sign in to Microsoft", "120554"),
                ("Your code is 58201734", "58201734"),
                ("Meeting moved to 2026, room 4412", nil),
                ("Lunch at 12:30? Call 555-1234", nil),
            ]
            let wrong = samples.filter { OneTimeCodes.extract($0.0) != $0.1 }.map { "\($0.0) → \(OneTimeCodes.extract($0.0) ?? "nil")" }
            check(wrong.isEmpty, "verification code extraction (\(wrong.joined(separator: "; ")))")
            let archived = NSArchiver.archivedData(withRootObject: NSAttributedString(string: "Your Instagram code is 664 021"))
            check(OneTimeCodes.textInAttributedBody(archived) == "Your Instagram code is 664 021", "reads a text from a Messages-style archived body")
            // A made-up Mail message file: multipart, the code only in quoted-printable HTML.
            let emlx = FileManager.default.temporaryDirectory.appendingPathComponent("sail-test-\(UUID()).emlx")
            let message = """
                Subject: Your account\r\nContent-Type: multipart/alternative; boundary="b1"\r\n\r\n--b1\r\n\
                Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n\
                <html><style>.x{color:red}</style><p>Your verification code is</p><p style=3D"font-size:2=\r\n4px">482913</p></html>\r\n--b1--\r\n
                """
            try? "\(message.utf8.count)\n\(message)".write(to: emlx, atomically: true, encoding: .utf8)
            let body = OneTimeCodes.bodyText(ofMessageAt: emlx.path)
            check(body.flatMap { OneTimeCodes.extract($0, near: 60) } == "482913", "finds a code in an email's body (got \(body.flatMap { OneTimeCodes.extract($0, near: 60) } ?? "nil"))")
            try? FileManager.default.removeItem(at: emlx)
            // Filling: one field, and six single-digit boxes.
            let codePage = open(URL(string: "https://example.com/code")!)
            try? await Task.sleep(for: .seconds(2))
            codePage.webView?.loadHTMLString("""
                <input id="one" autocomplete="one-time-code">
                <form>\((1...6).map { "<input class=d maxlength=1 id=d\($0)>" }.joined())</form>
                """, baseURL: URL(string: "https://example.com/verify"))
            try? await Task.sleep(for: .seconds(2))
            func pageValue(_ js: String) async -> String { (try? await codePage.webView?.callAsyncJavaScript(js, contentWorld: .page) as? String) ?? "?" }
            _ = try? await codePage.webView?.callAsyncJavaScript("document.getElementById('one').focus(); return 1", contentWorld: .page)
            _ = try? await codePage.webView?.callAsyncJavaScript("return window.__sailFillCode('482913')", contentWorld: .defaultClient)
            let single = await pageValue("return document.getElementById('one').value")
            _ = try? await codePage.webView?.callAsyncJavaScript("document.getElementById('d1').focus(); return 1", contentWorld: .page)
            _ = try? await codePage.webView?.callAsyncJavaScript("return window.__sailFillCode('120554')", contentWorld: .defaultClient)
            let boxes = await pageValue("return [...document.querySelectorAll('.d')].map(i => i.value).join('')")
            check(single == "482913" && boxes == "120554", "fills a code field and a row of single-digit boxes (got \(single), \(boxes))")
            codeWatch?.cancel(); codeWatch = nil; codeOffer = nil
            close(codePage)
            check(SpaceSymbol.from("🏠") == "house" && SpaceSymbol.from("briefcase") == "briefcase"
                  && SpaceSymbol.from("🦄") == "circle" && spaces.allSatisfy { NSImage(systemSymbolName: $0.icon, accessibilityDescription: nil) != nil },
                  "Space icons are symbols (emoji converted)")
            check(resolve("yt lofi beats")?.host() == "www.youtube.com" && resolve("w")?.host() == "www.google.com"
                  && SearchEngine.all.count >= 5, "keyword search (\"yt lofi\") and more search engines")
            commandBar = .newTab
            commandModel.type("amz usb hub")
            let pillResults = commandResults()
            check(commandModel.keyword == "amz" && commandModel.text == "usb hub"
                  && pillResults.first?.detail == "Search Amazon" && resolve(commandModel.fullText)?.host() == "www.amazon.com",
                  "typing a site keyword and a space shows its pill (Amazon)")
            commandBar = nil
            check(PasswordStore.allowsPasswords(scheme: "https", host: "a.com")
                  && !PasswordStore.allowsPasswords(scheme: "http", host: "a.com")
                  && PasswordStore.allowsPasswords(scheme: "http", host: "localhost")
                  && PasswordStore.site(for: URL(string: "http://localhost:3000")) == "localhost:3000"
                  && PasswordStore.site(for: URL(string: "https://www.a.com")) == "a.com",
                  "passwords only on https (or localhost), per port")
            let oddSettings = try? JSONDecoder().decode(Settings.self, from: Data(#"{"appearance":"purple","sleepAfterMinutes":"x","blockerEnabled":false}"#.utf8))
            check(oddSettings?.appearance == .system && oddSettings?.sleepAfterMinutes == 30 && oddSettings?.blockerEnabled == false,
                  "an unknown saved value falls back to its default instead of losing the save file")
            // Changes every 200 ms for 6 s: a save must still land within the 5 s throttle.
            let stateFile = store.directory.appendingPathComponent("state.json")
            let savedBefore = (try? FileManager.default.attributesOfItem(atPath: stateFile.path)[.modificationDate] as? Date) ?? .distantPast
            for _ in 0..<30 {
                markDirty()
                try? await Task.sleep(for: .milliseconds(200))
            }
            let savedAfter = (try? FileManager.default.attributesOfItem(atPath: stateFile.path)[.modificationDate] as? Date) ?? .distantPast
            check(savedAfter > savedBefore, "saving isn't held off by a stream of changes")
            // Duplicate and Move to Space.
            if spaces.count > 1 {
                let original = open(URL(string: "https://example.com/dup")!)
                let countBefore = space.today.count
                duplicate(original)
                let copy = selectedTab
                check(space.today.count == countBefore + 1 && copy !== original && copy?.url == original.url,
                      "duplicate tab opens a copy next to it")
                let target = spaces.first { $0 !== space }!
                if let copy { move(copy, toSpace: target) }
                check(!space.today.contains { $0 === copy } && target.today.last?.url == original.url
                      && target.today.last !== copy, "move tab to another Space (rebuilt with that Space's profile)")
                if let moved = target.today.last { target.remove(moved) }
                let here = space, shown = selectedTab
                open(URL(string: "https://example.com/elsewhere")!, inSpace: target)
                check(target.today.last?.url?.path == "/elsewhere" && space === here && selectedTab === shown,
                      "open link in another Space (stays in this one)")
                if let opened = target.today.last { target.remove(opened) }
                let before = target.today.count
                if let number = spaces.firstIndex(where: { $0 === target }).map({ $0 + 1 }) {
                    select(original)
                    moveSelectedTab(toSpaceNumber: number)
                }
                check(target.today.count == before + 1 && !space.today.contains { $0 === original },
                      "⌃⇧number moves the tab to that Space")
                if let moved = target.today.last { target.remove(moved) }
            }
            // Split view with a tab from another Space (and profile): drawn here, lives there.
            if let otherSpace = spaces.first(where: { $0 !== space && $0.profile !== space.profile }) ?? spaces.first(where: { $0 !== space }) {
                let home = space
                let base = open(URL(string: "https://example.com/here")!)
                switchSpace(to: otherSpace)
                let borrowed = open(URL(string: "https://example.org/there")!)
                switchSpace(to: home)
                select(base)
                addToSplit(borrowed, alongside: base)
                try? await Task.sleep(for: .seconds(2))
                let shared = visibleTabs.contains { $0 === base } && visibleTabs.contains { $0 === borrowed }
                let stayedHome = otherSpace.today.contains { $0 === borrowed } && !home.allTabs.contains { $0 === borrowed }
                let ownProfile = borrowed.webView?.configuration.websiteDataStore === otherSpace.profile.dataStore
                check(shared && stayedHome && ownProfile && selectedTab === borrowed,
                      "split view with a tab from another Space keeps that Space's profile")
                close(borrowed)
                check(currentSplit == nil && selectedTab === base, "closing the borrowed pane leaves the other pane")
                // ⇧⌘D, switch Space, click a tab there: back home, split with it.
                switchSpace(to: otherSpace)
                let picked = open(URL(string: "https://example.org/picked")!)
                switchSpace(to: home)
                select(base)
                startSplit()
                commandBar = nil  // e.g. clicking away to the Space bar
                switchSpace(to: otherSpace)
                select(picked)
                check(space === home && visibleTabs.contains { $0 === picked } && visibleTabs.contains { $0 === base } && splitPick == nil,
                      "⇧⌘D then clicking a tab in another Space splits with it")
                close(picked)
                close(base)
            }
            // A page that can't load shows an error page instead of staying blank.
            let missing = open(URL(string: "https://sail-test-nonexistent.invalid/")!)
            try? await Task.sleep(for: .seconds(4))
            check(missing.loadError?.title.hasPrefix("Can't find") == true, "unknown site shows an error page (got \(missing.loadError?.title ?? "none"))")
            close(missing)
            // A page with an open sign-in popup isn't put to sleep: real window.open popups, links
            // and the 10-minute limit are checked in Dev/MemoryProbes.swift (runSignInSleepTest).
            let site = URL(string: "https://example.com/page")!
            blocker.setAllowed(true, for: site)
            check(blocker.isAllowed(URL(string: "https://www.example.com/other")), "turn blocking off for a site")
            blocker.setAllowed(false, for: site)
            check(!blocker.isAllowed(site), "turn blocking back on")
            // YouTube ad script: on when signed out, off when signed in (a dummy sign-in cookie in
            // this run's throwaway store).
            let native = "Function.prototype.toString.call(JSON.parse).includes('[native code]')"
            let video = open(URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!)
            try? await Task.sleep(for: .seconds(4))
            let signedOut = try? await video.webView?.evaluateJavaScript(native) as? Bool
            let signIn = HTTPCookie(properties: [.domain: ".youtube.com", .path: "/", .name: "SAPISID", .value: "selftest", .secure: true])!
            let cookies = space.profile.dataStore.httpCookieStore
            await cookies.setCookie(signIn)
            video.webView?.reload()
            try? await Task.sleep(for: .seconds(4))
            let signedIn = try? await video.webView?.evaluateJavaScript(native) as? Bool
            await cookies.deleteCookie(signIn)
            close(video)
            check(signedOut == false && signedIn == true, "YouTube ad script runs signed out, not signed in")
            // Leftover site data: a throwaway on-disk store, never one of your real ones.
            let leftover = UUID()
            var holder: WKWebView? = {
                let config = WKWebViewConfiguration()
                config.websiteDataStore = WKWebsiteDataStore(forIdentifier: leftover)
                return WKWebView(frame: .zero, configuration: config)
            }()
            holder?.load(URLRequest(url: URL(string: "https://example.com")!))
            try? await Task.sleep(for: .seconds(3))
            let listed = await WKWebsiteDataStore.allDataStoreIdentifiers
            let live = Set(profiles.map(\.id))
            let orphans = Self.orphanedDataStores(listed + Array(live), keeping: live)
            check(listed.contains(leftover) && orphans.contains(leftover) && live.isDisjoint(with: orphans),
                  "leftover site data is found, live profiles are kept")
            let refusedInUse = (try? await WKWebsiteDataStore.remove(forIdentifier: leftover)) == nil
            print("[selftest] info: removing a store in use is refused: \(refusedInUse)")
            let removal = Task { await Self.removeDataStore(leftover) }
            try? await Task.sleep(for: .seconds(0.5))
            holder = nil  // the page goes away while removal is retrying
            let removed = await removal.value
            let after = await WKWebsiteDataStore.allDataStoreIdentifiers
            check(removed && !after.contains(leftover), "site data still in use is removed once free (retry)")

            // Site-search keywords you can edit (Settings › Search).
            do {
                settings.setKeyword("xx", to: KeywordSite(name: "Example", template: "https://example.org/find?q=%s"))
                let custom = resolve("xx foo")
                commandBar = .newTab
                commandModel.type("xx foo")
                let customPill = commandModel.keyword == "xx" && commandResults().first?.detail == "Search Example"
                commandBar = nil
                check(custom?.host() == "example.org" && custom?.query == "q=foo" && customPill,
                      "a keyword you add searches its site, with a pill (got \(custom?.absoluteString ?? "nil"))")
                settings.setKeyword("yt", to: nil)
                commandBar = .newTab
                commandModel.type("yt lofi")
                let noPill = commandModel.keyword == nil && commandModel.text == "yt lofi"
                commandBar = nil
                check(noPill && resolve("yt lofi")?.host() == "www.google.com",
                      "a removed built-in keyword is a normal search, no pill")
                let saved = (try? JSONEncoder().encode(settings)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
                check(saved?.keywords["xx"]?.name == "Example" && saved?.keywords["yt"] == nil
                      && saved?.removedKeywords == ["yt"] && saved?.customKeywords.count == 1 && saved?.keywords["amz"] != nil,
                      "keyword changes survive saving (only the differences are stored)")
                settings.restoreDefaultKeywords()
                check(resolve("yt lofi")?.host() == "www.youtube.com" && resolve("xx foo")?.host() == "www.google.com",
                      "Restore Defaults brings back the built-in keywords")
                let none = Set<String>()
                check(KeywordSite.problem(keyword: "Yt", name: "A", template: "https://a.com/?q=%s", existing: none) != nil
                      && KeywordSite.problem(keyword: "a b", name: "A", template: "https://a.com/?q=%s", existing: none) != nil
                      && KeywordSite.problem(keyword: "yt", name: "A", template: "https://a.com/?q=%s", existing: ["yt"]) != nil
                      && KeywordSite.problem(keyword: "a", name: "A", template: "https://a.com/?q=x", existing: none) != nil
                      && KeywordSite.problem(keyword: "a", name: "A", template: "ftp://a.com/%s", existing: none) != nil
                      && KeywordSite.problem(keyword: "a", name: "A", template: "https://a.com/?q=%s", existing: none) == nil,
                      "keyword editor rejects capitals, spaces, duplicates, a URL without %s or not http(s)")
                let odd = try? JSONDecoder().decode(Settings.self, from: Data(#"""
                    {"customKeywords":{"ok":{"name":"OK","template":"https://ok.com/?q=%s"},"bad":5},"removedKeywords":"yt",
                     "shortcutOverrides":{"reload":{"key":"r","modifiers":24},"back":"removed","forward":7,
                                          "zoomIn":{"key":"nonsense","modifiers":16},"someday":"removed","closeTab":"removed",
                                          "find":{"key":"f","modifiers":16}}}
                    """#.utf8))
                let garbage = try? JSONDecoder().decode(Settings.self, from: Data(#"{"customKeywords":"x","shortcutOverrides":[1,2],"removedKeywords":{}}"#.utf8))
                check(odd?.customKeywords.keys.sorted() == ["ok"] && odd?.removedKeywords.isEmpty == true
                      && odd?.shortcutOverrides["reload"] == .keys(ShortcutBinding("r", [.command, .option]))
                      && odd?.shortcutOverrides["back"] == .removed && odd?.shortcutOverrides["forward"] == nil
                      && odd?.shortcutOverrides["zoomIn"] == nil && odd?.shortcutOverrides["someday"] == nil
                      && odd?.shortcutOverrides["closeTab"] == nil && odd?.shortcutOverrides["find"] == nil
                      && garbage?.customKeywords.isEmpty == true && garbage?.shortcutOverrides.isEmpty == true,
                      "bad saved keywords and shortcuts are dropped one by one, not the whole save file (and unknown or unchangeable commands, or a default)")
            }
            // Shortcuts you can change (Settings › Shortcuts) change the real menu items.
            do {
                func menuItem(_ title: String, in menu: NSMenu? = NSApp.mainMenu) -> NSMenuItem? {
                    for item in menu?.items ?? [] {
                        if item.title == title { return item }
                        if let found = menuItem(title, in: item.submenu) { return found }
                    }
                    return nil
                }
                func keys(_ title: String) -> String {
                    guard let item = menuItem(title) else { return "missing" }
                    return "\(item.keyEquivalent)/\(item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask).rawValue)"
                }
                let commandOnly = NSEvent.ModifierFlags.command.rawValue
                let commandOption = NSEvent.ModifierFlags([.command, .option]).rawValue
                let before = keys("Reload")
                setShortcut(.reload, to: ShortcutBinding("k", [.command, .option]))
                try? await Task.sleep(for: .milliseconds(800))
                let changed = keys("Reload")
                check(before == "r/\(commandOnly)" && changed == "k/\(commandOption)" && binding(.reload)?.display == "⌥⌘K",
                      "changing a shortcut changes the menu item's keys (got \(before) → \(changed))")
                // The keys themselves: the new ones run the command, the old ones no longer do.
                func press(_ key: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                       windowNumber: 0, context: nil, characters: key,
                                                       charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)
                    else { return false }
                    return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
                }
                let sidebarWas = sidebarVisible
                setShortcut(.toggleSidebar, to: ShortcutBinding("j", [.command, .option]))
                try? await Task.sleep(for: .milliseconds(300))
                let oldKeyRan = press("s", .command, keyCode: 1) || sidebarVisible != sidebarWas
                let newKeyRan = press("j", [.command, .option], keyCode: 38) && sidebarVisible != sidebarWas
                sidebarVisible = sidebarWas
                sidebarPeek = false
                check(!oldKeyRan && newKeyRan, "a changed shortcut works at once and the old keys stop (old ran: \(oldKeyRan), new ran: \(newKeyRan))")
                setShortcut(.reload, to: nil)
                try? await Task.sleep(for: .milliseconds(800))
                let removed = keys("Reload")
                check(removed.hasPrefix("/") && shortcut(.reload) == nil, "removing a shortcut clears the menu item's keys (got \(removed))")
                setShortcut(.nextTab, to: ShortcutBinding("j", [.command, .control]))
                saveNow()
                let reloaded = store.load()?.settings.shortcutOverrides
                check(reloaded?["reload"] == .removed && reloaded?["nextTab"] == .keys(ShortcutBinding("j", [.command, .control])),
                      "changed shortcuts are saved")
                resetAllShortcuts()
                try? await Task.sleep(for: .milliseconds(800))
                let restored = keys("Reload")
                check(restored == "r/\(commandOnly)" && keys("Next Tab").hasPrefix("\u{F701}/") && shortcutOverrides.isEmpty,
                      "Restore All Defaults puts the menu keys back (got \(restored), next tab \(keys("Next Tab").unicodeScalars.first.map { String($0.value, radix: 16) } ?? "?"))")
                saveNow()
                check(shortcutConflict(ShortcutBinding("t"), for: .reload) == .command(.newTab)
                      && shortcutConflict(ShortcutBinding("q"), for: .reload) == .fixed("Quit Sail")
                      && shortcutConflict(ShortcutBinding("2", .control), for: .reload) == .fixed("Space 2")
                      && shortcutConflict(ShortcutBinding("w"), for: .reload) == .fixed("Close Tab")
                      && shortcutConflict(ShortcutBinding("r"), for: .reload) == nil
                      && shortcutConflict(ShortcutBinding("k", [.command, .option]), for: .reload) == nil,
                      "shortcut conflicts: another command, a system key, the ⌃digit Spaces, ⌘W")
                check(shortcutConflict(ShortcutBinding("right", .control), for: .nextSpace) == .fixed("Move right a space")
                      && shortcutConflict(ShortcutBinding("up", .control), for: .nextSpace) != nil
                      && shortcutConflict(ShortcutBinding("4", [.command, .shift]), for: .reload) == .fixed("Screenshot of an area")
                      && shortcutConflict(ShortcutBinding("6", [.command, .shift]), for: .reload) == nil,
                      "macOS's own keys (⌃←/→/↑/↓, ⇧⌘3/4/5) can't be given to a command")
                setShortcut(.find, to: ShortcutBinding("k", [.command, .option]))
                setShortcut(.reload, to: ShortcutBinding("f"))
                let resetClash = resetShortcut(.find)
                check(resetClash == .command(.reload) && binding(.find) == ShortcutBinding("k", [.command, .option])
                      && binding(.reload) == ShortcutBinding("f"),
                      "resetting a shortcut whose keys another command took asks first instead of doubling them up")
                resetAllShortcuts()
                try? await Task.sleep(for: .milliseconds(300))
                let shiftG = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                              windowNumber: 0, context: nil, characters: "G", charactersIgnoringModifiers: "G",
                                              isARepeat: false, keyCode: 5)
                let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option, .function, .numericPad],
                                            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{F701}",
                                            charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125)
                let g = shiftG.flatMap(ShortcutBinding.init(event:))
                let arrow = down.flatMap(ShortcutBinding.init(event:))
                check(g == ShortcutBinding("g", [.command, .shift]) && g?.display == "⇧⌘G"
                      && arrow == ShortcutBinding("down", [.command, .option]) && arrow?.display == "⌥⌘↓",
                      "a key press becomes a shortcut (⇧⌘G, ⌥⌘↓) (got \(g?.display ?? "nil"), \(arrow?.display ?? "nil"))")
            }

            // Sail's shortcuts win over a page that wants the keys (⌘S in Google Docs), except Find and
            // Back/Forward, which a page does better; keys Sail doesn't use stay the page's.
            do {
                let claimed = ["s", "p", "d", "t", "w"].allSatisfy { claimsShortcut(ShortcutBinding($0)) }
                let left = ["f", "g", "[", "]", "b", "z"].filter { claimsShortcut(ShortcutBinding($0)) }
                check(claimed && left.isEmpty, "Sail's shortcuts come before the page's, but Find, Back/Forward and others stay the page's (also claimed: \(left))")
                let tab = open(URL(string: "https://example.com/")!)
                try? await Task.sleep(for: .seconds(2))
                tab.webView?.loadHTMLString("""
                    <script>window.saves = 0; addEventListener('keydown', e => {
                      if (e.metaKey && e.key === 's') { e.preventDefault(); window.saves++; } }, true);</script>
                    """, baseURL: URL(string: "https://docs.example.com/"))
                try? await Task.sleep(for: .seconds(1))
                if let window = tab.webView?.window, window.isMainWindow, let page = tab.webView {
                    window.makeFirstResponder(page)
                    let sidebarWas = sidebarVisible
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command,
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, characters: "s",
                                                        charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1) {
                            NSApp.sendEvent(event)
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                    let saves = try? await page.callAsyncJavaScript("return window.saves", contentWorld: .page) as? Int
                    let toggled = sidebarVisible != sidebarWas
                    sidebarVisible = sidebarWas
                    sidebarPeek = false
                    check(toggled && saves == 0, "⌘S toggles the sidebar even on a page that takes ⌘S (toggled: \(toggled), page saw it \(saves ?? -1)×)")
                } else {
                    print("[selftest] SKIP ⌘S toggles the sidebar even on a page that takes ⌘S (window not in front)")
                }
                close(tab, discard: true)
            }

            // Google Slides' Print: a hidden frame loads the deck as a PDF "not as an attachment"
            // (the server sends it as one anyway). It goes to the print sheet, not to Downloads.
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail-print-test-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let deck = PDFDocument()
                for i in 0..<3 {
                    let image = NSImage(size: NSSize(width: 400, height: 300), flipped: false) { rect in
                        NSColor(hue: CGFloat(i) / 3, saturation: 0.5, brightness: 0.9, alpha: 1).setFill()
                        rect.fill()
                        return true
                    }
                    if let page = PDFPage(image: image) { deck.insert(page, at: i) }
                }
                deck.write(to: folder.appendingPathComponent("deck.pdf"))
                let page = folder.appendingPathComponent("slides.html")
                try? "<iframe style='display:none' src='deck.pdf?id=1&attachment=false'></iframe>"
                    .write(to: page, atomically: true, encoding: .utf8)
                let tab = open(URL(string: "https://example.com/")!)
                try? await Task.sleep(for: .seconds(2))
                let downloadsBefore = downloads.items.count
                var printed: PDFDocument?
                printPDFHook = { asked, document in if asked === tab { printed = document } }
                TabDelegate.printFromAnySite = true
                tab.webView?.loadFileURL(page, allowingReadAccessTo: folder)
                for _ in 0..<20 where printed == nil { try? await Task.sleep(for: .milliseconds(250)) }
                printPDFHook = nil
                TabDelegate.printFromAnySite = false
                close(tab, discard: true)
                check(printed?.pageCount == 3 && downloads.items.count == downloadsBefore
                      && TabDelegate.asksToPrint(URL(string: "https://docs.google.com/presentation/d/x/export/pdf?id=x&pageid=p&attachment=false")!)
                      && !TabDelegate.asksToPrint(URL(string: "https://docs.google.com/presentation/d/x/export/pdf?id=x")!)
                      && !TabDelegate.asksToPrint(URL(string: "https://lms.example.edu/files/1/view.pdf?attachment=false")!),
                      "a PDF a page asks for to print opens the print sheet, not a download (got \(printed?.pageCount ?? 0) pages, \(downloads.items.count - downloadsBefore) downloads)")
                try? FileManager.default.removeItem(at: folder)

                // Slides for Safari: Print and Download → PDF load the same PDF; only Print's click counts.
                let pdf = deck.dataRepresentation()?.base64EncodedString() ?? ""
                let slides = open(URL(string: "https://example.com/")!)
                try? await Task.sleep(for: .seconds(2))
                slides.webView?.loadHTMLString("""
                    <button id='print' aria-label='Print (⌘P)'>P</button><button id='download'>D</button>
                    <script>
                      const bytes = Uint8Array.from(atob('\(pdf)'), c => c.charCodeAt(0));
                      const load = () => { const f = document.createElement('iframe'); f.style.display = 'none';
                        f.src = URL.createObjectURL(new Blob([bytes], { type: 'application/pdf' })); document.body.append(f); };
                      document.getElementById('print').onclick = load;
                      document.getElementById('download').onclick = load;
                    </script>
                    """, baseURL: URL(string: "https://docs.google.com/presentation/d/test/edit"))
                try? await Task.sleep(for: .seconds(2))
                func press(_ id: String) async -> Int {
                    printed = nil
                    _ = try? await slides.webView?.callAsyncJavaScript(
                        "document.getElementById(id).click()", arguments: ["id": id], contentWorld: .page)
                    for _ in 0..<12 where printed == nil { try? await Task.sleep(for: .milliseconds(250)) }
                    return printed?.pageCount ?? 0
                }
                printPDFHook = { asked, document in if asked === slides { printed = document } }
                TabDelegate.printFromAnySite = true
                let viaDownload = await press("download")
                let viaPrint = await press("print")
                close(slides, discard: true)
                check(viaPrint == 3 && viaDownload == 0,
                      "Slides' Print button prints its PDF; Download, the same request, doesn't (got \(viaPrint), \(viaDownload) pages)")

                printPDFHook = nil
                TabDelegate.printFromAnySite = false
            }

            // Edpuzzle in Schoology's standalone tool page: a frame Schoology doesn't let use the
            // microphone gets it anyway (WebKit says "prompt", so Sail can ask), even one a form
            // submits into straight away (as Schoology's launch page does); elsewhere WebKit's usual "denied" stands. The request then
            // reaches Sail's sheet, asked for the frame's site in that page; answered Don't Allow here.
            do {
                let plain = "<iframe src='https://example.com/'></iframe>"
                let posted = """
                    <iframe name='tool'></iframe>
                    <form id='launch' target='tool' action='https://example.com/'></form>
                    <script>document.getElementById('launch').submit()</script>
                    """
                @MainActor func micFrame(_ page: String, base: String) async -> (Tab, WKFrameInfo?) {
                    let tab = open(URL(string: "https://example.com/")!)
                    if let preferences = tab.webView?.configuration.preferences {
                        // This tab only: a fake microphone (never the real one, no macOS prompt),
                        // and asking without the window focused, which a background run never is.
                        WebKitInternals.set(preferences, "_setMockCaptureDevicesEnabled:", true)
                        WebKitInternals.set(preferences, "_setGetUserMediaRequiresFocus:", false)
                    }
                    try? await Task.sleep(for: .seconds(2))
                    tab.webView?.loadHTMLString(page, baseURL: URL(string: base))
                    try? await Task.sleep(for: .seconds(3))
                    return (tab, tab.scriptFrames.last { $0.securityOrigin.host == "example.com" })
                }
                @MainActor func micPermission(_ tab: Tab, _ frame: WKFrameInfo?) async -> String {
                    guard let webView = tab.webView, let frame else { return "no frame" }
                    let state = try? await webView.callAsyncJavaScript(
                        "return (await navigator.permissions.query({ name: 'microphone' })).state",
                        in: frame, contentWorld: .page)
                    return state as? String ?? "?"
                }
                let launch = "https://district.schoology.com/external_tool/1/launch"
                let (plainTab, plainFrame) = await micFrame(plain, base: launch)
                let schoology = await micPermission(plainTab, plainFrame)
                close(plainTab, discard: true)
                let (postTab, postFrame) = await micFrame(posted, base: launch)
                let schoologyPosted = await micPermission(postTab, postFrame)
                let (otherTab, otherFrame) = await micFrame(plain, base: "https://example.org/embed")
                let other = await micPermission(otherTab, otherFrame)
                close(otherTab, discard: true)
                check(schoology == "prompt" && schoologyPosted == "prompt" && other == "denied",
                      "a frame in Schoology may ask for the microphone, loaded or submitted into; other sites' rules stand (got \(schoology), \(schoologyPosted), \(other))")

                // WebKit starts capture only for a page on screen; a background run has none.
                if postTab.webView?.window == nil {
                    print("[selftest] SKIP a framed site's microphone request reaches Sail's sheet (window not on screen)")
                } else {
                    mediaPermissions = [:]
                    if let webView = postTab.webView, let postFrame {
                        webView.callAsyncJavaScript("""
                            window.__sailMic = 'waiting';
                            navigator.mediaDevices.getUserMedia({ audio: true })
                              .then(() => { window.__sailMic = 'granted'; }, (e) => { window.__sailMic = e.name; });
                            """, in: postFrame, in: .page) { _ in }
                    }
                    var sheet: NSWindow?
                    for _ in 0..<20 where sheet == nil {
                        try? await Task.sleep(for: .milliseconds(250))
                        sheet = postTab.webView?.window?.attachedSheet
                    }
                    if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .alertSecondButtonReturn) }
                    try? await Task.sleep(for: .milliseconds(300))
                    let mic = postFrame == nil ? nil : try? await postTab.webView?.callAsyncJavaScript(
                        "return window.__sailMic", in: postFrame, contentWorld: .page)
                    check(sheet != nil && mediaPermissions["example.com (in district.schoology.com) microphone"] == .deny,
                          "a framed site's microphone request reaches Sail's sheet, asked for that site (got \(sheet == nil ? "no sheet" : "sheet"), \(mediaPermissions.keys.sorted()), page: \(mic as? String ?? "?"))")
                }
                mediaPermissions = [:]
                close(postTab, discard: true)
            }

            // The Start Focus sheet's sites carry over: kept on, switched off (still offered), added.
            do {
                let saved = (settings.focusBlocklist, settings.focusOfferedSites)
                settings.focusBlocklist = ["youtube.com", "netflix.com", "reddit.com"]
                settings.focusOfferedSites = []
                var draft = defaultFocusDraft()
                draft.blocklist.removeAll { $0 == "netflix.com" }
                draft.offeredSites.append("tiktok.com")
                draft.blocklist.append("tiktok.com")
                rememberSites(from: draft)
                let next = defaultFocusDraft()
                check(next.blocklist == ["youtube.com", "reddit.com", "tiktok.com"]
                      && next.offeredSites == ["youtube.com", "reddit.com", "tiktok.com", "netflix.com"]
                      && (try? JSONEncoder().encode(settings)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }?
                        .focusOfferedSites == ["netflix.com"],
                      "focus sites from the Start Focus sheet are remembered (got \(next.blocklist), offered \(next.offeredSites))")
                (settings.focusBlocklist, settings.focusOfferedSites) = saved
            }

            // Video full screen (Dev/FullscreenProbes.swift).
            await runFullscreenSelfTest(check)

            // Screen Time (Dev/ScreenTimeProbes.swift).
            await runScreenTimeSelfTest(check)
            await runUploadSelfTest(check)
            await runDownloadSelfTest(check)
            await runDownloadPolicySelfTest(check)
            await runTabNamingSelfTest(check)
            await runPeekSelfTest(check)
            await runNotificationSelfTest(check)
            // Verification codes on made-up Messages and Mail files (Dev/CodeProbes.swift).
            await runCodesSelfTest(check)
            await runEmbedSignInSelfTest(check)
            await runFileSelfTest(check)
            await runSitePermissionsSelfTest(check)
            // The Memory window (Dev/MemoryProbes.swift).
            await runMemorySelfTest(check)
            // Classes (Dev/ClassProbes.swift).
            await runClassesSelfTest(check)

            // Focus mode (Dev/FocusProbes.swift).
            await runFocusSelfTest(check)

            print("[selftest] \(failures.isEmpty ? "ALL PASSED" : "\(failures.count) FAILED")")
            fflush(stdout)
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    /// Development check, run with SAIL_EVAL=<js>: evaluate JavaScript in the first tab at a few
    /// points after launch and print the result. On an extension page this can call chrome.* APIs.
    func runEvalProbe(_ script: String) {
        Task { @MainActor in
            var elapsed = 0.0
            for checkpoint in [3.0, 10.0, 20.0] {
                try? await Task.sleep(for: .seconds(checkpoint - elapsed))
                elapsed = checkpoint
                guard let webView = selectedTab?.webView else { return }
                do {
                    let result = try await webView.callAsyncJavaScript(script, contentWorld: .page)
                    print("[eval \(Int(checkpoint))s] \(result ?? "nil")")
                } catch {
                    print("[eval \(Int(checkpoint))s] failed: \(error)")
                }
                fflush(stdout)
            }
        }
    }

    /// Development check, run with SAIL_PROBE=1: after the page loads, try fetching
    /// known ad/tracker URLs from inside the page and print which ones got blocked.
    func runAdBlockProbe() {
        Task { @MainActor in
            let delay = Double(ProcessInfo.processInfo.environment["SAIL_PROBE"] ?? "") ?? 10
            try? await Task.sleep(for: .seconds(delay))
            guard let webView = selectedTab?.webView else { return }
            // Load each URL the way a page would (a <script> tag) and record whether it loaded.
            let script = """
            const urls = [
              'https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js',
              'https://securepubads.g.doubleclick.net/tag/js/gpt.js',
              'https://www.google-analytics.com/analytics.js',
              'https://static.ads-twitter.com/uwt.js',
              'https://connect.facebook.net/en_US/fbevents.js',
              'https://bat.bing.com/bat.js',
              'https://static.criteo.net/js/ld/publishertag.js',
              'https://snap.licdn.com/li.lms-analytics/insight.min.js',
              'https://cdnjs.cloudflare.com/ajax/libs/lodash.js/4.17.21/lodash.min.js'
            ];
            const load = u => new Promise(done => {
              const s = document.createElement('script');
              s.src = u + '?probe=' + Date.now();
              s.onload = () => done('loaded');
              s.onerror = () => done('BLOCKED');
              document.head.appendChild(s);
            });
            const out = {};
            for (const u of urls) out[u.split('/')[2]] = await load(u);
            // fetch()/XHR-only rules (EasyPrivacy: ||primer.typekit.net^$xmlhttprequest).
            const get = u => fetch(u, {mode: 'no-cors'}).then(() => 'loaded', () => 'BLOCKED');
            out['fetch primer.typekit.net'] = await get('https://primer.typekit.net/primer.js?probe=' + Date.now());
            out['fetch cdnjs (control)'] = await get('https://cdnjs.cloudflare.com/ajax/libs/lodash.js/4.17.21/lodash.min.js');
            return JSON.stringify(out);
            """
            for context in extensions.contexts {
                for error in context.errors {
                    print("[probe] extension error: \(error.localizedDescription)")
                }
            }
            do {
                let result = try await webView.callAsyncJavaScript(script, contentWorld: .page)
                print("[probe] extensions loaded: \(extensions.contexts.count)")
                print("[probe] \(result ?? "nil")")
            } catch {
                print("[probe] failed: \(error)")
            }
            fflush(stdout)
        }
    }
}
