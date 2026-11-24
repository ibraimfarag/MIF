# Design system — one grid, one scale, one set of tokens

**What this is.** The visual contract every screen in MI CS is built against: the
surfaces and inks, the type scale, the spacing grid, the shapes, the motion. It
exists so the next screen is a decision about *what to show*, not about which of
six greys matches the card it sits on.

**State.** Tokens and both `ThemeData`s ship (`lib/core/theme/tokens.dart`,
`lib/core/theme/app_theme.dart`); the eight tints the screens keep recomposing now
have named tokens, measured in `docs/CONTRAST.md` (47 of 47 pairs in each mode).
Every surface is on the system: the thirteen routed screens (all ten
`lib/features/settings/sections/` files with them), the tray window
(`lib/core/window/tray_panel.dart` — its seven hand-built styles, ten alpha blends,
four raw radii and twelve raw gaps are gone), and the shell's own chrome except
what is deliberately outside the palette: the three macOS traffic-light dots and
their idle alphas (documented window chrome in `app_shell.dart`, carrying no text,
so no contrast pair applies), the title-bar height, and the brand mark's
cyan→green gradient (the logo, not a surface). The one unnamed compute the
migration killed is the `Color.lerp(...)` tint the shell used to sit on — flat
`background` now — and the hand-built alert card is an `AppCard` raised.
`test/ui_type_scale_test.dart` pins the scale the screens read.

## The rule

Read a token; do not write a number.

* A colour is a palette token (`AppColors.cyan`, `AppColors.errorWash`) or a
  theme role (`Theme.of(context).colorScheme.onSurface`). Never a hex literal,
  never `Colors.white`, never a `.withValues(alpha: …)` blend composed in a
  widget.
* A size is an `AppTypography` slot reached through the theme's `TextTheme`.
  Never a `fontSize:` in a screen.
* A gap is an `AppSpace` step. A corner is an `AppRadius` step. An icon is an
  `AppIconSize` step. A duration is an `AppMotion` duration passed through
  `AppMotion.of`.

The reason is not tidiness. The old UI drifted to eleven type sizes (10, 10.5, 11,
11.5, 12, 12.5, 13, 13.5, 15, 16, 18) and a 9 % blend that only one screen used —
and a colour that exists only after a widget computes it is a colour no audit can
measure. Both the contrast suites and the type-scale test can only assert about
things that have names.

## Surfaces

Four grounds, each one step away from the last. Depth is expressed by *which*
ground a panel is on, and by the 1 px border — not by a shadow.

| Token | dark | light | Use for |
|---|--:|--:|---|
| `background` | `#0A0E14` | `#F4F7FB` | the page itself, behind everything |
| `surface` | `#111826` | `#FFFFFF` | a card, a panel, a list that sits on the page |
| `surfaceRaised` | `#151E2E` | `#FBFCFE` | what floats above a card: dialog, popup menu, command palette, hover row |
| `surfaceSunken` | `#06090E` | `#E8EEF6` | a recessed well: log output, code block, zebra row |

`surfaceRaised` is deliberately *lighter* than `surface` in dark mode and only a
whisper lighter in light mode; in light mode the border carries the separation, so
`surfaceRaised` does not have to be a visible grey. A fourth grey that is 2 % off
its neighbour is how a card stops looking like a card.

## Ink

Three inks, not twelve.

| Token | dark | light | Use for |
|---|--:|--:|---|
| `textStrong` | `#F8FAFC` | `#0B1220` | headings, the primary line of a row, a number that matters |
| `text` | `#E2E8F0` | `#0F172A` | body copy — the default |
| `muted` | `#788AA0` | `#5B6B7F` | a timestamp, a unit, a caption, a disabled label |

`textStrong` exists because hierarchy on a dark ground cannot be carried by size
alone: 21 px and 13 px of the same near-white read as one block. Headings get the
extra step.

## Semantic colour, and the wash under it

The four semantic hues keep the same value in both modes, on purpose: a red badge
is the same red whatever theme the operator is in, so a screenshot pasted into a
ticket means the same thing. What changes is the ground it sits on.

| Hue | dark | light | Means |
|---|--:|--:|---|
| `cyan` | `#22D3EE` | `#0891B2` | the accent: primary action, selection, "live" |
| `green` | `#34D399` | `#047857` | success, allowed, compliant |
| `red` | `#FB5F7B` | `#BE123C` | danger, blocked, critical |
| `orange` | `#FB923C` | `#B45309` | warning, attention, degraded |
| `yellow` | `#FCD34D` | `#B45309` | medium severity only |

Each hue has a wash to paint a banner, a badge or a selected row on:

