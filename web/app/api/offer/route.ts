import { forward } from '@/lib/pi'

export const dynamic = 'force-dynamic'

export async function POST(req: Request) {
  const body = await req.text()
  return forward('/offer', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body,
  })
}
