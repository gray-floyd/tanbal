'use client'

import { useEffect, useRef } from 'react'
import type { ConnectionState } from '@/lib/webrtc'

interface Props {
  stream: MediaStream | null
  fps: number
  onFpsUpdate: (fps: number) => void
  status: ConnectionState
  cameraOn: boolean
}

const statusDot: Record<ConnectionState, string> = {
  idle: 'bg-zinc-500',
  connecting: 'bg-yellow-400',
  connected: 'bg-green-400',
  failed: 'bg-red-500',
}

const statusLabel: Record<ConnectionState, string> = {
  idle: 'Idle',
  connecting: 'Connecting…',
  connected: 'Live',
  failed: 'Failed',
}

export default function VideoFeed({ stream, fps, onFpsUpdate, status, cameraOn }: Props) {
  const videoRef = useRef<HTMLVideoElement>(null)

  useEffect(() => {
    const video = videoRef.current
    if (!video || !stream) return
    video.srcObject = stream
  }, [stream])

  // Count PRESENTED video frames. requestVideoFrameCallback fires once per
  // decoded frame (true ~15fps). The old approach watched video.currentTime on
  // every requestAnimationFrame, but currentTime is a continuous playback clock
  // that advances every rAF — so it reported the display refresh (~60Hz), not
  // the video's frame rate.
  useEffect(() => {
    const video = videoRef.current as (HTMLVideoElement & {
      requestVideoFrameCallback?: (cb: () => void) => number
      cancelVideoFrameCallback?: (h: number) => void
    }) | null
    if (!video || status !== 'connected' || !cameraOn) return
    if (!video.requestVideoFrameCallback) { onFpsUpdate(0); return }

    let frames = 0
    let lastTick = performance.now()
    let handle = 0
    let cancelled = false

    const onFrame = () => {
      if (cancelled) return
      frames++
      const now = performance.now()
      if (now - lastTick >= 1000) {
        onFpsUpdate(Math.round((frames / (now - lastTick)) * 1000))
        frames = 0
        lastTick = now
      }
      handle = video.requestVideoFrameCallback!(onFrame)
    }
    handle = video.requestVideoFrameCallback(onFrame)
    return () => { cancelled = true; video.cancelVideoFrameCallback?.(handle) }
  }, [status, onFpsUpdate, cameraOn])

  return (
    <div className="w-full flex flex-col gap-1.5">
      <div className="w-full bg-zinc-900 rounded-xl overflow-hidden aspect-[4/3] relative">
        <video
          ref={videoRef}
          autoPlay
          playsInline
          className="w-full h-full object-cover"
        />
        {(status !== 'connected' || !cameraOn) && (
          <div className="absolute inset-0 flex items-center justify-center bg-zinc-900">
            <span className="text-zinc-500 text-sm">
              {!cameraOn ? 'Camera off' : statusLabel[status]}
            </span>
          </div>
        )}
      </div>

      <div className="flex items-center justify-between px-1">
        <span className="text-zinc-600 text-xs tabular-nums">
          {status === 'connected' ? `${fps} fps` : '—'}
        </span>
        <div className="flex items-center gap-1.5">
          <div className={`w-1.5 h-1.5 rounded-full ${statusDot[status]}`} />
          <span className="text-zinc-600 text-xs">{statusLabel[status]}</span>
        </div>
      </div>
    </div>
  )
}
