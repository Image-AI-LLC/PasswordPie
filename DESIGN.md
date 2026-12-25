---
name: PasswordPie
description: Native Mac Quick Access uses periwinkle selection on cool daylight or twilight panels. The orange pie connects it to warm management windows.

colors:
  # Shared identity and warm primary controls.
  brand-accent: '#EE8C32'
  on-accent: '#302315'
  # QuickPalette and the shared panel field editor.
  selection: '#5B60D5'
  on-selection: '#FFFFFF'
  quick-surface: '#F5F7FF'
  quick-surface-dark: '#201E40'
  quick-field: '#FFFFFF'
  quick-field-dark: '#302E53'
  quick-text: '#171933'
  quick-text-dark: '#F7F7FF'
  quick-secondary: '#555978'
  quick-secondary-dark: '#C5C6E6'
  quick-border: '#8488A4'
  quick-border-dark: '#898CB6'
  quick-accent: '#4246BF'
  quick-accent-dark: '#BCC4FF'
  focused-row: '#E0E5FF'
  focused-row-dark: '#383667'
  text-disabled: '#656482'
  text-disabled-dark: '#B1B3D2'
  menu-arrow: '#676B8D'
  menu-arrow-dark: '#B1B3D2'
  caret: '#4246BF'
  caret-dark: '#BCC4FF'
  text-selection: '#C9D0FF'
  text-selection-dark: '#4D508E'
  # Palette: detached management windows and shared controls.
  surface: '#FFF6E7'
  surface-dark: '#28231F'
  field-surface: '#FFFFFF'
  field-surface-dark: '#37302A'
  text: '#302A24'
  text-dark: '#FFF6E7'
  text-secondary: '#70604F'
  text-secondary-dark: '#D4C4B2'
  text-tertiary: '#8F7F6E'
  text-tertiary-dark: '#A39585'
  border: '#C8BBAA'
  border-dark: '#776858'
  focus: '#A65312'
  focus-dark: '#F6B469'
  accent-text: '#A65312'
  accent-text-dark: '#F6B469'
  editor-caret: '#A65312'
  editor-caret-dark: '#F6B469'
  editor-selection: '#F6C993'
  editor-selection-dark: '#7A4E22'
  # Errors. Never use orange to mean failure.
  error: '#AA3027'
  error-dark: '#FFA396'
  # Password strength.
  strength-weak: '#D6453A'
  strength-medium: '#E3B505'
  strength-strong: '#4C9F5B'
  # Item icons.
  favorite: '#F4B400'
  tint-folder: '#D18A32'
  tint-folder-dark: '#E2A052'
  tint-tag: '#6F9A58'
  tint-tag-dark: '#8DB877'
  tint-neutral: '#8B7A69'
  tint-neutral-dark: '#B3A493'
  tint-note: '#D9A520'
  tint-note-dark: '#E8BC4C'
  tint-identity: '#B8694A'
  tint-identity-dark: '#D48A6B'
  # Large Type, always on its dark panel.
  large-type-letter: '#FFF6E7'
  large-type-digit: '#FFAD5C'
  large-type-symbol: '#8CD6C3'

typography:
  # One preview pixel represents one native point at 1x.
  wordmark: { fontFamily: "SF Pro", fontSize: "15px", fontWeight: 600 }
  database-name: { fontFamily: "SF Pro", fontSize: "17px", fontWeight: 600 }
  locked-title: { fontFamily: "SF Pro Rounded", fontSize: "19px", fontWeight: 700 }
  display-code: { fontFamily: "SF Mono", fontSize: "54px", fontWeight: 500 }
  search: { fontFamily: "SF Pro", fontSize: "16px", fontWeight: 400 }
  code-lg: { fontFamily: "SF Mono", fontSize: "17px", fontWeight: 500 }
  title: { fontFamily: "SF Pro", fontSize: "16px", fontWeight: 600 }
  item-title: { fontFamily: "SF Pro", fontSize: "18px", fontWeight: 600 }
  review-title: { fontFamily: "SF Pro", fontSize: "15px", fontWeight: 600 }
  primary-label: { fontFamily: "SF Pro", fontSize: "13px", fontWeight: 500 }
  unlock-label: { fontFamily: "SF Pro", fontSize: "13px", fontWeight: 600 }
  menu-item: { fontFamily: "SF Pro", fontSize: "14px", fontWeight: 400 }
  menu-action-title: { fontFamily: "SF Pro", fontSize: "14px", fontWeight: 500 }
  code-md: { fontFamily: "SF Mono", fontSize: "14px", fontWeight: 400 }
  body: { fontFamily: "SF Pro", fontSize: "13px", fontWeight: 400 }
  body-code: { fontFamily: "SF Mono", fontSize: "13px", fontWeight: 400 }
  control: { fontFamily: "SF Pro", fontSize: "12px", fontWeight: 400 }
  caption: { fontFamily: "SF Pro", fontSize: "11px", fontWeight: 400 }
  caption-medium: { fontFamily: "SF Pro", fontSize: "11px", fontWeight: 500 }
  label: { fontFamily: "SF Pro", fontSize: "10px", fontWeight: 600 }
  history-caption: { fontFamily: "SF Pro", fontSize: "10px", fontWeight: 400 }
  tile-letter: { fontFamily: "SF Pro", fontSize: "9.5px", fontWeight: 600 }

rounded:
  panel-locked: "16px"
  control-locked: "9px"
  menu: "5px"
  search-well: "8px"
  selection: "6px"
  focused-row: "7px"
  card: "12px"
  well: "5px"
  large-type: "14px"
  large-type-stripe: "8px"
  item-icon: "3.5px"
  action-tile: "7px"
  primary-button: "6px"
  split-button: "5px"

spacing:
  panel-width: "300px"
  lock-card-height: "144px"
  header-height: "45px"
  logo-size: "32px"
  row-height: "21px"
  action-row-height: "42px"
  action-tile: "28px"
  separator-height: "11px"
  group-header-height: "16px"
  details-width: "400px"
  details-max-height: "500px"
  generator-width: "412px"
  generator-height: "300px"
  preferences-width: "760px"
  preferences-height: "600px"
  preferences-sidebar-width: "188px"
  import-row-height: "40px"
  about-width: "440px"
  paywall-width: "400px"
  editor-width: "450px"
  editor-body-max-height: "720px"
  move-width: "440px"
  request-width: "580px"
  request-body-max-height: "460px"
  menu-bar-icon: "18px"

