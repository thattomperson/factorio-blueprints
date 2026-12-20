# Blueprint Designer: design plan

Target: Factorio 2.1 (`factorio_version` in `info.json`). No Space Age dependency.

## Core idea

The **designer surfaces** are the source of truth. Every tier of every design (a "cell") has a surface of its
own, and a blueprint item is just an export of that surface. Every exported blueprint contains one **design marker** entity carrying tags
`{bpd_design, bpd_tier, bpd_version}`. The marker is what lets the mod recognise its own blueprints, and later
what identifies each copy placed in the world. The marker has no sprite and no map colour. On the designer it
sits at the surface origin (the design origin); in an exported blueprint it is moved to the nearest tile inside the
contents' bounding box, so it never adds empty space, and its tags carry `bpd_ox, bpd_oy`: the design origin's
offset from the moved marker. Placed copies keep that offset to find their origin.

```
designer surfaces (lab tiles, always day, no enemies), one per cell, marker at (0.5, 0.5)
            tier 1        tier 2        tier 3
design 1  bpd-cell-1    bpd-cell-2    bpd-cell-5        shown in game as "<design> - T<n>"
design 2  bpd-cell-3    bpd-cell-4                      no size limit: nothing else shares a surface
```

Since 0.2.9. Before that every cell shared one surface, `bpd-designer`, in a grid (row = design, column = tier,
224x224 design areas at 256-tile spacing), and players panning in remote view could end up editing the wrong
tier. On load, `surface.migrate` clones each old cell onto its own surface (old cell centre -> new origin, so
stored snapshots, tiles and exports, which are all relative to the marker, stay valid), moves anyone editing,
and deletes `bpd-designer`.

Why one surface per (design, tier) rather than one per tier: designs sharing a tier surface would still need a
fixed spacing between them, which is a size limit. The cost is one surface per tier of every design; each is an
empty lab surface whose chunks are only generated where something is built or looked at, deleting a tier or
design deletes its surface, and surface names use a counter so numbers are never reused.

## Part 1: editor surface (built, v0.1.0)

* Shortcut / `Ctrl+Alt+B`:
  * holding a blueprint (inventory item or library record): open it on the designer. If it already has our
    marker, go to that design's cell; otherwise import it into a new design.
  * holding a blueprint book: import it (see "Blueprint books" below) and open the Designs window.
  * on the designer: save and return. The blueprint stays in the mod; take it from the Designs window (Get).
  * otherwise: open the Designs window (rename, Edit, Get blueprint, New design).
* You view the designer through **remote view**, so your character stays put and safe. Invisible void-powered
  radars keep it live-visible: one at the origin, and more on a 384-tile grid wherever an editor looks (the
  periodic pass also generates chunks around the view), so a design can grow in any direction.
* Switching to another cell's surface from remote view saves the cell you were on and edits that one instead.
* Creative rules on the designer only: ghosts are revived instantly (modules filled in), deconstruction marks
  delete instantly, upgrade marks replace instantly. Entities are `disabled_by_script` so designs cost no UPS.
* Leaving remote view any other way (Escape, switching surface) auto-saves.
* Each save normalises the cell (positions relative to the marker) and bumps the tier's `version` only if
  something actually changed. That snapshot is the input for parts 2 and 3.

Known gaps in 0.1: editing a library blueprint gives you an updated *copy* in the cursor rather than overwriting
the library entry; blueprints bigger than 224x224 got clipped (fixed in 0.2.9 by per-cell surfaces).

## Part 2: tiers / upgrades (built, v0.2.0)

* "New tier" button on the editing bar clones tier N's whole surface onto a new surface for tier N+1, then you edit it,
  e.g. swap stone furnaces for steel furnaces.
* **Diff engine** (shared with part 3): compare two snapshots by (position, name, direction):
  * same position, different entity of the same footprint and upgrade-compatible -> `order_upgrade`
    (bots do a fast-replace, so belts/inserters around it are untouched)
  * in old, not in new -> `order_deconstruction`
  * in new, not in old -> ghost (`create_entity{name="entity-ghost"}`, with recipe/settings via a one-entity
    blueprint so configuration is preserved)
  * same entity, different settings (recipe, filters, circuit conditions) -> paste settings / ghost over it
* "Upgrade to tier N+1" acts on one placed instance, or from the designs window on all instances of a tier.
* Placed rotation/flip is applied when mapping snapshot offsets to world positions.
* Before any upgrade, downgrade, update or force match, every pending construction request inside the copy's
  area (entity and tile ghosts, upgrade and deconstruction orders) is cancelled, so unfinished work from an
  earlier change (T1 -> T2 -> T3 before bots finish T2) can't block the new requests. The new plan is made
  against what is really built: each copy keeps a `trail` of earlier (tier, version) states while their work
  may be unfinished, and entities whose orders were cancelled are matched to those snapshots.
