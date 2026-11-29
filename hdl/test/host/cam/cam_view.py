#!/usr/bin/env python3
"""Live view of the camera JPEG stream: reassembles the UDP datagrams and plays complete frames with ffplay.

Run inside `nix develop ./nix` (ffplay comes from ffmpeg-full), start streaming with `cam_stream 1`:

    python3 hdl/test/host/cam/cam_view.py
    python3 hdl/test/host/cam/cam_view.py --scale 960x540 --save-every 30 --output cam-rx

Incomplete frames are dropped, the window shows the newest complete frame. Closing the window ends the viewer.
"""

import argparse
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'udp'))
from recv_jpeg import Frame, parse_packet  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--bind', default='0.0.0.0')
    parser.add_argument('--port', type=int, default=5001)
    parser.add_argument('--scale', default='1280x720', help='window size WxH')
    parser.add_argument('--save-every', type=int, default=0, help='also save every n-th complete frame, 0 saves none')
    parser.add_argument('--output', type=Path, default=Path('cam-rx'))
    parser.add_argument('--buffer', type=int, default=16 * 1024 * 1024)
    args = parser.parse_args()
    #SIGTERM ends the viewer like Ctrl-C, so the ffplay window closes with it
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    width, height = (int(v) for v in args.scale.lower().split('x'))
    if args.save_every:
        args.output.mkdir(parents=True, exist_ok=True)

    player = subprocess.Popen([
        'ffplay', '-loglevel', 'error', '-nostats', '-fflags', 'nobuffer', '-flags', 'low_delay',
        '-probesize', '32', '-analyzeduration', '0', '-f', 'mjpeg', '-framerate', '60', '-i', 'pipe:0',
        '-x', str(width), '-y', str(height), '-window_title', 'BlueJPEG camera',
    ], stdin=subprocess.PIPE)

    frames = {}
    shown = 0
    incomplete = 0
    window_start = time.monotonic()
    window_frames = 0
    window_bytes = 0
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
        udp.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, args.buffer)
        udp.bind((args.bind, args.port))
        udp.settimeout(0.25)
        print(f'Listening on {args.bind}:{args.port}', flush=True)
        try:
            while player.poll() is None:
                try:
                    packet, _peer = udp.recvfrom(65535)
                except socket.timeout:
                    continue
                try:
                    frame_id, sequence, last, payload = parse_packet(packet)
                    frame = frames.setdefault(frame_id, Frame())
                    frame.add(sequence, last, payload)
                except ValueError:
                    continue
                if not frame.complete():
                    continue
                jpeg = frame.jpeg()
                #frames older than the completed one will not finish any more
                for key in [k for k in frames if (frame_id - k) & 0xffff < 0x8000]:
                    if key != frame_id:
                        incomplete += 1
                    del frames[key]
                if jpeg[:2] != b'\xff\xd8' or jpeg[-2:] != b'\xff\xd9':
                    incomplete += 1
                    continue
                player.stdin.write(jpeg)
                player.stdin.flush()
                shown += 1
                window_frames += 1
                window_bytes += len(jpeg)
                if args.save_every and shown % args.save_every == 0:
                    (args.output / f'frame_{frame_id:05d}.jpg').write_bytes(jpeg)
                now = time.monotonic()
                if now - window_start >= 1:
                    rate = window_frames / (now - window_start)
                    print(f'{shown} frames, {rate:.2f} fps, {window_bytes / max(window_frames, 1) / 1024:.0f} KiB/frame, {incomplete} incomplete', flush=True)
                    window_start, window_frames, window_bytes = now, 0, 0
        except (KeyboardInterrupt, BrokenPipeError):
            pass
        finally:
            if player.poll() is None:
                player.terminate()
            player.wait()


if __name__ == '__main__':
    main()
