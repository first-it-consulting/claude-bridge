# Tier-based model list

## Intent

The Settings ▸ Models list shows every model the backend advertises, one row
each, with a tier assigned per row. On a backend serving sixteen models that is
sixteen rows, of which the user cares about three. What the user actually wants
to see is the five things Claude Desktop can offer — really three, since only
haiku, sonnet and opus are implemented — and to choose the model behind each.

Replace the flat list with one fixed row per tier.

## Goals

- The Models card shows exactly one row per `FamilyTier`: Haiku, Sonnet, Opus.
- Each row chooses which backend model backs that tier.
- The discovered-model list stops appearing as rows.

## Non-goals

- No new tiers. `fable` and `mythos` pass Claude Desktop's id filter but there
  is no evidence it recognises them as families, so they stay out until that is
  tested. `FamilyTier` is unchanged.
- No change to the wire format. `servedModels`, `modelsResponse` and
  `resolveModel` all keep working as they are.

## Constraints

**Storage does not change.** `Profile.models` stays `[ModelMapping]`. CLAUDE.md
is explicit that new fields on persisted types must be optional, and a shape
change would put every existing `settings.json` at risk of failing to decode,
which `ProfileStore.load()` answers by falling back to starter profiles. So the
redesign is a view change over the existing storage, not a new model.

**One model per tier is the rule, and it has to be enforced.** The user
confirmed this is the behaviour they want. The code did not enforce it: nothing
sets `enabled = false` automatically, and `reconcile` added discovered models
enabled, so a profile could hold two models on one tier. Under the new UI the
row binds to the first such model and the rest are not shown — but
`enabledModels` still serves them, so they reach Claude Desktop's picker while
being invisible in Settings. That is not hypothetical: a real profile carried
four enabled models across three tiers, and the fourth showed up in the picker
with no row behind it. See *The collapse* below.

**Discovery must stop appending rows.** `AppState.discoverModels` calls
`ModelCatalog.reconcile`, which appends a `ModelMapping` for every model the
backend lists. That is the source of the sixteen rows. In the new design
discovery only supplies the picker options, which `refreshServedModels` already
does via `servedModelIDs` without touching the profile.

## Approaches

**Reorganise the existing list by tier.** Group rows under tier headings.
Rejected: a backend serving sixteen models still shows sixteen rows, which is
the complaint.

**New storage shape, one slot per tier.** Cleanest to reason about, rejected:
it is a breaking change to `settings.json` and runs straight into the
optional-fields constraint above.

**Fixed tier rows over the existing storage.** Chosen. Three rows, each bound
to the `ModelMapping` carrying that tier. Nothing about the persisted shape
changes, so existing profiles open exactly as they did.

## The change

`ProfileEditor.swift` — replace `ModelTable` and `ModelRow` with `TierTable`
and `TierRow`. Three fixed rows in `FamilyTier.allCases` order. Each row:
enabled toggle, tier name, model ID field with a dropdown of discovered models,
and the "Shown as" field. The Default and delete columns go — with one model
per tier the default is implied, and removing a tier means clearing its model.
The header's "Add" menu goes with the flat list; the tier rows are how you add.
Footer text rewritten to describe tiers rather than rows.

`AppState.swift` — `discoverModels` stops calling `reconcile`. It refreshes
`servedModelIDs` and reports which assigned models the backend no longer
serves, which is what the existing unavailable banner already renders.

`ModelCatalog.reconcile` becomes unused by the app. Left in place with its
tests for now rather than deleted in the same change; removing it is a
separate cleanup.

## The collapse

A tier row binds to the first model carrying that tier, so anything else in the
tier is invisible in the editor — and `enabledModels` does not care about
visibility, so it is still advertised. The fix is to make storage match the UI
rather than to teach the UI about extras: `Profile.collapseTierModels()`
reduces every tier to one entry, and `ProfileStore.load()` runs it over every
profile.

What survives a tier is the entry the row would show: the first one actually
being served, else the tier's first entry. Preferring the served one matters —
a tier holding `[disabled, enabled]` would otherwise keep the disabled entry
and stop answering for a model that was working. Preferring the first entry
when nothing is served keeps a tier the user switched off switched off, rather
than deleting it out from under them. Tiers with no models stay absent; the
collapse never invents a row.

This is safe to be aggressive about because the dropdown is not fed by
`Profile.models` at all. It comes from `servedModelIDs`, which discovery
refreshes straight from the backend, so the stored rows carry nothing but "which
model backs which tier". A profile that had eighteen entries and three rows
loses fifteen entries and keeps every choice the user can still see and change.

`load()` collapses in memory, which is what the daemon needs; `AppState.onLaunch`
writes it back when `ProfileStore.needsTierCollapse()` says the file on disk is
still dirty, so the next launch and the daemon see the same list the menu does.

## Left to the builder

- What the row looks like when a tier has no model assigned: empty ID field,
  toggle disabled, since `enabledModels` filters blank IDs out anyway.
- Whether picking a model for a tier that already has one replaces it in place
  or appends. Replace in place, so the count stays at one per tier.