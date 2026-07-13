// The browser only talks to this same origin (/api/*); the Next server proxies
// to the Pi's C++ WebRTC server. Media flows peer-to-peer browser<->Pi via STUN.

export type ConnectionState = 'idle' | 'connecting' | 'connected' | 'failed'

interface Handlers {
  onVideoStream: (stream: MediaStream) => void
  onAudioTrack: (track: MediaStreamTrack) => void
  onStateChange: (state: ConnectionState) => void
}

export interface Connection {
  pc: RTCPeerConnection
  localStream: MediaStream | null // null = no mic permission (view-only)
}

export async function connect(handlers: Handlers): Promise<Connection> {
  const pc = new RTCPeerConnection({
    iceServers: [{ urls: 'stun:stun.l.google.com:19302' }],
  })

  // Mic is OPTIONAL — denied permission must not block watching the video.
  // When granted it starts DISABLED; half-duplex teleop enables it only while
  // held (the Whisplay has no echo cancellation).
  let localStream: MediaStream | null = null
  try {
    localStream = await navigator.mediaDevices.getUserMedia({ audio: true, video: false })
  } catch {
    console.warn('mic unavailable — connecting view-only (teleop disabled)')
  }
  const micTrack = localStream?.getAudioTracks()[0]
  if (micTrack) micTrack.enabled = false

  // Explicit transceivers so the SDP offer has both m-sections the C++ server
  // expects — audio (sendrecv with mic, recvonly without), video recvonly.
  if (micTrack) {
    pc.addTransceiver(micTrack, { direction: 'sendrecv' })
  } else {
    pc.addTransceiver('audio', { direction: 'recvonly' })
  }
  pc.addTransceiver('video', { direction: 'recvonly' })

  pc.ontrack = ({ track }) => {
    if (track.kind === 'video') {
      handlers.onVideoStream(new MediaStream([track]))
    } else if (track.kind === 'audio') {
      handlers.onAudioTrack(track)
    }
  }

  pc.onconnectionstatechange = () => {
    const map: Record<string, ConnectionState> = {
      new: 'idle',
      connecting: 'connecting',
      connected: 'connected',
      disconnected: 'failed',
      failed: 'failed',
      closed: 'idle',
    }
    handlers.onStateChange(map[pc.connectionState] ?? 'idle')
  }

  const offer = await pc.createOffer()
  await pc.setLocalDescription(offer)

  // Non-trickle server: wait for all ICE candidates before sending the offer.
  await new Promise<void>(resolve => {
    if (pc.iceGatheringState === 'complete') return resolve()
    pc.addEventListener('icegatheringstatechange', () => {
      if (pc.iceGatheringState === 'complete') resolve()
    })
  })

  const res = await fetch('/api/offer', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ sdp: pc.localDescription!.sdp, type: pc.localDescription!.type }),
  })
  if (!res.ok) throw new Error(`offer failed: ${res.status}`)
  await pc.setRemoteDescription(await res.json())

  return { pc, localStream }
}

export async function sendControl(payload: {
  camera?: boolean
  device_mic?: boolean
  device_speaker?: boolean
}): Promise<void> {
  try {
    await fetch('/api/control', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    })
  } catch {
    // best-effort — local state already applied
  }
}

export async function shutdown(): Promise<void> {
  try {
    await fetch('/api/shutdown', { method: 'POST' })
  } catch {
    // best-effort
  }
}
