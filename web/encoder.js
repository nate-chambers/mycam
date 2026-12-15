/* Capture the camera pixels at their source resolution, independent of CSS size.
   Drop frames before encoding when the connection is backed up. Never drop
   interdependent H.264 chunks after encode. */
export async function encode(video, socket, onSize, forceJPEG = false, onResize) {
  let active = true;
  let encoder, callback, lastTime = -Infinity, inFlight = false;
  const inputWidth = video.videoWidth, inputHeight = video.videoHeight;
  const shortSide = Number(document.getElementById('quality').value);
  const scale = Math.min(1, shortSide / Math.min(inputWidth, inputHeight));
  const width = Math.round(inputWidth * scale / 2) * 2, height = Math.round(inputHeight * scale / 2) * 2;
  let lastOutput = performance.now(), resizing = false;
  let frames = 0, key = true;
  const canvas = document.createElement('canvas');
  const context = canvas.getContext('2d', {alpha: false});
  const send = data => {
    if (active && socket.readyState === WebSocket.OPEN) {
      socket.send(data);
      if (typeof data !== 'string') lastOutput = performance.now();
    }
  };

  function jpeg() {
    if (!active) return;
    if (encoder && encoder.state !== 'closed') encoder.close();
    encoder = null;
    lastTime = -Infinity;
    canvas.width = width;
    canvas.height = height;
    send(JSON.stringify({type: 'format', codec: 'mjpeg'}));
    onSize(width, height, true);
  }

  // Above the chosen H.264 level's frame-size limit, iOS can accept the
  // configuration yet never output a frame. Keep the native pixels via JPEG.
  const blocks = Math.ceil(width / 16) * Math.ceil(height / 16);
  if (!forceJPEG && blocks <= 36864 && window.VideoEncoder && window.VideoFrame) {
    const pixels = width * height;
    const level = pixels > 2228224 ? '34' : pixels > 921600 ? '2a' : '20';
    const profiles = pixels > 2228224 ? ['4d00', '4200'] : ['4200', '4d00'];
    // A cold hardware encoder probe can take nearly two seconds. Bound the
    // total wait across profiles before falling back to JPEG.
    const deadline = new Promise(resolve => setTimeout(() => resolve(null), 2500));
    for (const profile of profiles) {
      const config = {
        codec: 'avc1.' + profile + level, width, height, framerate: 30,
        bitrate: Math.round(Math.max(1700000, Math.min(pixels * 5.5, 42000000))),
        latencyMode: 'realtime', avc: {format: 'annexb'}
      };
      try {
        const probe = await Promise.race([VideoEncoder.isConfigSupported(config), deadline]);
        if (!probe) break;
        if (!probe.supported) continue;
        encoder = new VideoEncoder({
          output(chunk) {
            if (!encoder || !active) return;
            const bytes = new Uint8Array(chunk.byteLength);
            chunk.copyTo(bytes);
            send(bytes);
          },
          error: jpeg
        });
        encoder.configure(config);
        lastOutput = performance.now();
        send(JSON.stringify({type: 'format', codec: 'h264', profile: config.codec}));
        onSize(width, height, false);
        break;
      } catch {
        if (encoder && encoder.state !== 'closed') encoder.close();
        encoder = null;
      }
    }
  }
  if (!encoder) jpeg();

  const useVideoFrames = Boolean(video.requestVideoFrameCallback);
  function next() {
    callback = useVideoFrames ? video.requestVideoFrameCallback(tick) : requestAnimationFrame(tick);
  }
  let lastCallback = performance.now();
  function tick(now) {
    if (!active) return;
    lastCallback = performance.now();
    next();
    capture(now);
  }
  // An opaque black screen can suppress presentation callbacks in some browsers.
  const backup = setInterval(() => {
    const now = performance.now();
    if (!active) return;
    if (encoder && now - lastOutput > 1500) jpeg();
    if (!encoder || now - lastCallback > 200) capture(now);
  }, 40);
  function capture(now) {
    if (!video.videoWidth || !video.videoHeight || resizing) return;
    if ((video.videoWidth !== inputWidth || video.videoHeight !== inputHeight) && onResize) {
      resizing = true;
      onResize();
      return;
    }
    if (inFlight || socket.bufferedAmount > 1000000 || now - lastTime < (encoder ? 24 : 65)) return;
    lastTime = now;
    if (encoder) {
      if (encoder.encodeQueueSize > 2) return;
      let frame;
      try {
        const timestamp = Math.round(now * 1000);
        frame = new VideoFrame(video, {timestamp});
        // iOS can deliver a rotated sensor buffer on portrait phones.
        if (frame.rotation || frame.flip || frame.codedWidth !== width || frame.codedHeight !== height) {
          frame.close();
          if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
          }
          context.drawImage(video, 0, 0, width, height);
          frame = new VideoFrame(canvas, {timestamp});
        }
        encoder.encode(frame, {keyFrame: key || frames++ % 45 === 0});
        key = false;
      } catch {
        jpeg();
      } finally {
        frame?.close();
      }
    } else {
      sendJPEG();
    }
  }
  async function sendJPEG() {
    inFlight = true;
    try {
      context.drawImage(video, 0, 0, width, height);
      const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', 0.84));
      if (blob && active) send(await blob.arrayBuffer());
    } catch {
      // A camera interrupted during drawImage can recover on the next tick.
    } finally {
      inFlight = false;
    }
  }
  next();
  return {
    requestKey: () => { key = true; },
    fallback: () => { if (encoder) jpeg(); },
    stop() {
      active = false;
      clearInterval(backup);
      if (useVideoFrames) video.cancelVideoFrameCallback(callback);
      else cancelAnimationFrame(callback);
      if (encoder && encoder.state !== 'closed') encoder.close();
      canvas.width = canvas.height = 1;
    }
  };
}
