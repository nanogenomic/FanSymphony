/* FanSymphony hub frontend — WebAudio 48 kHz capture, live DSP views, devices, solver.
   Zero external dependencies / CDNs. */
"use strict";

const $ = (id) => document.getElementById(id);

// ---------------------------------------------------------------- tabs
document.querySelectorAll(".tab").forEach((btn) => {
  btn.addEventListener("click", () => {
    if (btn.dataset.tab === "fans") pollFans();
    document.querySelectorAll(".tab").forEach((b) => b.classList.toggle("active", b === btn));
    document.querySelectorAll(".panel").forEach((p) =>
      p.classList.toggle("active", p.id === "tab-" + btn.dataset.tab));
  });
});

// ---------------------------------------------------------------- WebAudio 48 kHz mic capture
let audioCtx = null, mediaStream = null, processor = null, sourceNode = null;
let analyserNode = null, soloFilter = null, monitorGain = null;
let micRunning = false;
let rafId = 0;

const BAND_CENTERS = { "Sub (<180)": 100, "Mid (180-320)": 250, "Main (320-650)": 480,
  "High (650-1200)": 900, "Harsh (>1200)": 1800 };

function floatToInt16Chunk(f32) {
  const out = new Int16Array(f32.length);
  for (let i = 0; i < f32.length; i++) {
    let v = Math.max(-1, Math.min(1, f32[i]));
    out[i] = v < 0 ? v * 0x8000 : v * 0x7fff;
  }
  return out.buffer;
}

async function startMic() {
  if (micRunning) { stopMic(); return; }
  mediaStream = await navigator.mediaDevices.getUserMedia({
    audio: { channelCount: 1, echoCancellation: false, noiseSuppression: false, autoGainControl: false },
  });
  // Force a 48 kHz rendering context when the browser supports it.
  audioCtx = new (window.AudioContext || window.webkitAudioContext)({ sampleRate: 48000 });
  sourceNode = audioCtx.createMediaStreamSource(mediaStream);
  analyserNode = audioCtx.createAnalyser();
  analyserNode.fftSize = 4096;
  analyserNode.smoothingTimeConstant = 0.55;

  // Click-to-solo listening chain: source -> bandpass biquad -> monitor gain.
  soloFilter = audioCtx.createBiquadFilter();
  soloFilter.type = "bandpass";
  soloFilter.Q.value = 3.0;
  monitorGain = audioCtx.createGain();
  monitorGain.gain.value = 0.0; // muted until a band is soloed
  sourceNode.connect(analyserNode);
  sourceNode.connect(soloFilter);
  soloFilter.connect(monitorGain);
  monitorGain.connect(audioCtx.destination);

  const targetSr = 48000;
  const actualSr = audioCtx.sampleRate;
  processor = audioCtx.createScriptProcessor(4096, 1, 1);
  processor.onaudioprocess = (e) => {
    const input = e.inputBuffer.getChannelData(0);
    let payload = input;
    if (actualSr !== targetSr) {
      // cheap linear resample to 48 kHz int16 LE mono
      const ratio = targetSr / actualSr;
      const n = Math.floor(input.length * ratio);
      const rs = new Float32Array(n);
      for (let i = 0; i < n; i++) rs[i] = input[Math.floor(i / ratio)] || 0;
      payload = rs;
    }
    const buf = floatToInt16Chunk(payload);
    fetch("/pcm", { method: "POST", body: buf, headers: { "Content-Type": "application/octet-stream" } })
      .catch(() => {});
  };
  sourceNode.connect(processor);
  processor.connect(audioCtx.destination);

  micRunning = true;
  $("btn-mic").textContent = "Stop Mic";
  setStatus("streaming", true);
  drawLoop();
  pollLive();
}

function stopMic() {
  micRunning = false;
  cancelAnimationFrame(rafId);
  if (processor) { try { processor.disconnect(); processor.onaudioprocess = null; } catch (e) {} }
  if (sourceNode) { try { sourceNode.disconnect(); } catch (e) {} }
  if (monitorGain) { try { monitorGain.disconnect(); } catch (e) {} }
  if (mediaStream) mediaStream.getTracks().forEach((t) => t.stop());
  if (audioCtx) audioCtx.close().catch(() => {});
  audioCtx = processor = sourceNode = mediaStream = analyserNode = null;
  $("btn-mic").textContent = "Start Mic";
  setStatus("mic idle", false);
}

