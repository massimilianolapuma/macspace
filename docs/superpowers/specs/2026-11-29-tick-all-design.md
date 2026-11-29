# Tick or untick a whole suggestion section (#45) — short design

## Why

Every suggestion section (Avanzi, Cache, File d'installazione, Copie locali, Duplicati) starts with
its safe items ticked. Today they can only be unticked one by one, which is tedious with long
lists (a cache section of 200 items, hundreds of duplicate copies). The owner asked for a way to
untick them all at once, and to get back to where the section started.

## Goals

- One control per section that unticks every item, hidden ones behind "Mostra tutti" included.
- The same control brings the section back to its preselection.
- It reads as a Mac list's "all" checkbox: no new words in the footer.

## Non-goals and anti-goals

- No "tick everything": a bulk tick must never pick the items the app marked "Da controllare"
  (or, in Duplicati, an original) when a safer choice exists. One click must not turn a cautious
  section into "move everything to the Trash".
- No change to the sheet, the Trash guard or how single items tick.

## Approaches

- **A. A tri-state checkbox in the section's footer (chosen by the owner).** It sits in the items'
  checkbox column, before "3 di 8 · 1,2 GB". Mac convention (Mail, update lists), compact.
  Trade-off: from empty, a click goes back to the preselection, not to "everything".
- B. Two links in the footer, "Nessuna · Preselezione". Every word says what it does, but the
  footer grows and wraps in a narrow sidebar.
- A small "…" menu was dropped: one more click to reach a frequent action.

## Behaviour

The checkbox shows the section's state over **all** its items:

| Items ticked | Checkbox | A click |
|---|---|---|
| all | on | unticks every item |
| some | mixed (–) | unticks every item |
| none | off | goes back to the preselection |

From off:

- **Suggestions:** every item gets its preselection back (the user's own ticks are forgotten).
  When the preselection ticks nothing (a section where every item is "Da controllare", as
  leftovers often are), the click ticks every item instead, since that is then the only useful
  outcome and the user asked for it. The Trash sheet still shows every item's verdict.
- **Duplicati:** every copy gets its preselection back. "All" can never show there, since one
  copy of each group always stays. When the preselection ticks nothing in the whole search, the
  click ticks every copy but each group's original.

## Accessibility

- The checkbox is one element labelled "Tutte le voci" with the value "Spuntate", "Alcune
  spuntate" or "Non spuntate".
- Its action is named after what it will do: "Togli tutte le spunte" or "Ripristina la
  preselezione" ("Spunta tutte" in the fallback case).
- The tooltip uses the same words.

## Builder's calls

- The rule (state from ticks; next ticks from the state and the preselection) is plain logic. It
  goes in MacSpaceCore as a small pure type with Swift Testing tests, because the app target has
  no test target. ScanModel applies the result to `suggestionTicks` / `duplicateTicks`.
- Untick-all writes `false` for every item. Back-to-preselection clears the section's entries,
  so `preselected` decides again.
- Layout: the checkbox uses `WindowLayout.rowSlot`, padded like the rows' checkboxes. The
  "n di m · size" text follows it.
- New strings go in the catalog by hand, alphabetically.