components:
  lock-input:
    backgroundColor: "{colors.quick-field}"
    textColor: "{colors.quick-text}"
    typography: "{typography.body}"
    rounded: "{rounded.control-locked}"
    height: "38px"
    padding: "0px 11px"
  unlock:
    backgroundColor: "{colors.selection}"
    textColor: "{colors.on-selection}"
    typography: "{typography.unlock-label}"
    rounded: "{rounded.control-locked}"
    height: "36px"
  search-field:
    backgroundColor: "{colors.quick-field}"
    textColor: "{colors.quick-text}"
    typography: "{typography.search}"
    rounded: "{rounded.search-well}"
    height: "31px"
    padding: "0px 7px 0px 25px"
  detail-focused:
    backgroundColor: "{colors.focused-row}"
    textColor: "{colors.quick-text}"
    typography: "{typography.body}"
    rounded: "{rounded.focused-row}"
    padding: "5px 14px"
  button-primary:
    backgroundColor: "{colors.brand-accent}"
    textColor: "{colors.on-accent}"
    typography: "{typography.primary-label}"
    rounded: "{rounded.primary-button}"
    padding: "3px 12px"
  menu-selected:
    backgroundColor: "{colors.selection}"
    textColor: "{colors.on-selection}"
    typography: "{typography.menu-item}"
    rounded: "{rounded.selection}"
    height: "{spacing.row-height}"
  split-quiet:
    backgroundColor: "{colors.field-surface}"
    textColor: "{colors.text}"
    typography: "{typography.caption}"
    rounded: "{rounded.split-button}"
    height: "20px"
  split-primary:
    backgroundColor: "{colors.brand-accent}"
    textColor: "{colors.on-accent}"
    typography: "{typography.control}"
    rounded: "{rounded.split-button}"
    height: "28px"
  one-time-code:
    textColor: "{colors.accent-text}"
    typography: "{typography.code-lg}"
---

# Design System: PasswordPie

## Overview

**Creative North Star: "A menu at dusk"**

PasswordPie opens over the app where you need a login. A small orange pie identifies the utility;
the database filename gets the larger type. Once unlocked, the search field keeps the keyboard
while a periwinkle row shows which account will respond. Its details open alongside it, with a
softer tint on the current field.

Cool daylight and deep indigo keep this short interaction distinct from the cream and charcoal
windows where people manage their data. Use the native desktop for depth. Inside each panel,
spacing and a few thin outlines do the work.

**Key Characteristics:**

- **One mark.** The orange scalloped pie has a transparent keyhole. The menu bar uses its monochrome silhouette.
- **Two levels of selection.** White on periwinkle identifies the account; a quieter tint locates the field.
- **A menu, not a window.** Keep 14 pt text in 21 pt rows and the full hit area behind each inset highlight.
- **Native behavior.** Keep secure input, focus, biometrics and system window placement intact in both appearances.

## Colors

The palettes share one pie, not one action color. Tokens are sRGB. Component tokens show light mode;
substitute the matching `-dark` role where present. In [Palette.swift](Sources/PasswordPieApp/Palette.swift),
`QuickPalette` supplies SwiftUI panel colors, `MenuPalette` resolves them for AppKit, and `Palette`
supplies warm windows and shared controls. The mark lives in `art/source/mark.svg`.
One preview pixel represents one macOS point at 1×, independent of the backing scale.

### Quick Access

| Role | Light | Dark | Use |
|---|---|---|---|
| `selection` / `on-selection` | `#5B60D5` / `#FFFFFF` | same | Periwinkle and white for Unlock, Create Database, selected menu rows and hovered app choices. |
| `quick-surface` | `#F5F7FF` | `#201E40` | Daylight or twilight behind the lock form, menu, child panels, details and pinned accounts. |
| `quick-field` | `#FFFFFF` | `#302E53` | Secure and search wells, active linked-app controls. |
| `quick-text` | `#171933` | `#F7F7FF` | Database name, search, titles, ordinary values. |
| `quick-secondary` | `#555978` | `#C5C6E6` | Guidance, placeholders, gear, group names, duplicate usernames, field labels and copy hints. |
| `quick-border` | `#8488A4` | `#898CB6` | Resting field outlines and the divider between database links. |
| `quick-accent` | `#4246BF` | `#BCC4FF` | Active outlines, database links, Show N more, Edit and website values. |
| `focused-row` | `#E0E5FF` | `#383667` | Keyboard focus inside details. Keep the normal text colors. |
| `caret` / `text-selection` | `#4246BF` / `#C9D0FF` | `#BCC4FF` / `#4D508E` | Shared panel field editor for search and master password. |
| `text-disabled` | `#656482` | `#B1B3D2` | “No items found”. |
| `menu-arrow` | `#676B8D` | `#B1B3D2` | Unselected submenu triangle. |

**The Selection Rule.** Pair periwinkle with white in Quick Access and pie orange with dark ink on warm controls. Never switch the two foregrounds.

Menu separators use `menuInk` (the current `quick-text` at 16 %). The notice strip uses the same
ink at 3 % and 25 %. Details use `Color.primary` at 10 % for dividers and 12 % for the strength track.

### Warm windows and shared controls

In warm windows, `Palette.windowSurface` and `Palette.card` are aliases for `surface` and `field-surface`.

| Role | Light | Dark | Use |
|---|---|---|---|
| `brand-accent` / `on-accent` | `#EE8C32` / `#302315` | same | Pie orange and dark ink for warm primary actions. The mark and control tints use the orange alone. |
| `surface` | `#FFF6E7` | `#28231F` | Cream or warm charcoal in Preferences, About and the editor, including transparent title bars. |
| `field-surface` | `#FFFFFF` | `#37302A` | Warm inputs, cards, generator well and quiet split buttons. |
| `text` | `#302A24` | `#FFF6E7` | Warm window text and `MenuPalette.ink` for type-tile edges and secret note spans. |
| `text-secondary` | `#70604F` | `#D4C4B2` | Supporting copy and quiet split arrows. |
| `text-tertiary` | `#8F7F6E` | `#A39585` | Item editor details. |
| `border` | `#C8BBAA` | `#776858` | Warm control and notice outlines. |
| `focus` / `accent-text` | `#A65312` | `#F6B469` | Shortcut recorder, warm links and one-time codes, including codes in Quick Access. |
| `editor-caret` / `editor-selection` | `#A65312` / `#F6C993` | `#F6B469` / `#7A4E22` | Secret note editor, separate from the menu field editor. |
| `error` | `#AA3027` | `#FFA396` | Both palettes: lock errors, Preferences errors and one-time codes in the last 5 s. |

- Use explicit app colors instead of the user's system accent. Warm controls use `.tint(Palette.brandAccent)`
  or `BrandPrimaryButtonStyle`; the lock form draws its own action.
- Medium strength is yellow, failure is red. The monochrome menu bar template takes its tint from macOS.

### Item icons

Rows that open a submenu show a 13 pt SF Symbol; on a selected row it uses
`on-selection`. Tints are in the front matter: `favorite` for `star.fill`,
`tint-folder` for `folder.fill`, `tint-tag` for `tag.fill`, `tint-note` for
`note.text`, `tint-identity` for `person.crop.rectangle.fill`, and `tint-neutral` for
`lock.square.fill`, `creditcard.fill`, `doc.fill` and `key.fill`.

The empty database's action rows put a 14 pt medium symbol, centred at its own size, on a 28 × 28 pt tile, radius 7:
`square.and.arrow.down` (Import Passwords…), `arrow.triangle.2.circlepath` (Sync Chrome Passwords…) and `plus` (New
Item…). They are single-layer outlines: a filled square on the tile would read as a second tile. The
tile uses `selection` in light mode or `quick-accent-dark` in dark mode at 16 %, with a `quick-accent` symbol.
On a selected row the tile is white at 10 % and the symbol is solid white.

