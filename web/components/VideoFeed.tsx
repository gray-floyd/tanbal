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

  // Count actual video frames by watching currentTime changes
  useEffect(() => {
    const video = videoRef.current
    if (!video || status !== 'connected' || !cameraOn) return

    let frames = 0
    let lastVideoTime = -1
    let lastTick = performance.now()
    let rafId: number

    const tick = () => {
      if (video.currentTime !== lastVideoTime) {
        frames++
        lastVideoTime = video.currentTime
      }
      const now = performance.now()
      if (now - lastTick >= 1000) {
        onFpsUpdate(Math.round((frames / (now - lastTick)) * 1000))
        frames = 0
        lastTick = now
      }
      rafId = requestAnimationFrame(tick)
    }

    rafId = requestAnimationFrame(tick)
    return () => cancelAnimationFrame(rafId)
  }, [status, onFpsUpdate])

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
