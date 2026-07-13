// Shared password gate. Runs in both the edge runtime (proxy.ts) and Node
// (route handler), so it uses Web Crypto (available in both). The cookie holds
// a hash of the password, not the password itself.
export const AUTH_COOKIE = 'tanbal_auth'

export async function authToken(password: string): Promise<string> {
  const data = new TextEncoder().encode('tanbal-gate:' + password)
  const buf = await crypto.subtle.digest('SHA-256', data)
  return Array.from(new Uint8Array(buf)).map(b => b.toString(16).padStart(2, '0')).join('')
}