Entry rows show the site icon: bundled for the top 100 sites, otherwise the one the
browser extension handed over (see "Site icons without telling anyone" in
[UX.md](docs/UX.md)). The app never fetches icons. A letter tile stands in until one
arrives, and stays when none does. Extension icons are cached outside the database;
an option to save them into the KDBX as custom icons, so they sync, may come later.
The tile takes one of six hues (14°, 28°, 42°, 95°, 168°, 345°) from a stable FNV-1a
hash of the title. It runs from saturation 0.45 / brightness 0.95 to 0.7 / 0.78, with
a 0.5 pt black 25 % stroke and a white letter. Favorites get an 8 pt star badge:
`favorite`, or `on-selection` on a selected row.

### Type tile

An item that is not a login stands for itself with a type tile in place of the letter tile: a rounded square
(radius 24 % of its side) in its kind's tint with a 1 pt `ink` 10 % edge, and the kind's outline glyph at half the side
in the kind's ink, medium weight. An identity shows its initials instead, two letters in bold at 39 % of the side
("EC" for Emily Chen). 16 pt in the menu, 32 pt in the details header, 34 pt beside the editor's title field. On a
selected menu row the tile is dropped and the glyph (or initials) is drawn bare in `on-selection`, larger: a tinted
square on the periwinkle bar would read as a second selection.

| Kind | Fill (light and dark) | Ink light | Ink dark | Glyph |
|------|-----------------------|-----------|----------|-------|
| Credit card | `#D18A32` 22 % | `#7A4508` | `#F0B36A` | `creditcard` |
| Identity | `#B8694A` 22 % | `#7E3A22` | `#E8A184` | initials (`person` in the submenu) |
| Secure note, document | `#D9A520` 26 % | `#6A4C06` | `#EAC45A` | `doc.plaintext` |
| Login, password | `#EE8C32` 18 % | `#A65312` | `#F6B469` | `key.horizontal`, `lock` |

New Item's submenu lists the five kinds with the same glyphs at 13 pt in `quick-secondary` (`on-selection` when
selected), no tiles and no shortcuts.

An icon carries at most one mark, in its bottom-right corner. An account with anything synced from Chrome (direct
channel) shows a colour Chrome badge, 44 % of the 16 pt list icon and 38 % of the 32 pt details icon, with a 1 pt
(list) or 1.5 pt (details) ring in the colour of the row behind it: `quick-surface`, or `selection` on a selected row. A
favorite shows only its star, where it has always been, and no badge. The badge is drawn, because the app icon's
padding leaves nothing readable at 7 pt. `[Chrome] updated …` on the `password` label and on previous passwords
describes one change, so it stays on favorites too.

### Large Type

Black 88 % panel. Letters, digits and symbols use the three `large-type-*` inks, so
digits and symbols stay distinct at a glance. Stripes alternate white 18 % and 9 %. A
real space is drawn as ␣ at white 55 %.

## Typography

One family pair: **SF Pro** (system) and **SF Mono**. Never ship a web font in the
app. Size is the hierarchy.

| Token | Family | Size | Weight | Use |
|---|---|---|---|---|
| `wordmark` | SF Pro | 15 | 600 | PasswordPie beside the lock mark |
| `database-name` | SF Pro | 17 | 600 | Filename on the form and locked card |
| `locked-title` | SF Pro Rounded | 19 | 700 | “Locked” during the ⌘L transition |
| `display-code` | SF Mono | 54 | 500 | Large Type (starts at 54 pt, shrinks to fit) |
| `search` | SF Pro | 16 | 400 | Header search field and placeholder |
| `code-lg` | SF Mono | 17 | 500 | Live one-time code |
| `item-title` | SF Pro | 18 | 600 | Details title, non-login form title |
| `title` | SF Pro | 16 | 600 | Login editor title, Preferences and Premium headings |
| `review-title` | SF Pro | 15 | 600 | Request review heading |
| `primary-label` | SF Pro | 13 | 500 | BrandPrimaryButtonStyle |
| `unlock-label` | SF Pro | 13 | 600 | Unlock and Create Database |
| `menu-item` | SF Pro | 14 | 400 | Menu rows, " — username" |
| `menu-action-title` | SF Pro | 14 | 500 | Title of an empty database's action row |
| `code-md` | SF Mono | 14 | 400 | Generated password |
| `body` | SF Pro | 13 | 400 | Details values, editor and Preferences text |
| `body-code` | SF Mono | 13 | 400 | Revealed secrets |
| `control` | SF Pro | 12 | 400 | Generator labels and controls |
| `caption` | SF Pro | 11 | 400 | Guidance, database links and action-row subtitles |
| `caption-medium` | SF Pro | 11 | 500 | Group names, lock errors, Touch ID and copy hints |
| `label` | SF Pro | 10 | 600 | Details field labels |
| `history-caption` | SF Pro | 10 | 400 | Previous password timestamps |
| `tile-letter` | SF Pro | 9.5 | 600 | Letter on a 16 pt tile |

- Secrets (revealed passwords, one-time codes, generated strings) are SF Mono. Masked
  secrets use semibold monospaced masks at the value size (13 pt, or 15 pt for prominent fields).
- Built-in details labels are lower case ("username", "one-time password"); menu labels
  are title case. Menu groups keep their source casing. Form sections can use upper case. The line under an action row's
  title is a sentence fragment in sentence case, with no full stop.
- Readable copy is at least 10 pt. The 9.5 pt tile letter is an icon label.
- SF Symbols are 13 pt in rows, 14 pt on an action row's tile, 8 pt for the favorite badge, 13 pt (edit, pin) and 15 pt
  (star) in details, and 16 pt for the gear. The submenu arrow is a drawn 8.5 × 10 pt
  triangle.

### CJK (简体中文)

The UI is English today. When strings are localized, CJK uses the system cascade with
PingFang SC and no bundled font: same size as Latin, line height +0.1, no letter-spacing,
no synthesized bold or italic, at least 10 pt. The wordmark stays Latin. Menu groups render as written.

## Layout

- **Locked panel**: 300 pt wide, radius 16, with 20 pt side, 18 pt top and 14 pt bottom insets.
  The plain one-field form is about 243 pt tall. Each optional Touch ID or key-file row adds 26 pt;
  creating a database adds a confirmation field and gap (46 pt). Fit content rather than fixing the height.
  Center a 32 pt pie and the wordmark 6 pt apart. Leave 16 pt before the database name, truncated
  in the middle with its full name in help. Guidance follows 3 pt below the title group.
  An error replaces that line in `error`, up to three lines, with the full message in help.
  Leave 12 pt before the 38 pt secure fields and 8 pt between fields and the 36 pt action, all radius 9.
  The Open / New links sit 14 pt below the last control.
- **Locked card**: ⌘L folds the menu at its current width and 144 pt height, radius 16, anchored at the top left.
  Center a stack of the 46 pt pie, a 14 pt gap, “Locked”, a 4 pt gap and the database name.
- **Unlocked panel**: radius 5. The 45 pt header puts a 32 pt pie at (4, 4), a search well at (38, 5)
  and a 30 × 30 pt gear button at (width − 34, 5). The well is 31 pt tall, radius 8, as wide as
  the panel minus 76 pt (224 pt in the minimum panel). The menu below is at least 24 pt tall.