function setStatus(text, live) {
  const pill = $("stream-status");
  pill.textContent = text;
  pill.classList.toggle("live", !!live);
}

$("btn-mic").addEventListener("click", () => startMic().catch((e) => setStatus("mic error: " + e.name, false)));

// ---------------------------------------------------------------- live metrics + canvases
const spectrumCanvas = $("c-spectrum"), specCtx = spectrumCanvas.getContext("2d");
const waterfallCanvas = $("c-waterfall"), wfCtx = waterfallCanvas.getContext("2d");
const wfHistory = [];

function setStatusFromHealth(h) {
  if (!micRunning) return;
  setStatus(h.streaming ? "streaming" : "waiting for PCM…", h.streaming);
}

async function pollLive() {
  if (!micRunning) return;
  try {
    const [liveR, healthR] = await Promise.all([fetch("/live").then((r) => r.json()),
                                        fetch("/health").then((r) => r.json())]);
    setStatusFromHealth(healthR);
    renderMetrics(liveR);
    renderWarbleRadar(liveR.warble_bands || {});
    if ((liveR.spectrum_hz || []).length) renderSpectrumFromServer(liveR);
  } catch (e) { /* hub offline; keep last frame */ }
  setTimeout(pollLive, 900);
}

function renderMetrics(l) {
  $("m-spl").textContent = (l.spl_dba ?? -120).toFixed(1);
  $("m-beat").textContent = (l.beat_hz ?? 0).toFixed(2);
  $("m-swing").textContent = (l.beat_swing_db ?? 0).toFixed(1);
  const d = l.dissonance ?? 0;
  $("m-diss").textContent = d.toFixed(1);
  $("m-diss").parentElement.style.color = d > 65 ? "var(--bad)" : d > 30 ? "var(--warn)" : "var(--text)";
  $("m-interval").textContent = l.interval || "—";
}

// Client-side analyser drawing (instant), server spectrum as fallback.
function drawLoop() {
  if (!micRunning || !analyserNode) return;
  const bins = new Uint8Array(analyserNode.frequencyBinCount);
  const data = new Float32Array(analyserNode.frequencyBinCount);
  analyserNode.getByteFrequencyData(bins);
  analyserNode.getFloatFrequencyData(data);
  drawSpectrumCanvas(data, audioCtx.sampleRate);
  pushWaterfall(data, audioCtx.sampleRate);
  rafId = requestAnimationFrame(drawLoop);
}

function drawSpectrumCanvas(dba, sampleRate) {
  const w = spectrumCanvas.width, h = spectrumCanvas.height;
  specCtx.fillStyle = "#05070a"; specCtx.fillRect(0, 0, w, h);
  const n = Math.min(dba.length, w);
  const step = dba.length / n;
  specCtx.beginPath();
  for (let x = 0; x < n; x++) {
    const v = dba[Math.floor(x * step)];
    const y = h - Math.max(0, Math.min(1, (v + 100) / 100)) * h;
    if (x === 0) specCtx.moveTo(x, y); else specCtx.lineTo(x, y);
  }
  specCtx.strokeStyle = "#59d3c1"; specCtx.lineWidth = 1.4; specCtx.stroke();
  void sampleRate;
}

function renderSpectrumFromServer(l) {
  const hz = l.spectrum_hz, dba = l.spectrum_dba;
  const w = spectrumCanvas.width, h = spectrumCanvas.height;
  specCtx.fillStyle = "#05070a"; specCtx.fillRect(0, 0, w, h);
  specCtx.beginPath();
  for (let i = 0; i < hz.length; i++) {
    const x = (i / Math.max(1, hz.length - 1)) * w;
    const y = h - Math.max(0, Math.min(1, (dba[i] + 100) / 100)) * h;
    if (i === 0) specCtx.moveTo(x, y); else specCtx.lineTo(x, y);
  }
  specCtx.strokeStyle = "#59d3c1"; specCtx.lineWidth = 1.4; specCtx.stroke();
}

