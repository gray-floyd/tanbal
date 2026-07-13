'use client'

interface Props {
  active: boolean
  disabled: boolean
  onStart: () => void
  onStop: () => void
}

// Push-to-talk: hold to speak through the doll's speaker, release to hand back.
// Pointer capture keeps the release firing even if the finger slides off.
export default function Teleop({ active, disabled, onStart, onStop }: Props) {
  return (
    <div className="flex justify-center py-4 select-none">
      <button
        disabled={disabled}
        onPointerDown={(e) => {
          e.currentTarget.setPointerCapture(e.pointerId)
          onStart()
        }}
        onPointerUp={onStop}
        onPointerCancel={onStop}
        onContextMenu={(e) => e.preventDefault()}
        aria-label="Hold to talk"
        style={{ touchAction: 'none' }}
        className={`flex items-center gap-2 rounded-full px-8 py-4 text-base font-semibold transition-transform duration-150
          ${active ? 'bg-red-500/85 text-white scale-105' : 'bg-zinc-900 text-zinc-500'}
          ${disabled ? 'opacity-30 cursor-not-allowed' : ''}`}
      >
        <svg width="20" height="20" viewBox="0 0 24 24" fill={active ? 'currentColor' : 'none'}
             stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M12 1a3 3 0 0 0-3 3v8a3 3 0 0 0 6 0V4a3 3 0 0 0-3-3z" />
          <path d="M19 10v2a7 7 0 0 1-14 0v-2" fill="none" />
          <line x1="12" y1="19" x2="12" y2="23" />
          <line x1="8" y1="23" x2="16" y2="23" />
        </svg>
        {active ? 'Teleoping' : 'Teleop'}
      </button>
    </div>
  )
}