- **Menu rows**: item 21 pt, separator 11 pt, group header 16 pt. Icon 16 pt at x 16, title
  at x 38, arrow slot 16 pt, 26 pt from the right edge. Plain group names start at x 12; "Show N
  more" at x 42. An empty database's action rows are 42 pt: tile at x 12, centred; title
  and the line under it at x 50, baselines 18.5 pt and 34 pt below the row top; 12 pt
  clear on the right, reserving another 16 pt for a submenu arrow when needed.
- **Width**: the widest row, at least 300 pt, at most a quarter of the screen. An action row
  counts the wider of its title and its line. It never
  shrinks while the panel is open.
- **Height**: header + rows, inside the visible frame inset 8 pt on the left, right and
  bottom. Longer lists scroll; hovering within 30 pt of the top or bottom auto-scrolls.
- **Placement**: from the menu bar icon, the panel hangs from the icon's left edge flush
  under the menu bar, with square top corners. From the shortcut, it opens at the saved
  position, or centered 20 % down the screen; it can be dragged, and a drop within 300 pt of
  the center snaps back.
- **Submenus**: child windows to the right of the parent (left when they do not fit), with
  5 pt above and below the rows so the first row lines up with its parent. Radius 5.
- **Details popover**: a system popover on the right edge of the row, 400 pt wide, up to
  500 pt tall (it scrolls). The cool surface fills the popover frame, arrow included. Header:
  32 pt tile, title, pin, star and Edit, 14 pt side padding, 10 pt vertical. Fields: 14 pt side
  padding, 5 pt vertical, at least 38 pt tall.
- **Generator**: a 412 × 300 pt child window. Its menu backdrop is cool; the controls retain warm tints. The password well is 28 pt tall, radius 5, and fills the row beside the button.
- **Detached windows**: Preferences is 760 × 600 pt (minimum 700 × 460), About 440 pt wide,
  Editor 450 pt wide and as tall as its form, the Premium window 400 pt wide. The warm surface runs under a transparent title
  bar. About and the Premium window use radius 12 cards. Preferences has none.
- **Preferences**: a 188 pt list of panes on the left, full height, under the title bar (the window has no title
  text). The pane fills the rest: 28 pt at the sides, 24 pt at the bottom, its heading 42 pt from the top of the window, a `title` heading with one `body` `text-secondary` line, then
  groups 26 pt apart (see **Preferences groups**). The pane scrolls; the list does not.
- **Large Type**: a borderless window at screen-saver level, sized to the password. Its largest
  size is the visible frame minus 48 pt in width and height.
- **Spacing rhythm**: 4 · 5 · 8 · 10 · 12 · 14 · 20 · 24. **Menu bar mark**: 18 × 18 pt.

## Elevation & Depth

- Surfaces are opaque and flat. No drawn shadows and no blur besides system window and
  popover chrome.
- **Shadow Vocabulary**: no custom shadow on controls or rows. The desktop window server
  provides separation around the menu and its children. A floating editor stays visible
  above ordinary windows because there is no Dock or ⌘Tab entry to retrieve it.

## Shapes

- The only gradients are on letter tiles. Generated bitmaps are never interactive backgrounds.
- When the panel hangs from the menu bar icon, only its bottom corners are rounded.
- The app icon is a full-bleed cream tile with the pie at 84.2 % of its width; macOS applies
  the mask. See `art/README.md`.

## Components

- **Lock form** — one secure field and Unlock, or two fields and Create Database. Return moves
  from the first field to confirmation, then submits. Never disable Unlock just because the
  password is empty: a key file may be sufficient.
- **Key file row** — for a KeePass database (`.kdbx`, `.kdb`), under the Touch ID row: a 22 pt `caption`
  `quick-secondary` key symbol and the key file's name, middle-truncated, centered, with a 11 pt `xmark.circle.fill`
  after it that forgets the file (help: "Forget Key File"). With no file it reads "Choose Key File…", or "Add Key File…"
  on the New Database form, which asks first with the warning below. See "A key file that stays on this Mac" in
  [docs/UX.md](docs/UX.md).
- **Unlock motion** — while a database opens, the form stays in place: the field, the Touch ID and
  key-file rows and Open / New stop taking input. Fields dim to 55 % and secondary actions to 40 %. The button reads
  "Unlocking…" or "Creating…", and the pie's rim spins (not with Reduce Motion). On success the pie pulses, then
  0.4 s later the form fades and scales to 0.97 over 0.3 s and the menu takes over. A wrong password
  shakes the window (8 pt, three swings, 0.5 s), then shows the error and selects the password.
- **Lock motion (⌘L)** — the locked card fades in over the menu while the panel folds to the card in
  0.2 s and its corners go from 5 to 16. At 0.22 s the pie settles and the padlock clicks. At 0.9 s
  the card lifts 6 pt and fades out over 0.3 s. The menu shortcut during the scene grows the card
  into the lock form.
- **Menu bar mark** — the 18 pt monochrome pie carries a neutral dot at the lower right for five
  seconds after a standing permission is used, or while a request from another Mac is unannounced.
  Acknowledging the notice clears only the request reason for the dot. The development build uses a
  separate lower-left square. Both marks have a transparent gap around them.
- **Header** — pie (Open / New Database), “Search PasswordPie” and an outline gear (search scope, New
  Item, Lock, Preferences, databases, Quit). The 13 pt magnifier at (45, 14) and the padding both focus
  the field. Its single-line editor starts at (63, 10), 22 pt tall. Replace the 1 pt `quick-border`
  with a 1.5 pt `quick-accent` stroke while editing. Draw a 1 pt separator at y 42, inset 10 pt, only
  for an empty query when the first row is not a group header.
- **Reopening** — within 10 seconds of closing, the menu comes back with its search (selected, so typing
  replaces it) and selected account. See "Pick up where you left off" in [docs/UX.md](docs/UX.md).
- **Menu row** — icon, `menu-item` title (middle-truncated), optional " — username" for duplicate
  titles, optional arrow. Inset the `selection` fill 5 pt horizontally and 0.5 pt vertically, radius 6.
  Keep the entire row clickable. Activating an item flashes the selection
  off for 50 ms, back on, and acts 150 ms later.
- **Group header** — 16 pt band without fill or rules. Use `caption-medium` in `quick-secondary` as written.
  Not selectable.
  The header of an app's group (the accounts linked to the app in front) puts the app's icon, 11 pt, at x 6 and
  the name 5 pt after it. A site's group has no icon. See "An account remembers its app" in [docs/UX.md](docs/UX.md).
- **Separator** — 11 pt row with a centered 1 pt line at 16 % of `quick-text`, inset 10 pt on both sides.
- **Show N more** — selectable in `quick-accent` or white when selected; replaces itself with the hidden rows.
- **Hover timing** — a submenu or the generator opens 0.2 s after the pointer rests on its row. The first
  details popover since launch waits 0.7 s and animates in; later ones open at once. Moving towards an
  open submenu delays the change of selection by 0.2 s. This holds for a row that is already selected (the first
  row of a new showing, or one the keyboard moved to) and is not open yet: the pointer moving onto it opens it
  with the same delays. A row whose submenu, generator or details are open stays as it is. A panel that appears
  under a resting pointer opens nothing until the pointer moves.
