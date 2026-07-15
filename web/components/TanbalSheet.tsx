'use client'

export interface ToggleItem {
  key: string
  label: string
  sublabel: string
  on: boolean
  disabled?: boolean
  onToggle: () => void
}

// Bottom sheet holding the doll's own controls (mic / speaker / AI). Everything
// "robot" lives here, behind the Tanbal icon — separate from the phone-side
// Listen / Teleop on the main screen.
export default function TanbalSheet({ open, onClose, items }: {
  open: boolean
  onClose: () => void
  items: ToggleItem[]
}) {
  if (!open) return null
  return (
    <div className="fixed inset-0 z-50 flex items-end justify-center bg-black/60" onClick={onClose}>
      <div
        className="w-full max-w-[390px] rounded-t-3xl bg-zinc-900 p-5 pb-9"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="mx-auto mb-4 h-1 w-10 rounded-full bg-zinc-700" />
        <p className="mb-4 text-center text-[15px] font-semibold text-white">Tanbal</p>
        <div className="flex flex-col gap-2">
          {items.map((it) => (
            <button
              key={it.key}
              onClick={it.onToggle}
              disabled={it.disabled}
              className={`flex items-center justify-between rounded-xl bg-zinc-800/60 px-4 py-3 text-left ${it.disabled ? 'opacity-40' : ''}`}
            >
              <div>
                <div className="text-[15px] font-medium text-white">{it.label}</div>
                <div className="text-[12px] text-zinc-500">{it.sublabel}</div>
              </div>
              <span className={`relative inline-block h-7 w-12 rounded-full transition-colors ${it.on ? 'bg-green-500' : 'bg-zinc-600'}`}>
                <span className={`absolute top-0.5 h-6 w-6 rounded-full bg-white transition-transform ${it.on ? 'translate-x-[22px]' : 'translate-x-0.5'}`} />
              </span>
            </button>
          ))}
        </div>
      </div>
    </div>
  )
}
