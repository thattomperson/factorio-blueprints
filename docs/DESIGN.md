# Blueprint Designer: design plan

Target: Factorio 2.1 (`factorio_version` in `info.json`). No Space Age dependency.

## Core idea

The **designer surface** is the source of truth. Every design has a cell on it, and a blueprint item is just an
export of that cell. Every exported blueprint contains one **design marker** entity carrying tags
`{bpd_design, bpd_tier, bpd_version}`. The marker is what lets the mod recognise its own blueprints, and later
what identifies each copy placed in the world. The marker has no sprite and no map colour. On the designer it
sits at the cell centre (the design origin); in an exported blueprint it is moved to the nearest tile inside the
contents' bounding box, so it never adds empty space, and its tags carry `bpd_ox, bpd_oy`: the design origin's
offset from the moved marker. Placed copies keep that offset to find their origin.

```
designer surface (lab tiles, always day, no enemies)
            tier 1        tier 2        tier 3
design 1  [ cell 1,1 ]  [ cell 1,2 ]  [ cell 1,3 ]     cell = 224x224 design area,
design 2  [ cell 2,1 ]  [ cell 2,2 ]                   256-tile spacing, marker at centre
```

## Part 1: editor surface (built, v0.1.0)

* Shortcut / `Ctrl+Alt+B`:
  * holding a blueprint (inventory item or library record): open it on the designer. If it already has our
    marker, go to that design's cell; otherwise import it into a new design.
  * holding a blueprint book: import it (see "Blueprint books" below) and open the Designs window.
  * on the designer: save and return. The fresh blueprint lands in your cursor.
  * otherwise: open the Designs window (rename, Edit, Get blueprint, New design).
* You view the designer through **remote view**, so your character stays put and safe. An invisible void-powered
  radar per cell keeps it live-visible.
* Creative rules on the designer only: ghosts are revived instantly (modules filled in), deconstruction marks
  delete instantly, upgrade marks replace instantly. Entities are `disabled_by_script` so designs cost no UPS.
  Building outside a design area is refused.
* Leaving remote view any other way (Escape, switching surface) auto-saves.
* Each save normalises the cell (positions relative to the marker) and bumps the tier's `version` only if
  something actually changed. That snapshot is the input for parts 2 and 3.

Known gaps in 0.1: editing a library blueprint gives you an updated *copy* in the cursor rather than overwriting
the library entry; blueprints bigger than 224x224 get clipped.

## Part 2: tiers / upgrades (built, v0.2.0)

* "New tier" button on the editing bar copies tier N's cell into tier N+1 (one column right), then you edit it,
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
* "Delete tier" removes tier N: cells N+1.. are cloned one column left (the last column is wiped back to lab
  tiles), cell records and placed copies on later tiers are renumbered, and copies of tier N are unlinked (their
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

## Known limitations (v0.2)

* Circuit/copper wires are not part of diffs: newly ghosted entities come without wires, and wire-only edits
  don't count as a change. Placing the whole blueprint again fixes wires.
* Mirrored (flipped) placements depend on the flip-then-rotate order assumed in `scripts/transform.lua`;
  needs an in-game check.
* Snapshots of old versions are kept forever (no pruning yet).
* A blueprint you capture by hand on the designer surface gets the tags of the last *saved* version.

## Designer forces and "Unlock all research"

Every team designs on its own shadow force, `bpd-designer-<team>` (`scripts/forces.lua`):

* Everything on the designer surface belongs to the designer force: cells, radars, markers, and whatever is built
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

* Export: a design maps to a book of its saved tiers' blueprints (tier order, label = design name); "export all"
  is a book of those books. The blueprints are the tiers' stored exports, so they carry markers and placed copies
  are tracked as usual.
* Import: every book (top level or nested) that holds blueprints directly becomes one design; its blueprints
  become tiers in book order (empty slots and other planners are skipped). Name = book label, else the first
  blueprint's label without a trailing " T<n>". If every blueprint in a book carries a marker of the same
  existing design, that design is selected instead of importing a duplicate.
* Code: scripts/books.lua (designs.import_tier builds a blueprint into a new tier cell).
