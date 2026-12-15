import { $, focusPoint, notice, setLenses, setZoom, showTarget, socket } from './common.js';

const canvas = $('preview');
const context = canvas.getContext('2d', {alpha: false});
let ws, decoder, current, format, retry, generation, polling, quitting = false;
let key = true, drawing = false;
let phoneURL;
const pictures = [];
let animation, due = 0;

// Decoder callbacks arrive in bursts, especially around intra frames. Hold
// about two pictures for display and draw at most once per screen refresh.
function present(now) {
  animation = null;
  const period = 1000 / (format?.targetFps || 30);
  if (!pictures.length) {
    if (now - due < period) animation = requestAnimationFrame(present);
    else due = 0;
    return;
  }
  if (now >= due - 2) {
    while (pictures.length > 1 && now - due > period) {
      pictures.shift().close();
      due += period;
    }
    paint(pictures.shift(), generation);
    due += period;
    if (due < now - 2) due = now + period;
  }
  animation = requestAnimationFrame(present);
}

function enqueue(picture, id) {
  if (generation !== id || document.hidden) { picture.close(); return; }
  if (!current.usb) { paint(picture, id); return; }
  const now = performance.now();
  if (!due) due = now + 30;
  if (pictures.length >= 4) {
    pictures.shift().close();
    due = Math.min(due, now);
  }
  pictures.push(picture);
  if (!animation) animation = requestAnimationFrame(present);
}

function send(type, value) {
  if (ws?.readyState === 1) ws.send(JSON.stringify({type, value}));
}

function clearDecoder() {
  cancelAnimationFrame(animation);
  animation = null;
  due = 0;
  for (const picture of pictures) picture.close();
  pictures.length = 0;
  clearInterval(polling);
  polling = null;
  if (decoder && decoder.state !== 'closed') decoder.close();
  decoder = null;
  context.clearRect(0, 0, canvas.width, canvas.height);
}

function paint(frame, id) {
  if (generation === id && format?.width) {
    if (canvas.width !== format.width || canvas.height !== format.height) {
      canvas.width = format.width;
      canvas.height = format.height;
    }
    context.drawImage(frame, 0, 0);
  }
  frame.close();
}

async function previewJPEG(blob, id) {
  if (drawing) return;
  drawing = true;
  try {
    const image = blob || await fetch('/frame.jpg').then(response => response.blob());
    paint(await createImageBitmap(image), id);
  } catch { /* The camera may be switching. The next frame will retry. */ }
  finally { drawing = false; }
}

function configure(video) {
  clearDecoder();
  generation = video.generation;
  if (!['h264', 'hevc'].includes(video.codec)) return;
  const id = generation;
  function fallback() {
    if (id !== generation || polling) return;
    if (video.codec === 'hevc') send('decoderError');
    clearDecoder();
    polling = setInterval(() => previewJPEG(null, id), 130);
  }
  try {
    key = true;
    decoder = new VideoDecoder({output: frame => enqueue(frame, id), error: fallback});
    decoder.configure({codec: video.profile, optimizeForLatency: true});
  } catch { fallback(); }
}

// An Annex B access unit may start with parameter sets, before its IDR slice.
function isKey(data) {
  const b = new Uint8Array(data);
  for (let i = 2; i < b.length - 1; ++i) {
    if (b[i] === 1 && b[i-1] === 0 && b[i-2] === 0) {
      if (format.codec === 'hevc') {
        const type = (b[i+1] >> 1) & 63;
        if (type <= 31) return type >= 16 && type <= 23;
        continue;
      }
      const type = b[i+1] & 31;
      if (type === 5) return true;
      if (type === 1) return false;
    }
  }
  return false;
}

function frame(data) {
  if (format?.codec === 'mjpeg') {
    previewJPEG(new Blob([data], {type: 'image/jpeg'}), generation);
  } else if (decoder?.state === 'configured') {
    if (decoder.decodeQueueSize > 10) {
      if (!key) send('keyframe');
      key = true;
      return;
    }
    const intra = isKey(data);
    if (key && !intra) return;
    key = false;
    decoder.decode(new EncodedVideoChunk({
      type: intra ? 'key' : 'delta', data, timestamp: Math.round(performance.now() * 1000)
    }));
  }
}

