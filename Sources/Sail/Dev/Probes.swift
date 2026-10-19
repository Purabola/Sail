import Foundation
import WebKit

// Developer-only hooks, switched on with environment variables. None run in normal use.
//   SAIL_BENCH_URLS=a,b,c  open these sites one by one (benchmark mode; uses a fresh, unsaved state)
//   SAIL_BENCH_SLEEP=1     ...then put every background tab to sleep
//   SAIL_SELFTEST=1        check sleep/wake and saving, print PASS/FAIL, quit
//   SAIL_PROBE=<seconds>   test which ad/tracker scripts load in the current page
//   SAIL_EVAL=<js>         run JavaScript in the current page a few times and print the result

extension Browser {
    func runDevHooks(_ env: [String: String]) {
        if let urls = env["SAIL_BENCH_URLS"] {
            runBenchmark(urls: urls.split(separator: ",").compactMap { URL(string: String($0)) },
                         sleepAfter: env["SAIL_BENCH_SLEEP"] != nil)
        }
        if env["SAIL_SELFTEST"] != nil {
            runSelfTest()
        }
        if env["SAIL_PROBE"] != nil {
            runAdBlockProbe()
        }
        if let script = env["SAIL_EVAL"] {
            runEvalProbe(script)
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
                try? await Task.sleep(for: .seconds(8))
            }
            let awake = allTabs.filter(\.isAwake).count
            print("[bench] ready tabs=\(allTabs.count) awake=\(awake)")
            fflush(stdout)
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

            saveNow()
            let reloaded = store.load()
            let savedSpace = reloaded?.spaces.first { $0.id == currentSpaceID }
            check(savedSpace?.today.contains { $0.id == first.id } == true, "Today tab saved")
            check(savedSpace?.pinned.count == 1, "pinned tab saved")
            check(savedSpace?.today.first { $0.id == first.id }?.interactionState != nil, "tab history saved")
            check(resolve("sail boats")?.host() == "www.google.com", "search goes to Google")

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