function pushWaterfall(dba, sampleRate) {
  const w = waterfallCanvas.width, h = waterfallCanvas.height;
  const cols = 90;
  const col = new Float32Array(cols);
  const step = Math.floor(dba.length / cols) || 1;
  for (let c = 0; c < cols; c++) col[c] = dba[c * step];
  wfHistory.push(col);
  if (wfHistory.length > h) wfHistory.shift();
  const img = wfCtx.createImageData(w, h);
  for (let y = 0; y < wfHistory.length; y++) {
    const row = wfHistory[wfHistory.length - 1 - y];
    for (let x = 0; x < w; x++) {
      const c = Math.min(row.length - 1, Math.floor((x / w) * row.length));
      const v = Math.max(0, Math.min(1, (row[c] + 95) / 80));
      const p = (y * w + x) * 4;
      img.data[p] = Math.floor(20 + 70 * v);
      img.data[p + 1] = Math.floor(10 + 200 * v * v);
      img.data[p + 2] = Math.floor(30 + 170 * v);
      img.data[p + 3] = 255;
    }
  }
  wfCtx.putImageData(img, 0, 0);
  void sampleRate;
}

// ---------------------------------------------------------------- 5-band warble radar (click-to-solo)
let soloBand = null;

let lastBands = {};

function renderWarbleRadar(bands) {
  lastBands = bands;
  const radar = $("warble-radar");
  if (!radar.childElementCount) {
    for (const name of Object.keys(BAND_CENTERS)) {
      const div = document.createElement("div");
      div.className = "band";
      div.dataset.band = name;
      div.innerHTML = '<div class="bar"><div class="fill"></div></div>' +
        `<div class="hz">--</div><div class="name">${name}</div>`;
      div.addEventListener("click", () => toggleSolo(name));
      radar.appendChild(div);
    }
  }
  let maxDepth = 1;
  for (const b of Object.values(bands)) maxDepth = Math.max(maxDepth, b.mod_depth_pct || 0);
  radar.querySelectorAll(".band").forEach((div) => {
    const b = bands[div.dataset.band] || {};
    div.querySelector(".fill").style.height =
      Math.max(2, ((b.mod_depth_pct || 0) / maxDepth) * 64) + "px";
    div.querySelector(".hz").textContent = (b.beat_hz ? b.beat_hz.toFixed(2) : "--") + " Hz";
    div.classList.toggle("solo", soloBand === div.dataset.band);
  });
}

function toggleSolo(name) {
  soloBand = soloBand === name ? null : name;
  if (soloBand && soloFilter && monitorGain) {
    soloFilter.frequency.value = BAND_CENTERS[soloBand] || 500;
    monitorGain.gain.value = 0.85; // audibly monitor the bandpassed mic
    $("solo-label").textContent = "solo listening: " + soloBand;
  } else {
    if (monitorGain) monitorGain.gain.value = 0.0;
    $("solo-label").textContent = "no band soloed";
  }
  renderWarbleRadar(lastBands);
}
$("btn-solo-clear").addEventListener("click", () => {
  soloBand = null;
  if (monitorGain) monitorGain.gain.value = 0;
  $("solo-label").textContent = "no band soloed";
  renderWarbleRadar(lastBands);
});

// ---------------------------------------------------------------- devices & autodiscovery
async function loadDevices() {
  try {
    const r = await fetch("/api/devices").then((r) => r.json());
    $("custom-routes").value = (r.custom_routes || []).join(", ");
    $("gateway-host").value = r.gateway_host || "";
    renderDevices(r.devices || []);
  } catch (e) { /* hub offline */ }
}

