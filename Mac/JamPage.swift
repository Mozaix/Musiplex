// Generated from Client/jam.html (the Listen Together guest page). Edit that file, then copy it here.
enum JamPage {
    static let html = #"""
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Listen Together · Musiplex</title>
<style>
:root{--bg:#0d0d10;--raised:#1b1b21;--line:#2a2a31;--dim:#9a9aa3;--grad:linear-gradient(135deg,#a48bff,#ff6ea3)}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:#fff;font:16px -apple-system,system-ui,Segoe UI,Roboto,sans-serif;padding:20px 16px calc(20px + env(safe-area-inset-bottom))}
h1{font-size:22px;margin:0 0 4px}.dim{color:var(--dim)}.card{background:var(--raised);border-radius:16px;padding:14px;margin:14px 0}
.now{display:flex;gap:12px;align-items:center}img.art{width:64px;height:64px;border-radius:8px;background:var(--line);object-fit:cover;flex:none;display:block}
.t{min-width:0;flex:1}.t b,.t span{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.bar{height:4px;border-radius:2px;background:var(--line);margin:12px 0 4px;overflow:hidden}.bar i{display:block;height:100%;width:0;background:var(--grad)}
.times{display:flex;justify-content:space-between;font-size:12px}
.ctl{display:flex;justify-content:center;gap:28px;margin-top:6px}.ctl button{background:none;color:#fff;padding:6px;width:48px;height:48px;display:grid;place-items:center}
.ctl button.big{background:#fff;color:#000;border-radius:50%}.ctl svg{width:24px;height:24px;fill:currentColor}
input{width:100%;padding:12px 14px;border-radius:12px;border:0;background:var(--raised);color:#fff;font-size:16px;outline:none;margin-bottom:6px}
.tabs{display:flex;gap:8px;margin:0 0 12px}.tabs button{background:var(--raised);color:var(--dim)}.tabs button.on{background:#fff;color:#000}
.row{display:flex;gap:12px;align-items:center;padding:7px 0}.row img.art{width:44px;height:44px}
button{border:0;border-radius:999px;padding:8px 14px;font-weight:600;font-size:14px;background:var(--grad);color:#000;cursor:pointer;flex:none}
button.soft{background:var(--line);color:#fff}button.done{background:var(--line);color:var(--dim)}
.row.go{cursor:pointer}.head{display:flex;align-items:center;gap:12px;margin-bottom:10px}.back{background:none;color:var(--dim);padding:4px 0}
.next{font-size:14px;margin:8px 0 0}.msg{text-align:center;padding:40px 0}
.listen{display:block;width:100%;margin-top:12px;padding:11px}.listen.on{background:var(--line);color:#fff}
.ear{font-size:13px;text-align:center;margin-top:8px}.ear:empty{display:none}
#join{position:fixed;inset:0;z-index:5;background:rgba(0,0,0,.72);display:flex;align-items:flex-end;justify-content:center}#join[hidden]{display:none}
#join>div{width:100%;max-width:520px;background:var(--raised);border-radius:22px 22px 0 0;padding:24px 20px calc(24px + env(safe-area-inset-bottom));text-align:center}
#join button{display:block;width:100%;padding:15px;font-size:17px;margin-top:12px}#join p{margin:6px 0 10px}
</style></head><body>
<h1>Listen Together</h1><div class="dim" id="host">Join what's playing.</div>
<div class="card">
  <div class="now"><img class="art" id="art" alt="" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" onerror="this.src='data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'"><div class="t"><b id="title">—</b><span class="dim" id="artist"></span></div></div>
  <div class="bar"><i id="bar"></i></div><div class="times dim"><span id="pos">0:00</span><span id="dur"></span></div>
  <div class="ctl">
    <button data-a="prev" aria-label="Previous"><svg viewBox="0 0 24 24"><path d="M6 5h2v14H6zM20 5v14L9 12z"/></svg></button>
    <button data-a="toggle" class="big" aria-label="Play or pause" id="tog"></button>
    <button data-a="next" aria-label="Next"><svg viewBox="0 0 24 24"><path d="M16 5h2v14h-2zM4 5v14l11-7z"/></svg></button>
  </div>
  <div id="next"></div>
  <button class="listen" id="listen" hidden>Listen on this phone</button>
  <div class="dim ear" id="earsay"></div>
  <audio id="ear" preload="auto" playsinline></audio>
</div>
<div id="join" hidden><div><h1>Listen along?</h1><p class="dim" id="joinsay">Hear the same song on this phone, at the same time.</p>
  <button id="joinyes">Listen on this phone</button><button id="joinno" class="soft">Just pick songs</button></div></div>
<div class="tabs"><button data-tab="songs" class="on">Songs</button><button data-tab="albums">Albums</button><button data-tab="playlists">Playlists</button></div>
<div id="view"></div>
<script>
const code = new URLSearchParams(location.search).get("c") || "";
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const api = (p, opt) => fetch(`/jam/${p}${p.includes("?") ? "&" : "?"}c=${encodeURIComponent(code)}`, { cache: "no-store", ...opt }).then(r => { if (!r.ok) throw r.status; return r.json(); });
const artURL = id => `/jam/art/${encodeURIComponent(id)}?c=${encodeURIComponent(code)}`;
const BLANK = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7";
const img = id => `<img class="art" loading="lazy" alt="" src="${id ? artURL(id) : BLANK}" onerror="this.onerror=null;this.src=BLANK">`;
const time = s => { s = Math.max(0, Math.floor(s || 0)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };
const PLAY = `<svg viewBox="0 0 24 24"><path d="M7 4v16l13-8z"/></svg>`, PAUSE = `<svg viewBox="0 0 24 24"><path d="M6 4h4v16H6zM14 4h4v16h-4z"/></svg>`;
let over = false;
function ended() { over = true; document.body.innerHTML = `<div class="msg"><h1>This session has ended</h1><p class="dim">Ask for a new link to join again.</p></div>`; }
const fail = e => { if (e === 403) ended(); };

// ---- what's playing: checked every 2 seconds while this page is open, and at once when you come back to it
let now = null, lastID = "";
async function state() {
  if (over) return;
  try {
    const s = await api("state");
    now = { ...s, skew: (s.clock || Date.now() / 1000) - Date.now() / 1000 };
    $("host").textContent = `Playing on ${s.name}. Pause, skip, or pick something.`;
    $("title").textContent = s.now ? s.now.title : "Nothing playing";
    $("artist").textContent = s.now ? s.now.artist : "";
    const id = s.now ? s.now.id : "";
    if (id !== lastID) { lastID = id; $("art").src = id ? artURL(id) : BLANK; }
    $("tog").innerHTML = s.playing ? PAUSE : PLAY;
    $("dur").textContent = s.now && s.now.duration ? time(s.now.duration) : "";
    $("next").innerHTML = (s.next || []).length ? `<div class="dim next">Up next: ${s.next.slice(0, 3).map(n => esc(n.title)).join(" · ")}</div>` : "";
    $("listen").hidden = !s.audio;          // only servers that can send the songs (3.3.9 and later)
    if (s.audio && !asked) { asked = true; $("join").hidden = false; }      // a browser only plays sound after a tap
    tick(); follow();
  } catch (e) { fail(e); }
}
// Where the host is in the song right now.
function hostAt() {
  if (!now || !now.now) return 0;
  let p = now.position || 0;
  if (now.playing && now.stamp) p += (Date.now() / 1000 + now.skew - now.stamp) * (now.rate || 1);
  return now.now.duration ? Math.min(p, now.now.duration) : p;
}
function tick() {
  if (!now || !now.now) { $("bar").style.width = "0"; $("pos").textContent = "0:00"; return; }
  const dur = now.now.duration || 0, p = hostAt();
  $("pos").textContent = time(p);
  $("bar").style.width = dur ? `${(100 * p / dur).toFixed(2)}%` : "0";
}
let poll;
function live() {
  clearInterval(poll);
  if (over || (document.hidden && !listening)) return;   // while you listen it keeps up with the screen off
  state(); poll = setInterval(state, 2000);
}

// ---- Listen on this phone (3.3.9): the same song, in step with the host, also with the screen off.
// It catches up by playing slightly faster, and jumps only when it's far off, less and less often (4.1):
// every jump loads the song again, so on a slow connection jumping all the time meant no sound at all.
const ear = $("ear");
let listening = false, asked = false;
let lead = 0.3, jumps = 0, jumpAt = 0, jumping = 0, bumpy = 0, wasID = "", hostWas = null, passed = "", passedAt = 0, tries = 0, ready = null;
const secs = () => performance.now() / 1000;
const fileURL = id => `/jam/file/${encodeURIComponent(id)}?c=${encodeURIComponent(code)}`;
const say = t => { if ($("earsay").textContent !== t) $("earsay").textContent = t; };
// Seconds of the song already here, past where it's playing.
function ahead() {
  const b = ear.buffered, t = ear.currentTime;
  for (let i = 0; i < b.length; i++) if (b.start(i) <= t + 0.5 && b.end(i) > t) return b.end(i) - t;
  return 0;
}
function jump() {
  const dur = (now && now.now && now.now.duration) || 0, to = hostAt() + (now.playing ? lead : 0);
  jumpAt = jumping = secs();
  try { ear.currentTime = dur ? Math.min(to, Math.max(0, dur - 0.5)) : to; } catch {}
}
function load(id, fromStart) {
  wasID = ear.dataset.id = id; jumps = 0; jumpAt = secs(); jumping = 0; bumpy = secs(); ear.playbackRate = 1;
  ear.src = ready && ready.id === id ? ready.url : fileURL(id);
  if (!fromStart) ear.addEventListener("loadedmetadata", () => { if (ear.dataset.id === id && hostAt() > 1) jump(); }, { once: true });
}
const start = () => ear.play().catch(e => { if (e && e.name === "NotAllowedError") { setListening(false); say("Tap Listen on this phone once more to start the sound."); } });
function follow() {
  if (!now) return;
  // The host moved to another place in the song (not just time passing): jump there now.
  const at = hostAt(), t = secs();
  const moved = hostWas && hostWas.id === (now.now || {}).id && Math.abs(at - hostWas.at - (hostWas.playing ? (t - hostWas.t) * (now.rate || 1) : 0)) > 3;
  hostWas = now.now ? { id: now.now.id, at, t, playing: now.playing } : null;
  if (!listening) return;
  const id = now.now && now.now.id;
  if (!id) { ear.pause(); say("Nothing is playing yet. It starts here when the host plays something."); return; }
  // This phone finished the song a moment before the host: don't go back to its last seconds.
  if (id === passed && t - passedAt < 10) return;
  passed = "";
  if (ear.dataset.id !== id) load(id);
  if ("mediaSession" in navigator) {
    navigator.mediaSession.metadata = new MediaMetadata({ title: now.now.title, artist: now.now.artist, album: `Listening with ${now.name}`,
      artwork: [{ src: new URL(artURL(id), location.href).href, sizes: "512x512", type: "image/jpeg" }] });
    navigator.mediaSession.playbackState = now.playing ? "playing" : "paused";
  }
  if (!now.playing) { if (!ear.paused) ear.pause(); say("The host paused. It goes on here when they play."); return; }
  if (moved) { jumps = 0; if (ear.readyState >= 1) jump(); }
  if (ear.paused) { if (ear.readyState >= 1 && Math.abs(at - ear.currentTime) > 3 && !moved) jump(); start(); }
  if (ear.seeking || ear.readyState < 3) { say("Loading the song…"); if (t - bumpy > 25) { bumpy = t; load(id); start(); } return; }
  const base = now.rate || 1, behind = at - ear.currentTime, size = Math.abs(behind);
  let rate = base;
  if (size > 4 && t - jumpAt > Math.min(120, 8 * 2 ** jumps)) { jumps++; jump(); }
  else if (size > 0.35) { if (behind < 0) rate = base * 0.95; else if (ahead() > 5) rate = base * (size > 2 ? 1.08 : 1.04); }
  if (Math.abs(ear.playbackRate - rate) > 0.001) ear.playbackRate = rate;
  say(size > 4 ? `Playing here, ${Math.round(size)} seconds ${behind > 0 ? "behind" : "ahead of"} the host. It evens out at the next song.` : "Playing here, with the host. You can lock your phone.");
  fetchNext();
}
// The next song, loaded while this one plays, so it starts at once (also with the screen off).
async function fetchNext() {
  const n = ((now && now.next) || [])[0], dur = ear.duration || 0;
  if (!n || (ready && ready.id === n.id) || !(ahead() > 30 || (dur && ear.currentTime + ahead() > dur - 1))) return;
  if (ready && ready.url) URL.revokeObjectURL(ready.url);
  const mine = ready = { id: n.id, url: fileURL(n.id) };
  try {
    const r = await fetch(mine.url);
    if (!r.ok || +(r.headers.get("Content-Length") || 0) > 40e6) { r.body && r.body.cancel(); return; }
    const url = URL.createObjectURL(await r.blob());
    if (ready === mine) mine.url = url; else URL.revokeObjectURL(url);
  } catch { if (ready === mine) ready = null; }
}
ear.addEventListener("playing", () => {
  tries = 0;
  if (jumping) { lead = Math.min(4, Math.max(0.1, lead * 0.4 + (secs() - jumping) * 0.6)); jumping = 0; }   // how long a jump takes here
});
for (const e of ["waiting", "stalled", "seeking"]) ear.addEventListener(e, () => { bumpy = secs(); });
// The phone stopped it. If the song just ran out of loaded sound, go on; if someone stopped it (headphones
// unplugged, a call), stay quiet until they tap.
ear.addEventListener("pause", () => {
  if (!listening || !now || !now.playing || ear.ended || ear.seeking) return;
  if (secs() - bumpy < 6 || ahead() < 3) { bumpy = secs(); setTimeout(() => { if (listening && ear.paused && now && now.playing) start(); }, 400); }
  else setListening(false);
});
ear.addEventListener("error", () => {
  if (!listening || !ear.error) return;
  const id = ear.dataset.id;
  if (tries++ < 2) { ready = null; setTimeout(() => { if (listening && ear.dataset.id === id) { load(id); start(); } }, 1500); return; }
  say(ear.error.code === 2 ? "The connection dropped. It tries again with the next song." : "This phone can't play this song's format. It goes on with the next one.");
});
// A song ended: go straight to the next one (the page may be asleep until the next check).
ear.addEventListener("ended", () => {
  const n = now && (now.next || [])[0];
  if (listening && n && n.id) { passed = ear.dataset.id; passedAt = secs(); load(n.id, true); start(); }
  setTimeout(state, 300);
});
function setListening(on) {
  listening = on; tries = 0; passed = "";
  $("join").hidden = true;
  $("listen").textContent = on ? "Stop listening here" : "Listen on this phone";
  $("listen").classList.toggle("on", on);
  say(on ? "Loading the song…" : "");
  if (on) {
    const id = now && now.now && now.now.id;
    if (id) { if (ear.dataset.id !== id || !ear.src) load(id); start(); }   // started by your tap, so the phone allows it
    follow();
  } else ear.pause();
  live();
}
$("listen").onclick = () => setListening(!listening);
$("joinyes").onclick = () => setListening(true);
$("joinno").onclick = () => { $("join").hidden = true; };
if ("mediaSession" in navigator) {
  const set = (a, f) => { try { navigator.mediaSession.setActionHandler(a, f); } catch {} };
  set("play", () => setListening(true));
  set("pause", () => setListening(false));
  set("nexttrack", () => post("control?a=next").catch(() => {}));
  set("previoustrack", () => post("control?a=prev").catch(() => {}));
}
document.addEventListener("visibilitychange", live);
addEventListener("pageshow", live);
addEventListener("focus", state);
setInterval(tick, 500);

// ---- controls, and playing or adding songs
async function post(p) { try { await api(p, { method: "POST" }); } catch (e) { fail(e); throw e; } finally { setTimeout(state, 250); } }
document.querySelector(".ctl").onclick = e => { const b = e.target.closest("button[data-a]"); if (b) post(`control?a=${b.dataset.a}`).catch(() => {}); };
const row = (s, i) => `<div class="row">${img(s.id)}<div class="t"><b>${esc(s.title)}</b><span class="dim">${esc(s.artist)}</span></div><button class="soft" data-play="${i}">Play</button><button data-add="${esc(s.id)}">Add</button></div>`;
let songs = [], from = { kind: "song", id: "" };
$("view").onclick = async e => {
  const t = e.target;
  const add = t.closest("button[data-add]");
  if (add) {
    if (add.classList.contains("done")) return;
    add.textContent = "…";
    try { await post(`add?id=${encodeURIComponent(add.dataset.add)}`); add.textContent = "Added"; add.classList.add("done"); }
    catch (err) { add.textContent = err === 429 ? "Wait a moment" : "Try again"; }
    return;
  }
  const play = t.closest("button[data-play]");
  if (play) {
    const s = songs[+play.dataset.play];
    if (!s) return;
    const q = from.kind === "song" ? `play?kind=song&id=${encodeURIComponent(s.id)}` : `play?kind=${from.kind}&id=${encodeURIComponent(from.id)}&song=${encodeURIComponent(s.id)}`;
    play.textContent = "…";
    post(q).then(() => { play.textContent = "Playing"; }, err => { play.textContent = err === 429 ? "Wait a moment" : "Try again"; });
    return;
  }
  const all = t.closest("button[data-all]");
  if (all) { all.textContent = "…"; post(`play?kind=${from.kind}&id=${encodeURIComponent(from.id)}`).then(() => { all.textContent = "Playing"; }, () => { all.textContent = "Try again"; }); return; }
  if (t.closest("[data-back]")) return show(tab);
  const open = t.closest(".row.go");
  if (open) openList(open.dataset.kind, open.dataset.id);
};

// ---- Songs (search), Albums and Playlists
let tab = "songs", lists = null, timer;
document.querySelector(".tabs").onclick = e => { const b = e.target.closest("button[data-tab]"); if (b) show(b.dataset.tab); };
async function show(which) {
  tab = which;
  document.querySelectorAll(".tabs button").forEach(b => b.classList.toggle("on", b.dataset.tab === which));
  if (which === "songs") {
    $("view").innerHTML = `<input id="q" type="search" placeholder="Search songs or artists" autocomplete="off"><div id="list"></div>`;
    $("q").oninput = () => { clearTimeout(timer); timer = setTimeout(search, 250); };
    return search();
  }
  $("view").innerHTML = `<div class="msg dim">Loading…</div>`;
  try { lists = lists || await api("browse"); } catch (e) { fail(e); $("view").innerHTML = `<div class="msg dim">Couldn't load. Try again.</div>`; return; }
  if (tab !== which) return;
  const kind = which === "albums" ? "album" : "playlist";
  $("view").innerHTML = (lists[which] || []).map(a => `<div class="row go" data-kind="${kind}" data-id="${esc(a.id)}">${img(a.cover)}<div class="t"><b>${esc(a.name)}</b><span class="dim">${esc(a.subtitle || "")}${a.subtitle ? " · " : ""}${a.count} song${a.count === 1 ? "" : "s"}</span></div></div>`).join("")
    || `<div class="msg dim">No ${which} yet.</div>`;
}
async function search() {
  const q = ($("q") || {}).value || "";
  try {
    const r = await api(`search?q=${encodeURIComponent(q.trim())}`);
    if (tab !== "songs" || !$("list")) return;
    songs = r.songs; from = { kind: "song", id: "" };
    $("list").innerHTML = songs.map(row).join("") || `<div class="msg dim">No songs match.</div>`;
  } catch (e) { fail(e); }
}
async function openList(kind, id) {
  $("view").innerHTML = `<div class="msg dim">Loading…</div>`;
  try {
    const r = await api(`list?kind=${kind}&id=${encodeURIComponent(id)}`);
    songs = r.songs; from = { kind, id };
    $("view").innerHTML = `<button class="back" data-back>‹ ${kind === "album" ? "Albums" : "Playlists"}</button>
      <div class="head">${img(songs[0] && songs[0].id)}<div class="t"><b>${esc(r.name)}</b><span class="dim">${esc(r.subtitle || "")}</span></div><button data-all>Play</button></div>
      ${songs.map(row).join("") || `<div class="msg dim">No songs here.</div>`}`;
    scrollTo(0, 0);
  } catch (e) { fail(e); $("view").innerHTML = `<div class="msg dim">Couldn't load. Try again.</div>`; }
}
show("songs"); live();
</script>
</body></html>
"""#
}
