import { NextResponse } from 'next/server'
import type { NextRequest } from 'next/server'
import { AUTH_COOKIE, authToken } from '@/lib/auth'

// Next.js 16: "Middleware" is now "Proxy" (proxy.ts). Password gate — the app
// exposes the doll's mic and a power-off button, so require a password (no
// username). Unauthed page requests go to /login; unauthed API calls get 401.
export async function proxy(req: NextRequest) {
  const { pathname } = req.nextUrl

  // The login screen and its endpoint must be reachable without a cookie.
  if (pathname === '/login' || pathname === '/api/login') return NextResponse.next()

  const password = process.env.SITE_PASSWORD || ''
  if (!password) return NextResponse.next() // gate disabled if no password set

  const cookie = req.cookies.get(AUTH_COOKIE)?.value
  if (cookie && cookie === (await authToken(password))) return NextResponse.next()

  if (pathname.startsWith('/api/')) {
    return new NextResponse('unauthorized', { status: 401 })
  }
  const url = req.nextUrl.clone()
  url.pathname = '/login'
  url.search = ''
  return NextResponse.redirect(url)
}

export const config = {
  matcher: ['/((?!_next/static|_next/image|favicon.ico).*)'],
}