function renderDevices(devices) {
  const list = $("device-list");
  list.innerHTML = "";
  if (!devices.length) {
    list.innerHTML = '<p class="hint">No devices yet — run Discover.</p>';
    return;
  }
  for (const d of devices) {
    const div = document.createElement("div");
    div.className = "device";
    const locked = d.read_only_locked;
    div.innerHTML =
      `<div class="row"><span class="title">${esc(d.display_name || d.id)}</span>` +
      `<span class="badge ${d.online ? "online" : ""}">${d.online ? "online" : "offline"}</span>` +
      (locked ? '<span class="badge locked">READ-ONLY LOCK</span>' : "") +
      `<span class="hint">${esc(d.control_summary || "")}</span></div>` +
      `<div class="row"><span class="hint">${(d.sources || []).join(", ")} · ${d.os_name || "?"} · ` +
      `chips ${(d.hwmon_chips || []).length} · gpus ${(d.gpu_fans || []).length}` +
      (d.probe_error ? " · err: " + esc(d.probe_error) : "") + "</span></div>" +
      `<div class="row">` +
      `<button class="btn" data-act="probe">Probe</button>` +
      `<button class="btn" data-act="calibrate">Calibrate</button>` +
      `<select class="input" data-act="role">` +
      ["acoustic_peer", "controllable", "ignored"].map((role) =>
        `<option value="${role}" ${d.role === role ? "selected" : ""}>${role}</option>`).join("") +
      `</select>` +
      `<label class="hint"><input type="checkbox" data-act="lock" ${locked ? "checked" : ""}> read-only lock</label>` +
      `</div>`;
    div.querySelector('[data-act="probe"]').addEventListener("click", async () => {
      await fetch("/api/probe", { method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ device_id: d.id }) });
      loadDevices();
    });
    div.querySelector('[data-act="calibrate"]').addEventListener("click", async () => {
      const r = await fetch("/api/calibrate", { method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ device_id: d.id }) });
      const j = await r.json();
      alert(j.ok ? "Calibration complete (thermal-guarded, restored)." : "Calibration: " + j.error);
    });
    const roleSel = div.querySelector('[data-act="role"]');
    const lockChk = div.querySelector('[data-act="lock"]');
    const setRole = async () => {
      await fetch("/api/devices/role", { method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ device_id: d.id, role: roleSel.value, read_only_locked: lockChk.checked }) });
      loadDevices();
    };
    roleSel.addEventListener("change", setRole);
    lockChk.addEventListener("change", setRole);
    list.appendChild(div);
  }
}

$("btn-discover").addEventListener("click", async () => {
  await fetch("/api/discover", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" });
  loadDevices();
});

$("btn-routes").addEventListener("click", async () => {
  const routes = $("custom-routes").value.split(",").map((s) => s.trim()).filter(Boolean);
  await fetch("/api/routes", { method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ custom_routes: routes, gateway_host: $("gateway-host").value.trim() }) });
});

// ---------------------------------------------------------------- harmonic gear solver
$("btn-solve").addEventListener("click", async () => {
  const body = {
    leader_rpm: parseFloat($("sv-leader-rpm").value) || 0,
    leader_blades: parseInt($("sv-leader-blades").value, 10) || 7,
    follower_blades: parseInt($("sv-follower-blades").value, 10) || 7,
  };
  const r = await fetch("/api/harmonic-solve", { method: "POST",
    headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) }).then((r) => r.json());
  const tbody = $("sv-results");
  tbody.innerHTML = "";
  for (const t of r.targets || []) {
    const tr = document.createElement("tr");
    tr.innerHTML = `<td>${t.ratio_label}</td><td>${t.target_rpm}${t.in_range ? "" : " (out of range)"}</td>` +
      `<td>${t.beat_hz}</td><td>${t.note || "—"}</td><td>${t.cost}</td>`;
    tbody.appendChild(tr);
  }
});

// ---------------------------------------------------------------- service worker (offline)

