const PI_URL = process.env.NEXT_PUBLIC_PI_URL ?? 'http://10.0.0.227:8080'

export type ConnectionState = 'idle' | 'connecting' | 'connected' | 'failed'

interface Handlers {
  onVideoStream: (stream: MediaStream) => void
  onAudioTrack: (track: MediaStreamTrack) => void
  onStateChange: (state: ConnectionState) => void
}

export interface Connection {
  pc: RTCPeerConnection
  localStream: MediaStream
}

export async function connect(handlers: Handlers): Promise<Connection> {
  const pc = new RTCPeerConnection({
    iceServers: [{ urls: 'stun:stun.l.google.com:19302' }],
  })

  const localStream = await navigator.mediaDevices.getUserMedia({ audio: true, video: false })
  const micTrack = localStream.getAudioTracks()[0]

  // Explicit transceivers so the SDP offer includes m-sections for both
  // directions aiortc expects — audio sendrecv (mic both ways), video recvonly
  pc.addTransceiver(micTrack, { direction: 'sendrecv' })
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

  // aiortc requires all ICE candidates gathered before processing the offer
  await new Promise<void>(resolve => {
    if (pc.iceGatheringState === 'complete') return resolve()
    pc.addEventListener('icegatheringstatechange', () => {
      if (pc.iceGatheringState === 'complete') resolve()
    })
  })

  const res = await fetch(`${PI_URL}/offer`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ sdp: pc.localDescription!.sdp, type: pc.localDescription!.type }),
  })
  await pc.setRemoteDescription(await res.json())

  return { pc, localStream }
}

export async function sendControl(payload: {
  camera?: boolean
  device_mic?: boolean
  device_speaker?: boolean
}): Promise<void> {
  try {
    await fetch(`${PI_URL}/control`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    })
  } catch {
    // best-effort — local state already toggled, server will sync on reconnect
  }
}