* "Delete tier" removes tier N: its surface is deleted, cell records (and their surface names) and placed copies
  on later tiers are renumbered, and copies of tier N are unlinked (their
  marker is destroyed, buildings stay). Tier numbers stay stable for blueprints already saved: each design keeps
  `deleted_tiers` (in order) and every marker is tagged `bpd_rev = #deleted_tiers`, so an old blueprint's
  `bpd_tier` is replayed through later deletions (`designs.resolve_tier`). A blueprint of a deleted tier is
  imported as a new design / not tracked when placed.

## Part 3: instance tracking (built, v0.2.0)

* When a blueprint containing our marker is placed, `on_pre_build` gives the placement direction and flip, and
  the marker ghost's tags give design/tier/version. The mod revives marker ghosts instantly (no item needed)
  and records the instance:
  `storage.instances[unit_number] = {design, tier, version, surface, position, direction, flip}`.
* Mining the marker forgets the instance (the built entities stay).
* Designs window shows per design: number of placed copies, how many are behind the current version, with
  "Update all" and per-instance "Show on map".
* "Update" = diff(snapshot at instance's version -> current snapshot), applied at the instance. We keep each
  tier's snapshots by version (pruned once no instance references an old version).
* Optional drift check: compare the world footprint against the snapshot to flag copies that were hand-edited.

## Decisions

* Updating placed copies is **safe by default**: only what changed in the master between the copy's version and
  the latest is applied, so hand-made additions survive. **Force match** (per copy) makes a copy exactly match:
  anything else in its footprint is marked for deconstruction and every master entity is rebuilt superforced.
* **Tiles** (concrete, paths, ...) are part of a design. On the designer, tile ghosts are built at once and
  deconstructed tiles go straight back to lab floor (a sweep every 30 ticks catches any the game didn't raise an
  event for). Each saved version stores its tiles relative to the marker; a tile-only edit is a new version.
  Updating a copy ghosts changed tiles and marks removed ones for deconstruction; Force match also removes any
  other placeable tile in the footprint. The lab floor is never captured.

## Test sources and sinks

* Fixtures are the mod's own hidden prototypes, placed from editing-bar buttons (`cursor_ghost`), so design
  loaders/chests are never mistaken for them: `bpd-test-loader` (loader-1x1, `per_lane_filters`, 2 filters),
  `bpd-test-chest` (infinity chest, `gui_mode = "all"`), `bpd-test-pipe` (infinity pipe, `gui_mode = "all"`),
  `bpd-test-power` (electric energy interface). Each test
  loader gets a hidden, unselectable, not-blueprintable `bpd-test-loader-chest` on its container side. It is a
  plain 400-slot container (an infinity chest refills inside the engine, so nothing could count what the loader
  took): the script tops a source's box up to max(stack, 3 intervals at top speed) of each lane item and removes
  anything else, and empties a sink's box. The 30-tick settle sweep keeps those chests in step (moved on rotate,
  restocked on filter change, removed with the loader); during a run the meter services them instead.
* Test rates (`scripts/rates.lua`, `storage.meters[surface_index]`): starting a run or Clear (once run) resets the
  count and clears the designer force's production statistics for the tier's surface. While running, every
  `LOADER_INTERVAL` (10) ticks each loader box is serviced and counted (source: last level minus current; sink:
  contents, then cleared). Test pipes are taken over: their infinity filter is moved to `storage.held_pipes` and
  every tick a source fills its fluid segment (`add_fluid_segment_fluid`, counted from the second top-up) and a
  sink empties it (`clear_fluid_segment_fluid`). Filters go back on stop, leave and before every save capture
  (re-held right after); a filter the player sets during a run is picked up within 30 ticks. A snapshot of the
  totals each second gives a rolling one-minute window. Machine rows are `get_flow_count{count = true}` over the
  one-minute precision divided by min(60 s, time since start), frozen when the run stops. The left-side panel
  (`bpd_rates`) is rebuilt every second during a run. Test chests are not metered.
  Needs an in-game check: that a test pipe with no filter acts as a plain pipe of its segment, and the
  segment calls' behaviour in 2.1.
* Test runs: `cell.running` per tier. On, everything in the cell has `disabled_by_script = false`; things built or
  revived during a run run too. Leaving the cell (no other editor on it) stops the run. New tiers start stopped.
