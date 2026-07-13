'use client'

import { useRef, useState } from 'react'

export default function Login() {
  const inputRef = useRef<HTMLInputElement>(null)
  const [error, setError] = useState(false)
  const [busy, setBusy] = useState(false)

  async function submit(e: React.FormEvent) {
    e.preventDefault()
    // Read straight from the input so browser autofill / password managers work
    // even when React's onChange didn't fire.
    const password = inputRef.current?.value ?? ''
    if (!password) {
      setError(true)
      return
    }
    setBusy(true)
    setError(false)
    try {
      const r = await fetch('/api/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ password }),
      })
      if (r.ok) {
        window.location.href = '/'
      } else {
        setError(true)
        setBusy(false)
      }
    } catch {
      setError(true)
      setBusy(false)
    }
  }

  return (
    <main className="min-h-screen bg-black flex items-center justify-center px-6">
      <form onSubmit={submit} className="w-full max-w-[300px] flex flex-col gap-3">
        <h1 className="text-center text-white text-lg font-semibold mb-1">Tanbal</h1>
        <input
          ref={inputRef}
          type="password"
          name="password"
          placeholder="Password"
          autoFocus
          autoComplete="current-password"
          onChange={() => setError(false)}
          className={`w-full rounded-xl bg-zinc-900 px-4 py-3 text-white text-center outline-none border ${error ? 'border-red-500' : 'border-zinc-800'}`}
        />
        <button
          type="submit"
          disabled={busy}
          className="w-full rounded-xl bg-zinc-100 py-3 font-semibold text-black active:scale-[0.99] disabled:opacity-40"
        >
          {busy ? '…' : 'Enter'}
        </button>
        {error && <p className="text-center text-red-500 text-sm">Wrong password</p>}
      </form>
    </main>
  )
}
