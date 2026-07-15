// Server-side only. The Next server proxies signaling/control/battery/shutdown
// to the doll's C++ server so the browser only ever talks to this same origin
// (no mixed-content, no CORS, no auth in the browser).
//
// We reach the doll through ITS OWN ngrok tunnel — a stable public address —
// so the web app keeps working wherever the doll is (home, office, ...) rather
// than being tied to a LAN IP that changes with the network. WebRTC *media*
// still flows peer-to-peer browser<->Pi via STUN.
export const PI_URL = process.env.PI_URL || 'http://10.0.0.227:8081'
const PI_AUTH = process.env.PI_AUTH || '' // "Basic <base64 user:pass>" for the tunnel's gate

export async function forward(path: string, init: RequestInit = {}): Promise<Response> {
  const headers = new Headers(init.headers)
  if (PI_AUTH) headers.set('Authorization', PI_AUTH)
  headers.set('ngrok-skip-browser-warning', 'true') // bypass ngrok's interstitial
  try {
    const res = await fetch(`${PI_URL}${path}`, {
      ...init,
      headers,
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
