Design and edit blueprints on a dedicated designer surface, keep tiered versions of every design, and update
all the copies you've placed when the design changes.

# Editing a blueprint

* Hold a blueprint and press **Ctrl+Alt+B** (or the shortcut-bar button): you're taken to the designer surface
  with the blueprint built there. Place ghosts and they build instantly. Deconstruction and upgrade planners act
  instantly too.
* Press **Ctrl+Alt+B** again, click **Save & return**, or just press Escape: the design is saved and the updated
  blueprint is put in your cursor.
* **Unlock all research** on the editing bar lets you design with technologies, recipes and qualities you
  haven't researched yet, so you can plan future tiers. It only applies on the designer; your real research is
  never touched. Server admins can turn it off in the map settings.
* With an empty hand, the hotkey opens the **Designs** window: a searchable list of designs, and for the
  selected one a tier picker, a live preview, its stats, and **Edit**, **Get blueprint** and **Placed copies**.
  Rename or delete designs, import the blueprint or book you are holding, or start a **New design**.

# Tiers

* While editing, **+** copies the current tier into the next one (e.g. T1 with stone furnaces, then T2 with
  steel furnaces). The T1/T2 buttons switch between tiers.
* **Delete tier** removes the tier you are editing. Later tiers move down one, and their placed copies and
  saved blueprints keep working.

# Placed copies

Every blueprint the mod saves contains a small, invisible design marker, so every copy you place is tracked.
**Placed copies** lists them all with a minimap preview, by tier, filterable by status and surface:

* **Update**: apply what changed in the design since that copy was placed (hand-made additions are left alone).
* **Upgrade to the next tier**: ghosts the new buildings, marks removed ones for deconstruction, and upgrades
  same-size replacements in place.
* **Downgrade**: the reverse, back to the previous tier.
* **Force match**: make the copy exactly match the design, removing anything extra in its footprint.
* Update all outdated copies, or upgrade/downgrade every copy of a tier, in one click.

# Designs inside designs

* Paste one design onto another's designer surface (green circuits inside red circuits) and it is tracked there
  with its version, like a placed copy.
* When the inner design changes, the outer design shows it as outdated; **Update** rebuilds it and saves the
  outer design as a new version, so the change flows on to the outer design's placed copies.
* Hand edits to the inner part are detected, and **Force match** puts it back.

# Testing with real items

* **Run test** switches the tier you are editing on, so you can watch it work. Leaving stops it again.
* Designer-only **test loaders** (one item per lane), **test chests**, **test pipes** (one fluid each) and
  **test power** feed your design and
  take its output away.
* They never end up in your blueprints: each test loader, chest or pipe becomes a display panel saying what goes in
  (per lane, or which fluid), so you know what to feed it. Loaders and pipes that are part of your design are kept as they are.
* A **Test rates** panel shows what goes in and comes out per second while the test runs, measured at the test
  loaders and pipes, plus what the machines make and use: a rate calculator that uses your real build.

# Blueprint books

* **Get book** gives you a blueprint book of a design with one blueprint per tier. Export all designs as a book
  of books.
* Import a blueprint book and every book of blueprints in it becomes a design, with its blueprints as tiers in
  book order.

# Source and issues

Source, changelog and issue tracker: https://github.com/thattomperson/factorio-blueprints