| Wash | dark | light |
|---|--:|--:|
| `accentWash` | `#143444` | `#DBEAEE` |
| `errorWash` | `#241E2D` | `#FAECEF` |
| `successWash` | `#14272F` | `#EBF2F0` |
| `warningWash` | `#282428` | `#F7EBE7` |

A wash is an opaque token, not an alpha. `red.withValues(alpha: 0.08)` was the old
way, and it meant the same banner was three slightly different colours in three
screens — and that no audit could see any of them. Paint a banner as `errorWash`
with `text` on it and the hue in `red`; both pairings are measured.

The `yellow` / `orange` distinction is severity-only: `yellow` is never a fill and
never a border, and never appears as text outside a severity badge.

## Type

Eight sizes, four line-height multipliers, three inks. The scale is tight (10–30 px)
because a security console is read in long sittings.

| `TextTheme` slot | Size | Weight | Ink | Line height | Use |
|---|--:|--:|---|--:|---|
| `displayLarge` | 30 | 800 | strong | 1.10 | the hero number on a dashboard |
| `displayMedium` | 26 | 700 | strong | 1.15 | a screen's dominant figure |
| `headlineMedium` | 21 | 700 | strong | 1.25 | the page title |
| `titleLarge` | 16 | 700 | strong | 1.25 | a section or card title |
| `titleMedium` | 14 | 600 | body | 1.25 | a subtitle, a row's primary line |
| `titleSmall` | 13 | 600 | body | 1.20 | a dense row's primary line |
| `bodyLarge` | 14 | 400 | body | 1.45 | prose, a description |
| `bodyMedium` | 13 | 400 | body | 1.45 | **the default** — an unstyled `Text` resolves here |
| `bodySmall` | 11 | 400 | muted | 1.35 | a timestamp, a unit |
| `labelLarge` | 12 | 600 | body | 1.20 | a button label |
| `labelMedium` | 11 | 600 | muted | 1.20 | a chip or column label |
| `labelSmall` | 10 | 600 | muted | 1.20 | an overline, a rail label |

`bodyHeight` is 1.45 rather than Material's 1.4 to open Arabic diacritics and
Latin descenders without the line looking loose; titles get 1.25 because size
already separates them.

A screen asks for a slot, never a size: `Theme.of(context).textTheme.titleMedium`,
and in the shared widgets `context.textTheme` once that extension lands.

## Space

A 4 px grid with 8 px as the working step.

| Token | px | Use |
|---|--:|---|
| `xxs` | 2 | hairline separation inside one control |
| `xs` | 4 | the grid unit |
| `sm` | 6 | icon to label |
| `md` | 8 | rows, chips, dense stacks |
| `lg` | 12 | inside a card, between related controls |
| `xl` | 16 | card padding, between groups |
| `xxl` | 20 | section padding |
| `xxxl` | 24 | page padding, between sections |
| `huge` | 32 | between a page's major blocks |
| `giant` | 40 | above a hero |

Pre-composed paddings (`AppSpace.page`, `AppSpace.card`, `AppSpace.cardTight`) and
gaps (`AppSpace.gapSm` … `gapXL`) exist so the common case is one name instead of
a `SizedBox(height: 12)`.

## Shape

The radius rises with how far a surface floats.

| Token | px | Use |
|---|--:|---|
| `xs` | 6 | chip, badge, tag |
| `sm` | 8 | tiny control, inline code |
| `md` | 10 | input, button, list row |
| `lg` | 14 | card, panel on the page |
| `xl` | 18 | dialog, command palette, popup |
| `pill` | 999 | score ring, avatar, capsule |

Borders are 1 px `AppColors.border`; the focus ring is the one border that is
thicker (1.5 px `AppColors.focusRing`). A card has no shadow — the border and the
ground step do the work, and a shadow on a dark ground reads as a smudge.

## Icons

