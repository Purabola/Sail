import WebKit

/// YouTube ads (PLAN.md section 41). Content rules can't do this: ads come from the same hosts as
/// the video. So, on YouTube only (and its embeds), a page script:
///   1. strips the ad schedule from the player data before the player reads it,
///   2. mutes, speeds up and skips any ad that still plays (server-stitched ads),
///   3. hides ad boxes and the "ad blockers aren't allowed" dialog.
/// It runs in the page's own world, which the player reads. `ContentBlocker.apply` turns it on and
/// off with the rest of blocking. Not while you're signed in to YouTube: there YouTube notices each
/// of the three on its own and won't play the video at all (PLAN.md section 48).
enum YouTubeAds {
    /// What YouTube calls things. They change every few months; keep them all here.
    static let adKeys = ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams"]
    static let playerEndpoints = ["/youtubei/v1/player", "/youtubei/v1/next", "/youtubei/v1/reel/"]
    static let skipButtons = ".ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern"
    static let hidden = [
        "ytd-ad-slot-renderer", "ytd-in-feed-ad-layout-renderer", "ytd-banner-promo-renderer",
        "ytd-promoted-sparkles-web-renderer", "ytd-display-ad-renderer", "#player-ads", "#masthead-ad",
        ".ytd-merch-shelf-renderer", "ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer)",
        "ytd-reel-video-renderer:has(ytd-ad-slot-renderer)", ".ytp-ad-overlay-container",
        "ytd-enforcement-message-view-model", "tp-yt-paper-dialog:has(ytd-enforcement-message-view-model)",
        "tp-yt-iron-overlay-backdrop:has(~ tp-yt-paper-dialog ytd-enforcement-message-view-model)",
    ]

    static func install(on controller: WKUserContentController) { controller.addUserScript(script) }
    static func remove(from controller: WKUserContentController) {
        let others = controller.userScripts.filter { $0 !== script }
        guard others.count != controller.userScripts.count else { return }
        controller.removeAllUserScripts()
        others.forEach(controller.addUserScript)
    }

    static let script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    static var source: String {
        func json(_ value: Any) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        return """
        (() => {
          if (!/(^|\\.)youtube(-nocookie)?\\.com$/.test(location.hostname)) return;
          if (/(^|;\\s*)(__Secure-3P)?SAPISID=/.test(document.cookie)) return;  // signed in
          const KEYS = \(json(adKeys)), ENDPOINTS = \(json(playerEndpoints));

          // 1. No ad schedule: the player never starts a pre-roll or mid-roll.
          const strip = (o) => { if (o && typeof o === 'object') for (const k of KEYS) if (k in o) delete o[k]; };
          const prune = (o) => {
            if (!o || typeof o !== 'object') return o;
            strip(o);
            strip(o.playerResponse);
            if (Array.isArray(o)) o.forEach(x => x && strip(x.playerResponse));
            return o;
          };
          const looksLikePlayer = (o) => o && typeof o === 'object'
            && (KEYS.some(k => k in o) || 'playerResponse' in o || Array.isArray(o));
          const native = (wrapper, original) => {
            const text = Function.prototype.toString.call(original);
            Object.defineProperty(wrapper, 'toString', { value: () => text });
            return wrapper;
          };
          const parse = JSON.parse;
          JSON.parse = native(function () {
            const r = parse.apply(this, arguments);
            return looksLikePlayer(r) ? prune(r) : r;
          }, parse);
          const isPlayer = (url) => typeof url === 'string' && ENDPOINTS.some(e => url.includes(e));
          const json = Response.prototype.json, text = Response.prototype.text;
          Response.prototype.json = native(function () {
            return isPlayer(this.url) ? json.call(this).then(prune) : json.call(this);
          }, json);
          Response.prototype.text = native(function () {
            if (!isPlayer(this.url)) return text.call(this);
            return text.call(this).then(t => {
              try { return JSON.stringify(prune(parse(t))); } catch (e) { return t; }
            });
          }, text);
          let initial;
          try {
            Object.defineProperty(window, 'ytInitialPlayerResponse', {
              configurable: true,
              get: () => initial,
              set: (v) => { initial = prune(v); },
            });
          } catch (e) {}

          // 2. An ad that still plays (stitched into the video): muted, 16×, skipped when possible.
          let watched = null, saved = null, timer = 0;
          const tick = (player) => {
            const video = player.querySelector('video');
            if (player.classList.contains('ad-showing')) {
              if (video) {
                if (!saved) saved = { muted: video.muted, rate: video.playbackRate || 1 };
                video.muted = true;
                video.playbackRate = 16;
                if (isFinite(video.duration) && video.duration > 0 && video.currentTime < video.duration - 0.2)
                  video.currentTime = video.duration - 0.1;
              }
              document.querySelector(\(json([skipButtons]))[0])?.click();
              if (!timer) timer = setInterval(() => tick(player), 250);
            } else {
              if (timer) { clearInterval(timer); timer = 0; }
              if (saved && video) { video.muted = saved.muted; video.playbackRate = saved.rate; }
              saved = null;
            }
          };
          const watch = () => {
            const player = document.getElementById('movie_player');
            if (!player || player === watched) return;
            watched = player;
            new MutationObserver(() => tick(player)).observe(player, { attributes: true, attributeFilter: ['class'] });
            tick(player);
          };
          // Look for the player for 10 s (frames without one, like embeds' helpers, stop then);
          // later pages are caught by 'yt-navigate-finish' (PLAN.md §71).
          let tries = 0;
          const look = setInterval(() => { watch(); tries += 1; if (watched || tries >= 20) clearInterval(look); }, 500);
          document.addEventListener('yt-navigate-finish', watch);

          // 3. Ad boxes and the anti-adblock dialog. If the dialog paused the video, play on.
          const style = document.createElement('style');
          style.textContent = \(json([hidden.joined(separator: ",\n")]))[0] + ' { display: none !important; }';
          (document.head || document.documentElement).appendChild(style);
          document.addEventListener('yt-popup-opened', () => {
            setTimeout(() => {
              if (document.querySelector('ytd-enforcement-message-view-model'))
                document.querySelector('#movie_player video')?.play();
            }, 300);
          });
        })();
        """
    }
}
