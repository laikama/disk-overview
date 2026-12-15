# Design Contract — Disk Overview

The design tokens live in `Sources/SpaceHog/Theme.swift` and the shared views in
`Sources/SpaceHog/Components.swift`. This document says what those files are
trying to achieve, and — in §7 — what will crash if you undo it.

## 1. Visual Theme and Atmosphere
- A dashboard, not a document: cards on a pure-white page in light appearance,
  separated by hairline borders and soft shadows rather than by a grey canvas;
  generous internal padding and quiet secondary text. Dark appearance keeps a
  canvas a shade darker than the cards.
- Numbers are the hero. Every screen leads with what the user came to find out:
  how much space, how many items, which item is the biggest.
- Chrome stays quiet. Colour appears on data (size bars, chips, the active
  sidebar row) and on exactly one primary action per screen.

## 2. Colour Palette and Roles
- Surfaces are explicit adaptive colours, not `windowBackgroundColor` and
  friends, so both appearances stay under the app's control. The sidebar is
  solid (no translucent material) for the same flat, clean read.
  - Canvas `#FFFFFF` / `#161719`; surface `#FFFFFF` / `#202126`;
    muted fill `#F7F8FA` / `#26272D`. In light appearance canvas and surface
    are both white on purpose — the card reads through its border and shadow.
  - Border is a hairline at 9 % black / 10 % white; row separators half that.
- Brand accent `#4D6BFE` (light) / `#7E96FF` (dark) — DeepSeek-blue family.
  Applied through `.tint()` at the scene root, and deliberately **not**
  the user's system accent colour: the icon, the size bars and the primary
  buttons all have to agree with each other, and a user running a red accent
  should not get a red app icon paired with red size bars that read as
  warnings. Text on a brand fill uses `Palette.onBrand` (white in light,
  near-black navy in dark, where the brighter brand fails contrast under
  white).
- Red is reserved for errors; amber only for warnings and unreadable counts.
- Text uses `Color.primary` / `.secondary` / `.tertiary` so contrast tracks the
  system appearance.

## 3. Typography Rules
- System font (SF Pro) everywhere; no custom display faces.
- Page title `.title2.semibold`; hero `.title.semibold`; stat values
  `.title3.semibold`; body `.body`; metadata and labels `.caption`.
- All numerals are `.monospacedDigit()` so streaming values do not jitter.
- File paths use monospaced `.caption`, truncated in the middle.

## 3a. Identity
- The mark is a miniature treemap — one big block, three smaller neighbours —
  drawn from one geometry table (`TreemapMarkGeometry`) that the app icon
  script mirrors. Dock icon, sidebar badge (`AppMark`) and the empty-state
  illustrations (`TreemapGlyph`) must stay recognisably the same shape.
- Sidebar location icons are monochrome secondary grey; the active row's icon
  turns brand. One accent reads as state — six competing tints read as a toy.
  Empty states use `TreemapGlyph`, not stock SF-Symbol placeholders.

## 4. Component Styling
- Cards: 12 pt radius, 1 pt border, surface fill, a 4 pt shadow that deepens to
  10 pt on hover.
- Controls (search field, filter triggers, buttons): 8 pt radius, 28 pt height.
- Chips: capsule, `.caption2.medium`, neutral by default, brand for folders,
  amber for warnings.
- Result rows: fixed 52 pt height, 7 pt radius selection fill plus a 3 pt brand
  capsule on the leading edge, inset 6 pt from the card edge.
- Buttons: `.brand` (filled) for the single primary action, `.subtle` (bordered)
  for everything else.

## 5. Layout Principles
- `NavigationSplitView` with a 232 pt sidebar; the detail column hosts a
  hand-rolled 280 pt trailing details panel (never `.inspector`, see §7).
- The results screen is a vertical stack: page header → stat strip → optional
  permission banner → results card, all on a 20 pt gutter.
- The results card owns the filter bar, the column header, and the scrolling
  list, so the list scrolls inside the card rather than under it.
- Idle state is a centred hero: mark, one-line question, and the five quick
  locations as a single row of cards.
- Spacing scale: 4, 6, 8, 10, 12, 14, 16, 20.
- Column geometry lives in one `Columns` enum shared by the header and the rows.
  They must read the same constants or they drift apart — this has happened.

## 6. Depth and Elevation
- Sidebar and content canvas use solid adaptive fills; no system material.
- Elevation only on cards (see §4); no glassmorphism inside the content area.

## 7. Stability Rules (hard-won, do not regress)
- No SwiftUI `List`/`Table` for streaming scan results: the backing NSTableView
  hits a reentrant-layout crash when rows change during a scan. Use
  `ScrollView` + `LazyVStack`.
- No `.inspector` presentation: it reliably crashes the window with an
  update-constraints loop when toggled while results are on screen. Use the
  custom trailing panel.
- No AppKit-backed indeterminate `ProgressView` in views that update during a
  scan; use the pure-SwiftUI `IndeterminateBar` / symbol effects.
- No `ScrollView` in the sidebar column (macOS 26 sizes its document view to
  zero); the sidebar content is a plain `VStack` and must stay bounded.
- No `GeometryReader` inside result rows; row height is fixed and `MeterBar`
  takes an explicit width.
- The column header lives *inside* the results `ScrollView`, pinned via
  `LazyVStack(pinnedViews:)`. Outside it, a visible legacy scrollbar insets
  the rows but not the header and every fixed-width column drifts out of
  line with its title. Do not move it back out.

## 8. Interaction Rules
- Single click selects and focuses the list; ⌘-click adds or removes one row;
  ⇧-click selects a range; ⇧-arrow extends it; ⌘A selects everything visible.
  A multi-row selection raises a selection bar with a nested-item-aware total
  and a Finder reveal action for the primary item.
