'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import VideoFeed from '@/components/VideoFeed'
import Teleop from '@/components/Teleop'
import Battery from '@/components/Battery'
import TanbalSheet from '@/components/TanbalSheet'
import { connect, sendControl, shutdown } from '@/lib/webrtc'
import type { ConnectionState } from '@/lib/webrtc'

export default function Page() {
  const [stream, setStream] = useState<MediaStream | null>(null)
  const [status, setStatus] = useState<ConnectionState>('idle')
  const [fps, setFps] = useState(0)
  const [teleop, setTeleop] = useState(false)
  const [listen, setListen] = useState(false)          // hear the doll (phone playback) — default off
  const [robotMic, setRobotMic] = useState(false)       // doll's ears (device_mic) — default off
  const [robotSpeaker, setRobotSpeaker] = useState(false) // doll's voice (device_speaker) — default off
  const [tanbalOpen, setTanbalOpen] = useState(false)
  const [confirmOff, setConfirmOff] = useState(false)
  const [hasMic, setHasMic] = useState(true)

  const localStreamRef = useRef<MediaStream | null>(null)
  const audioRef = useRef<HTMLAudioElement | null>(null)
  const teleopRef = useRef(false)
  const listenRef = useRef(false)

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
        // Sync the doll's mic/speaker to the current toggles (server defaults on).
        sendControl({ device_mic: robotMic, device_speaker: robotSpeaker })
      })
      .catch((e) => {
        console.error('connect failed:', e?.name, e?.message)
        setStatus('failed')
      })
  }, [])

  // PHONE SIDE — hear the doll only when Listen is on AND not teleoping (else you
  // hear your own voice back through the doll's mic — no echo cancellation).
  const applyPlayback = useCallback(() => {
    if (audioRef.current) audioRef.current.muted = !(listenRef.current && !teleopRef.current)
  }, [])

  const toggleListen = useCallback(() => {
    const next = !listenRef.current
    listenRef.current = next
    setListen(next)
    applyPlayback()
  }, [applyPlayback])

  const startTeleop = useCallback(() => {
    if (status !== 'connected' || teleopRef.current) return
    teleopRef.current = true
    setTeleop(true)
    localStreamRef.current?.getAudioTracks().forEach(t => { t.enabled = true })
    applyPlayback()
    navigator.vibrate?.(10)
  }, [status, applyPlayback])

  const stopTeleop = useCallback(() => {
    if (!teleopRef.current) return
    teleopRef.current = false
    setTeleop(false)
    localStreamRef.current?.getAudioTracks().forEach(t => { t.enabled = false })
    applyPlayback()
  }, [applyPlayback])

  // ROBOT SIDE — the doll's own hardware (server mutes the matching branch).
  const toggleRobotMic = useCallback(() => {
    setRobotMic(prev => { const next = !prev; sendControl({ device_mic: next }); return next })
  }, [])

  const toggleRobotSpeaker = useCallback(() => {
    setRobotSpeaker(prev => { const next = !prev; sendControl({ device_speaker: next }); return next })
  }, [])

  const robotOff = !robotMic || !robotSpeaker
  // Contradictions: an action that can't do anything because the doll side is off.
  const teleopUnheard = teleop && !robotSpeaker   // talking, but the doll can't speak
  const listenSilent = listen && !robotMic        // listening, but the doll isn't hearing

  return (
    <main className="min-h-screen bg-black flex items-start justify-center">
      <div className="w-full max-w-[390px] min-h-screen flex flex-col bg-black px-4 py-6">
        {/* top bar: battery (left) — Tanbal, Listen, Power (right) */}
        <div className="flex items-center pb-8">
          <Battery />
          <div className="flex-1" />
          <button
            onClick={() => setTanbalOpen(true)}
            aria-label="Tanbal controls"
            className="relative w-9 h-9 flex items-center justify-center text-zinc-300"
          >
            <BearIcon />
            {robotOff && <span className="absolute right-1 top-1 h-2 w-2 rounded-full bg-orange-500" />}
          </button>
          <button
            onClick={toggleListen}
            aria-label="Listen to the doll"
            className={`w-9 h-9 flex items-center justify-center ${listen ? 'text-green-400' : 'text-zinc-500'}`}
          >
            {listen ? <HeadphonesIcon /> : <HeadphonesOffIcon />}
          </button>
          <button
            onClick={() => setConfirmOff(true)}
            aria-label="Power off"
            className="w-9 h-9 flex items-center justify-center text-zinc-600"
          >
            <PowerIcon />
          </button>
        </div>

        <VideoFeed stream={stream} fps={fps} onFpsUpdate={setFps} status={status} cameraOn />

        {/* No transcript/AI on web, so Teleop sits right under the video. */}
        <div className="mt-8 flex flex-col">
          {(teleopUnheard || listenSilent) && (
            <button
              onClick={teleopUnheard ? toggleRobotSpeaker : toggleRobotMic}
              className="mx-auto mb-3 flex items-center gap-2 rounded-full bg-amber-500/15 px-3.5 py-2 text-[12.5px] text-amber-400"
            >
              <span className="h-1.5 w-1.5 rounded-full bg-amber-400" />
              {teleopUnheard ? "Doll speaker is off — you won't be heard" : 'Doll mic is off — nothing to hear'}
              <span className="font-semibold underline underline-offset-2">Turn on</span>
            </button>
          )}

          <Teleop
            active={teleop}
            disabled={status !== 'connected' || !hasMic}
            onStart={startTeleop}
            onStop={stopTeleop}
          />
          {!hasMic && (
            <p className="text-center text-xs text-zinc-600">
              Mic blocked — view-only. Allow microphone access to teleop.
            </p>
          )}
        </div>
      </div>

      <TanbalSheet
        open={tanbalOpen}
        onClose={() => setTanbalOpen(false)}
        items={[
          { key: 'speaker', label: 'Speaker', sublabel: "Doll's voice", on: robotSpeaker, onToggle: toggleRobotSpeaker },
          { key: 'mic', label: 'Mic', sublabel: "Doll's ears", on: robotMic, onToggle: toggleRobotMic },
        ]}
      />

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

function BearIcon() {
  return (
    <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6">
      <circle cx="6.5" cy="6" r="2.4" />
      <circle cx="17.5" cy="6" r="2.4" />
      <circle cx="12" cy="13" r="7" />
      <circle cx="9.3" cy="12" r="0.9" fill="currentColor" stroke="none" />
      <circle cx="14.7" cy="12" r="0.9" fill="currentColor" stroke="none" />
      <path d="M10.4 15.4a2.2 2.2 0 0 0 3.2 0" strokeLinecap="round" />
    </svg>
  )
}

function HeadphonesIcon() {
  return (
    <svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
      <path d="M3 14v-2a9 9 0 0 1 18 0v2" />
      <rect x="2.5" y="14" width="4" height="6" rx="1.5" />
      <rect x="17.5" y="14" width="4" height="6" rx="1.5" />
    </svg>
  )
}

function HeadphonesOffIcon() {
  return (
    <svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
      <path d="M3 14v-2a9 9 0 0 1 14.5-7.1" />
      <rect x="2.5" y="14" width="4" height="6" rx="1.5" />
      <rect x="17.5" y="14" width="4" height="6" rx="1.5" />
      <line x1="2" y1="2" x2="22" y2="22" />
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
