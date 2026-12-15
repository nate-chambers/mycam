"""Decode one camera at a time. All calls run on the same worker thread."""
from io import BytesIO
import logging

import av
import numpy as np
import pyvirtualcam


class Camera:
    def __init__(self):
        self.decoder = self.output = self.frame = None
        self.format = self.nv12 = None
        self.enabled = True
        self.fps = 30
        self.error = ""

    def configure(self, codec, fps=30, large_video=False):
        self.reset()
        self.fps = fps
        self.decoder = av.CodecContext.create(codec, "r")
        self.decoder.thread_count = 4
        # 4K H.264 can arrive as one slice per picture. Decode pictures in
        # parallel there, avoiding the extra three-frame delay at 1080p.
        self.decoder.thread_type = "FRAME" if large_video else "SLICE"

    def close_output(self):
        if self.output:
            self.output.close()
            self.output = None
        self.error = ""

    def toggle(self, enabled):
        self.enabled = enabled
        self.close_output()

    def reset(self):
        self.close_output()
        self.decoder = self.frame = self.format = self.nv12 = None

    def pixels(self, frame):
        if frame.format.name != "yuv420p" or min(frame.width, frame.height) < 1440:
            return frame.to_ndarray(format="nv12")
        # Direct planar-to-NV12 copy into a reusable buffer. Source strides
        # include alignment padding, especially with portrait video.
        h, w = frame.height, frame.width
        if self.nv12 is None:
            self.nv12 = np.empty((h * 3 // 2, w), np.uint8)
        dest = self.nv12
        for plane, target in zip(frame.planes, (dest[:h], dest[h:, ::2], dest[h:, 1::2])):
            source = np.frombuffer(plane, np.uint8).reshape(-1, plane.line_size)
            target[:] = source[:target.shape[0], :target.shape[1]]
        return dest

    def push(self, packet):
        if not self.decoder:
            return None
        frames = self.decoder.decode(av.Packet(packet))
        if not frames:
            return None
        frame = self.frame = frames[-1]
        size = frame.width, frame.height
        if self.format != size:
            self.close_output()
            self.format = size
            self.nv12 = None

        if self.enabled and not self.error:
            try:
                if self.output is None:
                    self.output = pyvirtualcam.Camera(
                        *size, fps=self.fps, fmt=pyvirtualcam.PixelFormat.NV12, backend="obs")
                self.output.send(self.pixels(frame))
            except Exception:
                logging.exception("Could not send to OBS Virtual Camera")
                self.close_output()
                self.error = "Close other virtual camera senders and retry."
        return size

    def snapshot(self):
        if not self.frame:
            return None
        image = BytesIO()
        self.frame.to_image().save(image, "JPEG", quality=95)
        return image.getvalue()