- **Empty database** — when the open databases hold no visible entries (the Recycle Bin does not count), the
  menu is: a "Get Started" group header, the action rows, a separator, then Password Generator as a normal row,
  last. "Import Passwords…" (From a browser or a password manager) opens Preferences at Import. "Sync
  Chrome Passwords…" (Search what Chrome saved on this Mac; direct channel only, the App Store app has no Chrome
  reader) opens Preferences at Browsers, and does not switch sync on: that asks macOS for the Chrome key, which the user
  has not asked for yet. "New Item" (A login, card, identity, note or password) opens the
  submenu of kinds, as the gear's New Item, with the arrow at its end.
  The first action is selected on open. Action rows are selectable, run on Return or click with the usual flash, hide
  the panel, have no arrow, and open nothing on hover; New Item opens its submenu like any submenu row. Selected, the row takes the `selection` fill with
  `on-selection` title and symbol, tile at 10 % and subtitle at 94 %. VoiceOver reads the title, then the line. The
  group and the rows go with the first entry, and the generator returns to its usual place. Searching an empty
  database still shows "No items found", and the browser's site section stays above everything.
- **Details popover** — header (the 32 pt site icon or type tile, the title in `item-title`, then pin, the star and
  "Edit" in `quick-accent` 12.5 pt medium at the trailing edge), then one field per value: username, password (+ strength
  and previous passwords), one-time password, websites, custom fields, notes, tags. A card and an identity lay their
  fields out as their kind reads (docs/UX.md, "A form for each kind of item"):
  - Card: card number first, 15 pt SF Mono, hidden as "•••• •••• •••• 4242" (semibold dots) until Reveal; then
    expires, CVV and PIN in three equal columns; cardholder; short custom fields (24 characters or fewer, not hidden)
    two to a line, a value of digits in SF Mono; notes in `quick-secondary`.
  - Identity: email first at 15 pt; phone (SF Mono) and birthday side by side; the address on up to three lines;
    company and the rest.
  - Fields side by side share one hairline above the line, and a 0.5 pt `Color.primary` 10 % divider runs the full
    height between them. Hairlines are inset 14 pt from both sides. Up and down walk the same order. Pin opens that account in its own utility window and
  hides the menu.
- **Linked apps line** — under login and password titles, always present so the header stays 60 pt and fields
  never shift. With no apps linked: a quiet `+ Add app` button (18 pt tall, radius 5, 1 pt ink 25 % outline, 8 pt side
  padding, `caption` `quick-secondary`; hover fills `quick-field` with a 45 % outline and `quick-text`; open shows a
  `quick-accent` 85 % outline). With apps linked: "Shown first in" in `caption` with secondary styling, then one token per
  app, 6 pt apart, then a chip-adjacent `+` pill (24 × 18 pt visual, ≥ 24 × 24 pt hit target). A token is 18 pt tall,
  radius 5, a 1 pt ink 25 % outline and no fill: the app's icon at 12 pt, its name in `caption` `quick-text` (capped at
  136 pt with tail truncation), and a 7 pt bold `xmark` at 60 %, 5 pt between them and 6 pt at the sides. The close
  mark is always there, so nothing moves under the pointer. Hover: `quick-field` fill, outline at 45 %, mark at 100 %.
  A click anywhere on the token unlinks. Apps that do not fit collapse into an interactive `2 more ⌄` pill (no `+`
  sign) that opens a `quick-surface` popover listing all linked apps with a dedicated `×` remove button per row. Clicking
  `+ Add app` or `+` opens a `quick-surface` popover with the active app first (`Active app`), then `Running apps`
  (flagging apps previously removed from this account as `Removed earlier`), `Choose App…`, and a disabled browser note,
  while keeping the details open.
- **Link bubble** — says that an account was linked to an app, was unlinked, automatic adding stopped for an app
  ("Stopped adding Relay automatically", with "Turn Back On" and a swap double-click guard `≥ max(NSEvent.doubleClickInterval, 0.5 s)`),
  or that a site was added to an account ("portal.example is now a website of Northwind SSO", with "Undo"; then the
  account's icon carries no app mark). A borderless panel that never takes focus, at the pinned windows' level, centred
  48 pt above the bottom of the screen's visible frame. 44 pt tall, at most 560 pt wide, radius 10, `surface` with a
  1 pt `border` outline and the system window shadow; nothing behind it shows through. From the left, 12 pt in: the
  account's 24 pt icon with the app's icon as its mark (13 pt, bottom right, a 1.5 pt `surface` ring, radius 4, set
  6 pt out) — or for app-level stop, the app's 24 pt icon with a muted `nosign` mark in the same 28 pt leading width so
  text never shifts on swap — one line in `body` medium, cut in the middle when long, and one compact quiet split action
  button: "Undo", or "Turn Back On". It fades in and out over 0.2 s, stays 6 seconds, and waits while the pointer is on
  it. Locking closes it. Orange is not used: the bubble is a notice, not the surface's main action.
- **Pinned window** — one `quick-surface` window per account; pinning again brings it forward and leaves it in place. A
  new window starts at the top-right of the screen; each further one steps 28 pt down and left. Its level
  is the main-menu level minus 2, so it stays above normal windows and under PasswordPie's menu, also after
  PasswordPie deactivates. It never takes focus, so the app underneath keeps the caret while a field is
  clicked. While one is open, Control-Command-C (username), Shift-Command-C (password) and Option-Command-C
  (one-time password) work in every app and copy from the top window; clicking a window brings it to the top.
  Only its close button dismisses it; clicking elsewhere and copying or opening a field do not. Locking the
  vault or trashing the account does.
- **Primary button** — `BrandPrimaryButtonStyle` sets a 13 pt medium label on flat orange, 12 pt horizontal
  and 3 pt vertical padding, radius 6. Pressing reduces fill opacity to 80 %. The lock form has its own
  semibold, full-width action with white text on periwinkle. Its secure field has an 11 pt inset and a 1 pt border, replaced by a
  1.5 pt `quick-accent` outline while editing.
- **Split action button** — `SplitActionButton`, the one control for an action with an optional menu. The
  word runs the action; the arrow, present only when there is more, opens a menu that never repeats the word.
  Radius 5. Quiet: `field-surface`, `text` label, `text-secondary` arrow, ink 25 % hairline and divider. Primary:
  `brand-accent`, `on-accent` label and arrow, `on-accent` 28 % divider, no outline. Hover adds ink 10 %, pressed
  ink 18 %. Compact is 20 pt tall in `caption` with a 20 pt arrow; regular is 28 pt in `control` with a 24 pt arrow.
- **Copy hints** — only the popover’s built-in username and password show ⌃⌘C and ⇧⌘C. Omit a hint
  if its shortcut conflicts with the menu hotkey. Align it right in `caption-medium` and `quick-secondary`,
  leaving 8 pt after the value and at least 48 pt for the hint (72 pt with a menu). Hide it in place
  when the action appears. These are labels, not new bindings. Pinned windows show the actions instead.
  Plain ⌘C stays text copy; never preview a password in search or in an accessibility label.
- **Detail field** — `label` above the value, with a hairline on top. States: normal; focused (keyboard,
  `focused-row` inset 5 pt horizontally, radius 7); hover (a 1 pt dashed outline, dash 3 gap 2, radius 6, in `quick-secondary` 70 %, inset
  4 pt from the row's sides and 3 pt from its top and bottom, so it surrounds the whole row that takes the click; and
  inside it a compact quiet split action button at the right: "Copy" for most fields,
  "Open" for a website; a password's arrow adds Reveal / Conceal and Large Type, a website's adds Copy and
  Open and Fill. The password's Large Type shows its shortcut, ⇧⌘O, at the right of the menu item, as macOS menus do; a
  hidden field of the user's own and a previous password show none (docs/UX.md, "Large Type from the keyboard"). A click anywhere in the outline runs the button's action, also when that click is the one that
  brings PasswordPie to the front (macOS 15 and later); docs/UX.md, "The whole field is the button"); flashing (Return shows the button at 40 % for 0.3 s, then runs the
  primary action). In the popover, copy and open hide the panel. Masked secrets show 8 to 16 bullets; holding
  Option or Reveal shows them in `body-code`. The pinned window does not inherit a held Option, and that
  reveal clears when PasswordPie resigns active. An explicit reveal stays until conceal. Notes wrap to 8 lines.
- **Previous passwords** — direct channel. Below strength: a 28 pt row, `▸ previous passwords (2)`, in `caption`
  with secondary styling. When open it keeps the count and adds `⋯` on the right. History focus uses
  `focused-row` across the width. A row is two lines: `history-caption` for the time
  (`updated Oct 20`, `date unknown`, then `· not used yet` for a value never saved; `new · not used yet` alone for the password Reset Password generated, and the Chrome mark for a value from
  Chrome), and the value below. Two compact quiet split action buttons sit at the right and are always visible: Restore
  (Use for a value never saved) and Copy. Focused, they read `Restore ⌘↩` and `Copy ↩`, and neither is styled as the
  default. Clear Previous Passwords asks inline, because a modal would close the popover.
- **Chrome update failed** — below strength: the Chrome mark, `caption` `error` text and a compact quiet Try Again.
- **Notice row** — one shared slot under search. Show the Chrome question first, then an unreadable
  database warning, then unannounced requests from other Macs, then other database notices.
  For requests, Review opens Preferences → Agents. The × acknowledges the notice without rejecting the request.
- **Chrome batch row** — 26 pt, under the search field, ink 3 % fill and an ink 25 % line under it: `caption`-sized `quick-text`
  summary, `quick-accent` Review and a `quick-secondary` ×. It never takes the keyboard.
- **One-time code** — grouped code in `code-lg` `accent-text` with a 14 pt countdown pie; both turn `error`
  in the last 5 s.
- **Locked one-time code** — no Premium, on both channels. In the details the row keeps the unlocked row's height (45
  pt), so it does not jump when Premium arrives, and takes a `field-surface` 55 % tint across its width (the focused
  `focused-row` fill wins). A `lock.fill` about 8 pt tall (9 pt font) in `accent-text` 85 % follows the label.
  Where the code would be: six 7 pt dots in `accent-text` 50 %, 4.7 pt apart in two groups of three with one empty slot
  between them (centres 11.7 pt apart, 23.4 pt across the gap), the first centre 17.5 pt from the row's leading edge,
  and their centre halfway between the label's baseline and the row's bottom edge (29.5 pt down a 45 pt row). No
  countdown pie and no text. A compact primary split action button, Upgrade to unlock (label semibold), is always
  visible 10 pt from the right, centred in the row. Clicking the row or the button, or Return on the row, runs it.
  VoiceOver reads "Locked. Included with Premium." for the dots, not each dot. The item's code is never computed and its
  period never read.
