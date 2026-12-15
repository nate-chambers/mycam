import { $, focusPoint, notice, setLenses, setZoom, showTarget, socket } from './common.js';
import { encode } from './encoder.js';

const video = $('preview');
let ws, track, encoder, lock, captureId = 0, version = 0;
let ready = false, busy = false, point = false, jpeg = false;
let side = localStorage.getItem('camera') || 'environment';
let current = '', devices = [], mode = '1080', width, height, zoom;
const saved = localStorage.getItem('quality');
$('quality').value = ['1080', '1440', '2160'].includes(saved) ? saved : saved === 'max' ? '2160' : mode;

function send(data) {
  if (ws?.readyState === 1) ws.send(JSON.stringify(data));
}

function state() {
  if (!track) return;
  send({type: 'state', settings: {
    side, devices, current, quality: mode, point, zoom, black: !$('curtain').hidden
  }});
}

function render() {
  const live = Boolean(track);
  $('connection').classList.toggle('on', ready);
  $('connection').textContent = ready ? 'PC connected' : 'Reconnecting…';
  $('start').disabled = !ready || busy;
  $('flip').disabled = $('quality').disabled = $('lens').disabled = busy;
  $('stop').disabled = $('black').disabled = !live;
  $('welcome').hidden = live;
  $('stage').classList.toggle('live', live);
  $('stage').classList.toggle('point', live && point);
  $('aim').hidden = $('hud').hidden = !live;
  $('focusMode').textContent = point ? 'Tap to focus' : 'Camera autofocus';
  $('side').textContent = side === 'user' ? 'Front camera' : 'Back camera';
  setZoom(live && zoom);
  setLenses(live ? devices : [], current);
  $('side').hidden = !$('lens').hidden;
}

async function awake() {
  if (lock || !track || document.hidden) return;
  try {
    const requested = await navigator.wakeLock.request('screen');
    if (!track || lock) { await requested.release(); return; }
    lock = requested;
    $('wake').textContent = '';
    requested.addEventListener('release', () => {
      if (lock !== requested) return;
      lock = null;
      if (track) {
        $('wake').textContent = 'Auto-lock possible';
        blackout(false);
        notice('Keep the phone unlocked. iOS released the screen wake lock.');
      }
    });
  } catch {
    $('wake').textContent = 'Auto-lock possible';
  }
}

function blackout(on) {
  if (!track && on) return;
  $('curtain').hidden = !on;
  if (on) {
    $('curtain').querySelector('span').textContent = lock ? 'Tap to wake' : 'Auto-lock may pause video. Tap to wake.';
    $('curtain').focus();
    awake();
  }
  state();
}

function stop(message = 'Stream stopped. Tap Start camera to resume.') {
  captureId++;
  version++;
  busy = false;
  encoder?.stop();
  encoder = null;
  track?.stop();
  track = null;
  video.srcObject = null;
  lock?.release().catch(() => {});
  lock = null;
  $('curtain').hidden = true;
  $('hint').textContent = message;
  send({type: 'stop'});
  render();
}

async function startEncoding() {
  if (!track || !video.videoWidth || !video.videoHeight) return;
  const id = ++version;
  encoder?.stop();
  encoder = null;
  const next = await encode(video, ws, (w, h, usingJPEG) => {
    if (id !== version) return;
    $('delivery').textContent = 'Sending…';
    width = w;
    height = h;
    jpeg = usingJPEG;
    $('size').textContent = w + ' × ' + h + (jpeg ? ' · JPEG' : '');
  }, jpeg, () => {
    if (id === version) startEncoding().catch(() => stop('Camera changed size. Tap Start camera to retry.'));
  });
  if (id !== version) next.stop();
  else encoder = next;
}

async function start(deviceId = '') {
  if (!ready || busy) return;
  const id = ++captureId;
  busy = true;
  jpeg = false;
  mode = $('quality').value;
  $('hint').textContent = 'Opening camera…';
  render();
  version++;
  encoder?.stop();
  encoder = null;
  track?.stop();
  track = null;
  send({type: 'stop'});
  try {
    const height = Number(mode);
    const width = Math.round(height * 16 / 9);
    const source = deviceId ? {deviceId: {exact: deviceId}} : {facingMode: {ideal: side}};
    const constraints = {
      ...source, width: {ideal: width}, height: {ideal: height},
      frameRate: {ideal: 30, max: 30}
    };
    if (mode === '1440') constraints.resizeMode = {ideal: 'crop-and-scale'};
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({audio: false, video: constraints});
    } catch (error) {
      if (error.name !== 'OverconstrainedError') throw error;
      stream = await navigator.mediaDevices.getUserMedia({audio: false, video: source});
    }
    if (id !== captureId) { stream.getTracks().forEach(t => t.stop()); return; }
    track = stream.getVideoTracks()[0];
    track.onended = () => { if (id === captureId) stop('Camera interrupted. Tap Start camera to retry.'); };
    const settings = track.getSettings();
    side = settings.facingMode || side;
    current = settings.deviceId;
    localStorage.setItem('camera', side);
    localStorage.setItem('quality', mode);
    const supported = navigator.mediaDevices.getSupportedConstraints();
    const caps = track.getCapabilities?.() || {};
    const modes = caps.focusMode || [];
    point = Boolean(supported.pointsOfInterest && track.applyConstraints &&
      (modes.includes('single-shot') || modes.includes('continuous') || settings.pointsOfInterest));
    zoom = supported.zoom && caps.zoom?.max > caps.zoom?.min
      ? {min: caps.zoom.min, max: caps.zoom.max, value: settings.zoom ?? caps.zoom.min}
      : null;
    video.srcObject = stream;
    video.muted = true;
    await video.play();
    if (id !== captureId) return;
    const inputs = await navigator.mediaDevices.enumerateDevices().catch(() => []);
    if (id !== captureId) return;
    devices = inputs.filter(d => d.kind === 'videoinput' && d.deviceId)
      .map((d, i) => ({id: d.deviceId, label: d.label || 'Camera ' + (i + 1)}));
    if (!current) current = devices.find(d => d.label === track.label)?.id;
    awake();
    if (id !== captureId) return;
    state();
    await startEncoding();
    if (id !== captureId) return;
    busy = false;
    render();
  } catch (error) {
    if (id !== captureId) return;
    stop(error.name === 'NotAllowedError' ?
      'Allow camera access in Safari or iPhone Settings, then try again.' :
      'Camera unavailable. Close other camera apps or choose a different lens and try again.');
  }
}