// ---------------------------------------------------------------- Fans tab (read-only fleet view, phone-first)
const bladesInput = $("fans-blades");
bladesInput.value = localStorage.getItem("fs-blades") || "7";
bladesInput.addEventListener("change", () => { localStorage.setItem("fs-blades", bladesInput.value); pollFans(); });
let fansTimer = 0;
let lastFans = null;
const esc = (t) => String(t).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const clampBlades = (n) => Math.max(3, Math.min(15, n));
const fanBladeKey = (host, label) => "fs-blade:" + host + "|" + label;
function bladesFor(host, label, serverBlades) {
  // Priority: per-fan UI edit (localStorage) > server-provided blades > global default.
  const stored = parseInt(localStorage.getItem(fanBladeKey(host, label)), 10);
  if (!isNaN(stored) && stored >= 3 && stored <= 15) return stored;
  if (serverBlades) return clampBlades(parseInt(serverBlades, 10) || 7);
  return clampBlades(parseInt(bladesInput.value, 10) || 7);
}
$("fans-hosts").addEventListener("change", (e) => {
  const t = e.target;
  if (t && t.matches && t.matches("[data-fan-blade]")) {
    const n = parseInt(t.value, 10);
    if (!isNaN(n) && n >= 3 && n <= 15) {
      localStorage.setItem(fanBladeKey(t.dataset.host, t.dataset.label), String(n));
      if (lastFans) renderFans(lastFans);
    }
  }
});
function renderFans(d) {
  const all = [];
  const html = Object.values(d.hosts || {}).map((h) => {
    if (!h.ok) return `<div class="device"><div class="title">${esc(h.name)} <span class="badge locked">offline</span></div><div class="hint">${esc(h.error || "")}</div></div>`;
    const temps = Object.entries(h.temps || {}).filter(([, v]) => v != null)
      .map(([k, v]) => `<span class="badge">${esc(k)} ${Number(v).toFixed(0)}°C</span>`).join(" ");
    const rows = (h.fans || []).map((f) => {
      const rpm = Number(f.rpm);
      const blades = bladesFor(h.name, f.label, f.blades);
      const hz = rpm > 0 ? Math.round((rpm * blades) / 60) : null; // guard rpm > 0 before BPF math
      if (hz) all.push({ host: h.name, label: f.label, hz });
      return `<tr><td>${esc(f.label)}</td><td>${f.rpm != null ? Math.round(rpm) : "—"}</td><td>${f.duty != null ? f.duty + "%" : "—"}</td>` +
        `<td><input class="input mini" type="number" min="3" max="15" value="${blades}" data-fan-blade data-host="${esc(h.name)}" data-label="${esc(f.label)}"></td>` +
        `<td>${hz != null ? hz + " Hz" : "—"}</td></tr>`;
    }).join("");
    const notes = (h.notes || []).concat(h.mode ? ["mode: " + h.mode] : [], h.training ? ["training mode (fans pinned for load)"] : [],
      (h.guard_hits || []).length ? ["guards: " + h.guard_hits.join(", ")] : []).map((n) => `<div class="hint">${esc(n)}</div>`).join("");
    return `<div class="device"><div class="title">${esc(h.name)} ${temps}</div>
      <div class="tablewrap"><table class="solve-table"><thead><tr><th>Fan</th><th>RPM</th><th>Duty</th><th>Blades</th><th>Blade-pass</th></tr></thead><tbody>${rows}</tbody></table></div>${notes}</div>`;
  }).join("");
  $("fans-hosts").innerHTML = html || '<p class="hint">No data yet.</p>';
  // Beat pairs computed on the same rounded Hz that is displayed (<= 25 Hz).
  const pairs = [];
  for (let i = 0; i < all.length; i++) for (let j = i + 1; j < all.length; j++) {
    const diff = Math.abs(all[i].hz - all[j].hz);
    if (diff <= 25) pairs.push({ a: all[i], b: all[j], diff });
  }
  pairs.sort((x, y) => x.diff - y.diff);
  $("fans-beats").innerHTML = pairs.length ? pairs.slice(0, 12).map((p) =>
    `<div class="device"><span class="title">${esc(p.a.host)} ${esc(p.a.label)}</span> ↔ <span class="title">${esc(p.b.host)} ${esc(p.b.label)}</span>
     <div class="hint">${p.a.hz} Hz vs ${p.b.hz} Hz → beat ${p.diff} Hz ${p.diff < 1 ? "(unison)" : p.diff < 12 ? "(audible warble)" : "(slow rough)"}</div></div>`).join("")
    : '<p class="hint">No fan pairs within 25 Hz of each other right now.</p>';
  $("fans-updated").textContent = d.ts ? "updated " + new Date(d.ts * 1000).toLocaleTimeString() : "no data";
}
function fansVisible() {
  const panel = $("tab-fans");
  return document.visibilityState === "visible" && (!panel || panel.classList.contains("active"));
}
async function pollFans() {
  clearTimeout(fansTimer);
  if (fansVisible()) {
    try { lastFans = await (await fetch("/api/fans")).json(); renderFans(lastFans); }
    catch (e) { $("fans-updated").textContent = "hub unreachable"; }
  }
  fansTimer = setTimeout(pollFans, 6000); // keep the timer alive, just skip fetching while hidden
}
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible" && fansVisible()) { clearTimeout(fansTimer); pollFans(); }
});
pollFans();

if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("/sw.js").catch(() => {});
}

loadDevices();