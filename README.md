# Blueprint Designer (Factorio 2.1 mod)

Design and edit blueprints on a dedicated designer surface. See [docs/DESIGN.md](docs/DESIGN.md) for the full plan
and known limitations.

## Install for testing

Copy or symlink this folder into your Factorio `mods` directory as `blueprint-designer_0.2.3`
(or zip it as `blueprint-designer_0.2.3.zip` containing a top-level `blueprint-designer_0.2.3/` folder).

## Use

* Hold a blueprint and press **Ctrl+Alt+B** (or the shortcut-bar button): you're taken to the designer surface
  with the blueprint built there. Place ghosts, they build instantly. Deconstruct/upgrade planners act instantly.
* Press **Ctrl+Alt+B** again, click **Save & return**, or just press Escape: the design is saved. Nothing is added
  to your inventory: take the blueprint from the Designs window with **Get blueprint** when you need it.
* **Unlock all research** on the editing bar lets you design with technologies, recipes and qualities your team
  hasn't researched yet (for future tiers). It only applies on the designer, through a separate designer force;
  your team's research is never touched. A map setting can turn the button off.
* With an empty hand, the hotkey opens the **Designs** window: a searchable list of designs on the left and,
  for the selected one, a tier picker, a live camera preview of that tier, its stats, and **Edit**,
  **Get blueprint** and **Placed copies**. Rename a design in place, delete it (asks first; its placed copies are
  unlinked), import the blueprint or book you are holding with the titlebar button, or start a **New design**.
* Organise designs into **folders**, nested as deep as you like (e.g. Train Stuff / Stations / Drop Off).
  **New folder** makes one inside the selected folder; click a folder to select it and again to open or close
  it. Move a design or folder with the folder drop-down next to its name. Deleting a folder keeps everything in
  it: its contents move up one level. New designs and imports go into the selected folder, and search looks
  inside closed folders.

## Testing a design with real items

* The editing bar has a **Run test** button (play/pause). While it is on, every building in the tier you are editing
  runs; otherwise designs stay switched off and cost nothing. Leaving the designer stops the test. The reset button
  empties belts, machines and inserters again (modules stay).
* Four test tools sit next to it, and they only exist on the designer:
  * **Test loader**: set an item on each lane. Facing out of your design it feeds the belt; turned round (R) it takes
    items off the belt and deletes them. The mod keeps a supply chest behind it for you.
  * **Test chest**: an infinity chest, for inserters to take from or put into.
  * **Test pipe**: an infinity pipe. Pick a fluid and set it to fill the pipe (a source) or empty it (a sink).
  * **Test power**: unlimited electricity. Connect it to your poles.
* None of them end up in saved or exported blueprints. Each test loader, test chest and test pipe is
  replaced by a **display panel** saying what goes in (per lane for loaders, the fluid for pipes) or that things come
  out there, so whoever builds the
  blueprint knows what to feed it. Test power is left out. Loaders, chests and pipes that are part of your design are
  ordinary entities and are always kept.
* Paste or import one of those blueprints on the designer again and the panels turn back into the test tools.
* A **Test rates** panel on the left shows, per second over the last minute of the run, what the test loaders and
  test pipes fed in and took out, and what the design's machines made and used up (from the game's production
  statistics for that tier's surface). Pressing play or the reset button starts the count again, so let the design
  fill up, press reset, and read off its real throughput. Test chests are not counted (their items show up under
  Machines when a machine uses them).

## Blueprint books

* **Get book** in the Designs window gives you a blueprint book of the selected design: one blueprint per saved
  tier, in tier order, labelled with the design's name. A folder's **Get book** gives a book with a nested book
  per folder inside it and per design in it, and the export button in the titlebar does the same for everything.
* Hold a blueprint book and press **Ctrl+Alt+B** (or use the import button): every book that holds blueprints
  becomes one design, with its blueprints as T1, T2, ... in book order. Nested books are searched too, so a book
  of books imports as several designs. A book that holds only books becomes a folder (an existing folder of the
  same name is reused), so an exported folder comes back as the same folders. A book exported from this save
  that matches existing designs selects them instead of importing them again.

## Tiers and placed copies

* While editing, **+** on the editing bar copies the current tier into the next one (e.g. T1 stone furnaces -> T2,
  then swap in steel furnaces). The T1/T2 buttons switch between tiers; hover one for its version and copy count.
* **Delete tier** (the red bin on the editing bar, asks first with a preview) removes the tier you are editing and clears its design area.
  Later tiers move down one; their placed copies and saved blueprints keep working. Copies placed from the
  deleted tier are unlinked: their buildings stay, but they are no longer tracked. A design's only tier can't
  be deleted.
* Every blueprint the mod saves contains a small design marker. Wherever you place it, that copy is tracked
  (hold Alt to see its label).
* Designs window -> **Placed copies** lists every placed copy with a minimap preview, tabbed by tier and
  filterable by status and surface. Tick copies to Update / Downgrade / Upgrade them together, or use the row's
  buttons:
  * **Update**: apply what changed in the master since that copy was placed (hand-made additions are left alone).
  * **Upgrade to T(n+1)**: ghosts the new stuff, marks removed things for deconstruction, upgrades same-size
    replacements in place.
  * **Downgrade to T(n-1)**: the reverse of Upgrade, moving the copy back to the previous tier.
  * **Force match**: make the copy exactly match the master, removing anything extra in its footprint.
  * Footer: **Update all outdated**, and a drop-down of **Upgrade all Tn -> Tn+1** / **Downgrade all Tn -> Tn-1**.

## Designs inside designs

* Paste one design's blueprint onto another design's designer surface (say Green circuits inside Red circuits)
  and it becomes a **nested copy**: tracked like a placed copy, with its tier, version and rotation. Red's own
  blueprint stays one flat blueprint, so placing Red in the world tracks only Red.
* Red's Designs page lists what it **Contains**, each with its version and status: up to date, outdated
  (Green has a newer version), or edited (the green part was hand-edited inside Red; counts missing, turned or
  re-recipe'd buildings). Green's page shows where it is **Used in**. Saving Green tells you which designs use it.
* **Update** (or **Update all outdated**) rebuilds the nested copy on Red's designer at once and saves Red as a
  new version, so Red's placed copies show as outdated in turn: changes flow up one level at a time
  (Green -> Red -> Science block). **Force match** puts a hand-edited nested copy back to its master.
* A design can't contain itself, directly or through other designs. Pasting a design onto its own tier only
  copies its contents. New tiers keep their nested copies, and importing an outer blueprint as a new design
  restores them.

## Contributing and releases

See [CONTRIBUTING.md](CONTRIBUTING.md): Conventional Commits, squash merges, and `npm run release` + tag push
for GitHub and mod portal releases.

## Tests

`pip install lupa && python3 -I tests/run.py` runs the control logic against a mocked game runtime.
Not a substitute for an in-game test.