const sliders = ['exposure', 'brightness', 'contrast', 'lensPosition'];
const editing = new Set();
function readout(input) {
  if (input.id === 'lensPosition') {
    input.setAttribute('aria-valuetext', (input.valueAsNumber * 100).toFixed(1) + '% from near to far');
    return;
  }
  const ev = input.id === 'exposure';
  const n = input.valueAsNumber;
  $(input.id + 'Value').textContent = (n > 0 ? '+' : '') + n.toFixed(ev ? 1 : 0) + (ev ? ' EV' : '');
}
for (const name of sliders) {
  const input = $(name);
  input.oninput = () => {
    readout(input);
    send(name, input.valueAsNumber);
  };
  // Keep an older acknowledgement from moving the thumb during a drag.
  input.onpointerdown = () => editing.add(name);
  input.onlostpointercapture = input.onchange = input.onblur = () => editing.delete(name);
  if (name !== 'lensPosition') input.ondblclick = () => send(name, 0);
}
$('resetImage').onclick = () => send('resetImage');
$('autoFocus').onclick = () => send('autoFocus');
for (const button of $('rate').children) {
  button.onclick = () => send('rate', Number(button.dataset.fps));
}

function cameraControls(cap) {
  const native = Boolean(cap?.rate);
  $('rate').hidden = $('adjustments').hidden = $('lenses').hidden = !native;
  $('focusControl').hidden = !native || !(cap.manualFocus || (cap.autoFocus && cap.point));
  if (!native) {
    editing.clear();
    if (cap) setLenses(cap.devices || [], cap.current);
    return;
  }
  $('manualFocus').hidden = !cap.manualFocus;
  $('autoFocus').hidden = !cap.autoFocus;
  $('autoFocus').setAttribute('aria-pressed', String(cap.focusMode === 'auto'));
  for (const button of $('rate').children) {
    button.setAttribute('aria-pressed', String(Number(button.dataset.fps) === cap.rate));
  }
  $('lens').hidden = true;
  const lenses = $('lenses');
  const devices = cap.devices.filter(d => d.front === (cap.side === 'user'));
  const key = JSON.stringify(devices);
  if (lenses.dataset.key !== key) {
    lenses.dataset.key = key;
    lenses.replaceChildren(...devices.map(d => {
      const button = document.createElement('button');
      button.textContent = d.short;
      button.title = d.label;
      button.setAttribute('aria-label', d.label);
      button.value = d.id;
      button.onclick = () => send('lens', d.id);
      return button;
    }));
  }
  for (const button of lenses.children) {
    button.setAttribute('aria-pressed', String(button.value === cap.current));
  }
  $('exposure').min = cap.evMin;
  $('exposure').max = cap.evMax;
  $('exposure').disabled = cap.evMin >= cap.evMax;
  for (const name of sliders) {
    if (editing.has(name) || cap[name] === undefined) continue;
    $(name).value = cap[name];
    readout($(name));
  }
}

function focusStatus(cap) {
  const aperture = cap.fNumber > 0 ? 'ƒ/' + cap.fNumber.toFixed(1) + ' · ' : '';
  const modes = {
    fixed: 'Fixed focus',
    auto: cap.point ? 'Click to lock focus' : 'Camera autofocus',
    focusing: 'Focusing…',
    locked: 'Focus locked'
  };
  return aperture + (modes[cap.focusMode] || (cap.point ? 'Click to focus' : 'Camera autofocus'));
}