Five sizes: `xs` 16 (inside a chip or badge), `sm` 20 (beside body text, the
control default), `md` 24 (a section title), `lg` 32 (a card's leading icon),
`xl` 40 (an empty state's hero). An icon is never sized by the text around it.

## Depth, and the strata

Depth here is **light, not shadow**. A shadow on a card is banned (`What a screen
may not do`); the same "this sits nearer" reading is carried by `surfaceRaised`, a
1 px border that brightens when the thing is live (22 % → 45 %), and — where a
reading deserves a halo — a radial glow in **the tone of the reading it
surrounds**: the dashboard's hero wraps the shield and glows in
`AppColors.scoreColor`, while a plate glows in `AppColors.healthColor`. What a
glow never takes is the accent hue. A halo is the reading drawn a second time, so
in `cyan` it would be decoration that happens to agree with the number.
The glow is a wash, and a wash is mode-aware: 20 % of the tone on the dark ground,
12 % on the light one. It may blend where a fill may not, because a glow is a
light and a fill is a surface.

`AppHeroAura` owns that halo and the sparks coming off it. **Nothing in it
follows the pointer.** The card used to drift three layers under the cursor; it
does not any more, because light does not lean toward a mouse the user is only
passing over, and a panel that shifts under a crossing cursor reads as a wobble
rather than depth. What moves is the aura itself: one glow breathing by
`AppAura.pulse` over `AppAura.period`, and `AppAura.embers` sparks born in a ring
around the reading, climbing `AppAura.rise` of the box with `AppAura.streak`
behind them, hot at birth and the reading's own tone by the time they are gone.
Every position is a pure function of the loop's phase and that ember's hashed
seed, so phase 1 *is* phase 0: no spark pops in, and none pops out. The arrival
is a one-shot bloom from `AppAura.bloomScale`.

**The one loop in the app, and the fence around it.** A perpetual ticker is
banned everywhere else — on a console that stays open for hours it is battery and
attention spent on nothing, it makes "did that change because the data changed?"
unanswerable, and it would hang every `pumpAndSettle()` and hand each QA capture a
different phase. The aura is allowed one because a live reading is the card's
whole point, and it is fenced three ways: `AppAura.looping` is false for the
suites and the captures (both harnesses set it), reduced motion leaves a single
still frame instead of a slow loop, and `TickerMode` stops the ticker whenever the
hero is not on screen. Every other thing that moves still settles once, through
`AppMotion.of`.

`AppPostureBlock` reads the same surface one line per layer: name, verdict word,
figure, over a plate that fills by the reading. The fill is clipped and rounded,
never an alpha, because a colour diluted over another colour is a colour nobody
measured.

* A plate **with** a destination is a control: focusable, answers Enter and Space
  (an `ActivateIntent` action, not a click handler that happens to be reachable),
  lights on hover or on focus, and presses on a click.
* A plate with **nowhere to go** is inert *on purpose*, and not a dead button: no
  hover light, no cursor change, no press, and a reader is told it is disabled
  rather than sold a control that does nothing. Its status word is where the
  reason lives.
* **Nothing is not 0 %.** Both fill nothing, and the difference lives in the
  words: an unreported layer states the silence word and prints no figure, where a
  stopped layer prints `0 %`. Colouring them the same is deliberate — the tone
  cannot carry a distinction the figure already carries.
* The tone is the **health** ladder — `green` at ≥ 0.9, `orange` above 0, `muted`
  at nothing — which is deliberately *not* the score ladder (`scoreColor`,
  80 / 50). A score is a report card; health is a state.

## Motion

| Token | ms | Use |
|---|--:|---|
| `quick` | 120 | hover, colour change, focus ring |
| `base` | 180 | the default: a row expanding, a chip appearing |
| `calm` | 260 | a panel sliding in, a section arriving |
| `slow` | 400 | a one-off page transition |

Curves: `AppMotion.standard` (`easeOutCubic`) for something entering,
`AppMotion.emphasized` (`easeInOutCubic`) for something moving between two places.

**Every duration goes through `AppMotion.of(context, token)`**, which returns
`Duration.zero` when the platform asks for reduced motion. This is a health
feature, not polish: the shell is open for long stretches, and a user who has
turned motion off at the OS level must not get an animated console anyway.

## Focus and keyboard

Focus is a **ring**, drawn in `AppColors.focusRing` (dark `#67E8F9`, light
`#0891B2`), never a tint of the accent hue. A ring in `cyan` disappears on a
selected row, because the selection ground is `accentWash` — the ring has to be
legible against the accent's own wash. The ring is measured against the page, a
card and a raised panel (3.43:1 at worst, against a 3:1 bar).

Colour is never the only signal: a state also changes an icon, a label or a
border. Every control that acts on data is reachable by keyboard, and the focus
ring is visible for all of them.

## What a screen may not do

* Write a hex colour, `Colors.white`, or an `alpha:` blend.
* Write a `fontSize:`.
* Write a padding, gap or radius that is not an `AppSpace` / `AppRadius` step.
* Use a shadow to express depth on a card.
* Use `yellow` as a fill, a border, or text outside a severity badge.
* Animate without `AppMotion.of`.

## Migrating a screen — the checklist

A migration is a **visual** change: providers, IPC calls, timers and the engine
contract stay exactly as they are. If a test of the screen's behaviour changes,
the migration went too far.

1. **The frame.** The screen's body becomes `AppPage(title:, subtitle:, eyebrow:,
   actions:, child:)`. The page owns the padding and the title; the screen stops
   drawing either.
2. **Text.** Every `Text(...)` becomes an `AppText.<slot>(...)`. Page title →
   `headline`, card title → `title`, a row's primary line → `subtitle`, prose →
   `body`, a timestamp or unit → `caption`, a column header → `label`, an
   overline → `micro`. No `fontSize:` survives.
3. **Containers.** Every `Container`/`Material` that draws a ground becomes an
   `AppCard` — `surface` for something on the page, `raised` for something that
   floats, `sunken` for a well (log output, code, a zebra row). A card has a
   border and no shadow.
4. **Pills and banners.** An inline label becomes an `AppBadge`; a multi-line
   message becomes an `AppInlineNotice`. Neither is hand-built from a `Container`
   with a radius and an alpha.
5. **Tables and rows.** A hand-built table becomes `AppTable` with `AppColumn`s; a
   single dense line becomes `AppListRow`. Zebra striping, the sticky header and
   the hover ground come from the widget, not the screen.
6. **Numbers.** A headline figure becomes `AppStat` (`AppNumber` inside, so it
   does not jitter), a labelled ratio becomes `AppMeter`, a label/value pair
   becomes `AppKeyValue`. A **hero score** is `AppScoreRing` —
   `variant: AppRingVariant.shield` when the ring *is* the screen's answer and
   plain when it is one figure among many — and the screen's "what do I do now?"
   is an `AppActionBar` of `AppActionTile`s, each naming its destination with the
   rail's own `nav.*` key so a tile and the rail row it opens cannot drift apart.
7. **The three states.** Empty → `AppEmptyState`; loading → `AppLoadingState`;
   failed → `AppErrorState`, which must carry both the reason *and* what fixes it
   (this app already classifies engine failures — do not lose that). A screen that
   renders a raw `CircularProgressIndicator` or a bare `Text('error')` is not
   migrated.
8. **Destructive actions** go through `AppDialog.showConfirm(danger: true)`, and
   the confirm button names the action ("Delete the rule"), not "OK".
9. **Transient feedback** — the `SnackBar`s — moves to the notification surface.
   A migrated screen does not show a raw `SnackBar`.
10. **Tints.** Every `withValues(alpha: …)` wash becomes the matching token:
    `accentWash`, `errorWash`, `successWash`, `warningWash`. A tint that no token
    covers is a token that is missing — say so rather than keeping the alpha.
11. **Space and shape.** Gaps and paddings are `AppSpace` steps, corners are
    `AppRadius` steps, icons are `AppIconSize` steps, durations go through
    `AppMotion.of`.
12. **Translations stay put.** New keys go in that module's own i18n file
    (`lib/core/i18n/*`), never inline English, never inline Arabic.

**Done means:** `flutter analyze` clean; the screen's existing tests still pass
unchanged; it renders in both modes and in RTL without overflow; and these four
greps come back empty for that file —
`fontSize:`, `Colors.`, `withValues(alpha`, `EdgeInsets.all(`.

## Where this is enforced

| Claim | Test |
|---|---|
| The scale reaches the theme, in both modes | `test/ui_type_scale_test.dart` |
| Component themes are built from tokens (card radius, rail indicator, focus border, divider, dialog and popup grounds) | `test/ui_type_scale_test.dart` |
| Spacing, radius and type tokens are ordered | `test/ui_type_scale_test.dart` |
| Reduced motion yields a zero duration | `test/ui_type_scale_test.dart` |
| A score's face fits its ring at any score or size, the verdict word agrees with the band colour, and a tile with no action is announced once and does nothing | `test/widgets/app_shield_test.dart` |
| The hero drifts by its token reaches and moves nothing else, and no layer animates without a state change | `test/widgets/app_hero_depth_test.dart` |
| A plate states itself once to a reader, a plate with a route is a control, a plate without one is inert, and the tone is the health ladder | `test/widgets/app_layer_strata_test.dart` |
| Every colour pairing in this document clears WCAG 2.2 | `test/dark_contrast_audit_test.dart`, `test/light_contrast_audit_test.dart` |
| Every palette token appears in a measured pair | both audits' coverage test |
| Nothing in a screen is a raw number or a literal | review — no automated check exists for this, and pretending otherwise would be worse than saying so |

## Not decided yet

* The sidebar's grouping and labels, the command palette, and the notification
  surface — designed in the shell step, and they will add tokens here when they
  do.
* Density modes (comfortable / compact) as a user setting; the `md`/`lg` steps
  are the comfortable row today.
* Light-mode shadows for the tray panel and the title bar, which sit outside the
  app's own window chrome.