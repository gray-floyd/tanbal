// Server-side only. The Next server (on the Mac, on the Pi's LAN) forwards
// signaling/control/battery/shutdown to the C++ server so the browser only ever
// talks to this same origin — no mixed-content, no CORS, no auth in the browser.
// WebRTC *media* still flows peer-to-peer browser<->Pi via STUN.
export const PI_URL = process.env.PI_URL || 'http://10.0.0.227:8081'

/** Proxy a request to the Pi's C++ server and pass its response straight back. */
export async function forward(path: string, init: RequestInit = {}): Promise<Response> {
  try {
    const res = await fetch(`${PI_URL}${path}`, {
      ...init,
      signal: AbortSignal.timeout(25_000),
    })
    const body = await res.text()
    return new Response(body, {
      status: res.status,
      headers: { 'Content-Type': res.headers.get('content-type') || 'application/json' },
    })
  } catch (e) {
    return Response.json(
      { error: `pi unreachable: ${(e as Error).message}` },
      { status: 502 },
    )
  }
}
