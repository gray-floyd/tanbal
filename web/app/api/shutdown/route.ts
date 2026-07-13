import { forward } from '@/lib/pi'

export const dynamic = 'force-dynamic'

export async function POST() {
  return forward('/shutdown', { method: 'POST' })
}