- Double click reveals in Finder; rows drag out to Finder, the Dock, and Mail.
- Arrow keys, Page Up/Down and Home/End move the selection and scroll it into
  view; `⏎` reveals; Space (or ⌘Y) toggles Quick Look, and the panel follows
  the selection while open. Every action also has a menu-bar item, and
  therefore a discoverable shortcut.
- A filter that hides a row also deselects it: the selection bar must never
  claim rows the list does not show or total hidden content.
- Clicking a column header sorts by it; clicking the active header flips the
  direction. The header is the only sort control — no redundant pop-up.
- Row hover reveals a Finder button in a reserved trailing slot, so a row never
  reflows under the pointer.
- Every row and Treemap tile has the same read-only context menu: reveal,
  Quick Look, and copy path.
- The shipping app is read-only. It never moves, trashes, restores, renames, or
  deletes user files; cleanup is handed off to Finder where the operation stays
  visible and user-controlled.
- Selecting a folder and something inside it counts only the folder in the
  selection total, because the folder's allocated size already includes its
  descendants.
- Filters live in the results-card header; scan controls live in the page
  header; neither lives in the sidebar.
- The app states what it cannot see: missing Full Disk Access gets a banner with
  a button to the right settings pane, and "no results" is never shown when the
  real answer is "not allowed to look".
- Advisory beats automatic: the 建议关注 chip and card explain what a known
  space sink is and what deleting it costs, but never offer one-click cleanup.
  The 重复 view likewise presents evidence and Finder links, never an automatic
  deletion action.

## 9. Treemap
- Box area is space used; children are laid out with a squarified algorithm so
  tiles stay close to square. Slice-and-dice produces slivers that cannot be
  hit with a pointer or compared by eye, which defeats the point.
- Nesting goes as deep as the space allows (SpaceSniffer style, up to 8
  levels): any folder tile large enough has its contents drawn inside it, and
  alternating shades separate each level from the folder it sits in. Layout is
  breadth first under a tile budget, so when the budget runs out it is the
  deepest detail that is dropped, never a sibling box.
- Each subdivided tile reserves a header strip for its own label (two lines at
  the top level, one "name  size" line deeper); without it the nested boxes are
  drawn straight over the parent's name.
- Once a scan finishes, the treemap browses the complete folder hierarchy
  (`ScanReport.tree`), so every folder can be opened. While scanning it is
  rebuilt from the retained top-N instead, and whatever a folder holds beyond
  its retained children gets an explicit grey "other smaller items" box. In
  the full tree the same grey box stands for the small files folded past 200
  per folder. A treemap whose boxes do not add up to the folder it claims to
  describe is worse than no treemap. That box is deliberately colourless and
  carries no entry, so it cannot be selected.
- Double-click zooms: a folder opens itself, a nested file opens the folder it
  sits in, and a file directly in the current view is shown in the Finder.
  The drill stack is kept as ids and resolved against the current tree, so a
  finished scan replacing the preview tree can never leave stale boxes.
- The whole map is one `Canvas`, not a view per tile: hundreds of rectangles
  all move together on resize, and one draw pass costs far less than hundreds
  of SwiftUI views — which also keeps §7 intact, since there is no view
  hierarchy here to invalidate.
- The tile layout is memoised per (node, backing tree, size, data version),
  and the tile Canvas is an equatable view of (layout, selection): hover
  re-evaluates the body on every pointer move, and with thousands of nested
  tiles neither the layout nor the tile redraw is affordable per mouse event.
  The hover highlight is a separate overlay Canvas.
- The Canvas is one opaque blob to VoiceOver, so the top-level tiles are
  re-exposed as accessibility children positioned where they are drawn.

## 10. Localisation
- The development language is Simplified Chinese and **the Chinese text is the
  translation key**. The source stays readable, and a missing translation
  degrades to the original wording rather than to a bare identifier.
- Interpolation uses positional format specifiers, never Swift string
  interpolation: word order differs between languages and a translator has to
  be able to move the arguments.
- Strings whose grammar changes with a count go through `LN(_:_:)` with `%ld`
  in the key; plural-marking languages provide the variants in their
  `Localizable.stringsdict`. Chinese needs no entry — the key itself is
  already correct — and `localizedStringWithFormat` keeps the locale's digit
  grouping.
- `SpaceHogCore` carries its own table so it stays usable as a standalone
  library.
- The app bundle must declare `CFBundleLocalizations`. Without it macOS pins
  the process to `CFBundleDevelopmentRegion` and no other table is ever chosen,
  no matter what the SwiftPM resource bundles contain.

## 11. Responsive Behaviour
- Minimum window 900 × 600; default 1240 × 820.
- The stat strip and the launch grid are adaptive grids and reflow as the window
  narrows; the results card absorbs the remaining height.
- The result table carries ~400 pt of fixed columns, so it degrades in a fixed
  order rather than clipping. As the workspace narrows: the inspector steps
  aside below 860 pt of detail width, then 修改日期 drops below 600 pt of row
  content, then 类型 below 490 pt. The name column never falls below ~200 pt.
  A single `GeometryReader` in the detail column is the one source of that
  width; do not add more, and never inside a row (§7).
- Results remain readable and interactive while scanning; progress is a slim bar
  under the page header plus a monospaced current-path line.
- Verify layout changes headlessly at a chosen size and appearance:
  `swift run SpaceHog --window 900x600 --appearance dark --scan ~/Downloads --snapshot /tmp/a.png`
  (`-AppleInterfaceStyle Dark` on the command line does *not* move AppKit's
  effective appearance, so the explicit flag is the only way to check the dark
  palette without changing the system setting.)
