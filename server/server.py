from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

from .webrtc import WebRTCManager


class OfferRequest(BaseModel):
    sdp: str
    type: str


class ControlRequest(BaseModel):
    camera: bool | None = None
    device_mic: bool | None = None
    device_speaker: bool | None = None


class Server:
    def __init__(self, width: int = 640, height: int = 480, framerate: int = 15,
                 mic_gain: float = 2.0):
        self._manager = WebRTCManager(width=width, height=height, framerate=framerate,
                                      mic_gain=mic_gain)
        self.app = self._build_app()

    def _build_app(self) -> FastAPI:
        manager = self._manager

        @asynccontextmanager
        async def lifespan(_: FastAPI):
            yield
            await manager.shutdown()

        app = FastAPI(lifespan=lifespan)
        app.add_middleware(
            CORSMiddleware,
            allow_origins=["*"],
            allow_methods=["*"],
            allow_headers=["*"],
        )

        @app.post("/offer")
        async def offer(req: OfferRequest):
            return await manager.handle_offer(req.sdp, req.type)

        @app.post("/control")
        async def control(req: ControlRequest):
            await manager.apply_control(req.camera, req.device_mic, req.device_speaker)
            return {"ok": True}

        @app.get("/health")
        async def health():
            return {"ok": True}

        return app