- **Item editor** — a 450 pt wide floating window on `surface`. Its scroll body follows the form up to
  the smaller of 720 pt and the visible screen height less 160 pt. The footer is additional. The login
  title uses `title` beside a 28 pt site icon. During a save the form is disabled at 50 % opacity.
  The window grows and shrinks downward from its top edge. Content scrolls above a fixed footer: a 1 pt `ink` 10 % hairline inset 20 pt, then
  Move to Trash on the left and Cancel and Save on the right, 76 × 28 pt, radius 6, 14 pt above and below (Cancel
  `#FFFDF8` with a 0.6 pt `ink` 16 % edge; Save `brand-accent` with `on-accent` semibold). The window title is "New
  Item" while the kinds are on show and "Edit Credit Card" (the kind) otherwise. A new item's editor starts with the
  kind strip: full width (410 pt), 28 pt tall, `ink` 7 % (12 % dark), radius 7; each kind as wide as its name; the
  chosen one a `field-surface` segment 24 pt tall, radius 5.5, 0.5 pt `ink` 16 % edge, its name semibold `text`, the
  others `text-secondary`; 18 pt below it.
  A card, an identity, a note and a password use labelled fields: the 34 pt type tile, 12 pt, then the title field
  (36 pt, `item-title` 18 pt semibold, 12 pt inside). Each field is its name, lowercase, 10.5 pt medium `text-secondary`,
  5 pt above a `field-surface` box 30 pt tall, radius 6, 0.8 pt `ink` 16 % (20 % dark) edge, text 10 pt in; the box
  with the keyboard has a 1.5 pt `focus` edge. Fields 12 pt apart; side by side with a 12 pt gap, widths by weight
  (city 1.4 : state 0.6 : ZIP 1). A section starts with its name in upper case, 10 pt semibold `text-tertiary`,
  0.7 tracking, 22 pt after the field above. The card number, expiry, CVV, PIN and phone are SF Mono 13; the card's
  network sits inside the number's box at its end, upper case 8.5 pt heavy italic in a 0.8 pt `ink` 30 % box, radius 3,
  15 pt tall. An eye sits inside a hidden field's box at its end, 12 pt `text-tertiary`. "+ Add Field" and "+ Add
  One-Time Password" in `body` `text-secondary`, 16 pt under the last field, 18 pt apart.
  A secure note: under the title, 14 pt down, a toolbar 16 pt tall: "Selected text" (10.5 pt medium
  `text-secondary`), Mark secret ⌘⇧S (`key.horizontal` and 12 pt `text`; disabled at 55 % without a selection), and
  at the end Conceal secrets (`eye.slash`, 12 pt, a mini switch). Then the "note" box, 268 pt tall: 14 pt text with
  7 pt line spacing, 10 pt inside; a secret is SF Mono 13 on a chip, radius 4, 19 pt tall, 4 pt wider than its
  letters each side: `brand-accent` 16 % when shown, `ink` 8 % with bullets in place of its letters when concealed.
  No Add Field.
  The login's form is the one below, unchanged. While a save is being written the content is
  at 50 % opacity and takes no input, the three buttons are disabled, a small spinner sits before Cancel, and Save reads Saving…. A
  save that failed puts one `caption` line in `error` between Move to Trash and Cancel, up to two lines. First
  the site icon (28 pt), the title in 16 pt semibold and the favorite star (`favorite` when on, `text-secondary` outline when
  off). Then cards: `field-surface`, radius 8, 20 pt from the window edge, 12 pt apart, rows 30 pt with a `Color.primary`
  8 % line inset 12 pt. A row is a 122 pt label column (`control`, `text-secondary`) and the value in `body`; a
  secret that is shown is `body-code`. A value is a plain field: only the one with the keyboard gets a `surface` fill
  and a 1.5 pt `focus` outline, radius 5. Row actions sit in 20 pt slots at the end, in `text-secondary`: `eye`, then
  `minus.circle` last. A list (websites, other fields) ends with a 28 pt add row in the value column: `plus` and the
  label in `control` `text-secondary`. Orange is only Save, the focus outline and a switch that is on. Other fields
  and Notes have a 11.5 pt medium `text-secondary` name over the card. Unnamed form fields is one folded row: a
  chevron, the name and the count; open, a small Remove All… button sits at its end and the rows follow.
  Behavior: docs/UX.md, "Edit every field of an item".
