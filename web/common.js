export const $ = id => document.getElementById(id);

const icons = {
  reset: '<path d="M3 11a9 9 0 1 1 2.5 7.2M3 5v6h6"/>',
  power: '<path d="M12 2v10M6 5a9 9 0 1 0 12 0"/>',
  wifi: '<path d="M2 8a16 16 0 0 1 20 0M5 12a11 11 0 0 1 14 0M8.5 16a5 5 0 0 1 7 0M12 20h.01"/>',
  copy: '<rect x="8" y="8" width="12" height="13" rx="2"/><path d="M15 5V4a1 1 0 0 0-1-1H5a2 2 0 0 0-2 2v10a1 1 0 0 0 1 1h1"/>',
  camera: '<path d="M3 7h4l2-3h6l2 3h4a1 1 0 0 1 1 1v11a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1V8a1 1 0 0 1 1-1Z"/><circle cx="12" cy="13" r="4"/>',
  flip: '<path d="M21 10a9.2 9.2 0 0 0-16-4L3 9m0-5v5h5m-5 5a9.2 9.2 0 0 0 16 4l2-3m0 5v-5h-5"/><circle cx="12" cy="12" r="2.2"/>',
  screen: '<path d="M19 15.7a8.4 8.4 0 0 1-10.8-11A8.5 8.5 0 1 0 19 15.7Z"/><path d="M17 3v6m-3-3h6"/>',
  focus: '<path d="M3 8V4a1 1 0 0 1 1-1h4m8 0h4a1 1 0 0 1 1 1v4m0 8v4a1 1 0 0 1-1 1h-4m-8 0H4a1 1 0 0 1-1-1v-4"/><circle cx="12" cy="12" r="4"/>',
  expand: '<path d="M3 9V3h6m6 0h6v6m0 6v6h-6m-6 0H3v-6"/>',
  video: '<rect x="2" y="5" width="14" height="14" rx="3"/><path d="m16 10 6-4v12l-6-4Z"/>',
  phone: '<rect x="5" y="2" width="14" height="20" rx="3"/><path d="M10 18h4"/>',
  stop: '<rect x="5" y="5" width="14" height="14" rx="2" fill="currentColor"/>',
  check: '<path d="m5 12 4 4L19 6"/>',
};

document.querySelectorAll('[data-icon]').forEach(el => {
  el.insertAdjacentHTML('afterbegin', '<svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">' + icons[el.dataset.icon] + '</svg>');
});

let timeout;
export function notice(text, duration = 3800) {
  clearTimeout(timeout);
  $('toast').textContent = text;
  $('toast').hidden = false;
  timeout = setTimeout(() => { $('toast').hidden = true; }, duration);
}

export function focusPoint(event, media, width, height) {
  if (!width || !height) return null;
  const rect = media.getBoundingClientRect();
  const scale = Math.min(rect.width / width, rect.height / height);
  const x = (event.clientX - rect.left - rect.width / 2) / (width * scale) + 0.5;
  const y = (event.clientY - rect.top - rect.height / 2) / (height * scale) + 0.5;
  return x < 0 || x > 1 || y < 0 || y > 1 ? null : {x, y};
}

export function showTarget({x, y}, width, height) {
  const rect = $('stage').getBoundingClientRect();
  const scale = Math.min(rect.width / width, rect.height / height);
  const target = $('target');
  target.animate([
    { transform: 'translate(' + (x - 0.5) * width * scale + 'px,' + (y - 0.5) * height * scale + 'px)', opacity: 1 },
    { transform: 'translate(' + (x - 0.5) * width * scale + 'px,' + (y - 0.5) * height * scale + 'px)', opacity: 0 }
  ], {duration: 1500, easing: 'ease-in'});
}

export function setLenses(devices, current) {
  const select = $('lens');
  const key = JSON.stringify(devices);
  if (select.dataset.key !== key) {
    select.dataset.key = key;
    select.replaceChildren(...devices.map(({label, id}) => new Option(label, id)));
  }
  select.hidden = devices.length < 2;
  select.value = current || devices[0]?.id || '';
}

export function setZoom(zoom) {
  const select = $('zoom');
  select.hidden = !zoom;
  if (!zoom) return;
  const {min, max, value} = zoom;
  const steps = [min, 0.5, 1, 1.5, 2, 3, 4, 5, 6, 8, 10, 15, max, value];
  const values = [...new Set(steps.filter(v => v >= min && v <= max))].sort((a, b) => a - b);
  if (select.dataset.steps !== values.join()) {
    select.dataset.steps = values.join();
    select.replaceChildren(...values.map(v => new Option(Number(v.toFixed(2)) + '×', v)));
  }
  select.value = value;
}

export function socket(path = '/ws') {
  const ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + path);
  ws.binaryType = 'arraybuffer';
  return ws;
}
