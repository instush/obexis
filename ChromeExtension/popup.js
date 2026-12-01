const stateEl = document.getElementById("state");
const toggle = document.getElementById("enabled");

function render(s) {
  if (!s) return;
  toggle.checked = s.enabled;
  let kind;
  let text;
  if (!s.enabled) {
    kind = "off";
    text = "Off: not connecting or watching anything";
  } else if (s.connected && s.watching > 0) {
    kind = "capturing";
    text = `Capturing ${s.watching} tab${s.watching === 1 ? "" : "s"}/window${s.watching === 1 ? "" : "s"} · ${s.full ? "full details" : "basic details"}`;
  } else if (s.connected) {
    kind = "connected";
    text = "Connected. Add tabs to a group in Obexis to capture them.";
  } else if (s.connecting) {
    kind = "sleeping";
    text = "Looking for the Obexis app…";
  } else {
    kind = "sleeping";
    text = "Asleep: the Obexis app isn't running";
  }
  stateEl.dataset.kind = kind;
  stateEl.textContent = text;
}

async function refresh() {
  try {
    render(await chrome.runtime.sendMessage({ type: "status" }));
  } catch { /* worker restarting */ }
}

toggle.addEventListener("change", async () => {
  try {
    render(await chrome.runtime.sendMessage({ type: "setEnabled", enabled: toggle.checked }));
  } catch {}
});

refresh();
setInterval(refresh, 1000);