- **Password reminder** — `error` is its only colour. In the menu, Passwords to Change is the first row: the
  `clock.badge.exclamationmark.fill` symbol in `error`, the title, and the count in `error` `menu-item` 6 pt before
  the arrow (`on-selection` on a selected row). A due account has a 6 pt `error` dot at the top right of its icon,
  clear of the star and the Chrome badge at the bottom right. In the details, a 30 pt `change password` row under
  strength: the phrase in `body` (`error` from the due day on) and a small Reset Password button at the end; when its new password
  could not be written, one `caption` line in `error` under the phrase. In the
  editor, a Password reminder card after the main one: Change every (a pop-up, and a 56 pt days field for Custom) and,
  once a period is set, Reset link. A Custom that is not a whole number of days from 1 to 3650 stops Save and shows one
  `caption` line in `error` under Change every, cleared when the field or the pop-up changes. Behavior: docs/UX.md, "A reminder to change a password".
- **QR scan button** — at the end of the editor's One-time password field: `qrcode.viewfinder` as a borderless menu
  button. A click scans the clipboard; its menu has Scan Clipboard and Choose Image…. The whole row takes a dropped image
  or image file, and ⌘V of an image in the field scans it. A failure is one `caption` line in `error` under the field; a
  code that reads shows under it as the **One-time code**, or the **Locked one-time code**'s dots with Upgrade to unlock (no
  tint).
- **Add Two-Step Code window** — 380 pt, `surface`, 16 pt padding, floating level so it stays over the browser.
  Choosing: a 22 pt `qrcode` symbol in `brand-accent`, the issuer in `body` semibold, the account in `body`, "Scanned on
  host" in `caption` `text-secondary`; "Add to" in `caption` semibold `text-secondary`; then a 220 pt list of radio rows
  (title, and username · "has a code" in `caption` `text-secondary`), the page's site first, a plain search field with an ink 20 % radius 5
  hairline (no system focus ring), the search results, and New Item with the title it will get. Cancel and Add (`BrandPrimaryButtonStyle`, default). Add on an
  item with a code asks "Replace the existing code?" (Replace is destructive). Added: "Added to <title>", the **One-time
  code** on an ink 5 % radius 8 well with a quiet Copy and a primary Done; locked, the **Locked one-time code**'s dots and
  Upgrade to unlock, which is primary, and Done a
  plain system button. Expired: one `body` line and a primary Close. Never the system's blue default button. Locking
  closes it.
- **New password question window** — direct channel only. 380 pt, `surface`, 16 pt padding, floating level so it
  stays over the browser, where the website's own answer is. The window's title is the account's title. A 22 pt
  `key.horizontal` symbol in `brand-accent`; "Did <host> accept the new password?" in `body` semibold; one `caption`
  `text-secondary` line saying what Use New Password does. Not Yet (Escape) is a plain system button and Use New
  Password is `BrandPrimaryButtonStyle`, the default. A write that failed adds "Couldn't save. Nothing changed." in
  `caption` `error` and the window stays. The close button is Not Yet. Never the system's blue default button. Locking
  closes it.
- **Browser question window** — direct channel only: "Allow “<browser>” to fill passwords?", asked once per browser
  built on Chromium (docs/UX.md, "Other browsers built on Chrome"). 480 pt, `surface`, 20 pt padding, the
  approval window's panel (no title, no close button), in front of everything. Two icon rows share one text edge 44 pt
  in: the pie at 30 pt with "PasswordPie" in `caption` medium `text-secondary` over the question in `title` (16 pt
  semibold), then the browser's own icon at 32 pt with its name in 14 pt medium and "Signed by <organization>" in
  `caption` `text-secondary` (left out when the certificate names none). Below, from the left edge: what it gets in
  `body`; the rule for deciding in `body` medium; where to change the answer in `caption` `text-secondary`. The
  browser's name never breaks across lines. No fills, cards or rules: only the buttons are filled. Don't Allow and
  Allow are two plain system buttons of equal width, large, 10 pt apart; neither is the default and no key presses
  either, so neither answer is pushed. Never `BrandPrimaryButtonStyle` here, and never the system's blue default
  button. Board and critic log: `art/browser-approval/`.
- **Allow line** — over a browser the person said no to, the extension banner's row reads "Allow “<browser>” to Fill
  Passwords…" with that browser's icon: the same row, height and hover as "Add Chrome Extension…". A click opens the
  browser question window again.
- **Move to Another Database…** — from an eligible item's details. The 440 pt window has 16 pt padding,
  12 pt between sections and a 13 pt semibold source heading. Show a destination picker only for multiple
  choices. Keep the folder and history consequences above Cancel and Move. Refusals and failures use 11 pt
  `error`. Disable Move until valid. After success, offer Show Item and Done. Locking closes the window.
- **Requests from other Macs** — direct download only. In Preferences → Agents, a 12 pt medium agent
  name anchors the row. Group the Mac and time, command, project and item count below or beside it in
  11 pt text. Middle-truncate long commands and paths. Keep Reject and Review… at the right. Reject All
  asks for confirmation. List existing permissions separately by database with a Revoke action.
- **Request review** — direct download only. A waiting request can add up to two 11 pt lines below the database name
  on the lock form. The review itself is 580 pt wide with 20 pt padding. Keep the 15 pt semibold
  heading and 12 pt request summary above a scrolling body capped at 460 pt. Set command previews
  in 11 pt monospace. Keep problems and the action bar outside the scroll area, Reject on the left,
  available durations on the right. The one-use action includes a Touch ID symbol.
- **Preferences pane list** — `surface` with ink 4 % over it, and a 1 pt ink 8 % line on its right edge. Rows start
  42 pt from the top of the window, 8 pt from the sides, 30 pt tall, radius 7: a 13 pt symbol in a 20 pt slot, 8 pt,
  the name in `body`. No tile behind the symbol. Unselected: the symbol is `text-secondary`. Selected: the row takes
  `brand-accent` at 14 % (22 % in dark), the symbol `accent-text`, the name `text` in medium. The `selection` fill is
  not used here: the list says where you are, and the page's controls stay the loudest thing in the window. A row
  under the pointer that is not selected takes ink 6 %. Premium is the last row, as the others.
- **Preferences groups** — no cards. A pane is its `title` and one `text-secondary` line, then groups 26 pt apart.
  A group is its name in `caption` semibold `text-secondary` (sentence case), a 1 pt ink 9 % line 6 pt under it, and
  its rows 12 pt under that, with the same line between rows. General's first group has no name. Content is at most
  560 pt wide, 28 pt from the list.
- **Preferences controls** — the shortcut's keys and a pop-up menu share one box: 30 pt tall, radius 7,
  `field-surface` at 70 %, a 1 pt ink 16 % outline. Keys are `body` medium on ink 7 % radius 4 chips. A pop-up shows
  its value and a 9 pt `chevron.up.chevron.down` in `text-secondary`. Recording: "Press a shortcut…" in
  `accent-text` and a 2 pt `focus` outline. Reset and Cancel are `caption` medium `accent-text`, left of the box.