* Saving (`designs.save`) and hand-made blueprints on the designer (`on_player_setup_blueprint`) run
  `testing.strip`: test loaders/chests/pipes become `display-panel` entities (text like
  `Input: left [item=iron-plate], right [item=copper-plate]` or `Output: [fluid=water]`; a pipe in `remove`,
  `at-most` or `exactly 0%` mode counts as a sink, `always_show`), tagged `bpd_test` with the fixture's
  settings; test power is dropped; entity numbers are made contiguous and wires touching fixtures removed. The
  strip happens before snapshotting, so snapshots, copy updates, force match, tier diffs and books all see the
  panels. A tagged panel ghost revived on the designer is rebuilt as its fixture. Fixture ghosts in the world are
  removed.
* Needs an in-game check: which side a 1x1 loader's container is on for each loader type (the code tries the
  other side if the loader doesn't pick up the chest), and that per-lane filter 1 is the left lane.

## Composition: designs inside designs

* A nested copy is an ordinary `storage.instances` entry with `nested = true` whose marker sits on another
  design's cell surface (the outer design and tier come from the surface: `instances.parent`). It is made by
  pasting a design's blueprint onto a designer cell: `designs.instant_revive` hands marker ghosts to
  `instances.on_designer_marker`, which uses the same pre-build placement transform as a copy in the world.
* Saving the outer cell leaves every marker out of its snapshot, so the outer design's contents are the
  flattened buildings (including the nested ones) and world updates of the outer design never see markers.
  `create_blueprint`'s index -> entity mapping (`designs.tag_markers`) tags the nested markers in the outer
  blueprint `bpd_nested` with the inner design, tier, version and transform. Placing the outer blueprint in the
  world, or pasting it onto a third design, drops those markers: the inner design is part of the outer one
  there, and changes reach it one level at a time. Importing the outer blueprint as a new design (`build_into`)
  keeps them as nested copies of the new design. `designs.identify` and the export re-tagging ignore them.
* Versions: a nested copy is outdated like any copy. `instances.apply` on a nested copy runs the usual diff on the
  designer, where the creative rules build ghosts / remove / upgrade at once (`instances.settle_parent` sweeps
  what is left), then saves the outer cell, which gets a new version if anything changed, so the outer design's
  own copies become outdated. Saving a design prints which outer designs now hold outdated copies of it.
