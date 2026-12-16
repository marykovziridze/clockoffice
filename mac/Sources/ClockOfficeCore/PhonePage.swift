import CryptoKit
import Foundation

/// The phone page itself: one screen of HTML, its style and its script, built into the app so nothing is fetched from
/// anywhere else. None of it holds a word from a session; those come only after the passcode (`PhoneDoor`).
/// The script builds every element itself and sets words as text, never as HTML: a message cannot become part of the page.
enum PhonePage {
    static let html = #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-title" content="ClockOffice">
    <meta name="apple-mobile-web-app-status-bar-style" content="default">
    <meta name="theme-color" content="#FBF7F8" media="(prefers-color-scheme: light)">
    <meta name="theme-color" content="#262426" media="(prefers-color-scheme: dark)">
    <meta name="format-detection" content="telephone=no, date=no, address=no, email=no">
    <title>ClockOffice</title>
    <link rel="manifest" href="/manifest.webmanifest">
    <link rel="apple-touch-icon" href="/icon.png">
    <link rel="stylesheet" href="/app.css">
    </head>
    <body>
    <div id="app"></div>
    <div id="cover" aria-hidden="true"></div>
    <noscript>This page needs JavaScript.</noscript>
    <script src="/app.js"></script>
    </body>
    </html>
    """#

    /// The page as it is sent: its look and its code within it, so one request brings all of it. Apart, a lost one of
    /// the three left a white screen. The policy names both by their hash; nothing else on the page can run.
    static let edition = SHA256.hash(data: Data((css + js).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    static let whole = html
        .replacingOccurrences(of: "<title>", with: #"<meta name="page" content="\#(edition)">"# + "\n<title>")
        .replacingOccurrences(of: #"<link rel="stylesheet" href="/app.css">"#, with: "<style>" + css + "</style>")
        .replacingOccurrences(of: #"<script src="/app.js"></script>"#, with: "<script>" + js + "</script>")
    static let hashes: (js: String, css: String) = {
        func name(_ s: String) -> String { "'sha256-" + Data(SHA256.hash(data: Data(s.utf8))).base64EncodedString() + "'" }
        return (name(js), name(css))
    }()

    static let manifest = #"""
    {"name":"ClockOffice","short_name":"ClockOffice","id":"/","start_url":"/","scope":"/","display":"standalone",
     "background_color":"#FBF7F8","theme_color":"#FBF7F8","icons":[{"src":"/icon.png","sizes":"180x180","type":"image/png"}]}
    """#

    static let css = #"""
    :root { color-scheme: light dark; --panel:#FBF7F8; --ink:#1D1D1F; --sub:#66666B; --hair:rgba(0,0,0,.08); --accent:#A8480A;
      --bubble:rgba(29,29,31,.09); --fill:rgba(29,29,31,.07); --press:rgba(29,29,31,.18); --out:#C4281C; }
    @media (prefers-color-scheme: dark) { :root { --panel:#262426; --ink:#F5F5F7; --sub:#A8A8AD; --hair:rgba(255,255,255,.10);
      --accent:#FFA35C; --bubble:rgba(245,245,247,.10); --fill:rgba(245,245,247,.10); --press:rgba(245,245,247,.26);
      --out:#FF8A80; } }
    * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
    html { -webkit-text-size-adjust: 100%; }
    body { margin:0; background:var(--panel); color:var(--ink); font:17px/1.4 -apple-system, system-ui, sans-serif; overscroll-behavior-y:none; }
    button { font:inherit; color:inherit; background:none; border:0; border-radius:0; padding:0; text-align:left; cursor:pointer; touch-action:manipulation; }
    /* For a keyboard only; a finger never sees it. */
    button:focus-visible, a:focus-visible { outline:2px solid var(--ink); outline-offset:-2px; }
    #cover { display:none; position:fixed; inset:0; background:var(--panel); z-index:9; }
    .covered #cover { display:block; }
    .dial { flex:none; width:30px; height:30px; display:block; overflow:visible; }
    .dial .hand { transform-origin:0 0; transform:rotate(66deg); }
    .working > .dial .hand { animation:turn 3.6s linear infinite; }
    .dial .shine { opacity:.3; animation:breathe 3.2s ease-in-out infinite; }
    @keyframes turn { from { transform:rotate(66deg) } to { transform:rotate(426deg) } }
    @keyframes breathe { 50% { opacity:1 } }
    /* The Mac does not answer: every dial stands where it stood when it last did. */
    .adrift .dial .hand, .adrift .dial .shine { animation-play-state:paused; }

    /* The screen is exactly what the keyboard leaves free: header, conversation, message box, as in a chat app. */
    .screen { position:fixed; left:0; right:0; top:var(--top, 0px); height:var(--high, 100dvh); display:flex; flex-direction:column; }
    .scroll { flex:1; min-height:0; overflow-x:hidden; overflow-y:auto; overscroll-behavior:contain; }
    /* A hair taller than its room, so it always has something to scroll: else a drag moved the whole page under it. */
    .scroll > main { display:flow-root; min-height:calc(100% + 1px); }
    /* The page itself never moves; only what is made to scroll does. (Not the setup steps, which are a plain page.) */
    .still, .still body { position:fixed; inset:0; width:100%; height:100%; overflow:hidden; overscroll-behavior:none; }
    header { flex:none; background:var(--panel); border-bottom:1px solid var(--hair);
      padding:env(safe-area-inset-top) max(20px, env(safe-area-inset-right)) 0 max(20px, env(safe-area-inset-left)); }
    header .bar { display:flex; align-items:center; min-height:56px; gap:12px; }
    header h1 { margin:0; font-size:22px; line-height:1.25; font-weight:700; letter-spacing:-.01em; }
    header .who { flex:1; min-width:0; }
    header.session h1 { font-size:17px; font-weight:600; letter-spacing:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    header .stands { font-size:15px; color:var(--sub); }
    .asking header .stands { color:var(--accent); }
    .lock { min-height:44px; color:var(--sub); font-size:15px; font-variant-numeric:tabular-nums; white-space:nowrap; }
    .back { width:32px; height:44px; margin-left:-10px; display:flex; align-items:center; justify-content:center; }
    main { max-width:720px; margin:0 auto; padding:0 max(20px, env(safe-area-inset-right)) 28px max(20px, env(safe-area-inset-left)); }

    .row { display:grid; grid-template-columns:30px 1fr auto; column-gap:14px; width:calc(100% + 40px); margin:0 -20px; padding:14px 20px; align-items:start; }
    .row:active { background:var(--fill); }
    .row .project { grid-column:2 / 4; color:var(--sub); font-size:15px; line-height:20px; margin-bottom:2px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .row .dial { grid-column:1; margin-top:-3px; }
    .row .title { overflow-wrap:anywhere; }
    .row .age { color:var(--sub); font-size:15px; line-height:24px; white-space:nowrap; font-variant-numeric:tabular-nums; }
    .row .line { grid-column:2 / 4; margin-top:4px; overflow-wrap:anywhere; }
    .row.asking .title { font-weight:600; }
    .row.asking .age { color:var(--accent); font-weight:600; }
    .row.done .title { color:var(--sub); }
    .row.done .line { color:var(--sub); font-size:15px; display:-webkit-box; -webkit-box-orient:vertical; -webkit-line-clamp:2; overflow:hidden; }
    main > .row:first-of-type { margin-top:6px; }
    .asking + .working, .asking + .done, .working + .done { margin-top:13px; position:relative; }
    .asking + .working::before, .asking + .done::before, .working + .done::before { content:""; position:absolute; top:-7px; left:64px; right:0; height:1px; background:var(--hair); }

    .tell { display:flex; align-items:center; justify-content:space-between; gap:14px; margin-top:20px; padding-top:14px; border-top:1px solid var(--hair); color:var(--sub); font-size:15px; }
    .tell button { flex:none; min-height:44px; padding:0 4px; font-size:17px; font-weight:600; color:var(--ink); }
    .empty { color:var(--sub); padding:28px 0; margin:0; }
    .trouble { margin:0 -20px; padding:10px 20px; background:var(--fill); font-size:15px; }
    .said { margin:24px 0; overflow-wrap:anywhere; }
    .said.you { margin-left:auto; width:fit-content; max-width:84%; background:var(--bubble); border-radius:20px; padding:8px 16px; }
    .said > :first-child { margin-top:0 } .said > :last-child { margin-bottom:0 }
    .said p, .said ul, .said ol { margin:0 0 12px; } .said ul, .said ol { padding-left:20px; } .said li { margin:6px 0; }
    .said h3 { font-size:17px; margin:24px 0 4px; }
    .said code { font:14px/1.45 ui-monospace, Menlo, monospace; background:var(--fill); border-radius:4px; padding:1px 4px; }
    .said pre { margin:0 -20px 12px; padding:10px 20px; background:var(--fill); overflow-x:auto; }
    .said pre code { background:none; padding:0; white-space:pre; overflow-wrap:normal; }
    .said a { color:var(--accent); } .said .mac { color:var(--sub); font-size:15px; } .said .you a, .said.you a { color:inherit; } .said .here { color:var(--accent); }
    .said .pics { color:var(--sub); font-size:15px; }
    .ask { margin:24px 0 0; padding-top:20px; border-top:1px solid var(--hair); overflow-wrap:anywhere; }
    .ask .says { font-weight:600; white-space:pre-wrap; }
    /* Claude is at work: the Mac's three dots, one soft wave across them. */
    .think { display:flex; align-items:center; gap:5px; height:24px; margin:24px 0 0; }
    .think i { width:7px; height:7px; border-radius:50%; background:var(--sub); opacity:.35; animation:think 1.2s linear infinite; }
    @keyframes think { 12.5% { opacity:.81; transform:translateY(-1.4px) } 25% { opacity:1; transform:translateY(-2px) } 37.5% { opacity:.81; transform:translateY(-1.4px) } 50%, 100% { opacity:.35; transform:none } }
    .foot { color:var(--sub); font-size:15px; margin:22px 0 0; }
    .more { min-height:44px; margin-top:8px; color:var(--sub); font-size:15px; }

    /* What fills up, at the foot: the plan's limits on the list, the context in a session. A small table: what, how much
       of it is used, and what goes with it. Quiet until a number is 80 or more; red for one thing only, a limit used up. */
    .facts { display:grid; grid-template-columns:auto auto 1fr; gap:3px 14px; color:var(--sub); font-size:15px; line-height:20px; font-variant-numeric:tabular-nums; white-space:nowrap; }
    .facts > :nth-child(3n) { text-align:right; overflow:hidden; text-overflow:ellipsis; }
    .facts b { font-weight:inherit; }
    .facts .high b { font-weight:600; color:var(--ink); }
    .facts .out, .facts .out b { font-weight:600; color:var(--out); }
    .facts .asof { grid-column:1 / -1; text-align:left; }
    .dock > * + .facts { margin-top:12px; }
    /* With the keyboard up the room is for the conversation. */
    .typing .dock .facts, .typing .dock .next { display:none; }
    /* The line about the Mac is the one fact that stays over the keyboard: a reply would not go. */
    .facts .gone { color:var(--ink); } .facts .gone + span { color:var(--ink); font-weight:600; }
    .typing .dock .facts.adrift { display:grid; margin-top:8px; } .typing .dock .facts.adrift > :nth-child(n+4) { display:none; }
    .dock .next { display:flex; align-items:center; gap:10px; width:100%; min-height:44px; margin:-8px 0 4px; font-weight:600; }
    .dock .next span { flex:1; min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; } .dock .next i { font-style:normal; font-weight:400; color:var(--accent); font-variant-numeric:tabular-nums; }
    .none { margin:20px 0 0; padding-top:14px; border-top:1px solid var(--hair); color:var(--sub); font-size:15px; }
    .tell + .none { margin-top:6px; padding-top:0; border-top:0; }

    /* The same message box and answers as the Mac's window. */
    .dock { flex:none; width:100%; background:var(--panel); border-top:1px solid var(--hair); max-width:720px; margin:0 auto;
      padding:12px max(20px, env(safe-area-inset-right)) max(14px, calc(env(safe-area-inset-bottom) - 8px)) max(20px, env(safe-area-inset-left)); }
    .typing .dock { padding-bottom:12px; }
    .dock .why { margin:0; color:var(--sub); font-size:15px; }
    .dock .problem { margin:0 0 10px; color:var(--accent); font-size:15px; }
    .dock .picks { display:flex; flex-wrap:wrap; gap:8px; margin-bottom:10px; }
    .dock .picks:last-child { margin-bottom:0; }
    .dock .picks button, .dock .two button { min-height:44px; border-radius:22px; padding:8px 18px; background:var(--fill); font-weight:600; overflow-wrap:anywhere; }
    .dock .two { display:grid; grid-template-columns:1fr 1fr; gap:10px; }
    .dock .two button { text-align:center; min-height:50px; border-radius:25px; }
    .dock .two .yes { background:var(--ink); color:var(--panel); }
    .dock button:active { opacity:.6; }
    .dock .going { display:flex; align-items:center; justify-content:space-between; gap:14px; min-height:50px; }
    .dock .going button { min-height:44px; font-weight:600; padding:0 4px; }
    .dock .box { display:grid; grid-template-columns:auto 1fr auto; align-items:end; background:var(--fill); border-radius:24px; padding:4px; }
    .dock .box .tools { display:contents; } .dock .box .tools span { display:none; }
    .dock .box textarea { grid-column:1 / 3; grid-row:2; } .dock .box:has(.plus) textarea { grid-column:2; }
    .dock .box .plus { grid-column:1; grid-row:2; } .dock .box .go { grid-column:3; grid-row:2; }
    .dock .plus { background:var(--panel); width:40px; height:40px; flex:none; display:flex; align-items:center; justify-content:center; border-radius:50%; }
    .dock .strip { grid-column:1 / -1; display:flex; flex-wrap:wrap; gap:8px; padding:6px 6px 8px; } .dock .strip:empty { display:none; }
    .dock .one { position:relative; max-width:100%; }
    .dock .one canvas { display:block; width:80px; height:80px; object-fit:cover; border-radius:16px; }
    .dock .one .paper { display:block; max-width:220px; padding:0 42px 0 14px; line-height:44px; border-radius:16px; background:var(--panel); font-size:15px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .dock .one.going canvas { opacity:.4; } .dock .one.going .paper { color:var(--sub); }
    .dock .one .off { position:absolute; top:-2px; right:-2px; width:40px; height:40px; display:flex; align-items:center; justify-content:center; }
    .dock .one .off i { width:22px; height:22px; border-radius:50%; background:var(--ink); color:var(--panel); display:flex; align-items:center; justify-content:center; }
    .dock .one .again { display:block; min-height:32px; font-size:15px; font-weight:600; color:var(--accent); }
    .pic { display:block; padding:0; margin:0 0 8px; max-width:100%; } .pic canvas { display:block; max-width:100%; max-height:320px; border-radius:12px; }
    .here { display:inline; padding:0; min-height:0; color:inherit; font:inherit; text-align:left; text-decoration:underline; text-underline-offset:3px; overflow-wrap:anywhere; }
    .pages { display:flex; flex-wrap:wrap; gap:8px; margin:4px 0 12px; }
    .pages button { min-height:44px; border-radius:22px; padding:8px 18px; background:var(--fill); font-weight:600; overflow-wrap:anywhere; text-align:left; }
    .pages button:active, .here:active { opacity:.6; }
    .pic .wait { color:var(--sub); font-size:15px; }
    /* Over the page, closed by the phone's own step back too: a picture. */
    .big { position:fixed; inset:0; z-index:8; background:#000; overflow:hidden; touch-action:none; }
    .big canvas { position:absolute; left:0; top:0; transform-origin:0 0; }
    .big .shut { position:absolute; top:calc(env(safe-area-inset-top) + 8px); right:12px; width:44px; height:44px; border-radius:50%; background:rgba(40,40,42,.72); color:#fff; display:flex; align-items:center; justify-content:center; }
    .big .nth { position:absolute; left:0; right:0; bottom:calc(env(safe-area-inset-bottom) + 14px); text-align:center; color:#fff; font-size:15px; font-variant-numeric:tabular-nums; text-shadow:0 0 6px #000; pointer-events:none; }
    /* Claude's pictures, side by side, each in its own shape. */
    .looks { display:flex; gap:8px; margin:16px -20px 0; padding:0 20px; overflow-x:auto; overscroll-behavior-x:contain; scrollbar-width:none; }
    .looks::-webkit-scrollbar { display:none; }
    .look { flex:none; height:150px; max-width:78vw; overflow:hidden; border-radius:10px; position:relative; background:var(--fill); }
    /* An edge over the picture: a white one had none. */
    .look::after { content:""; position:absolute; inset:0; border-radius:10px; border:1px solid var(--press); pointer-events:none; }
    .looks.one .look { height:230px; }
    .look canvas { display:block; width:100%; height:100%; object-fit:cover; }
    .look:active { opacity:.7; }

    .gauge { position:absolute; left:0; top:0; height:0; visibility:hidden; overflow:hidden; pointer-events:none; }
    .dock textarea, .gauge { display:block; width:100%; border:0; outline:0; resize:none; background:none; color:var(--ink); font:inherit; line-height:24px; padding:8px 10px; max-height:184px; caret-color:var(--ink); }
    .dock textarea::placeholder { color:var(--sub); opacity:1; }
    .dock .go { width:40px; height:40px; border-radius:50%; background:var(--ink); color:var(--panel); display:flex; align-items:center; justify-content:center; flex:none; }
    .dock .go:disabled { opacity:.3; }
    .dock .all { width:100%; min-height:50px; border-radius:25px; background:var(--ink); color:var(--panel); font-weight:600; text-align:center; }
    .dock .all:disabled { opacity:.3; }
    .dock .two + .box { margin-top:12px; }
    .dock .why a { color:var(--ink); font-weight:600; }
    .asks { margin-top:26px; } .asks:first-child { margin-top:0; }
    .asks .says { margin-bottom:6px; } .asks .many { color:var(--sub); font-size:15px; margin-bottom:4px; }
    .asks button { display:grid; grid-template-columns:1fr 22px; gap:2px 12px; width:calc(100% + 40px); margin:0 -20px; padding:11px 20px; min-height:44px; border-top:1px solid var(--hair); overflow-wrap:anywhere; }
    .asks button:disabled { color:var(--ink); opacity:1; cursor:default; }
    .asks button:not(:disabled):active { background:var(--fill); }
    .asks button .more-on { grid-column:1; color:var(--sub); font-size:15px; }
    .asks button svg { grid-column:2; grid-row:1; align-self:center; visibility:hidden; }
    .asks button[aria-pressed=true] { font-weight:600; } .asks button[aria-pressed=true] .more-on { font-weight:400; }
    .asks button[aria-pressed=true] svg { visibility:visible; }
    .asks textarea { display:block; width:calc(100% + 40px); margin:0 -20px; padding:12px 20px; border:0; border-top:1px solid var(--hair); border-bottom:1px solid var(--hair); border-radius:0; outline:0; resize:none; background:none; color:var(--ink); font:inherit; line-height:24px; caret-color:var(--ink); }
    .asks textarea::placeholder { color:var(--sub); opacity:1; }
    .part { margin:16px 0 0; } .part .name { color:var(--sub); font-size:15px; }
    .part pre { margin:6px -20px 0; padding:12px 20px; background:var(--fill); font:14px/1.45 ui-monospace, Menlo, monospace; white-space:pre-wrap; overflow-wrap:anywhere; }

    .door { height:100vh; height:100dvh; overflow-y:auto; overscroll-behavior:contain; display:flex; flex-direction:column; align-items:center; justify-content:center; user-select:none; -webkit-user-select:none;
      padding:calc(env(safe-area-inset-top) + 16px) 24px calc(env(safe-area-inset-bottom) + 16px); text-align:center; }
    .door .dial { width:84px; height:84px; }
    .door p { margin:26px 0 0; max-width:300px; min-height:2.8em; display:flex; align-items:center; justify-content:center; }
    .door small { margin-top:26px; color:var(--sub); font-size:15px; max-width:280px; }
    .lost h1 { margin:44px 0 0; font-size:22px; line-height:1.25; font-weight:700; letter-spacing:-.01em; }
    .lost .when { min-height:0; margin-top:10px; color:var(--sub); font-size:15px; font-variant-numeric:tabular-nums; }
    /* The clock stopped when the Mac last answered: both hands stand at that time, and the caption under the title
       reads it out. Its two orange marks light up each time the page asks again, and at no other time. */
    .door.lost { justify-content:flex-start; padding-top:calc(env(safe-area-inset-top) + 10vh); }
    .lost .dial { width:min(200px, 50vw); height:min(200px, 50vw); }
    .lost .dial .mark { opacity:.35; }
    .lost.trying .dial .mark { animation:ask 1.8s ease-out; }
    .lost .dial.turns .hand { animation:turn 3.6s linear infinite; }
    @keyframes ask { 12% { opacity:1 } 100% { opacity:.35 } }
    /* What to do, as the limits are set under a list: where on the left, what on the right. */
    .checks { display:grid; grid-template-columns:auto auto; justify-content:center; gap:14px 20px; margin:48px 0 0; text-align:left; }
    .checks .where { color:var(--sub); white-space:nowrap; }
    .lost .again { min-height:44px; margin-top:40px; padding:0 14px; font-weight:600; text-align:center; }
    .lost .again:active { opacity:.6; } .lost .again:disabled { color:var(--sub); }
    .dots { display:flex; gap:20px; height:14px; margin:6px 0 34px; justify-content:center; }
    .dots i { width:13px; height:13px; border-radius:50%; border:1.5px solid var(--ink); }
    .dots i.on { background:var(--ink); }
    .dots.many { gap:12px; }
    .checking .dots { opacity:.4; }
    .no .dots { animation:no .38s ease-out; }
    @keyframes no { 20% { transform:translateX(-11px) } 45% { transform:translateX(9px) } 70% { transform:translateX(-5px) } 100% { transform:none } }
    .keys { display:grid; grid-template-columns:repeat(3, 76px); gap:14px 24px; }
    .keys button { width:76px; height:76px; border-radius:50%; text-align:center; font-size:17px; }
    .keys .n { background:var(--fill); font-size:34px; line-height:1; font-weight:400; transition:background .25s; }
    .keys .n:active { background:var(--press); transition:none; }
    .keys .w:active { opacity:.4; }
    .keys .dim { color:var(--sub); opacity:.6; }
    .keys button[hidden] { display:block; visibility:hidden; }
    @media (max-height: 640px) { .door .dial { display:none } .door.lost .dial { display:block } .door.lost { padding-top:calc(env(safe-area-inset-top) + 5vh); } .lost h1 { margin-top:32px; } .checks { margin-top:32px; } .lost .again { margin-top:24px; } .keys { gap:8px 22px; } .dots { margin-bottom:20px; } }
    @media (prefers-reduced-motion: reduce) { .dial *, .dots, .think i { animation:none !important } .think i { opacity:.7 } .dial .shine { opacity:.8 } .lost .dial .mark { opacity:1 } }
    """#

    static let js = #"""
    "use strict";
    (() => {
      const app = document.getElementById("app");
      document.documentElement.classList.add("still");
      // A drag that begins where nothing scrolls (the top bar, the message box) is taken by nobody, so the phone does
      // not slide the whole app with it. Two fingers are left alone: that is zooming.
      let finger = null;
      document.addEventListener("touchstart", (e) => { finger = e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY } : null; }, { passive: true });
      document.addEventListener("touchmove", (e) => {
        if (!finger || e.touches.length !== 1 || !e.cancelable || !(e.target instanceof Element) || e.target.closest(".scroll, .big")) return;
        const down = e.touches[0].clientY - finger.y, box = e.target.closest("textarea, .door");
        // A long reply scrolls in its box, and a small screen's number pad on its page, until their ends.
        if (box && box.scrollHeight > box.clientHeight + 1 && (down > 0 ? box.scrollTop > 0 : box.scrollTop + box.clientHeight < box.scrollHeight - 1)) return;
        e.preventDefault();
      }, { passive: false });
      const colours = { asking: "#F27A1A", working: "#F2B705", done: "#2E9E5B", limited: "#D92D20" };
      let until = 0;            // when this unlock ends, on this phone's own running clock
      let view = "door";        // door | list | session
      let resume = null;        // the session that was open when the page locked
      let openId = null, limit = 8, rows = null, said = null, lastSessions = "", lastSaid = "";
      let usage = null, lastUsage = "";      // the plan's limits
      let place = null;         // where the user was reading when they left the app
      let late = null;          // an answer that did not arrive after the user went on: { id, name, words }
      let length = 0, unreachable = false, busy = false, flying = 0, round = 0, listScroll = 0;

      const el = (tag, cls, ...kids) => {
        const e = document.createElement(tag);
        if (cls) e.className = cls;
        for (const k of kids) if (k !== null && k !== undefined) e.append(k);
        return e;
      };
      const scroll = el("div", "scroll");
      const toEndNow = () => { scroll.scrollTop = scroll.scrollHeight; };
      const button = (cls, label, run, ...kids) => {
        const b = el("button", cls, ...kids);
        b.type = "button"; if (label) b.setAttribute("aria-label", label);
        b.addEventListener("click", run);
        return b;
      };

      // The app's dial by its own measures (DialView): 30 marks, 5 of them batons, one hand, one hub. "plain" is the
      // face of the app's icon, without a ring: on the locked page no colour may say anything about a session.
      function dial(state, stopped) {
        const ns = "http://www.w3.org/2000/svg", plain = state === "plain", c = colours[state];
        const s = document.createElementNS(ns, "svg"), k = 0.688 / 400;
        const add = (to, tag, at) => { const n = document.createElementNS(ns, tag); for (const x in at) n.setAttribute(x, at[x]); to.append(n); return n; };
        const bar = (to, r0, r1, w, deg, fill) => add(to, "rect", { x: -w * k / 2, y: -r1 * k, width: w * k, height: (r1 - r0) * k, fill, transform: `rotate(${deg})` });
        s.setAttribute("viewBox", plain ? "-0.7 -0.7 1.4 1.4" : "-1 -1 2 2"); s.setAttribute("class", "dial"); s.setAttribute("aria-hidden", "true");
        if (state === "asking") {
          const id = "shine", g = add(add(s, "defs", {}), "radialGradient", { id });
          for (const [at, o] of [[.6, 0], [.68, .7], [.81, .26], [1, 0]]) add(g, "stop", { offset: at, "stop-color": c, "stop-opacity": o });
          add(s, "circle", { r: 1.47, fill: `url(#${id})`, class: "shine" });
        }
        if (!plain) { add(s, "circle", { r: 1, fill: c }); add(s, "circle", { r: .8, fill: "#fff" }); }
        const ink = plain ? "currentColor" : "#111214";
        for (let d = 0; d < 360; d += 12) {
          if (d % 72 === 0) { const b = bar(s, 280, 400, plain ? 34 : 42, d, plain && (d === 72 || d === 288) ? "#F27A1A" : ink); if (plain && (d === 72 || d === 288)) b.setAttribute("class", "mark"); }
          else bar(s, 356, 400, plain ? 11 : 15, d, "#B4B8BD");
        }
        const hand = add(s, "g", { class: "hand" }), own = !plain && state !== "working", tint = own ? c : ink;
        bar(hand, -75, 250, own ? 46 : plain ? 26 : 32, 0, tint);
        add(s, "circle", { r: (own ? 52 : plain ? 34 : 42) * k, fill: tint });
        // A stopped clock tells its time: an hour hand under the one hand, both where they stood then.
        if (stopped) {
          const t = new Date(stopped * 1000), hour = add(s, "g", { class: "hand hour" });
          bar(hour, 0, 158, 40, 0, ink); s.insertBefore(hour, hand);
          hand.style.transform = `rotate(${t.getMinutes() * 6}deg)`; hour.style.transform = `rotate(${(t.getHours() % 12) * 30 + t.getMinutes() / 2}deg)`;
        }
        return s;
      }

      const age = (since) => {
        const s = Math.max(0, Date.now() / 1000 - since);
        return s < 60 ? "now" : s < 3600 ? `${Math.floor(s / 60)} min` : s < 86400 ? `${Math.floor(s / 3600)} h` : `${Math.floor(s / 86400)} d`;
      };

      // The way to the Mac. Null means it did not answer.
      let met = 0, heard = 0;
      async function call(path, body, patience = 9000) {
        flying++;
        const stop = new AbortController(), t = setTimeout(() => stop.abort(), patience);
        try {
          const r = await fetch("/api/" + path, {
            method: body === undefined ? "GET" : "POST", cache: "no-store", credentials: "same-origin", signal: stop.signal,
            headers: { "X-ClockOffice": "phone", ...(body === undefined ? {} : { "Content-Type": "application/json" }) },
            // An answer on its way goes on when the phone is locked or another app is opened.
            keepalive: body !== undefined, body: body === undefined ? undefined : JSON.stringify(body) });
          // Tailscale answers itself when ClockOffice is not running. An answer cut off on the way is none at all.
          if (r.status >= 500) return null;
          const data = await r.json();
          heard = Date.now(); answered();
          if (Date.now() - met > 60000) { met = Date.now(); try { localStorage.setItem(metAt, String(Math.floor(met / 1000))); } catch { /* not kept, then */ } }
          return data && typeof data === "object" ? { status: r.status, data } : null;
        } catch { return null; } finally { clearTimeout(t); flying--; }
      }

      // Words from a session leave the screen and this page's hands together. The user's own half-typed ones are kept.
      function forget(message) {
        // The session that was open is opened again after the passcode.
        if (view === "session") resume = openId;
        dropDock(); clearPictures();
        until = 0; rows = said = openId = null; lastSessions = lastSaid = ""; round++; adrift(false);
        view = "door"; app.className = ""; door(message);
      }

      // The locked page: dots and a number pad, as the phone's own. It draws no field, so no keyboard comes up.
      // `length` is how many digits the passcode has; known, the last digit is the Enter.
      let code = "", press = null;
      // The Mac does not answer. The app's dial becomes a stopped clock, at the time it last did; under it, what to
      // do, in the order it is most often the cause. Asked again by itself every few seconds, and
      // the two orange marks light up each time; the page goes on where it was as soon as there is an answer.
      let lost = false;
      const metAt = "clockoffice-met", calm = matchMedia("(prefers-reduced-motion: reduce)");
      // What the Mac said before it went, when it could and this page was open to hear it (`listen`): { why: "restarting" |
      // "asleep", at: seconds }. A restart that takes longer than a minute is no longer believed.
      const partingAt = "clockoffice-parting";
      // One question is always with the Mac, and it answers the moment it is about to sleep or to restart.
      let listening = null;
      async function listen() {
        if (listening || document.hidden) return;
        const mine = listening = new AbortController(), t = setTimeout(() => mine.abort(), 70000); let soon = 4000;
        try {
          const r = await fetch("/api/parting", { cache: "no-store", credentials: "same-origin", signal: mine.signal, headers: { "X-ClockOffice": "phone" } });
          const d = r.status === 200 ? await r.json() : {};
          if (d.why === "asleep" || d.why === "restarting") localStorage.setItem(partingAt, JSON.stringify({ why: d.why, at: Math.floor(Date.now() / 1000) }));
          else if (r.status === 200) soon = 100;
        } catch { /* asked again */ }
        clearTimeout(t);
        if (listening === mine) { listening = null; setTimeout(listen, soon); }
      }
      // It answers again some time after it said so: that is over.
      function answered() { try { const p = JSON.parse(localStorage.getItem(partingAt) || "null"); if (p && Date.now() / 1000 - p.at > 5) localStorage.removeItem(partingAt); } catch { /* not kept, then */ } }
      function parting() {
        try {
          const p = JSON.parse(localStorage.getItem(partingAt) || "null");
          return p && (p.why === "asleep" || (p.why === "restarting" && Date.now() / 1000 - p.at < 60)) ? p : null;
        } catch { return null; }
      }
      function away() {
        if (lost && view === "door") return tried(false);
        if (view !== "door") forget();
        lost = true; press = null; code = "";
        let met = null; try { met = Number(localStorage.getItem(metAt)) || null; } catch { /* not known, then */ }
        const offline = navigator.onLine === false, told = offline ? null : parting(), why = told && told.why;
        const again = why === "restarting" ? null : button("again", null, () => { tried(true); look(); }, "Try again");
        const h = el("h1", "", offline ? "Your phone is offline" : why === "restarting" ? "ClockOffice is restarting" : why === "asleep" ? "Your Mac is asleep" : "Can’t reach your Mac");
        const at = why === "asleep" ? told.at : met;
        const when = why === "restarting" ? "Back in a few seconds" : why === "asleep" ? `Since ${clock(at)}` : met ? `Last reached ${clock(met)}` : null;
        const checks = offline ? [["On this phone", "turn on Wi-Fi or mobile data"]] : why === "restarting" ? []
          : why ? [["On your Mac", "wake it and plug it in"]] : [["On your Mac", "wake it, open ClockOffice"], ["On this phone", "turn on Tailscale"]];
        // Restarting, it is at work, as a session's dial is: one hand, turning.
        const face = dial("plain", why === "restarting" ? null : at);
        if (why === "restarting") face.classList.add("turns");
        h.setAttribute("role", "status");
        app.className = "";
        app.replaceChildren(el("div", "door lost", face, h, when ? el("p", "when", when) : null,
          checks.length ? el("div", "checks", ...checks.flatMap(([where, what]) => [el("span", "where", where), el("span", "", what)])) : null, again));
        window.scrollTo(0, 0);
      }
      function tried(now) { const b = document.querySelector(".lost .again"); if (b) { b.disabled = now; b.textContent = now ? "Trying…" : "Try again"; } }
      // One question to the Mac, one glow of the marks.
      function asks() { const d = document.querySelector(".lost"); if (d) { d.classList.remove("trying"); void d.offsetWidth; d.classList.add("trying"); } }
      // The Mac answers again. The stopped clock winds on to where the app's own hand rests and moves to its place
      // over the passcode, which comes in under it. `old` is the clock as it stood: where, and its hands.
      function stood() {
        const d = document.querySelector(".lost .dial"), hands = d ? d.querySelectorAll(".hand") : [];
        if (!d || calm.matches || !d.animate) return null;
        const turn = (e) => { const m = new DOMMatrix(getComputedStyle(e).transform); return (Math.atan2(m.b, m.a) * 180 / Math.PI + 360) % 360; };
        return { box: d.getBoundingClientRect(), hour: hands.length > 1 ? hands[0] : null, angles: [...hands].map(turn) };
      }
      function wind(old, page) {
        const d = page.querySelector(".dial"), hand = d.querySelector(".hand"), box = d.getBoundingClientRect();
        const how = { duration: 800, easing: "cubic-bezier(.45,0,.15,1)" }, on = (a) => `rotate(${a <= 66 ? 66 : 426}deg)`, round = (a) => `rotate(${a < 36 ? 66 : 426}deg)`;
        for (const k of page.children) if (k !== d) k.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 350, delay: box.width ? 450 : 0, fill: "backwards" });
        if (!box.width) return;
        d.animate([{ transform: `translate(${old.box.x + old.box.width / 2 - box.x - box.width / 2}px, ${old.box.y + old.box.height / 2 - box.y - box.height / 2}px) scale(${old.box.width / box.width})` }, { transform: "none" }], how);
        const minute = old.angles[old.angles.length - 1];
        hand.animate([{ transform: `rotate(${minute}deg)` }, { transform: round(minute) }], how);
        // The hour hand comes along, closes on the other and is gone: the app's dial has one.
        if (old.hour) {
          d.insertBefore(old.hour, hand);
          old.hour.animate([{ transform: `rotate(${old.angles[0]}deg)`, opacity: 1 }, { opacity: 1, offset: .7 }, { transform: on(old.angles[0]), opacity: 0 }], how).onfinish = () => old.hour.remove();
          old.hour.style.opacity = 0;
        }
      }
      function door(message, blocked) {
        const old = lost ? stood() : null;
        code = ""; lost = false;
        const say = el("p", "", message || "Enter your passcode"); say.setAttribute("role", "status"); if (message) say.dataset.said = "1";
        if (blocked) {
          press = null;
          say.textContent = "Too many wrong passcodes. On your Mac, right-click the ClockOffice icon, open “Phone page” and let the phone try again.";
          app.replaceChildren(el("div", "door", dial("plain"), say));
          return;
        }
        const dots = el("div", "dots"), keys = el("div", "keys"), onHome = navigator.standalone || matchMedia("(display-mode: standalone)").matches;
        const page = el("div", "door", dial("plain"), say, dots, keys, onHome ? null : el("small", "", /Android/.test(navigator.userAgent) ? "For an icon: Chrome’s menu ⋮, Add to Home screen" : "For an icon: Safari’s menu, Share, Add to Home Screen"));
        dots.setAttribute("aria-hidden", "true");
        const key = (cls, label, what, name) => button(cls, name, () => press(what), label);
        for (const n of "123456789") keys.append(key("n", n, n));
        const enter = key("w", "Unlock", "Enter"), erase = key("w", "Delete", "Backspace", "Delete the last digit");
        keys.append(enter, key("n", "0", "0"), erase);
        const show = () => {
          const all = length || code.length;
          dots.replaceChildren(...Array.from({ length: all }, (_, i) => el("i", i < code.length ? "on" : "")));
          dots.classList.toggle("many", all > 8);
          enter.hidden = !!length; enter.classList.toggle("dim", code.length < 6); erase.hidden = !code.length;
        };
        press = (what) => {
          if (busy) return;
          if (what === "Backspace") code = code.slice(0, -1);
          else if (what === "Enter") { if (code.length >= 6) return send(); say.textContent = "Your passcode has at least 6 digits"; return; }
          else if (code.length < (length || 12)) code += what;
          page.classList.remove("no"); show();
          if (length && code.length === length) send();
        };
        async function send() {
          busy = true; page.classList.add("checking");
          const r = await call("unlock", { passcode: code });
          busy = false; page.classList.remove("checking"); code = "";
          if (view !== "door") return;
          if (r && r.status === 200) { length = r.data.digits || 0; until = performance.now() + r.data.left * 1000; view = "list"; press = null; draw(); await tick(); bellState(); return; }
          if (!r) return away();
          if (r.data.blocked) return door(null, true);
          say.textContent = r.data.left ? `Wrong passcode. ${r.data.left} ${r.data.left === 1 ? "try" : "tries"} left.` : "That didn't work. Try again.";
          page.classList.add("no");
          show();
        }
        show();
        app.replaceChildren(page);
        if (old) wind(old, page);
        window.scrollTo(0, 0);
      }
      document.addEventListener("keydown", (e) => {
        if (view !== "door" || !press || e.metaKey || e.ctrlKey || e.altKey) return;
        if (e.key === "Enter" && document.activeElement && document.activeElement.tagName === "BUTTON") return;
        if (/^[0-9]$/.test(e.key) || e.key === "Backspace" || e.key === "Enter") { e.preventDefault(); press(e.key); }
      });

      const timeLeft = () => { const s = Math.max(0, Math.ceil((until - performance.now()) / 1000)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };
      function lockButton() {
        const t = el("span", "left", timeLeft()); t.setAttribute("aria-hidden", "true");
        return button("lock", "Lock now", async () => {
          // An answer still waiting out its undo time goes first; locked, the Mac would not take it.
          const by = timeLeft(), out = leave();
          forget();
          if (out) await Promise.race([out, pause(2500)]);
          const asked = call("lock", {});
          if (!(await asked) && view === "door") door(`Your Mac didn't hear that. It locks by itself within ${by}.`);
        }, "Lock ", t);
      }

      // What is on the screen stays there: a row, a message, the header are made again only when what they show has changed,
      // and only they. Drawn anew as a whole every few seconds, the page stopped a scroll under the finger, lost a tap,
      // moved the conversation and started every dial over.
      const nodes = new Map(); let turnNo = 0;
      function stay(key, shows, make) {
        const sig = JSON.stringify(shows), had = nodes.get(key);
        if (had && had.sig === sig) { had.turn = turnNo; return had.node; }
        const node = make(); nodes.set(key, { sig, node, turn: turnNo }); return node;
      }
      function fill(into, kids) {
        const want = new Set(kids);
        for (const c of [...into.childNodes]) if (!want.has(c)) c.remove();
        kids.forEach((k, i) => { if (into.childNodes[i] !== k) into.insertBefore(k, into.childNodes[i] || null); });
      }
      function draw() {
        if (view === "list") drawList(); else if (view === "session") drawSession();
      }
      // A short drop, with the list or a session open: what the Mac said last stays, its dials stand still, and the
      // facts at the foot begin with one about the Mac. Asked again every few seconds; it goes as it came.
      const macGone = () => unreachable ? [el("span", "gone", "Mac"), el("span", "", "no answer"), el("span", "", heard ? `since ${clock(heard / 1000)}` : "")] : [];
      function adrift(now) { unreachable = now; document.body.classList.toggle("adrift", now); }

      function drawList() {
        const kids = [late ? el("div", "trouble", `${late.name}: ${late.words}`) : null];
        if (!rows) kids.push(el("p", "empty", unreachable ? "" : "Loading…"));
        else if (!rows.length) kids.push(stay("none", "", () => el("p", "empty", "No sessions running.")));
        else {
          const order = ["asking", "working", "done"];
          const list = [...rows].sort((a, b) => order.indexOf(a.state) - order.indexOf(b.state) || (a.state === "asking" ? a.since - b.since : b.since - a.since));
          for (const r of list) {
            const when = r.state === "asking" ? age(r.since) : stands(r), line = r.state !== "working" && r.line !== r.title ? r.line : "";
            kids.push(stay("row " + r.id, [r.state, r.limited, r.project, r.title, when, line], () => button(`row ${r.state}`, null, () => show(r.id), el("span", "project", r.project), dial(r.limited ? "limited" : r.state),
              el("span", "title", r.title), el("span", "age", when), line ? el("span", "line", line) : null)));
          }
        }
        if (rows) kids.push(stay("tell", bell, () => tell() || el("i")), stay("why", [!!usage, usage && usage.on, known().length > 0], () => noLimits() || el("i")));
        const n = (rows || []).filter((r) => r.state === "asking").length;
        const head = !rows ? "ClockOffice" : n ? `${n} need${n === 1 ? "s" : ""} you` : "Nothing needs you";
        app.className = "screen";
        paint(stay("head", ["list", head], () => el("header", "", el("div", "bar", el("div", "who", el("h1", "", head)), lockButton()))), kids, limits());
      }
      // "Session", "62% used", "resets 21:30": one row of the table. Only a number of 80 or more stands out, and only the
      // plan's limits run out in red: a full context is no reason to wait.
      function fact(name, percent, also, runsOut) {
        const state = runsOut && percent >= 99.5 ? "high out" : percent >= 80 ? "high" : "";
        return [el("span", "", name), el("span", state, el("b", "", `${Math.round(percent)}%`), " used"), el("span", state === "high out" ? "out" : "", also)];
      }
      // "resets 17:01", in the phone's own time; with its day when that is not today.
      const clock = (at) => { const d = new Date(at * 1000), t = d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", hour12: false }); return d.toDateString() === new Date().toDateString() ? t : d.toLocaleDateString("en-GB", { weekday: "short" }) + " " + t; };
      const live = (w) => w && (!w.resets || w.resets * 1000 > Date.now()) ? w : null;
      const known = () => usage && usage.on ? [["Session", live(usage.session)], ["Week", live(usage.week)]].filter((x) => x[1]) : [];
      function limits() {
        const all = rows ? known() : [], mac = macGone();
        if (!all.length) return mac.length ? same("limits", el("div", "dock", el("div", "facts adrift", ...mac))) : null;
        // A reading older than a quarter of an hour says so.
        const old = usage.at && Date.now() / 1000 - usage.at > 900 ? el("div", "asof", `As of ${clock(usage.at)}`) : null;
        return same("limits", el("div", "dock", el("div", mac.length ? "facts adrift" : "facts", ...mac, ...all.flatMap(([name, x]) => fact(name, x.percent, x.resets ? `resets ${clock(x.resets)}` : "", true)), old)));
      }
      // The one that is there already, when this one reads the same.
      const same = (key, node) => stay(key, node.outerHTML, () => node);
      // Why there are none: the last words of the list, where they are found once and are in nobody's way after.
      function noLimits() {
        if (!usage || known().length) return null;
        return el("p", "none", usage.on ? "Usage limits show once a session on your Mac reports them."
          : "Usage limits are off. On your Mac, right-click the ClockOffice icon and switch on “Show usage and model”.");
      }
      // When the used-up limit starts again: the later one, when both are used up.
      function resets() {
        const at = usage ? [live(usage.session), live(usage.week)].filter((x) => x && x.percent >= 99.5 && x.resets).map((x) => x.resets) : [];
        return at.length ? clock(Math.max(...at)) : null;
      }
      const stands = (r) => r.limited ? "out of limit" : r.state === "working" ? "working" : r.state === "done" ? `done ${age(r.since)}` : `Waiting ${age(r.since)}`;

      // Notifications: only from the Home Screen icon, which is the only place the phone allows them.
      const atHome = navigator.standalone || matchMedia("(display-mode: standalone)").matches;
      let bell = "none", bellBusy = false;      // none | off | on | denied
      const key64 = (k) => Uint8Array.from(atob(k.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
      // The phone's push service sometimes never answers (a simulator's does not): nothing waits on it for ever.
      const within = (ms, p) => Promise.race([p, new Promise((_, no) => setTimeout(() => no(new Error("slow")), ms))]);
      async function bellState() {
        if (!atHome || !("serviceWorker" in navigator)) return;
        try {
          const reg = await navigator.serviceWorker.register("/sw.js");
          if (!("PushManager" in window) || !("Notification" in window)) return;
          const sub = await within(4000, reg.pushManager.getSubscription()).catch(() => null), allowed = Notification.permission;
          bell = allowed === "denied" ? "denied" : sub && allowed === "granted" ? "on" : "off";
          // The Mac is told again each time: it may have forgotten this phone.
          if (bell === "on" && view !== "door") await call("push", { endpoint: sub.endpoint });
          if (view === "list") draw();
        } catch { bell = "none"; }
      }
      async function ring() {
        if (bellBusy) return;
        bellBusy = true; bell = "wait"; draw();
        try {
          // Asked first: the phone shows its question only right after a tap.
          const said = await Notification.requestPermission();
          if (said !== "granted") { bell = said === "denied" ? "denied" : "off"; return; }
          const reg = await within(8000, navigator.serviceWorker.ready), r = await call("push");
          if (!r || r.status !== 200) throw 0;
          const old = await within(4000, reg.pushManager.getSubscription()).catch(() => null);
          if (old) await old.unsubscribe();
          const sub = await within(20000, reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key64(r.data.key) }));
          const told = await call("push", { endpoint: sub.endpoint });
          if (!told || told.status !== 200) { await sub.unsubscribe(); throw 0; }
          bell = "on";
        } catch { bell = "failed"; } finally { bellBusy = false; if (view === "list") draw(); }
      }
      async function hush() {
        if (bellBusy) return;
        bellBusy = true;
        try {
          const reg = await within(8000, navigator.serviceWorker.ready), sub = await within(4000, reg.pushManager.getSubscription());
          if (sub) { await call("push/off", { endpoint: sub.endpoint }); await sub.unsubscribe(); }
          bell = "off";
        } catch { /* stays as it was */ } finally { bellBusy = false; if (view === "list") draw(); }
      }
      function tell() {
        const line = (words, b) => el("div", "tell", el("span", "", words), b);
        if (bell === "off") return line("Get a notification when a session needs you and you’re away from your Mac", button("", null, ring, "Turn on"));
        if (bell === "on") return line("Notifications are on", button("", null, hush, "Turn off"));
        if (bell === "wait") return line("Turning on notifications…");
        if (bell === "denied") return line("Notifications are blocked: Settings › Notifications › ClockOffice");
        if (bell === "failed") return line("Notifications couldn’t be turned on", button("", null, ring, "Try again"));
        return null;
      }

      const wasOpen = "clockoffice-open";
      // The last words of the sessions looked at, so one opened again is there at once. Gone with the lock and on leaving.
      const met8 = new Map();
      function reopen() {
        // Kept until the list is there: a first request lost on the way forgot which session was open.
        if (!rows) return;
        const id = resume; resume = null;
        if (id && view === "list" && (rows || []).some((r) => r.id === id)) show(id);
      }
      function show(id) {
        listScroll = scroll.scrollTop; dropDock(); resume = place = null;
        view = "session"; openId = id; limit = 8; said = met8.get(id) || null; lastSaid = ""; round++; take(id);
        if (late) { if (late.id === id) problem = late.words; late = null; }
        // Opened again after a lock, the step back to the list is there already.
        if (!history.state || !history.state.session) step({ session: true });
        draw(); if (said) toEndNow(); else scroll.scrollTop = 0; slide(1); tick(true);
      }
      // From the Home Screen icon an iPhone has its own swipe back between steps of a page, and shows a white picture for
      // the step before. So there the page takes no steps of its own, and the swipe is its own too.
      const own = (navigator.standalone || matchMedia("(display-mode: standalone)").matches) && !/Android/.test(navigator.userAgent);
      const step = (state) => { if (!own) history.pushState(state, ""); };
      function stepBack() { if (!own) history.back(); else if (!liftLast()) { back(); slide(-1); } }
      function slide(way) { if (own && !calm.matches && app.animate) app.animate([{ transform: `translateX(${way * 14}%)`, opacity: .4 }, { transform: "none", opacity: 1 }], { duration: 200, easing: "cubic-bezier(.2,.7,.2,1)" }); }
      let edge = null;
      document.addEventListener("touchstart", (e) => { const t = e.touches[0]; edge = own && e.touches.length === 1 && t.clientX < 26 && view === "session" && !overs.length ? { x: t.clientX, y: t.clientY, at: Date.now() } : null; }, { passive: true });
      document.addEventListener("touchend", (e) => {
        const t = e.changedTouches[0], a = edge; edge = null;
        if (a && t.clientX - a.x > 60 && Math.abs(t.clientY - a.y) < (t.clientX - a.x) * .7 && Date.now() - a.at < 900) stepBack();
      }, { passive: true });
      function back() {
        if (view !== "session") return;
        place = null; dropDock(); view = "list"; openId = null; said = null; lastSaid = ""; round++; draw(); scroll.scrollTop = listScroll;
      }
      window.addEventListener("popstate", () => { if (!liftLast()) back(); });

      function drawSession() {
        const r = (rows || []).find((x) => x.id === openId);
        const kids = [];
        if (!rows) kids.push(el("p", "empty", unreachable ? "" : "Loading…"));
        else if (!r) kids.push(stay("ended", "", () => el("p", "empty", "This session has ended.")));
        else {
          if (!said) kids.push(el("p", "empty", unreachable ? "" : "Loading…"));
          else {
            if (said.length >= limit && limit < 60) kids.push(stay("more", "", () => button("more", null, () => { limit = Math.min(60, limit + 16); tick(); }, "Earlier messages")));
            for (const t of said) kids.push(stay("turn " + t.id, t, () => message(t)));
          }
          if (sent && sent.id === r.id) { if (lastYou() !== sent.after) sent = null; else { const m = sent; kids.push(stay("sent", [m.text, m.after, m.n], () => message({ you: true, text: m.text, pictures: 0, shots: m.shots || [], n: m.n || 0 }))); } }
          if (said && !r.limited && (r.state === "working" || (sent && sent.id === r.id))) kids.push(stay("think", "", thinking));
          if (r.ask) {
            // Ticked answers belong to the question drawn with them.
            if (r.ask.kind === "questions" && (!quiz || quiz.id !== r.ask.id)) quizNo++;
            kids.push(stay("ask", [r.ask, quizNo], () => asking(r.ask)));
          } else if (r.question) kids.push(stay("question", r.question, () => el("div", "ask", el("div", "says", r.question))));
          if (r.limited) kids.push(stay("foot", resets(), () => el("p", "foot", resets() ? `Waits until ${resets()}, when your plan's limit resets.` : "Waits until your plan's limit resets.")));
        }
        // At work, the dial and the dots in the conversation say it.
        const s = r && (r.state !== "working" || r.limited) ? stands(r) : "";
        app.className = r ? "screen " + r.state : "screen";
        const title = r ? r.title : rows ? "Ended" : "", face = r ? r.limited ? "limited" : r.state : null;
        paint(stay("head", ["session", title, face, s], () => el("header", "session", el("div", `bar ${r ? r.state : ""}`, button("back", "Back to all sessions", stepBack, chevron()), face ? dial(face) : null,
          el("div", "who", el("h1", "", title), s ? el("div", "stands", s[0].toUpperCase() + s.slice(1)) : null), lockButton()))), kids, dockFor(r));
      }
      let quizNo = 0;
      function asking(ask) {
        if (ask.kind === "questions") return el("div", "ask", ...questions(ask));
        if (ask.kind === "plan") return el("div", "ask said", el("div", "says", "Approve this plan?"), ...blocks(ask.plan || ""));
        return el("div", "ask", el("div", "says", `Allow ${ask.tool}?`), ...ask.parts.map((p) => el("div", "part", el("div", "name", p.name.replace(/_/g, " ")), el("pre", "", p.text))),
          ask.more ? el("p", "foot", ask.more === 1 ? "One more request after this one" : `${ask.more} more requests after this one`) : null);
      }

      function paint(head, kids, below) {
        const was = scroll.scrollTop, main = stay("main", [view, openId], () => el("main"));
        fill(main, kids.filter(Boolean)); fill(scroll, [main]); fill(app, [head, scroll, below].filter(Boolean));
        if (scroll.scrollTop !== was) scroll.scrollTop = was;
        for (const [k, n] of nodes) if (n.turn !== turnNo) nodes.delete(k);
        turnNo++;
      }

      // What can be done with the open session: Allow and Deny, its own answers, a message box, or why there is nothing.
      let quiz = null;
      let dock = null, dockKey = "", draft = "", began = null, problem = "", going = null, sent = null;
      let files = [];          // what goes along: { name, blob, canvas, id, state: "going" | "there" | "failed" }
      // Half-typed words and half-ticked answers, by session: they outlive the lock, a look at another session, and
      // the phone closing the page behind the user's back. Only the user's own words are kept on the phone, for a day,
      // until they are sent.
      const kept = new Map(), box64 = "clockoffice-drafts";
      try {
        for (const [id, d] of Object.entries(JSON.parse(localStorage.getItem(box64) || "{}"))) if (typeof d.text === "string" && Date.now() - d.at < 864e5) kept.set(id, { text: d.text, at: d.at });
      } catch { /* none, or not readable */ }
      function keep(id) {
        if (!id) return;
        const ticked = quiz && (quiz.picks.some((p) => p.size) || quiz.words.some((w) => w.trim()));
        if (draft.trim() || ticked || files.length) kept.set(id, { text: draft, began, quiz: ticked ? quiz : null, files, at: Date.now() }); else kept.delete(id);
        store();
      }
      function store() {
        const out = {};
        for (const [id, d] of kept) if (d.text.trim()) out[id] = { text: d.text, at: d.at };
        try { if (Object.keys(out).length) localStorage.setItem(box64, JSON.stringify(out)); else localStorage.removeItem(box64); } catch { /* kept in the page then */ }
      }
      function take(id) { const d = kept.get(id); if (d) { draft = d.text; began = d.began || null; quiz = d.quiz || null; files = d.files || []; for (const f of files) if (f.state === "failed") put(f); } }
      // An answer waiting out its undo time, when the user goes elsewhere: they pressed it and did not take it back, so
      // it goes out now. It used to be dropped without a word.
      function leave() {
        if (!going) return null;
        const { run, timer } = going; clearTimeout(timer); going = null;
        return run();
      }
      function dropDock() {
        leave();
        keep(openId);
        dock = null; dockKey = draft = problem = ""; began = going = sent = quiz = null; files = [];
      }
      function dockFor(r) {
        if (!r) { if (going) clearTimeout(going.timer); going = null; dock = null; dockKey = ""; return null; }
        const asks = r.ask || r.options.length;
        // An answer waiting out its undo time belongs to the question it was pressed on.
        if (going && going.about !== (r.ask ? r.ask.id : r.mark)) { clearTimeout(going.timer); going = null; problem = "Not sent: this session moved on before your answer went out."; }
        const key = JSON.stringify([r.id, r.ask, asks ? r.mark : 0, r.options, r.canType, r.why, problem, going && going.label]);
        // These change while the user types: they are put in place by themselves, the box stays as it is.
        if (dock && key === dockKey) {
          for (const [cls, n] of [[".next", next(r)], [".facts", context(r)]]) { const old = dock.querySelector(cls); if (old && n) { if (old.outerHTML !== n.outerHTML) old.replaceWith(n); } else if (old) old.remove(); else if (n) dock[cls === ".next" ? "prepend" : "append"](n); }
          return dock;
        }
        const typing = dock && document.activeElement && dock.contains(document.activeElement) && document.activeElement.tagName === "TEXTAREA";
        dockKey = key;
        const bad = problem ? el("p", "problem", problem) : null, d = el("div", "dock", next(r), bad);
        if (bad) bad.setAttribute("role", "alert");
        if (going) d.append(el("div", "going", el("span", "", going.label), button("", null, () => { clearTimeout(going.timer); going = null; redock(); }, "Undo")));
        else if (r.ask && r.ask.kind === "questions") {
          if (!r.ask.whole) d.append(el("p", "why", r.why || "This can't be shown here in full. Answer it on your Mac."));
          else {
            const go = button("all", null, () => { if (complete()) act("answers", { id: r.id, ask: r.ask.id, picks: quiz.picks.map((p) => [...p]), words: quiz.words.map((w) => w.trim()) }); }, r.ask.questions.length > 1 ? "Send answers" : "Send answer");
            go.disabled = !(quiz && quiz.id === r.ask.id && complete()); d.append(go);
          }
        } else if (r.ask && r.ask.kind === "plan") {
          const no = button("", null, () => act("decide", { id: r.id, ask: r.ask.id, allow: false }), "Stop here");
          if (r.ask.whole) d.append(el("div", "two", no, button("yes", null, () => soon("Approving…", r.ask.id, () => act("decide", { id: r.id, ask: r.ask.id, allow: true })), "Approve")));
          else d.append(el("p", "why", "This can't be shown here in full, so approve it on your Mac."));
          d.append(box(r, "What should change?", (text, was) => act("feedback", { id: r.id, ask: r.ask.id, text }, text, was)));
        } else if (r.ask && !r.ask.id) {
          d.append(el("p", "why", r.why || "Allow or deny this one on your Mac."));
        } else if (r.ask) {
          const decide = (allow) => act("decide", { id: r.id, ask: r.ask.id, allow });
          const no = button("", null, () => decide(false), "Deny");
          if (r.ask.whole) d.append(el("div", "two", no, button("yes", null, () => soon("Allowing…", r.ask.id, () => decide(true)), "Allow")));
          else d.append(el("p", "why", "This can't be shown here in full, so allow it on your Mac."), el("div", "two", no));
          if (!r.ask.whole) d.lastChild.style.marginTop = "10px";
        } else {
          if (r.options.length) d.append(el("div", "picks", ...r.options.map((o, n) => button("", null, () => soon(`Answering “${o}”…`, r.mark, () => act("option", { id: r.id, mark: r.mark, n }, o)), o))));
          if (r.canType) d.append(box(r));
          else if (r.why) {
            const p = el("p", "why", r.why);
            if (r.link) { const a = el("a", "", "Open it in Claude"); a.href = r.link; a.target = "_blank"; a.rel = "noopener noreferrer"; p.append(" ", a); }
            d.append(p);
          }
        }
        const about = context(r); if (about) d.append(about);
        dock = d;
        if (typing) setTimeout(() => { const t = d.querySelector("textarea"); if (t) t.focus(); });
        return d;
      }
      // This one has what it needs and another waits: straight there. Never by itself, or a second tap would answer a
      // question the user has not read.
      function next(r) {
        if (r.state === "asking") return null;
        const n = (rows || []).filter((x) => x.state === "asking" && x.id !== r.id).sort((a, b) => a.since - b.since)[0];
        if (!n) return null;
        const b = button("next", null, () => show(n.id), el("span", "", "Next: ", n.title), el("i", "", age(n.since))); b.dataset.to = n.id; return b;
      }
      // The context and the model that has it, as the list has the plan's limits.
      function context(r) {
        const full = r.context !== undefined && r.context !== null;
        const mac = macGone(), kids = [...mac, ...(full ? fact("Context", r.context, r.model || "", false) : r.model ? [el("span", "", "Model"), el("span", "", r.model), el("span")] : [])];
        return kids.length ? el("div", mac.length ? "facts adrift" : "facts", ...kids) : null;
      }
      // A question dialog: its answers as rows to tick, and room for other words. Sent all at once.
      function questions(ask) {
        if (!quiz || quiz.id !== ask.id) quiz = { id: ask.id, picks: ask.questions.map(() => new Set()), words: ask.questions.map(() => "") };
        const mine = quiz;
        return ask.questions.map((q, i) => {
          const box = el("div", "asks", el("div", "says", q.text), q.many ? el("div", "many", "Choose one or more") : null), picks = mine.picks[i], all = [];
          const own = el("textarea");
          const show = () => { all.forEach((b, n) => b.setAttribute("aria-pressed", picks.has(n))); ready(); };
          q.options.forEach((o, n) => {
            const tick = icon("0 0 20 20", 20, "M4 10.5 8.5 15 16.5 5.5");
            const b = button("", null, () => {
              if (picks.has(n)) picks.delete(n); else { if (!q.many) { picks.clear(); mine.words[i] = own.value = ""; } picks.add(n); }
              show();
            }, el("span", "", o.name), ask.whole ? tick : null, o.text && o.text !== o.name ? el("span", "more-on", o.text) : null);
            b.disabled = !ask.whole; all.push(b); box.append(b);
          });
          if (!ask.whole) return box;       // to read only
          own.rows = 1; own.value = mine.words[i]; own.placeholder = "Something else"; own.maxLength = 2000; own.setAttribute("aria-label", `Something else: ${q.text}`);
          own.addEventListener("input", () => {
            mine.words[i] = own.value; if (!q.many && own.value.trim()) picks.clear();
            own.style.height = "auto"; own.style.height = own.scrollHeight + "px"; show();
          });
          box.append(own); all.forEach((b, n) => b.setAttribute("aria-pressed", picks.has(n)));
          return box;
        });
      }
      const complete = () => quiz && quiz.picks.every((p, i) => p.size || quiz.words[i].trim());
      function ready() { const b = dock && dock.querySelector(".all"); if (b) b.disabled = !complete(); }
      function icon(box, size, d) {
        const ns = "http://www.w3.org/2000/svg", s = document.createElementNS(ns, "svg"), p = document.createElementNS(ns, "path");
        for (const [x, v] of Object.entries({ viewBox: box, width: size, height: size, "aria-hidden": "true" })) s.setAttribute(x, v);
        for (const [x, v] of Object.entries({ d, fill: "none", stroke: "currentColor", "stroke-width": 2.2, "stroke-linecap": "round", "stroke-linejoin": "round" })) p.setAttribute(x, v);
        s.append(p); return s;
      }
      function chevron() {
        const ns = "http://www.w3.org/2000/svg", arrow = document.createElementNS(ns, "svg"), line = document.createElementNS(ns, "path");
        for (const [x, v] of Object.entries({ viewBox: "0 0 12 20", width: 11, height: 19, "aria-hidden": "true" })) arrow.setAttribute(x, v);
        for (const [x, v] of Object.entries({ d: "M10 2 2 10l8 8", fill: "none", stroke: "currentColor", "stroke-width": 2.4, "stroke-linecap": "round", "stroke-linejoin": "round" })) line.setAttribute(x, v);
        arrow.append(line); return arrow;
      }
      function redock() { if (view === "session") drawSession(); }
      // As on the Mac: a press goes out after four seconds, so a slip can be taken back.
      function soon(label, about, run) {
        problem = "";
        going = { label, about, run, timer: setTimeout(() => { going = null; redock(); run(); }, 4000) };
        redock();
      }
      // Files that go along. A picture is made smaller on the phone first; each goes to the Mac as soon as it is added.
      const picker = el("input"); picker.type = "file"; picker.multiple = true; picker.hidden = true;
      picker.accept = "image/*,.pdf,.txt,.md,.csv,.json,.rtf,.docx,.xlsx,.pptx";
      document.body.append(picker);
      let strip = null, refit = () => {};
      let pickFor = null;       // the session the picker was opened in: the page may lock while the user chooses
      picker.addEventListener("change", async () => {
        const list = [...picker.files], id = pickFor; picker.value = "";
        if (view === "session" && openId === id) return add(list);
        if (!id) return;
        // Kept with that session's draft; they go to the Mac when it is opened again (`take`).
        const had = kept.get(id) || { text: "", began: null, quiz: null, files: [] }, more = [];
        for (const given of list.slice(0, 4 - had.files.length)) { const f = await prepared(given); if (f.blob.size <= 8 * 1048576) more.push({ ...f, state: "failed" }); }
        if (openId === id) { files.push(...more); more.forEach(put); keep(id); }
        else kept.set(id, { ...had, files: [...had.files, ...more], at: Date.now() });
      });
      // A file as it goes to the Mac; a picture made smaller.
      async function prepared(given) {
        const f = { name: given.name || "picture.jpg", blob: given, canvas: null, id: null, state: "going" };
        if (given.type.startsWith("image/")) {
          try { const s = await smaller(given); f.canvas = s.canvas; f.blob = s.blob; f.name = "picture.jpg"; } catch { /* as it is, then */ }
        }
        return f;
      }
      async function smaller(blob) {
        const im = await createImageBitmap(blob), k = Math.min(1, 2000 / Math.max(im.width, im.height)), c = el("canvas");
        c.width = Math.max(1, Math.round(im.width * k)); c.height = Math.max(1, Math.round(im.height * k));
        const g = c.getContext("2d"); g.fillStyle = "#fff"; g.fillRect(0, 0, c.width, c.height); g.drawImage(im, 0, 0, c.width, c.height); im.close();
        return { canvas: c, blob: await new Promise((ok, no) => c.toBlob((b) => b ? ok(b) : no(new Error("picture")), "image/jpeg", .88)) };
      }
      async function add(list) {
        for (const given of list) {
          if (problem) tellIn("");
          if (files.length >= 4) { tellIn("Four files at a time."); break; }
          const f = { name: given.name || "picture.jpg", blob: given, canvas: null, id: null, state: "going" };
          files.push(f); drawStrip();
          Object.assign(f, await prepared(given));
          if (f.blob.size > 8 * 1048576) { files = files.filter((x) => x !== f); tellIn("That file is larger than 8 MB."); drawStrip(); continue; }
          put(f);
        }
        keep(openId);
      }
      async function put(f) {
        f.state = "going"; f.why = ""; drawStrip(); flying++;
        // Lost on the way, as after the phone was away: once more, then the user is asked.
        for (let i = 0; i < 2 && f.state === "going"; i++) {
          const stop = new AbortController(), t = setTimeout(() => stop.abort(), 65000);
          try {
            const r = await fetch("/api/upload?name=" + encodeURIComponent(f.name.slice(-120)), { method: "POST", cache: "no-store", credentials: "same-origin", signal: stop.signal,
              headers: { "X-ClockOffice": "phone", "Content-Type": "application/octet-stream" }, body: f.blob });
            const d = await r.json().catch(() => ({}));
            if (r.status === 200 && d.file) { f.id = d.file; f.state = "there"; } else { f.state = "failed"; f.why = d.problem || ""; }
          } catch { if (i) f.state = "failed"; else await pause(1000); } finally { clearTimeout(t); }
        }
        flying--; drawStrip();
      }
      function tellIn(words) { problem = words; dockKey = ""; redock(); }
      function drawStrip() {
        if (strip) strip.replaceChildren(...files.map((f) => {
          const off = button("off", `Remove ${f.canvas ? "the picture" : f.name}`, () => { files = files.filter((x) => x !== f); keep(openId); drawStrip(); }, el("i", "", icon("0 0 20 20", 12, "M4 4l12 12M16 4 4 16")));
          return el("div", "one" + (f.state === "there" ? "" : " going"), f.canvas || el("span", "paper", f.name), off,
            f.state === "failed" ? f.why ? el("span", "again", f.why) : button("again", null, () => put(f), "Try again") : null);
        }));
        refit();
      }
      const gauge = el("textarea", "gauge"); gauge.rows = 1; gauge.tabIndex = -1; gauge.setAttribute("aria-hidden", "true"); document.body.append(gauge);
      let typedAt = 0, heldAt = 0;
      function box(r, hint, out) {
        const t = el("textarea"), go = button("go", "Send", send);
        t.rows = 1; t.value = draft; t.placeholder = hint || (r.state === "asking" ? "Type a reply" : "Message"); t.maxLength = 2000; t.setAttribute("aria-label", t.placeholder);
        go.append(icon("0 0 20 20", 20, "M10 17V4M4 9.5 10 3.5l6 6"));
        const ready = () => !files.some((f) => f.state !== "there") && (t.value.trim() || (!out && files.length));
        const fit = () => {
          // The box grows over the conversation: who reads its end keeps it in sight.
          const atEnd = scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 40;
          go.disabled = !ready();
          // Measured on a twin out of sight: made small for a moment to be measured, the box itself moved everything.
          gauge.style.width = t.clientWidth + "px"; gauge.value = t.value;
          const high = gauge.scrollHeight + "px"; if (!t.clientWidth || t.style.height === high) return;
          t.style.height = high;
          if (atEnd && view === "session") toEndNow();
        };
        t.addEventListener("input", () => {
          // The question as it stood when the first letter was typed is the one this answers.
          const now = (rows || []).find((x) => x.id === openId);
          if (!draft.trim() && now) began = { mark: now.mark, asking: now.state === "asking" };
          typedAt = Date.now(); draft = t.value; fit(); keep(openId);
        });
        // Return makes a new line, as in any phone chat; the round button sends. On a keyboard with keys, ⌘Return does too.
        t.addEventListener("keydown", (e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && !e.isComposing) { e.preventDefault(); send(); } });
        function send() {
          const text = t.value.trim();
          if (!ready()) return;
          // Words brought back from before answer what the user has in front of them now.
          const now = (rows || []).find((x) => x.id === openId);
          if (!began && now) began = { mark: now.mark, asking: now.state === "asking" };
          if (!began) return;
          const was = { ...began, files }; draft = ""; began = null; files = []; t.value = ""; drawStrip(); keep(openId);
          if (out) out(text, was); else act("reply", { id: r.id, mark: was.mark, asking: was.asking, text, files: was.files.map((f) => f.id) }, text, was);
        }
        setTimeout(fit);
        if (out) return el("div", "box", t, el("div", "tools", el("span"), go));
        t.addEventListener("paste", (e) => {
          const found = [...(e.clipboardData ? e.clipboardData.files : [])];
          if (found.length) { e.preventDefault(); add(found); }
        });
        // The phone's own choice of photo, camera or file. A copied picture is pasted in the field, as words are.
        const plus = button("plus", "Add a photo or a file", () => { pickFor = openId; picker.click(); }, icon("0 0 20 20", 20, "M10 4v12M4 10h12"));
        strip = el("div", "strip"); refit = fit; drawStrip();
        return el("div", "box", strip, t, el("div", "tools", plus, go));
      }
      async function act(path, body, words, was) {
        problem = "";
        const name = ((rows || []).find((x) => x.id === body.id) || {}).title || "Session";
        const mine = path === "reply" || path === "feedback", along = was && was.files || [];
        if (mine) sent = { id: body.id, text: words, after: lastYou(), n: along.length, shots: along.map((f) => f.canvas).filter(Boolean) };
        redock(); toEndNow();
        const r = await call(path, body, 18000), fine = r && r.status === 200 && r.data.ok;
        const here = view === "session" && openId === body.id;
        // Not sent: the words come back, unless new ones are being typed. Where the question had moved on, the next try
        // is for the one on screen by then: the user has read why, and sees it.
        if (!fine && mine) {
          const again = r && r.status === 200 ? null : was;
          // What was being typed meanwhile stands below them; together they answer what is on screen when they are sent.
          const join = (now, old) => ({ text: now.text.trim() ? words + (words ? "\n\n" : "") + now.text : words, files: [...along, ...now.files.filter((f) => !along.includes(f))], began: now.text.trim() || now.files.length ? null : old });
          if (here) { const j = join({ text: draft, files }, again); draft = j.text; files = j.files; began = j.began; dockKey = ""; keep(openId); }
          else { const k = kept.get(body.id) || { text: "", files: [], quiz: null }; kept.set(body.id, { ...k, ...join(k, again), at: Date.now() }); store(); }
        }
        if (!here) {
          // The user has gone on: what did not arrive is said on the list, or in that session when it is opened.
          if (!fine) { late = { id: body.id, name, words: r && r.data.problem || (r && r.status === 401 ? "Not sent: the page had locked." : "Can't reach your Mac. Look whether it arrived before you send it again.") }; if (view === "list") draw(); }
          return;
        }
        if (r && r.status === 401) return forget("Locked again. Enter your passcode.");
        if (!fine) { sent = null; problem = r && r.data.problem || "Can't reach your Mac. Look whether it arrived before you send it again."; }
        else if (path === "answers") { quiz = null; keep(openId); }
        redock(); tick();
      }

      // The pictures of a conversation, fetched once and gone with it when the page locks or is left.
      const shown = new Map();
      function picture(turn, n) {
        const key = `${openId}/${turn}/${n}`, b = button("pic", "Show the picture larger", () => { const c = shown.get(key); if (c instanceof HTMLCanvasElement) larger(c); });
        b.dataset.key = key;
        const c = shown.get(key);
        if (c instanceof HTMLCanvasElement) { b.append(c); return b; }
        b.append(el("span", "wait", c === "none" ? "Picture (on your Mac)" : "Picture…"));
        if (!c) fetchPicture(key, `/api/picture?id=${encodeURIComponent(openId)}&turn=${encodeURIComponent(turn)}&n=${n}`);
        return b;
      }
      const pause = (ms) => new Promise((ok) => setTimeout(ok, ms));
      async function fetchPicture(key, path) {
        // Only the latest asking counts: the page may have been left and opened again meanwhile.
        const mine = {}, still = () => shown.get(key) === mine; shown.set(key, mine);
        let k = "none";
        // The first request after the phone wakes is often lost, so a lost one is asked again.
        for (let i = 0; i < 4 && still(); i++) {
          if (i) await pause(i * 1000);
          try {
            const r = await fetch(path, { cache: "no-store", credentials: "same-origin", headers: { "X-ClockOffice": "phone" } });
            if (r.status !== 200) break;
            const im = await createImageBitmap(await r.blob()), c = el("canvas");
            c.width = im.width; c.height = im.height; c.getContext("2d").drawImage(im, 0, 0); im.close(); k = c; break;
          } catch { /* asked again */ }
        }
        if (!still()) return;
        const end = scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 80;
        shown.set(key, k);
        for (const b of document.querySelectorAll(".pic")) if (b.dataset.key === key) b.replaceChildren(k === "none" ? el("span", "wait", "Picture (on your Mac)") : k);
        if (end) toEndNow();
      }
      // What lies over the page. The phone's step back closes the topmost first, not the session under it.
      const overs = [];
      function lay(node) { overs.push(node); document.body.append(node); step({ session: view === "session", over: true }); }
      const liftLast = () => { const n = overs.pop(); if (n) n.remove(); return !!n; };
      const X = "M4 4l12 12M16 4 4 16";
      const copyOf = (c) => { const k = el("canvas"); k.width = c.width; k.height = c.height; k.getContext("2d").drawImage(c, 0, 0); return k; };
      function larger(c) { gallery([{ now: c }], 0); }
      // Pictures over the whole screen: pinch or tap twice to come closer, drag to look round, swipe to the next one.
      // `all`: each with what there is of it now, and where to fetch it large.
      function gallery(all, at) {
        const box = el("div", "big"), nth = el("div", "nth"), shut = button("shut", "Close the picture", stepBack, icon("0 0 20 20", 20, X));
        box.setAttribute("role", "dialog"); box.setAttribute("aria-label", "Picture");
        let c = null, n = at, k = 1, fit = 1, x = 0, y = 0;
        const put = () => {
          const W = box.clientWidth, H = box.clientHeight, w = c.width * k, h = c.height * k;
          x = w <= W ? (W - w) / 2 : Math.min(0, Math.max(W - w, x)); y = h <= H ? (H - h) / 2 : Math.min(0, Math.max(H - h, y));
          c.style.transform = `translate(${x}px,${y}px) scale(${k})`;
        };
        const near = (to, px, py) => { to = Math.min(Math.max(to, fit), Math.max(fit * 8, 2)); x = px - (px - x) * to / k; y = py - (py - y) * to / k; k = to; put(); };
        const set = (next) => {
          const was = c && c.width * k, keep = c && k > fit * 1.02;
          const old = c; c = copyOf(next); if (old) old.replaceWith(c); else box.prepend(c);
          fit = Math.min(box.clientWidth / c.width, box.clientHeight / c.height); k = keep ? was / c.width : fit; put();
        };
        async function go(to) {
          n = to; const p = all[n], mine = n; if (c) { c.remove(); c = null; }
          nth.textContent = all.length > 1 ? `${n + 1} of ${all.length}` : "";
          const now = p.now || shown.get(p.small); if (now instanceof HTMLCanvasElement) set(now);
          if (!p.big) return;
          const full = await fetchCanvas(p.big);
          if (n !== mine || !box.isConnected) return;
          if (full) set(full); else if (!c) nth.textContent = "This picture can't be shown.";
        }
        let a = null, tap = 0, moved = false;
        const spot = (t) => t.length > 1 ? { x: (t[0].clientX + t[1].clientX) / 2, y: (t[0].clientY + t[1].clientY) / 2, d: Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY) } : { x: t[0].clientX, y: t[0].clientY, d: 0 };
        box.addEventListener("touchstart", (e) => { if (!a) moved = false; a = { ...spot(e.touches), sx: a ? a.sx : e.touches[0].clientX, many: e.touches.length > 1 || !!(a && a.many) }; }, { passive: true });
        box.addEventListener("touchmove", (e) => {
          e.preventDefault(); if (!a || !c) return;
          const b = spot(e.touches); if (Math.hypot(b.x - a.x, b.y - a.y) > 6 || b.d) moved = true;
          if (!moved) return;
          if (k > fit * 1.02 || b.d) { x += b.x - a.x; y += b.y - a.y; if (a.d && b.d) near(k * b.d / a.d, b.x, b.y); else put(); a = { ...a, ...b }; }
        }, { passive: false });
        box.addEventListener("touchend", (e) => {
          if (e.touches.length) { a = { ...a, ...spot(e.touches) }; return; }
          const t = e.changedTouches[0], by = a ? t.clientX - a.sx : 0, many = a && a.many; a = null;
          if (!moved && !many && c) { if (Date.now() - tap < 320) { near(k > fit * 1.02 ? fit : Math.max(fit * 2.5, 1 / devicePixelRatio), t.clientX, t.clientY); tap = 0; } else tap = Date.now(); }
          else if (!many && k <= fit * 1.02 && Math.abs(by) > 60) { const to = n + (by < 0 ? 1 : -1); if (all[to]) go(to); }
        });
        box.addEventListener("touchcancel", () => { a = null; });
        box.append(nth, shut); lay(box); go(at);
      }
      async function fetchCanvas(path) {
        for (let i = 0; i < 3; i++) {
          if (i) await pause(i * 1000);
          if (view !== "session" || document.hidden) return null;
          const stop = new AbortController(), t = setTimeout(() => stop.abort(), 20000);
          try {
            const r = await fetch(path, { cache: "no-store", credentials: "same-origin", signal: stop.signal, headers: { "X-ClockOffice": "phone" } });
            if (r.status !== 200) return null;
            const im = await createImageBitmap(await r.blob()), c = el("canvas");
            c.width = im.width; c.height = im.height; c.getContext("2d").drawImage(im, 0, 0); im.close(); return c;
          } catch { /* asked again */ } finally { clearTimeout(t); }
        }
        return null;
      }
      // Claude's pictures as a strip. Each is fetched when it comes into sight, three at a time: a long conversation has
      // a hundred of them.
      const waiting = []; let fetching = 0;
      const sight = new IntersectionObserver((all) => { for (const e of all) if (e.isIntersecting) { sight.unobserve(e.target); waiting.push(e.target); } pull(); }, { rootMargin: "200px" });
      async function pull() {
        while (fetching < 3 && waiting.length) {
          const b = waiting.shift(), k = b.dataset.look; if (!b.isConnected || shown.get(k)) continue;
          fetching++; const mine = {}; shown.set(k, mine);
          fetchCanvas("/api/picture?k=" + k).then((c) => {
            fetching--; if (shown.get(k) === mine) { if (c) shown.set(k, c); else { shown.delete(k); setTimeout(() => { if (b.isConnected && !b.firstChild) sight.observe(b); }, 5000); } }
            if (c) for (const o of document.querySelectorAll(".look")) if (o.dataset.look === k && !o.firstChild) o.append(copyOf(c));
            pull();
          });
        }
      }
      function lookStrip(looks, id) {
        const all = looks.map((l) => ({ small: l.k, big: `/api/picture?k=${l.k}&big=1` })), box = el("div", looks.length === 1 ? "looks one" : "looks");
        box.dataset.strip = id;
        looks.forEach((l, n) => {
          const b = button("look", `Picture ${n + 1} of ${looks.length}, show it larger`, () => gallery(all, n)), c = shown.get(l.k);
          b.dataset.look = l.k; b.style.aspectRatio = String(Math.min(2.4, Math.max(.45, l.w / l.h)));
          if (c instanceof HTMLCanvasElement) b.append(copyOf(c)); else sight.observe(b);
          box.append(b);
        });
        return box;
      }
      function clearPictures() { met8.clear(); nodes.clear(); scroll.replaceChildren(); shown.clear(); waiting.length = 0; while (liftLast()) { /* all of them */ } }

      const lastYou = () => { const y = (said || []).filter((t) => t.you).pop(); return y ? y.id : ""; };

      // The conversation is drawn anew with every word that comes in: the wave goes on where it was, by the clock.
      function thinking() {
        const box = el("div", "think", el("i"), el("i"), el("i"));
        box.setAttribute("role", "img"); box.setAttribute("aria-label", "Claude is working");
        [...box.children].forEach((d, i) => { d.style.animationDelay = `${-((Date.now() % 1200) + (3 - i) * 216) % 1200}ms`; });
        return box;
      }
      function message(t) {
        const box = el("div", t.you ? "said you" : "said");
        if (t.shots) { for (const c of t.shots) { const k = el("canvas"); k.width = c.width; k.height = c.height; k.getContext("2d").drawImage(c, 0, 0); box.append(el("span", "pic", k)); } if (t.n > t.shots.length) box.append(el("p", "pics", t.n - t.shots.length === 1 ? "1 file" : `${t.n - t.shots.length} files`)); }
        else for (let n = 0; n < t.pictures; n++) box.append(picture(t.id, n));
        if (t.you) { const p = el("p"); p.style.whiteSpace = "pre-wrap"; p.append(...linked(t.text)); if (t.text) box.append(p); }
        else {
          speaking = t.pages ? t.id : null;
          box.append(...blocks(t.text));
          speaking = null;
          if (t.looks) box.append(lookStrip(t.looks, t.id));
          if (t.pages && t.pages.length) box.append(el("div", "pages", ...t.pages.map((name, n) => button("", null, () => openPage(t.id, { n }), "Open ", name))));
        }
        return box;
      }

      // Just enough Markdown to read a message. Everything becomes a text node or an element made here.
      // A web address as a link. One that names the Mac itself ("127.0.0.1") opens nothing on a phone: in a message the
      // Mac passes that page on, at an address of its own; anywhere else it says so instead.
      let speaking = null, opening = false;
      async function openPage(turn, what) {
        if (opening) return;
        opening = true; if (problem) tellIn("");
        const r = await call("open", { id: openId, turn, ...what }, 12000); opening = false;
        if (r && r.status === 401) return forget("Locked again. Enter your passcode.");
        const to = r && r.data.url;
        // Only ever this same Mac.
        if (to && new URL(to).hostname === location.hostname) {
          // Where the phone starts this page anew on the way back, it goes on in the same conversation.
          try { localStorage.setItem(wasOpen, JSON.stringify({ id: openId, at: Date.now() })); } catch { /* the list, then */ }
          // The page opened gets no hold on this one: it could put a page of its own here, asking for the passcode.
          const w = window.open("", "_blank");
          if (w) { w.opener = null; w.location.href = to; } else location.href = to;
        } else tellIn(r && r.data.problem || "Can't reach your Mac.");
      }
      const onMac = (h) => /^(localhost|.*\.localhost|127(\.\d+){3}|0\.0\.0\.0|\[::1?\])$/.test(h);
      function link(url, label) {
        let u; try { u = new URL(url); } catch { return [label || url]; }
        if (onMac(u.hostname)) {
          if (!speaking || u.protocol !== "http:") return [label || url, el("span", "mac", " (opens on your Mac only)")];
          const turn = speaking; return [button("here", null, () => openPage(turn, { url }), label || url)];
        }
        const a = el("a", "", label || url); a.href = u.href; a.target = "_blank"; a.rel = "noopener noreferrer";
        // A label that reads as one address and leads to another, or a name put before the real one, says where it goes.
        const lies = (label && /[a-z0-9-]\.[a-z]{2,}/i.test(label) && !label.toLowerCase().includes(u.hostname)) || u.username;
        return lies ? [a, ` (${u.hostname})`] : [a];
      }
      // Where a plain address ends: not with the full stop, comma or bracket that belongs to the sentence round it.
      function ends(url) {
        for (;;) {
          const c = url[url.length - 1];
          if (/[.,;:!?'"*_~…’”]/.test(c)) url = url.slice(0, -1);
          else if (c === ")" && url.split(")").length > url.split("(").length) url = url.slice(0, -1);
          else if (c === "]" && url.split("]").length > url.split("[").length) url = url.slice(0, -1);
          else return url;
        }
      }
      const plainUrl = "https?:\\/\\/[^\\s<>\"`]{1,2000}";
      function linked(text) {
        const out = [], re = new RegExp(plainUrl, "gi"); let at = 0, m;
        while ((m = re.exec(text))) {
          const url = ends(m[0]);
          if (url.length < 10) continue;
          if (m.index > at) out.push(text.slice(at, m.index));
          out.push(...link(url)); at = re.lastIndex = m.index + url.length;
        }
        if (at < text.length) out.push(text.slice(at));
        return out;
      }
      function inline(text) {
        const out = [], re = /`([^`\n]{1,2000})`|\*\*([^*\n]{1,2000})\*\*|\[([^\[\]\n]{1,500})\]\((https?:\/\/[^\s()]{1,2000})\)/g;
        let at = 0, m;
        while ((m = re.exec(text))) {
          if (m.index > at) out.push(...linked(text.slice(at, m.index)));
          if (m[1] !== undefined) out.push(el("code", "", ...(/^https?:\/\/\S+$/i.test(m[1]) ? link(m[1]) : [m[1]])));
          else if (m[2] !== undefined) out.push(el("strong", "", ...linked(m[2].replace(/`/g, ""))));
          else out.push(...link(m[4], m[3]));
          at = re.lastIndex;
        }
        if (at < text.length) out.push(...linked(text.slice(at)));
        return out;
      }
      function blocks(text) {
        const out = []; let para = [], list = null, fence = null;
        const flush = () => { if (para.length) { const p = el("p"); para.forEach((l, i) => { if (i) p.append(el("br")); p.append(...inline(l)); }); out.push(p); para = []; } list = null; };
        for (const l of text.split("\n")) {
          if (fence) { if (/^\s*(```|~~~)\s*$/.test(l)) { out.push(el("pre", "", el("code", "", fence.join("\n")))); fence = null; } else fence.push(l); continue; }
          if (/^\s*(```|~~~)/.test(l)) { flush(); fence = []; continue; }
          const h = /^#{1,6}\s+(.*)/.exec(l), b = /^\s*[-*•]\s+(.*)/.exec(l), n = /^\s*(\d+)[.)]\s+(.*)/.exec(l), deep = Math.min(3, Math.floor(/^\s*/.exec(l)[0].replace(/\t/g, "  ").length / 2));
          if (h) { flush(); out.push(el("h3", "", ...inline(h[1]))); }
          else if (b || n) {
            const tag = b ? "UL" : "OL";
            if (!list || list.tagName !== tag) { flush(); list = el(tag.toLowerCase()); if (n) list.start = Number(n[1]); out.push(list); }
            const li = el("li", "", ...inline(b ? b[1] : n[2]));
            if (deep) li.style.marginLeft = `${deep * 18}px`;
            list.append(li);
          } else if (!l.trim()) flush();
          else { if (list) flush(); para.push(l); }
        }
        if (fence) out.push(el("pre", "", el("code", "", fence.join("\n"))));
        flush();
        return out;
      }

      // One look at the Mac. What comes back for a screen that was left meanwhile is thrown away.
      async function tick(toEnd) {
        if (view === "door" || document.hidden) return;
        const mine = ++round, id = openId, wanted = limit;
        let [list, plan] = await Promise.all([call("sessions"), call("usage")]);
        if (mine !== round) return;
        if (list && list.status === 200 && !Array.isArray(list.data)) list = null;
        if (list && list.status !== 200) return forget("Locked again. Enter your passcode.");
        let words = null;
        if (list && id) {
          words = await call(`conversation?id=${encodeURIComponent(id)}&limit=${wanted}`);
          if (mine !== round) return;
          if (words && words.status === 401) return forget("Locked again. Enter your passcode.");
        }
        if (words && words.status === 200 && !Array.isArray(words.data)) words = null;
        const use = plan && plan.status === 200 ? JSON.stringify({ ...plan.data, at: Math.floor((plan.data.at || 0) / 300) }) : lastUsage;
        const gone = !list || (id && !words), a = list ? JSON.stringify(list.data) : lastSessions;
        const b = words && words.status === 200 ? JSON.stringify(words.data) : lastSaid;
        if (a === lastSessions && b === lastSaid && gone === unreachable && use === lastUsage && !toEnd && !place && !resume) return;
        // While the user types, the conversation above stands still; what came in is shown at the first pause. A question
        // is not kept back.
        const then = (rows || []).find((x) => x.id === id), now = list && id && list.data.find((x) => x.id === id);
        if (!toEnd && then && now && said && gone === unreachable && Date.now() - typedAt < 1800 && then.state === now.state && JSON.stringify(then.ask) === JSON.stringify(now.ask)) {
          heldAt = heldAt || Date.now(); if (Date.now() - heldAt < 15000) return;
        }
        heldAt = 0;
        const again = unreachable && !gone;
        const fromEnd = scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight;
        const earlier = said && words && words.status === 200 && said.length && words.data.length > said.length && words.data[0].id !== said[0].id;
        adrift(gone); lastSessions = a; lastSaid = b;
        if (plan && plan.status === 200) { usage = plan.data; lastUsage = use; }
        if (list) rows = list.data;
        if (words && words.status === 200) { said = words.data; met8.set(id, said.slice(-8)); if (met8.size > 12) met8.delete(met8.keys().next().value); }
        draw();
        if (view === "session" && (toEnd || (fromEnd < 80 && !touching))) toEndNow();
        else if (earlier) scroll.scrollTop = scroll.scrollHeight - scroll.clientHeight - fromEnd;
        // Back from another app: where the user was reading, once there is something to read.
        if (place && rows && (view === "list" || said)) {
          if (place.id === openId) { if (view === "session" && place.atEnd) toEndNow(); else scroll.scrollTop = place.top; }
          place = null;
        }
        if (resume && view === "list") reopen();
        // It was away: perhaps for an update.
        if (again) look();
      }

      let touching = false;
      for (const [n, v] of [["touchstart", true], ["touchend", false], ["touchcancel", false]]) document.addEventListener(n, (e) => { touching = v || e.touches.length > 0; }, { passive: true });

      const glass = window.visualViewport;
      // Opened from the home screen, the whole page shrinks with the keyboard: its full height is remembered, per way up.
      let tall = 0, wide = 0, seen = "";
      function fitGlass() {
        if (glass.scale > 1.01) return;
        if (window.innerWidth !== wide) { wide = window.innerWidth; tall = 0; }
        tall = Math.max(tall, window.innerHeight, glass.height);
        const keys = tall - glass.height > 120, high = Math.round(glass.height), top = Math.round(glass.offsetTop), now = `${high} ${top} ${keys}`;
        // The phone tells this with every letter; only a real change moves anything.
        if (now !== seen) {
          const atEnd = scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 80; seen = now;
          document.documentElement.style.setProperty("--high", high + "px");
          document.documentElement.style.setProperty("--top", top + "px");
          document.body.classList.toggle("typing", keys);
          if (atEnd && view === "session") toEndNow();
        }
        if (!keys && window.scrollY) window.scrollTo(0, 0);
      }
      if (glass) { glass.addEventListener("resize", fitGlass); glass.addEventListener("scroll", fitGlass); fitGlass(); }

      // Not `performance.now()` alone: some phones stop it while the page sleeps, so the Mac is asked on return.
      setInterval(() => {
        if (view === "door") return;
        // With the Mac gone there is nobody to take a passcode: the stopped clock, then.
        if (performance.now() >= until) return unreachable ? away() : forget("Locked again after 5 minutes.");
        const t = document.querySelector(".left"); if (t) t.textContent = timeLeft();
      }, 500);
      setInterval(() => { if (!flying) { if (lost && !document.hidden) look(); else tick(); } }, 4000);
      addEventListener("online", () => { if (lost) { lost = false; away(); look(); } });
      addEventListener("offline", () => { if (lost) { lost = false; away(); } });

      // After an update of ClockOffice an open page was still the old one, until it was closed and opened by hand. It
      // comes in anew by itself, once for each version, when nothing typed could be lost.
      async function newer(page) {
        const mine = (document.querySelector("meta[name=page]") || {}).content;
        if (!page || !mine || page === mine || draft.trim() || files.length || code) return false;
        try {
          if (sessionStorage.getItem("clockoffice-page") === page) return false;
          sessionStorage.setItem("clockoffice-page", page);
          if (view === "session") localStorage.setItem(wasOpen, JSON.stringify({ id: openId, at: Date.now() }));
          if ("caches" in window) await caches.delete("clockoffice-page");
        } catch { return false; }
        location.reload(); return true;
      }
      let looks = 0;            // only the latest look counts: an old one that timed out locked a page that worked again
      async function look() {
        const mine = ++looks;
        if (lost) asks();
        // The first request after the phone wakes is often lost: a short wait, then once more.
        const slow = setTimeout(() => { const p = document.querySelector(".door:not(.lost) > p"); if (mine === looks && view === "door" && !code && !busy && p && !p.dataset.said) p.textContent = "Connecting to your Mac…"; }, 900);
        const r = await call("state", undefined, 2500) || (mine === looks && !lost ? await call("state", undefined, 4000) : null);
        clearTimeout(slow);
        if (mine !== looks || document.hidden) return;
        if (r && r.status === 200 && view === "door" && !busy && (lost || length !== r.data.digits || /^Connecting/.test((document.querySelector(".door > p") || {}).textContent))) { length = r.data.digits; if (!code && !r.data.blocked && !r.data.unlocked) door(); }
        if (busy || (r && r.status === 200 && await newer(r.data.page))) return;
        if (r && r.status === 200 && r.data.unlocked) {
          until = performance.now() + r.data.left * 1000;
          if (view === "door") { view = "list"; lost = false; press = null; }
          if (view === "list") draw();
          await tick(view === "session" && !place);
          if (bell === "none") bellState();
        } else if (r && r.status === 403) forget("This phone isn't signed in to your own Tailscale account.");
        else if (r) { if (view !== "door" || r.data.blocked) forget(); if (r.data.blocked) door(null, true); }
        else if (view !== "door" || !code) away();
      }
      // Covered and emptied while away, so the picture the phone keeps of open apps shows nothing.
      document.addEventListener("visibilitychange", async () => {
        if (document.hidden) {
          document.body.classList.add("covered"); round++; looks++;
          if (listening) { listening.abort(); listening = null; }
          // Nothing of a session stays in the page meanwhile; a half-typed reply does. An answer pressed just now goes out.
          if (view !== "door") {
            if (!place && (view === "list" ? rows : said)) place = { id: openId, top: scroll.scrollTop, atEnd: scroll.scrollHeight - scroll.scrollTop - scroll.clientHeight < 80 };
            leave(); rows = said = null; lastSessions = lastSaid = ""; app.replaceChildren(); clearPictures(); dock = null; dockKey = ""; }
          return;
        }
        shownAgain();
      });
      // Uncovered at once, with the page's own frame on it: the cover used to wait for the Mac, a white screen for as long
      // as that took, and for good when an answer came back broken.
      function shownAgain() {
        try { if (view !== "door") draw(); } finally { document.body.classList.remove("covered"); }
        look(); listen();
      }
      window.addEventListener("pagehide", () => document.body.classList.add("covered"));
      window.addEventListener("pageshow", (e) => { if (document.hidden) return; if (e.persisted) shownAgain(); else document.body.classList.remove("covered"); });

      try { const w = JSON.parse(localStorage.getItem(wasOpen) || "null"); localStorage.removeItem(wasOpen); if (w && Date.now() - w.at < 6e5) resume = w.id; } catch { /* the list, then */ }
      door(); look(); listen();
    })();
    """#
}
