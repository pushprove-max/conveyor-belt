// SPDX-License-Identifier: Apache-2.0
// The band /conveyor-belt:auto draws (hooks/auto.tsx), as `conveyor.sh auto band` prints it.
export type AutoBand = { scope: 'full' | 'narrow' | 'off'; since: string | null; count: number }
// One line's answer on the /units pane's Actions tab, and the Undo it offers (hooks/actions.ts Act).
export type PaneAct = { addr: string; id: string; args: string[]; repo: string; label: string; again: string; done: string }
export type PaneSaid = { text: string; sending?: boolean; undo?: PaneAct | null; lead?: string; section?: string; alone?: boolean }

declare module 'claude-code' {
  interface PluginState {
    // autoBand: hooks/auto.tsx. The others are the /units views' atoms (hooks/units.tsx); `state` is sources.ts's
    // State, which the contract file cannot import.
    'conveyor-belt': {
      autoBand: AutoBand | null
      state: Record<string, unknown> | null
      view: { band: boolean; pane: boolean; status: boolean }
      frame: number
      details: boolean
      now: number
      // The pane's tab, whether the tabs under `+<n> more` are shown, and the Actions tab's presses
      // (hooks/units-actions.tsx).
      tab: 'board' | 'actions' | 'belt' | 'needs' | 'landed'
      tabsMore: boolean
      presses: { armed: { addr: string; at: number; n?: number } | null; said: Record<string, PaneSaid>; undoRow: string | null; arms?: number; spent?: number }
      // The Needs you tab: the card whose actions are open, the card in focus, and how many pictures were read.
      needOpen: string | null
      needFocus: string | null
      pics: number
      // The last press on a card's path link that opened nothing: the card (`<repo>/<card>`) and the line it draws.
      linkFail: { card: string; text: string } | null
    }
  }
}