video.addEventListener('resize', () => {
  if (track && !busy && (width !== video.videoWidth || height !== video.videoHeight)) {
    startEncoding().catch(() => stop('Rotate your phone and tap Start camera again.'));
  }
});

async function focus(p) {
  if (!p || !track) return;
  if (!point) {
    const text = 'This camera controls focus automatically. Point focus is unavailable.';
    notice(text);
    send({type: 'notice', text});
    return;
  }
  const modes = track.getCapabilities?.().focusMode || [];
  const setting = {pointsOfInterest: [{x: p.x, y: p.y}]};
  if (modes.includes('single-shot')) setting.focusMode = 'single-shot';
  else if (modes.includes('continuous')) setting.focusMode = 'continuous';
  try {
    await track.applyConstraints({advanced: [setting]});
    showTarget(p, width, height);
    send({type: 'focused', x: p.x, y: p.y});
  } catch {
    const text = 'The camera could not set that focus point.';
    notice(text);
    send({type: 'notice', text});
  }
}

async function changeZoom(value) {
  if (!zoom || !track || !Number.isFinite(value) || value < zoom.min || value > zoom.max) return;
  const camera = track;
  try {
    await camera.applyConstraints({advanced: [{zoom: value}]});
    if (camera !== track) return;
    zoom.value = camera.getSettings().zoom ?? value;
    if (Math.abs(value - zoom.value) > .05) throw new Error();
  } catch {
    const text = 'That zoom level is unavailable on this camera.';
    notice(text);
    send({type: 'notice', text});
  }
  setZoom(zoom);
  state();
}

function flip() {
  if (busy) return;
  side = side === 'user' ? 'environment' : 'user';
  if (track) start();
  else render();
}

function changeQuality() {
  if (track) start(current);
  else localStorage.setItem('quality', $('quality').value);
}

function connect() {
  if (document.hidden || (ws && ws.readyState < 2)) return;
  ws = socket();
  ws.onmessage = e => {
    const msg = JSON.parse(e.data);
    if (msg.type === 'ready') {
      ready = true;
      $('hint').textContent = 'Stream video to your PC over Wi-Fi.';
      render();
    } else if (msg.type === 'receiving') {
      $('delivery').textContent = 'Live';
    } else if (msg.type === 'keyframe') encoder?.requestKey();
    else if (msg.type === 'fallback') encoder?.fallback();
    else if (msg.type === 'stop') stop();
    else if (!busy && track) {
      if (msg.type === 'flip') flip();
      if (msg.type === 'quality') {
        $('quality').value = msg.value;
        changeQuality();
      }
      if (msg.type === 'lens') start(msg.value);
      if (msg.type === 'focus') focus(msg);
      if (msg.type === 'zoom') changeZoom(msg.value);
      if (msg.type === 'black') blackout(msg.value);
    }
  };
  ws.onclose = e => {
    if (e.target !== ws) return;
    ready = false;
    stop(e.reason || 'Check Wi-Fi and Tailscale. Close any other MyCam tabs on your phone.');
    setTimeout(connect, 2500);
  };
}

$('start').onclick = () => start();
$('stop').onclick = () => stop();
$('black').onclick = () => blackout(true);
$('curtain').onclick = () => blackout(false);
$('flip').onclick = flip;
$('quality').onchange = changeQuality;
$('zoom').onchange = e => changeZoom(Number(e.target.value));
$('lens').onchange = e => start(e.target.value);
video.onclick = e => focus(focusPoint(e, video, width, height));
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) { connect(); return; }
  if (track || busy) stop('Camera paused. Keep MyCam open and use Black screen instead of locking.');
  // Release Safari's session when switching to the Home Screen app.
  ready = false;
  ws?.close();
});
window.addEventListener('pagehide', () => { stop(); ws?.close(); });
window.addEventListener('pageshow', connect);
render();
connect();