* Drift (`diff.drift`): the snapshot entities of the copy's version that are missing at the copy, turned (only
  for prototypes that support directions) or set to another recipe. Extra entities in the area are not counted
  (they may be the outer design's). Shown for nested copies in the Designs window ("Contains") and Copies window.
* No cycles: a marker is refused when the pasted design already contains the outer one (`instances.contains`,
  following nested copies transitively). Pasting a design onto its own cell only copies its contents.
* New tiers: `clone_area` raises `on_entity_cloned` for the nested markers and `instances.on_entity_cloned`
  copies their records; `surface.prepare_cell` skips tracked markers when it re-finds the cell's own. A deleted
  cell surface forgets its nested copies (`on_surface_deleted`). Deconstructing a nested marker on the designer
  unlinks it; the cell's own marker can't be deconstructed.

## Known limitations (v0.2)

* Circuit/copper wires are not part of diffs: newly ghosted entities come without wires, and wire-only edits
  don't count as a change. Placing the whole blueprint again fixes wires.
* Mirrored (flipped) placements depend on the flip-then-rotate order assumed in `scripts/transform.lua`;
  needs an in-game check.
* Snapshots of old versions are kept forever (no pruning yet).
* A blueprint you capture by hand on the designer surface gets the tags of the last *saved* version.

## Designer forces and "Unlock all research"

Every team designs on its own shadow force, `bpd-designer-<team>` (`scripts/forces.lua`):

* Everything on the designer surfaces belongs to the designer force: radars, markers, and whatever is built
  or pasted there. Saves capture that force. Old saves are migrated on configuration change.
* Entering the designer moves the player onto it; leaving (any way) moves them back. Their character follows the
  player's force, so the designer force is a mutual cease-fire friend of the team, and the team's character
  bonuses (inventory size, reach, health, robot counts...) are copied onto it so nothing about the character
  changes. The designer force shares its chart; the team's own chart sharing is not touched.
* Normally the designer force mirrors the team's research (technologies, levels and script-enabled recipes),
  re-synced on entering and on every research the team finishes or loses. The editing bar's
  **Unlock all research** toggle researches everything on the designer force instead, so you can design tiers
  with buildings, recipes and qualities you haven't reached. The team's real research never changes.
* The toggle is per team (shared by everyone on the team who is designing) and announced to them. The map setting
  "Allow unlocking all research in the designer" (runtime, admins) hides it and puts the designer force back on
  the team's research.
* Hand-crafting runs on the character, so while on the designer force any queued craft the team can't make is
  cancelled at once (ingredients refunded), and again on leaving.
* If no force can be created (64 max), designing happens on the real force as before and the toggle is hidden.

Trade-offs: while designing, the player is on another force, so team chat goes to the designer force, the
character's personal roboport doesn't help the team's construction, and other mods see an
`on_player_changed_force`. `research_all_technologies` raises `on_research_finished` for the designer force once
per unlock. Buildings placed with unlocked tech stay in the design after relocking; placing that blueprint in the
world gives ghosts that robots build once the team has the research.

## Blueprint books

* Export: a design maps to a book of its saved tiers' blueprints (tier order, label = design name); a folder is a
  book of its subfolders' books (by name) then its designs' books; "export all" is the top level as a folder
  book labelled "Blueprint designs". Folders with nothing saved are left out. The blueprints are the tiers' stored exports, so they carry markers and placed copies
  are tracked as usual.
* Import: every book (top level or nested) that holds blueprints directly becomes one design; its blueprints
  become tiers in book order (empty slots and other planners are skipped). Name = book label, else the first
  blueprint's label without a trailing " T<n>". If every blueprint in a book carries a marker of the same
  existing design, that design is selected instead of importing a duplicate.
* A book holding only books becomes a folder named after its label (found-or-created by name in its parent, so
  re-importing an export doesn't duplicate folders), except an unlabelled or "Blueprint designs" book at the top
  level, which is only a wrapper. Imports from the Designs window land in the selected folder.

## Folders

* storage.folders[id] = { id, name, parent } (parent nil = top level); design.folder = folder id or nil. A
  missing folder id counts as the top level. Folders are shared; which ones are open is per player
  (storage.ui[i].open). Code: scripts/folders.lua.
* The Designs window's tree is a scroll-pane of list_box_item buttons (toggled = selected), indented 16 px per
  level. Clicking a selected folder opens/closes it. Search keeps matching designs and the folders above them
  (all open); a folder whose name matches shows all of its contents.
* Moving uses a drop-down of folder paths; a folder can't go inside itself (its subtree is left out of its
  drop-down and folders.move refuses it). Deleting a folder moves its folders and designs up to its parent.
* Code: scripts/books.lua (designs.import_tier builds a blueprint into a new tier cell).

## Parametrised blueprints

Factorio keeps a blueprint's parametrisation (the list behind the "Blueprint parametrisation" window) only in
the blueprint string; the runtime API can't read or write it. scripts/params.lua decodes export strings
(`helpers.decode_string` + `json_to_table`) to read it, and splices the list back into the JSON to write it.

* The designer holds the entities as the blueprint does: with their placeholders (`parameter-<n>` items,
  recipes, fluids, signals). The list is kept per cell (`cell.parameters`, plus `cell.parameter_sets[version]`).
* Writing the list is the last change made to a saved blueprint (tags and label first, bpd_ph patched into the
  JSON in the same way), in case changing entities through the API afterwards makes the game rebuild the list.
  A failure is logged and printed once.
* Every save writes the list into the blueprint, after dropping entries for placeholders nothing uses any more
  and adding a plain entry for placeholders picked straight on the designer. The marker is tagged `bpd_ph`, a
  digest of the list as saved.
* Editing: the parametrise button on the editing bar saves the tier and opens its blueprint (in a script
  inventory) in the game's own blueprint window. Whenever one of the player's windows closes (the
  parametrisation window is a separate window over the blueprint's), on on_player_configured_blueprint, and
  before every save, the blueprint is checked; it is only emptied on the next open or when leaving. If the list's digest differs from `bpd_ph`,
  the blueprint is taken as the tier's new content (`designs.adopt_parameters`: the cell's entities are cleared
  and the blueprint is built back in, because ticking "Parameter" swaps things for placeholders in the entities).
  Holding such an edited blueprint and pressing the hotkey, or importing it, does the same, but only if it is
  of the tier's current version.
* Importing a parametrised blueprint keeps its list.
* Placed copies: one tick after a copy is placed, its area is captured and compared with the snapshot to learn
  the values picked for each placeholder and parametrised number (`inst.params`). Updates put those values back
  into everything they build (`ctx.resolve` in diff.lua). A building that uses a placeholder the copy has no
  value for (a parameter added after the copy was placed) is left alone and reported.
* Unverified in-game: that `player.opened` on a script-inventory blueprint shows the parametrise button, and
  that script `build_blueprint` keeps placeholders on the designer.
