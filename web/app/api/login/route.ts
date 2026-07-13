import { AUTH_COOKIE, authToken } from '@/lib/auth'

export const dynamic = 'force-dynamic'

export async function POST(req: Request) {
  const { password } = await req.json().catch(() => ({ password: '' }))
  const expected = process.env.SITE_PASSWORD || ''

  if (!expected || password !== expected) {
    return Response.json({ ok: false }, { status: 401 })
  }

  const token = await authToken(expected)
  return new Response(JSON.stringify({ ok: true }), {
    status: 200,
    headers: {
      'Content-Type': 'application/json',
      'Set-Cookie': `${AUTH_COOKIE}=${token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000`,
    },
  })
}
