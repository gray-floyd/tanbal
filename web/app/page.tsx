'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import VideoFeed from '@/components/VideoFeed'
import Controls from '@/components/Controls'
import Battery from '@/components/Battery'
import { connect, sendControl } from '@/lib/webrtc'
import type { ConnectionState } from '@/lib/webrtc'

export default function Page() {
  const [stream, setStream] = useState<MediaStream | null>(null)
  const [status, setStatus] = useState<ConnectionState>('idle')
  const [fps, setFps] = useState(0)
  const [eye, setEye] = useState(true)
  const [mic, setMic] = useState(true)      // browser mic -> device speaker
  const [speaker, setSpeaker] = useState(true)  // device mic -> browser
  const localStreamRef = useRef<MediaStream | null>(null)
  const audioRef = useRef<HTMLAudioElement | null>(null)

  useEffect(() => {
    // dedicated audio element for device mic — avoids browser autoplay block on video
    const audio = new Audio()
    audio.autoplay = true
    audioRef.current = audio
    return () => { audio.srcObject = null }
  }, [])

  useEffect(() => {
    setStatus('connecting')
    connect({
      onVideoStream: setStream,
      onAudioTrack: (track) => {
        if (audioRef.current) {
          audioRef.current.srcObject = new MediaStream([track])
          audioRef.current.play().catch(() => {})
        }
      },
      onStateChange: setStatus,
    })
      .then(({ localStream }) => { localStreamRef.current = localStream })
      .catch((e) => {
        console.error('connect failed:', e?.name, e?.message)
        setStatus('failed')
      })
  }, [])

  const toggleEye = useCallback(async () => {
    const next = !eye
    setEye(next)
    await sendControl({ camera: next })
  }, [eye])

  const toggleMic = useCallback(async () => {
    const next = !mic
    setMic(next)
    localStreamRef.current?.getAudioTracks().forEach(t => { t.enabled = next })
    await sendControl({ device_speaker: next })
  }, [mic])

  const toggleSpeaker = useCallback(async () => {
    const next = !speaker
    setSpeaker(next)
    if (audioRef.current) audioRef.current.muted = !next
    await sendControl({ device_mic: next })
  }, [speaker])

  const handleFps = useCallback((f: number) => setFps(f), [])

  return (
    <main className="min-h-screen bg-black flex items-start justify-center">
      <div className="w-full max-w-[390px] min-h-screen flex flex-col bg-black px-4 py-6">
        <div className="flex justify-start pb-8">
          <Battery />
        </div>
        <VideoFeed
          stream={stream}
          fps={fps}
          onFpsUpdate={handleFps}
          status={status}
          cameraOn={eye}
        />
        <Controls
          eyeOn={eye}
          micOn={mic}
          speakerOn={speaker}
          onEye={toggleEye}
          onMic={toggleMic}
          onSpeaker={toggleSpeaker}
          disabled={status !== 'connected'}
        />
      </div>
    </main>
  )
}
