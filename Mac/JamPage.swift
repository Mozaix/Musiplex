// Generated from Client/jam.html (the Listen Together guest page). Edit that file, then copy it here.
enum JamPage {
    static let html = #"""
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Listen Together · Musiplex</title>
<style>
:root{--bg:#0d0d10;--raised:#1b1b21;--dim:#9a9aa3;--grad:linear-gradient(135deg,#a48bff,#ff6ea3)}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:#fff;font:16px -apple-system,system-ui,Segoe UI,Roboto,sans-serif;padding:20px 16px calc(20px + env(safe-area-inset-bottom))}
h1{font-size:22px;margin:0 0 4px}.dim{color:var(--dim)}.card{background:var(--raised);border-radius:16px;padding:14px;margin:14px 0}
.now{display:flex;gap:12px;align-items:center}.art{width:56px;height:56px;border-radius:8px;background:#2a2a31 center/cover;flex:none}
.t{min-width:0}.t b,.t span{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
input{width:100%;padding:12px 14px;border-radius:12px;border:0;background:var(--raised);color:#fff;font-size:16px;outline:none}
.row{display:flex;gap:12px;align-items:center;padding:8px 0}.row .art{width:44px;height:44px}.row .t{flex:1}
button{border:0;border-radius:999px;padding:8px 14px;font-weight:600;font-size:14px;background:var(--grad);color:#000;cursor:pointer}
button.done{background:#2a2a31;color:var(--dim)}.next{font-size:14px;margin:4px 0 0}.msg{text-align:center;padding:40px 0}
</style></head><body>
<h1>Listen Together</h1><div class="dim" id="host">Add songs to what's playing.</div>
<div class="card"><div class="dim" style="font-size:13px;margin-bottom:8px">NOW PLAYING</div><div class="now"><div class="art" id="art"></div><div class="t"><b id="title">—</b><span class="dim" id="artist"></span></div></div><div id="next"></div></div>
<input id="q" type="search" placeholder="Search songs or artists" autocomplete="off">
<div id="list"></div>
<script>
const code = new URLSearchParams(location.search).get("c") || "";
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const api = (p, opt) => fetch(`/jam/${p}${p.includes("?") ? "&" : "?"}c=${encodeURIComponent(code)}`, opt).then(r => { if (!r.ok) throw r.status; return r.json(); });
const art = id => `url("/jam/art/${encodeURIComponent(id)}?c=${encodeURIComponent(code)}")`;
function ended() { document.body.innerHTML = `<div class="msg"><h1>This session has ended</h1><p class="dim">Ask for a new link to join again.</p></div>`; }
async function state() {
  try {
    const s = await api("state");
    $("host").textContent = `Add songs to what's playing on ${s.name}.`;
    $("title").textContent = s.now ? s.now.title : "Nothing playing";
    $("artist").textContent = s.now ? s.now.artist : "";
    $("art").style.backgroundImage = s.now ? art(s.now.id) : "";
    $("next").innerHTML = (s.next || []).length ? `<div class="dim next">Up next: ${s.next.slice(0, 3).map(n => esc(n.title)).join(" · ")}</div>` : "";
  } catch (e) { if (e === 403) ended(); }
}
let timer;
async function search() {
  const q = $("q").value.trim();
  try {
    const r = await api(`search?q=${encodeURIComponent(q)}`);
    $("list").innerHTML = r.songs.map(s => `<div class="row"><div class="art" style='background-image:${art(s.id)}'></div><div class="t"><b>${esc(s.title)}</b><span class="dim">${esc(s.artist)}</span></div><button data-id="${esc(s.id)}">Add</button></div>`).join("") || `<div class="msg dim">No songs match.</div>`;
  } catch (e) { if (e === 403) ended(); }
}
$("list").onclick = async e => {
  const b = e.target.closest("button[data-id]"); if (!b || b.classList.contains("done")) return;
  b.textContent = "…";
  try { await api(`add?id=${encodeURIComponent(b.dataset.id)}`, { method: "POST" }); b.textContent = "Added"; b.classList.add("done"); state(); }
  catch (err) { b.textContent = err === 429 ? "Wait a moment" : "Try again"; if (err === 403) ended(); }
};
$("q").oninput = () => { clearTimeout(timer); timer = setTimeout(search, 250); };
state(); search(); setInterval(state, 5000);
</script>
</body></html>
"""#
}