- **Import > sources** — the header's second line is the database's name. Two columns 28 pt apart, Browsers and
  Password managers, each a group name, its line, and rows. A row is 40 pt tall: the source's icon at 26 pt, 10 pt,
  its name in `body`, and at the right edge the kind of file in `caption` `text-secondary`. A 1 pt ink 9 % line
  under each row. Under the pointer the row takes `brand-accent` at 14 %. No chevrons and no boxes. Then a line and
  one row across both columns, Another App, with "Any CSV file with a header row" at its right. Last, one `caption`
  `text-secondary` line on where the file is read. The icon is the installed app's own icon; a source that is not
  installed shows the icon bundled for it (`Assets/ImportIcons`) on a white plate, radius 20 % of its size, with a
  black 10 % hairline, so a dark mark stays visible on the dark surface. A source with neither shows a letter tile,
  as items without a site icon do.
- **Import > a source** — a quiet "‹ All Sources" button, then the source's icon at 34 pt beside "Import from
  Chrome" in `title` and the database's name in `body` `text-secondary`. Two parts follow, each a `body` semibold
  title with no box and no number. Part 1: the export steps, 7 pt apart, each a `caption` semibold `text-secondary`
  digit and the step in `body`, menu and button names in semibold. Under the first step, Open Chrome (system button;
  only when the app is installed). After the last step, where the source has one: "Or paste into Chrome's address
  bar:" in `caption` `text-secondary` and the address in `body-code` in a 26 pt box (radius 6, `field-surface` at
  70 %, ink 14 % outline) with a `doc.on.doc` copy button inside its right edge. Part 2: the drop zone, then what
  importing does in `caption` `text-secondary`.
- **Drop zone** — the page's only box: radius 12, `field-surface` at 70 %, a 1 pt ink 12 % outline, at least 76 pt
  tall. "Drop the file here" in `body` medium and the file names it takes in `caption` `text-secondary` on the left;
  Choose File… (`BrandPrimaryButtonStyle`) on the right. A file dragged over it: the outline is 1.5 pt
  `brand-accent` and the fill `brand-accent` at 12 %. With a file read, the same box holds a row: `doc.fill`, the
  count and file name in `body` medium, and the one primary action, Import N Passwords (`BrandPrimaryButtonStyle`),
  with Choose Another File as a link. While a file is being read: a small system progress spinner and "Reading
  name…" in `text-secondary`. A password field (system secure field, 220 pt) with Unlock replaces the button until
  the file opens. Errors are `caption` `error` under the box. Done: `checkmark.circle.fill` in `text-secondary`, what
  happened in `body`, and for a plain-text file Delete File and Keep File (system buttons). Orange is never a status.
- **Preferences > Database, key file and master password** — groups under the Database group. "Key file": `body`
  medium title, a `caption` `text-secondary` line that says what the open database needs, and "On" with a check when it
  has one. Below that, system buttons at their natural width: Add Key File… and Use Existing Key File…; then, on a second
  row, Remove Key File… (only with a key file) and Forget Key File at the right (only when this Mac keeps one). The outcome is a `caption` line, `error` when it
  failed. "Master password": the same title and line, and Change Master Password… at the right. Every button that changes
  keys is disabled while the database is locked or is not a `.kdbx`. The warnings are system alerts (warning style), not
  custom views: Without this key file, the database cannot be opened, and PasswordPie cannot recover it. Keep a backup
  somewhere else: not in the database's folder, and not in the same cloud storage.
- **Premium window** — both channels. 40 pt pie, `title`, one line of `body` `text-secondary`. App Store channel: no
  sign-in block and no account line; the status line, the plan cards, Restore Purchases and Manage Subscription.
  Direct channel: the status block, then, without Premium, the direct offer and Open Account Settings; with an
  activation only, Open Account Settings. No sign-in, no email, no Sign Out. It closes by itself when Premium arrives,
  unless it has something to say, such as an activation.
- **Status block** (direct channel) — the title ("Free", "Premium is on", "Premium is off") in `body` medium and its detail
  in `caption` `text-secondary`. An activation in its last 30 days adds one `body` medium line saying when it ends. A
  link's outcome follows as a `caption` line: `error` when refused, `text-secondary` otherwise. Orange is never a status.
- **Direct offer** (direct channel) — a hairline, one `caption` line, then Get Premium (a regular primary split action
  button, the surface's one main action) and Redeem a Key (system button); a hairline, the `caption` line on how
  Premium already bought reaches this Mac, and Open Account Settings (system button).
- **Plan card** — radius 12 on `field-surface` with an ink 7 % hairline: the plan name from Apple in `body` medium, one
  `caption` line, and a regular split action button at the right: primary for the one-time plan, quiet for the subscription,
  so the surface keeps one main action. The button shows the price from Apple, and no price is ever written in the code. While
  buying it says "Waiting…"; an owned plan shows "Owned" in `text-secondary`.
- **Premium pane** (App Store channel) — last in the Preferences list: the status line, then the plans as rows.
- **Premium pane** (direct channel) — last in the Preferences list: the status block and the direct offer, as in the
  window. Errors use `error`; everything else `text-secondary`. Orange is never a status.
- **Strength meter** — 5 pt capsule on a 12 % track, at least 6 pt wide: `strength-weak` below 0.4,
  `strength-medium` below 0.7, otherwise `strength-strong`.
- **Password Generator** — password well (`code-md`), a regular primary split action button (Copy, with Save as
  Password Item in its arrow), Characters / Words segmented control, slider rows (70 pt label, 24 pt value), "Avoid
  ambiguous characters" or a separator picker, Regenerate Password and a system progress bar for strength. The
  split button is ours; the rest are system controls.
- **Large Type** — `display-code`, radius 14, 24 pt padding. Characters stay in groups of 4 on alternating
  stripes, with nothing inserted between groups. The window wraps whole groups. It closes on any key, when it
  loses focus, and when the vault locks.

## Do's and Don'ts

### Do:

- **Do** add a token here and in `Palette.swift` before using a new color.
- **Do** check contrast: at least 4.5:1 for text.
- **Do** keep revealed secrets in SF Mono and mask them by default.
- **Do** keep search focused as selection moves, and label only the shortcuts available for the current field.

### Don't:

- **Don't** bring back the silver shield, metal seams, door or dial.
- **Don't** use the system accent in place of the Quick Access selection or warm primary action.
- **Don't** use `brand-accent` as text on cream or put white text on orange.
- **Don't** add shadows, blurs or gradients beyond the ones listed.
- **Don't** use a web font, emoji or illustrations in the panel.

## Responsive behavior

The unlocked panel sizes itself to its rows and any 26 pt notice, and resizes animate in 0.075 s. The locked panel sizes itself to its
form, and the locked card is always 144 pt tall. Surfaces follow light and dark, except the always-dark Large Type panel. Dynamic Type is not supported.

## Known gaps

- **Two panel radii**: the locked panel is 16 and the unlocked panel 5, so corners change during unlock.
- **Two reds**: `error` and `strength-weak` are close but separate.
- **Two strength meters**: details draws its own capsule; the generator uses a system `ProgressView`.
