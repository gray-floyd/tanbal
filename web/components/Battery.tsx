'use client'

import { useEffect, useState } from 'react'

const PI_URL = process.env.NEXT_PUBLIC_PI_URL ?? 'http://10.0.0.227:8080'

export default function Battery() {
  const [pct, setPct] = useState<number | null>(null)
  const [charging, setCharging] = useState(false)

  useEffect(() => {
    let alive = true
    const poll = async () => {
      try {
        const r = await fetch(`${PI_URL}/battery`)
        if (!r.ok) throw new Error()
        const j = await r.json()
        if (alive) {
          setPct(Math.max(0, Math.min(100, j.percent)))
          setCharging(!!j.charging)
        }
      } catch {
        if (alive) setPct(null)
      }
    }
    poll()
    const id = setInterval(poll, 30_000)
    return () => {
      alive = false
      clearInterval(id)
    }
  }, [])

  if (pct === null) return null

  const fill = pct <= 20 ? '#FF3B30' : '#34C759'
  const bodyW = 34
  const fillW = Math.max(2, (bodyW - 4) * (pct / 100))

  return (
    <div className="flex items-center gap-1" title={charging ? `${pct}% — charging` : `${pct}%`}>
      {charging && (
        <svg width="9" height="13" viewBox="0 0 10 14" aria-hidden>
          <path d="M6 0L0 8h3.5L4 14l6-8H6.5L6 0z" fill="#34C759" />
        </svg>
      )}
      <svg width="43" height="19" viewBox="0 0 43 19" role="img" aria-label={`Battery ${pct}%`}>
        <rect x="0.5" y="2.25" width={bodyW} height="14.5" rx="4" fill="none" stroke="rgba(255,255,255,0.5)" strokeWidth="1.3" />
        <path d="M36 7v5c1.6-.4 2.5-1.3 2.5-2.5S37.6 7.4 36 7z" fill="rgba(255,255,255,0.5)" />
        <rect x="2.5" y="4.25" width={fillW} height="10.5" rx="2.5" fill={fill} />
        <text x={2 + bodyW / 2} y="13.3" textAnchor="middle" fontSize="9.5" fontWeight="700" fill="#fff">
          {pct}
        </text>
      </svg>
    </div>
  )
}