function render(status) {
  current = status;
  if (status.url && status.url !== phoneURL) $('qr').src = '/qr.png';
  phoneURL = status.url;
  format = status.video;
  const cap = status.capture;
  const live = Boolean(format.width);
  if (!document.hidden && format.generation !== generation) configure(format);
  $('connection').textContent = status.connected ? 'iPhone connected' : 'Waiting for iPhone';
  $('connection').classList.toggle('on', status.connected);
  $('address').textContent = phoneURL.replace('https://', '');
  $('copy').hidden = $('qr').hidden = status.connected || status.usb;
  $('transport').hidden = false;
  $('transport').value = status.usb ? 'usb' : 'wifi';
  $('transport').disabled = status.connected;
  $('transport').title = status.connected ? 'Close MyCam on your iPhone to change connection.' : '';
  $('network').hidden = Boolean(status.usb);
  $('wired').hidden = !status.usb;
  $('title').textContent = status.connected ? (cap.quality ? 'Starting camera…' : 'iPhone connected') : 'Connect your iPhone';
  $('hint').textContent = status.connected ? 'Tap Start camera on your iPhone to begin streaming.' :
    'Join the same Wi-Fi and turn on Tailscale. Scan the code with your iPhone camera to open MyCam in Safari.';
  if (status.usb && !live) {
    if (!status.connected) {
      $('title').textContent = 'Connect by USB';
      $('hint').textContent = status.usbHint;
    }
    $('hint').textContent += ' Turn off Personal Hotspot to keep Windows from using cellular data.';
  }
  $('intro').hidden = live;
  $('stage').classList.toggle('live', live);
  $('stage').classList.toggle('point', Boolean(cap.point));
  $('remote').hidden = $('aim').hidden = $('hud').hidden = canvas.hidden = !live;
  $('webcam').disabled = false;
  $('webcam').setAttribute('aria-checked', String(status.webcam && !status.error));
  $('output').textContent = status.error || (!status.webcam ? 'Preview only. Turn on to use in video apps.' :
    status.sending ? 'Sending video to Windows. Select OBS Virtual Camera in your app.' :
    'Select this camera in your video app.');
  cameraControls(live && cap);
  setZoom(live && cap.zoom);
  if (live) {
    $('size').textContent = format.width + ' × ' + format.height;
    $('fps').textContent = format.fps ? format.fps + ' fps' : '';
    $('focusMode').textContent = focusStatus(cap);
    $('quality').value = cap.quality;
    $('fps').title = format.captureFps ?
      format.codec.toUpperCase() + ' · Camera ' + format.captureFps + ' fps · Encoder ' + format.encodedFps + ' fps · PC ' + format.processingMs + ' ms/frame' :
      'Frames decoded on this PC per second';
    $('blackText').textContent = cap.black ? 'Show screen' : 'Black screen';
  }
}

function offline() {
  clearDecoder();
  cameraControls(null);
  setZoom(null);
  generation = null;
  format = null;
  $('connection').textContent = quitting ? 'Offline' : 'Reconnecting…';
  $('connection').classList.remove('on');
  $('transport').disabled = true;
  $('webcam').disabled = true;
  $('stage').classList.remove('live');
  $('qr').hidden = $('copy').hidden = $('remote').hidden = $('aim').hidden = $('hud').hidden = canvas.hidden = true;
  $('intro').hidden = false;
  $('title').textContent = quitting ? 'MyCam is off' : 'Connection lost';
  $('hint').textContent = quitting ? 'You can close this window. Open MyCam on your PC to start again.' :
    'Relaunch MyCam if this page doesn’t reconnect.';
  $('output').textContent = 'No video output.';
  if (!quitting) retry = setTimeout(connect, 2000);
}

function connect() {
  clearTimeout(retry);
  ws = socket('/ws?ui=3');
  ws.onopen = () => {
    send('preview', !document.hidden);
    if (location.hash === '#usb') {
      send('usb', true);
      history.replaceState(null, '', '/');
    }
  };
  ws.onmessage = event => {
    if (typeof event.data !== 'string') { frame(event.data); return; }
    const data = JSON.parse(event.data);
    if (data.type === 'status') render(data);
    if (data.type === 'notice') notice(data.text);
    if (data.type === 'focused') showTarget(data, canvas.width, canvas.height);
  };
  ws.onclose = offline;
}

document.addEventListener('visibilitychange', () => {
  send('preview', !document.hidden);
  if (document.hidden) clearDecoder();
  else if (format) configure(format);
});

$('copy').onclick = async () => {
  try {
    await navigator.clipboard.writeText(phoneURL + '/');
    notice('iPhone address copied');
  } catch { notice(phoneURL); }
};
$('transport').onchange = e => {
  e.target.disabled = true;
  send('usb', e.target.value === 'usb');
};
$('webcam').onclick = () => send('webcam', !current.webcam || Boolean(current.error));
$('quality').onchange = e => send('quality', e.target.value);
$('lens').onchange = e => send('lens', e.target.value);
$('black').onclick = () => send('black', !current.capture.black);
$('stop').onclick = () => send('stop');
$('flip').onclick = () => send('flip');
$('zoom').onchange = e => send('zoom', Number(e.target.value));
$('full').onclick = () => document.fullscreenElement ? document.exitFullscreen() : $('monitor').requestFullscreen();
$('quit').onclick = async () => {
  if (format?.width && !confirm('Stop streaming and quit MyCam?')) return;
  try {
    const result = await fetch('/quit', {method: 'POST'});
    if (!result.ok) throw new Error();
    quitting = true;
    $('quit').disabled = true;
    clearTimeout(retry);
    offline();
  } catch { notice('Could not reach the MyCam server.'); }
};
canvas.onclick = e => {
  const point = focusPoint(e, canvas, canvas.width, canvas.height);
  if (point && ws.readyState === 1) ws.send(JSON.stringify({type: 'focus', ...point}));
};
connect();
