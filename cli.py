#!/usr/bin/env python3
import argparse
import logging
import sys

import uvicorn

from server import Server

LOG_FILE = "/var/log/tanbal.log"


def main():
    parser = argparse.ArgumentParser(description="Tanbal streaming server")
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--width", type=int, default=640)
    parser.add_argument("--height", type=int, default=480)
    parser.add_argument("--fps", type=int, default=15)
    parser.add_argument("--mic-gain", type=float, default=2.0,
                        help="digital make-up gain for the mic (analog PGA is already maxed)")
    parser.add_argument("--log-level", default="info")
    args = parser.parse_args()

    handlers: list[logging.Handler] = [logging.StreamHandler(sys.stdout)]
    try:
        handlers.append(logging.FileHandler(LOG_FILE))
    except PermissionError:
        pass  # fall back to stdout only if no write access

    logging.basicConfig(
        level=args.log_level.upper(),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
        handlers=handlers,
    )

    from server.audio import setup_capture_mixer
    setup_capture_mixer()

    server = Server(width=args.width, height=args.height, framerate=args.fps,
                    mic_gain=args.mic_gain)
    uvicorn.run(server.app, host=args.host, port=args.port, log_level=args.log_level)


if __name__ == "__main__":
    main()
