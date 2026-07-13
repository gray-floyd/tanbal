'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import VideoFeed from '@/components/VideoFeed'
import Teleop from '@/components/Teleop'
import Battery from '@/components/Battery'
import { connect, sendControl, shutdown } from '@/lib/webrtc'
import type { ConnectionState } from '@/lib/webrtc'

export default function Page() {
  const [stream, setStream] = useState<MediaStream | null>(null)
  const [status, setStatus] = useState<ConnectionState>('idle')
  const [fps, setFps] = useState(0)
  const [teleop, setTeleop] = useState(false)
  const [speaker, setSpeaker] = useState(false) // hear the doll's mic — default off
  const [confirmOff, setConfirmOff] = useState(false)
  const [hasMic, setHasMic] = useState(true)

  const localStreamRef = useRef<MediaStream | null>(null)
  const audioRef = useRef<HTMLAudioElement | null>(null)
  const teleopRef = useRef(false)
  const speakerRef = useRef(false)

  useEffect(() => {
    // Dedicated audio element for the doll's mic (avoids the video autoplay block).
    const audio = new Audio()
    audio.autoplay = true
    audio.muted = true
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
      .then(({ localStream }) => {
        localStreamRef.current = localStream
        setHasMic(localStream !== null)
      })
      .catch((e) => {
        console.error('connect failed:', e?.name, e?.message)
        setStatus('failed')
      })
  }, [])

  // Hear the doll only when the speaker is on AND not teleoping (else you hear
  // your own voice come back through the doll's mic — no echo cancellation).
  const applyPlayback = useCallback(() => {
    if (audioRef.current) audioRef.current.muted = !(speakerRef.current && !teleopRef.current)
  }, [])

  const startTeleop = useCallback(() => {
    if (status !== 'connected' || teleopRef.current) return
    teleopRef.current = true
    setTeleop(true)
    localStreamRef.current?.getAudioTracks().forEach(t => { t.enabled = true })
    applyPlayback()
    sendControl({ device_speaker: true })
    navigator.vibrate?.(10)
  }, [status, applyPlayback])

  const stopTeleop = useCallback(() => {
    if (!teleopRef.current) return
    teleopRef.current = false
    setTeleop(false)
    localStreamRef.current?.getAudioTracks().forEach(t => { t.enabled = false })
    applyPlayback()
    sendControl({ device_speaker: false })
  }, [applyPlayback])

  const toggleSpeaker = useCallback(() => {
    const next = !speakerRef.current
    speakerRef.current = next
    setSpeaker(next)
    applyPlayback()
    sendControl({ device_mic: next })
  }, [applyPlayback])

  return (
    <main className="min-h-screen bg-black flex items-start justify-center">
      <div className="w-full max-w-[390px] min-h-screen flex flex-col bg-black px-4 py-6">
        {/* top bar: battery left, speaker + power right */}
        <div className="flex items-center pb-8">
          <Battery />
          <div className="flex-1" />
          <button
            onClick={toggleSpeaker}
            aria-label="Toggle hearing the doll"
            className="w-8 h-8 flex items-center justify-center text-zinc-500"
          >
            {speaker ? <SpeakerIcon /> : <SpeakerOffIcon />}
          </button>
          <button
            onClick={() => setConfirmOff(true)}
            aria-label="Power off"
            className="w-8 h-8 flex items-center justify-center text-zinc-600"
          >
            <PowerIcon />
          </button>
        </div>

        <VideoFeed stream={stream} fps={fps} onFpsUpdate={setFps} status={status} cameraOn />

        <div className="flex-1" />

        <Teleop
          active={teleop}
          disabled={status !== 'connected' || !hasMic}
          onStart={startTeleop}
          onStop={stopTeleop}
        />
        {!hasMic && (
          <p className="pb-2 text-center text-xs text-zinc-600">
            Mic blocked — view-only. Allow microphone access to teleop.
          </p>
        )}
      </div>

      {confirmOff && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 px-6"
             onClick={() => setConfirmOff(false)}>
          <div className="w-full max-w-[300px] rounded-2xl bg-zinc-900 p-5 text-center"
               onClick={(e) => e.stopPropagation()}>
            <p className="text-white text-[15px] font-semibold">Shut down Tanbal?</p>
            <p className="text-zinc-500 text-[13px] mt-1">It will need power reconnected to boot again.</p>
            <div className="mt-5 flex gap-2">
              <button
                onClick={() => setConfirmOff(false)}
                className="flex-1 rounded-xl bg-zinc-800 py-2.5 text-sm font-medium text-zinc-300"
              >
                Cancel
              </button>
              <button
                onClick={() => { setConfirmOff(false); shutdown() }}
                className="flex-1 rounded-xl bg-red-500 py-2.5 text-sm font-semibold text-white"
              >
                Shut Down
              </button>
            </div>
          </div>
        </div>
      )}
    </main>
  )
}

function SpeakerIcon() {
  return (
    <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
      <polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5" />
      <path d="M15.54 8.46a5 5 0 0 1 0 7.07" />
      <path d="M19.07 4.93a10 10 0 0 1 0 14.14" />
    </svg>
  )
}

function SpeakerOffIcon() {
  return (
    <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
      <polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5" />
      <line x1="23" y1="9" x2="17" y2="15" />
      <line x1="17" y1="9" x2="23" y2="15" />
    </svg>
  )
}

function PowerIcon() {
  return (
    <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
      <path d="M18.36 6.64a9 9 0 1 1-12.73 0" />
      <line x1="12" y1="2" x2="12" y2="12" />
    </svg>
  )
}
