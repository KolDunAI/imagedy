# BlueSketchy UI — handoff for another project

Collected 2026-12-15 from `app/lib/` (Flutter app; native CAD core in
`core/` is irrelevant to the UI and is not described here).
Companion abstract spec: `../Multiedy/design-guide.md` (“calm glass”,
351 lines) — that file states *rules*; this file states *what the code
actually does*, with exact values and file paths, so another project can
reproduce or copy it.

All user-visible strings in BlueSketchy are Russian. Widget APIs are
language-neutral.

---

## 1. Stack

| Item | Value | Source |
|---|---|---|
| Flutter / Dart | Flutter 3.50.2 / Dart 3.14.2 (`sdk: ^3.14.2`) | toolchain, `app/pubspec.yaml:22` |
| UI kit | `material_ui: ^1.1.0` (resolved 1.13.0) — **every** file imports `package:material_ui/material_ui.dart` instead of `package:flutter/material.dart` (37 files). It re-exports Material widgets (`Scaffold`, `TextField`, …) plus extras used here (`Icons`, …). A new project must either take this dependency or do a find-replace to `material.dart` — verify nothing used is material_ui-only first. | `app/pubspec.yaml:33` |
| Icons | Material `Icons.*` (dominant) + `flutter_tabler_icons: ^1.43.0` (`TablerIcons.*`, mostly CAD ops: cube, wall, cone_2, spiral, route…) + 4 custom-drawn glyphs (`ShapeIcon`, see §5) | `pubspec.yaml:43` |
| Persistence | `shared_preferences: ^2.5.6` (settings only), `path_provider` (project dir) | `pubspec.yaml:38-39` |
| Misc deps | `file_selector`, `image`, `share_plus`, `ffi`, `cupertino_icons` | `pubspec.yaml:37-44` |
| Fonts | **None bundled.** System font; mono stack is a string fallback: `'monospace'` → `JetBrains Mono, Roboto Mono, Consolas, Courier New` (`kMonoFont/kMonoFallback`, `palette.dart:299-300`) | — |
| State mgmt | Plain `ChangeNotifier` + `ListenableBuilder`. No Provider/Riverpod/BLoC. One big `EditorController` (5883 lines) lives above the tree in `AppShell` so it survives rotation/resize. | `app.dart:72-82`, `state/editor_controller.dart` |
| Routing | No router package. `Navigator` + one custom `ProjectRoute` (hero-like morph, §6.3). | `app.dart`, `projects/project_route.dart` |
| Platforms | Android (primary, arm64, native core via CMake), Windows, iOS, Web (mock core). Status bar hidden on mobile (`SystemUiMode.manual`, overlays: bottom only, re-hidden 2 s after it reappears). | `main.dart:53-68` |
| App icon brand colour | `#2B80CC` (adaptive icon bg, web/workplace theme) from `../icon.png` | `pubspec.yaml:102-122` |

Entry point `main.dart`: `WidgetsFlutterBinding.ensureInitialized()` →
hide status bar → `AppSettings.load()` → load core (FFI, fallback mock) →
`ProjectLibrary` → `runApp(BlueSketchApp(...))`. If the core is missing a
red dismissible banner (“Ядро не загрузилось…”) with the reason is shown
over everything, collapsing to a small “Нет ядра” chip (`app.dart:252-336`).

Global app behaviour (`app.dart:56-70`, `_AppScrollBehavior`):
mouse/trackpad/stylus scroll lists; **no stretch overscroll** (it would
change glass transparency); `ClampingScrollPhysics` everywhere.

## 2. File map — portable core vs CAD-specific

Portable verbatim (the reusable design system, ~2 100 lines):

| File | Lines | Contents |
|---|---|---|
| `lib/theme/palette.dart` | 300 | `GlassPalette` (ThemeExtension), `BlueprintColors`, `SemanticColors`, `Motion`, `Dims`, `WidthClass`, mono font constants |
| `lib/theme/app_theme.dart` | 82 | `buildTheme(p)`, tooltip theme, `GrainTexture` (currently unused, §9) |
| `lib/widgets/glass.dart` | 601 | `GlassScope`, `GlassCard`, `GlassButton`, `GlassBackground`, `GlassSegmented`, `StaggerIn`, `PanelLabel` |
| `lib/widgets/glass_dialog.dart` | 274 | `GlassDialog`, `GlassMenuItem<T>`, `showGlassMenu<T>()` |
| `lib/widgets/`.dart` | 597 | `NumericPad` (269), `ScrubArea`/`ScrubHandle` + value-scrub maths (128), `EditableName` (100), `ShapeIconPainter` (66) |
| `lib/state/app_settings.dart` | 204 | `AppSettings` (theme/light-mode/toolbar prefs, debounced 700 ms writes), `ToolbarPrefs` |
| `lib/settings/settings_sheet.dart` | 104 | Settings bottom sheet pattern |
| `lib/projects/project_route.dart` | 186 | Card→screen morph route (needs a thumbnail + `ThumbMeta`, CAD-flavoured but the mechanism is generic) |

CAD-specific (do not copy; only mine for layout patterns):

| File | Lines | Role in UI |
|---|---|---|
| `lib/editor/editor_screen.dart` | 1503 | Main editor shell: canvas fullscreen + floating panels (§6.2) |
| `lib/editor/panels.dart` | 2728 | `EditorHeader`, `TopToolbar`/`Ribbon`, `Dock`, `AdaptivePanel`, `OperationPanel`, `RadialVariants`, `AngleField`, `TaperInput` |
| `lib/editor/commands.dart` | 1235 | `Command`/`CommandGroup`/`MenuEntry` model — one action object drives button, menu item **and** hotkey (§5.3) |
| `lib/editor/browser.dart` | 717 | Left slide-in panel: model tree / parameters table tabs |
| `lib/editor/timeline.dart` | 483 | Bottom feature-history bar (`TimelineBar`, `_FeatureChip`) |
| `lib/editor/array_panel.dart`, `copy_dialogs.dart`, `model_text_dialog.dart`, `object_menu.dart` | 416+153+113+51 | Operation dialogs |
| `lib/canvas/sketch_canvas.dart` + `blueprint_painter.dart` | 1196+898 | 2D sketch canvas, gesture router, painters |
| `lib/model/model_view.dart` + `op_handles.dart` | 2083+308 | 3D view (software rasteriser + z-buffer), view-cube buttons, drag handles |
| `lib/drawing/drawing_screen.dart` + `drawing_sheet.dart` | 534+1126 | Drawing sheet with projected views, title block |
| `lib/projects/projects_screen.dart` | 308 | Project grid home screen (§6.1) |
| `lib/export/*` | 276+257+146+142+130+84 | Export screen (WYSIWYG preview), STL dialog, thumbnails |
| `lib/cloud/*`, `lib/settings/screen_calibration.dart` | 155+185+147, 334 | WebDAV sync UI; ruler-based screen calibration dialog |
| `lib/state/editor_controller.dart`, `op_specs.dart`, `sketch_measure.dart` | 5883+192+252 | App state, operation field specs, measurement — not UI-kit |

## 3. Design tokens (exact values)

### 3.1 `GlassPalette` — `lib/theme/palette.dart:58-158`

One `ThemeExtension<GlassPalette>`; widgets never hard-code colours, they
read roles via `GlassScope.paletteOf(context)` (falls back to
`GlassPalette.of(context)`). Brand seeds: blue `0xFF1E4E8C`, sky
`0xFF4F8FD8`, teal `0xFF3BA7B5`, navy `0xFF123563`.

| Role | Light | Dark |
|---|---|---|
| backgroundTop / Bottom | `0xFFEEF3FA` / `0xFFDCE6F4` | `0xFF0B1626` / `0xFF0F1E33` |
| blobs (3, unused by current background, §9) | `1E4E8C@24%`, `4F8FD8@22%`, `3BA7B5@20%` | `@20%`, `@17%`, `@13%` |
| glassFill | `0x8CF4F8FD` (55%) | `0x1AFFFFFF` (10%) |
| glassBorder | `0xA6FBFDFF` (65%) | `0x2EFFFFFF` (18%) |
| glassHighlight | `0x59FBFDFF` (35%) | `0x0FFFFFFF` (6%) |
| shadow | `0x1A0F1E33` | `0x4D000000` |
| text / textMuted | `0xFF0E1B2E` / `0xFF4A5A72` | `0xFFF2F6FC` / `0xFF9AA8BD` |
| accent | `0xCC123563` (navy, 80%) | `0xD9FFFFFF` (white, 85%) |
| highlightFill / Border | `0xE6FBFDFF` / white | `0x30FFFFFF` / `0xA6FFFFFF` |
| glow | `0x33123563` | `0x33FFFFFF` |
| solidFill (≈90%, dialogs/sheets) | `0xE6EEF3FA` | `0xE6132238` |
| tooltipFill | `0xF0101A2A` both themes | |

Two derived palettes, selected per-overlay via nested `GlassScope.overlay`:
- `blueprintOverlay()` — over the blue canvas: dark-navy glass
  (`glassFill 0x4A0A1C36` ≈29%, `solidFill 0xE6102A4C`), white text,
  `isOverlay=true`. Independent of app theme.
- `overlay()` — over 3D/gradient: dark → `glassFill 0x47000000`, text
  `050B14→white` logic inverted per brightness; light → white glass
  `0x73FFFFFF`, dark text.

Semantic colours (meaning only): error `0xFF8E2B2B`, warning/amber
`0xFFE0A030`, ok = teal. Canvas: line white, selected/snap yellow
`0xFFFFD23F`, under-defined `0xFF9FD3FF`, conflict `0xFFFF7A6B`, projected
`0xFF3D89DF`, broken projection `0xFFF05B5B`. Blueprint bg (theme-
independent): day `0xFF1E4E8C`, night `0xFF173E70`; grid major white@35%,
minor white@18% (`palette.dart:201-247`).

`buildTheme` (`app_theme.dart:10-43`): Material 3, `ColorScheme.fromSeed(
seedColor: brandBlue)` overridden with `primary=accent`,
`secondaryContainer=highlightFill`, `surface=backgroundTop`,
`onSurface=text`; `extensions:[p]`; tooltips: 350 ms wait / 150 ms exit,
12 px white text, `tooltipFill`, radius 12, 15% white border, max-width
360; `focusColor = accent@20%`.

### 3.2 Geometry — `Dims` (`palette.dart:272-283`)

Card radius 22, header 28, side panel 26, field 14, tooltip 12; round
button 40 (small 34), icon 20 (small 18); **min touch target 48**
(enforced by padding `ConstrainedBox` around a visually smaller face);
card padding 16; screen gap between floating panels 8.

### 3.3 Typography (used consistently)

Title 16 w800 · button label 14 w600 · panel label / tab / field caption
13 w600 `textMuted` · body 14 · tooltip 12 · dialog title 18 w700 ·
mono for numbers/expressions. Canvas text via cached `TextPainter`,
never per-frame layout.

### 3.4 Motion — `Motion` (`palette.dart:250-268`)

micro 150 ms · quick 180 · standard 250 · panel 280 · swap 320 · camera
400 · smoothScroll 350. Curves: panelIn `easeOutCubic`, panelOut
`easeInCubic`. `Motion.of(context, d, light:)` caps any duration at
150 ms in light mode or when `MediaQuery.disableAnimations` is set.

## 4. The glass recipe as implemented — `lib/widgets/glass.dart`

`GlassCard` (`:39-133`): shadow `blur 24, offset (0,6)` (+ glow layer
`blur 28`, alpha .35 dark/.22 light, if `glow`); diagonal gradient
`alphaBlend(glassHighlight, fill) → fill → fill`; 1 px border (1.4 px
tinted); foreground emboss gradient (white .45 light/.07 dark at top →
transparent → black .05/.14 at bottom); content wrapped in
`RepaintBoundary`. Options: `radius`, `padding`, `solid` (≈90% fill),
`glow`, `tint` (10% tint blended in, border tint@55%), `blur`
(**declared but unused** — see §9).

`GlassButton` (`:137-422`) — the workhorse. Params: `icon` (required),
`tooltip` (required), `label`, `onPressed`, `onLongPress`, `active`,
`primary`, `tint`, `small`, `focusNode`, `autofocus`, `expand`,
`trailing`, `shape` (custom glyph), `glyph` (text/number instead of
icon), `width`, `onHover`, `danger`, `glow`.
Behaviour: capsule if label else circle; gloss foreground gradient
(top .45 light/.10 dark, ×1.5 active-light/×2.4 active-dark, ×1.5
hover/focus, ×0.6 pressed, clamp .9; bottom black .10/.28); tinted
variant = tint@7% fill / @32% border (active: 20%/80% 1.3 px + glow
shadow blur 12) — never a solid colour fill; `danger` = solid
`0xFFB3261E`/`0xFFE5534B` border (the one deliberate exception);
`glow` = solid `0xFF2F7DFF` with large halo (the primary “accept”
action). Focus ring 2 px `accent` outside, shown **only** in
traditional (keyboard) highlight mode. Enter/Space activate via
`FocusableActionDetector`; wrapped in `Semantics(button, selected,
label)` + `Tooltip`; right-click = long-press; state colour changes
animate over `Motion.micro`. Disabled = `textMuted@50%`.

`GlassBackground` (`:424-462`): `RepaintBoundary` + custom painter —
currently a plain vertical gradient (top lightened 10%/5%, bottom
darkened 4%/10%). **The 3 blurred blobs from the guide were removed**
(band­ing/noise on Windows); `blobs` still exist in the palette.

`GlassSegmented<T>` (`:465-533`): outer radius 22/padding 4, segment
radius 18, min size 40×40, icon 18 + optional 13 w600 label.

`GlassDialog` (`glass_dialog.dart:11-116`): drop-in `AlertDialog`
replacement — `BackdropFilter blur σ18`, `GlassCard(solid:true)`,
title 18 w700 and actions pinned, body scrolls (`Scrollbar` +
`SingleChildScrollView`), `AnimatedPadding` follows keyboard
(`viewInsets`, 100 ms), min-width 260, `maxWidth` default 460.
Actions are plain Material `TextButton`/`FilledButton` (filled =
confirm/destructive).

`showGlassMenu<T>(context, globalOffset, items, {width:248})`
(`glass_dialog.dart:150-220`): anchored popup, `BackdropFilter σ16`,
radius 18, rows 44 px, max height clamped 120–560 with scroll, flips
to stay on screen, 120 ms fade+scale(0.96→1) from top-left. Items:
`GlassMenuItem(value,label,icon,danger,enabled,checked)` or
`.header(label)` (non-tappable, divider below).

`GlassScope` (`glass.dart:10-36`): InheritedWidget carrying palette +
`light` (low-performance mode). `GlassScope.overlay(ctx, palette,
child)` nests a different palette preserving `light`.
Widgets read palette/light from here, not from Theme directly.

`StaggerIn` (`glass.dart:536-584`): entrance = fade + rise 25% of own
height + scale .85→1 over `Motion.panel`, delay baked into one
AnimationController (no timers); in light/reduced-motion: fade only.

`PanelLabel` (`glass.dart:587-601`): 13 w600 `textMuted`, ellipsis.

Light mode (`GlassScope.light`): cards/buttons become flat fills
(α-blended ≈85% over `backgroundBottom`; over canvas `0xD9123563`) —
no blur, grain, gloss or shadow; animations capped at 150 ms fade.
Auto-detected once: frame times sampled 1.5 s at first launch, p90
> 12 ms ⇒ light on (`app.dart:117-135`); user can override manually
or return to auto (`app_settings.dart:49-89`).

## 5. Portable widgets beyond glass

- **`NumericPad`** (`widgets/numeric_pad.dart:12-269`): expression
  field using the *system* keyboard on Android/Windows (expressions,
  parameter names, units allowed), live-evaluated value under the
  field, tap-to-insert parameter chips. Title 16 w800, mono input.
  (Deliberately not an on-screen keypad — platform difference.)
- **`ScrubArea`/`ScrubHandle`** + `scrubValue(expr, dxPx)` /
  `snapExpression(...)` (`widgets/scrub.dart`): drag horizontally on a
  numeric field = Photoshop-style scrub; step scales with magnitude
  (0.1 at small values), Shift = ×0.1 step; expressions containing
  parameters are left untouched; optional snap-to-list within
  tolerance. Handle is a “↔” chip with tooltip.
- **`EditableName`** (`widgets/editable_name.dart`): tap/right-click a
  label → becomes a text field; Enter/blur commits, Esc cancels;
  `editing` can be forced externally.
- **`ShapeIconPainter`/`ShapeIcon`** (`widgets/shape_icons.dart`):
  custom `CustomPainter` glyphs not in Material icons — `arc3pt`,
  `arcCenter`, `slot`, `arcSlot`. Used via `GlassButton(shape:)`.
- **`Command` model** (`editor/commands.dart:12-190`): one object
  {id, icon, label, tooltip, shortcut, enabled, active} backs the
  toolbar button, menu entry and hotkey simultaneously;
  `CommandButton` (`panels.dart:21-58`) wraps it in a `GlassButton`
  and drops the label when space is tight (compression ladder §6.4).
  This single-source-of-truth pattern is worth copying even without
  CAD.
- **`Dock`** (`panels.dart:899-1078`): macOS-style dock — buttons grow
  as pointer (mouse/stylus) approaches, widest shows its label.
  Driven by a hover `ValueNotifier<Offset?>` tracked at screen level.
- **`RadialVariants`** (`panels.dart:1974-2092`): hover/long-press a
  button → variants fan out on a circle around it; other buttons are
  dimmed behind a barrier.
- **`ScaleDownToWidth`** (`panels.dart:2561-2619`) and **`HitOnly`**
  (`:2620-2643`): custom `RenderProxyBox`es — scale a row down to fit
  (min scale clamp) instead of wrapping; pass touches through unless
  a hit-test predicate accepts. Good generic utilities.
- **`AdaptivePanel`** (`panels.dart:648-888`): right-side tool column
  that becomes a horizontal strip in narrow layout; only applicable
  tools are shown at all.

## 6. Screens & layouts

Navigation root (`app.dart:74-246`, `AppShell`): Projects ⇄ Editor ⇄
Export/Drawing. EditorController is created on open, disposed on pop;
autosave on app pause (`hidden`/`paused`, not `inactive`);

thumbnail regenerated on save (3D isometric lines if bodies exist,
else blueprint raster).

### 6.1 Projects (home) — `projects/projects_screen.dart`

`Scaffold` over `GlassBackground`. Header = `GlassCard(radius:28)`:
logo+“BlueSketch” (only ≥600 px) · expanding search `TextField`
(borderless, search icon) · cloud button · settings `GlassButton` ·
primary “Новый чертёж” capsule (label dropped <600 px, autofocus,
Ctrl+N; Ctrl+, = settings). Body = `GridView` max cross-extent 320,
spacing 12, aspect 1.2, each card `StaggerIn` delayed 40 ms×(i mod 12).
Card = thumbnail (radius 14) + name 14 w700 + date·type 12 muted;
tap opens, long-press/right-click opens a Material `showMenu`
(rename/duplicate/delete/copy-text/STL/JPG). Content max-width 1400,
padding 12. Empty state = centred primary button.

### 6.2 Editor — `editor/editor_screen.dart:562-~1100`

`LayoutBuilder` decides everything from **available width**, never
device type: `WidthClass` narrow <600 · medium 600–1000 · wide ≥1000
(`palette.dart:287-297`). Canvas (`SketchCanvas` or `ModelView`)
fills the window (`Positioned.fill`) — main content first priority.
Floating overlays with 8 px gaps, all heights *measured* after
layout (`_MeasureHeight` render object reporting up) so panels never
overlap when content wraps:

- **Header** (56 px, 48 short screens): in sketch mode = bare
  `EditorHeader` under `blueprintOverlay()` palette (no card, no
  blur — panels over content rule); in model mode = `GlassCard`
  radius 28. Contains back, editable project name, mode switch,
  save state, toolbar toggle/pin. Mobile: rises into the hidden
  status-bar area; camera cutouts are avoided by padding the header
  (cutout in the middle 35–65% band is ignored — header centre is
  empty there).
- **Top toolbar / Ribbon** (optional, pinned or transient):
  `AnimatedSwitcher` fade+size 280 ms. Tabs → groups with big icon +
  caption + ▾; group menu has sections/submenus; unpinned toolbar
  closes after a pick (like a menu). Wide default = open+pinned;
  medium/narrow default = closed. State persisted **per width
  class** (`ToolbarPrefs` in `AppSettings`).
- **Right side**: `AdaptivePanel` = icon dock (64 px, labels only in
  tooltips) ⇄ during an operation a 280 px (320 wide) `GlassCard`
  `OperationPanel` with slide-in from right (320 ms swap), plus
  `OperationSelectBar` under it in model mode. Selection-filter
  buttons sit top-left under the header.
- **Left**: `BrowserPanel` slide-in (280/320 px; full-width minus
  padding when narrow) — tabs “Модель” (feature tree) / “Параметры”
  (expression table).
- **Bottom**: `TimelineBar` (feature chips + rollback marker;
  height 56 wide / 48 medium / 24 narrow, measured when expanded).
- **Narrow (<600)**: right panel disappears → horizontal
  `AdaptivePanel` strip above the timeline; operation panel becomes
  a bottom sheet capped at 60% height; browser nearly full-width.
- Transient centres: hint pill, DOF counter, message plate, export
  progress card; `NumericPad` and context (object) menus anchor to
  the object/point.
- Back (Android/system): cancels operation → closes dimension
  editing → exits to projects; never prompts (autosaved).
  Shortcuts via `Shortcuts`/`Actions` (`_CmdIntent`): single-letter
  tool keys ignored while typing in fields.

### 6.3 Card ⇄ editor transition — `projects/project_route.dart`

Custom `PageRoute`, 820 ms `easeInOutCubic`. The whole card rect
morphs to fullscreen, radius 22→0; thumbnail cover→contain + fades
(8–50%) while the live 3D (started from the thumbnail’s camera pose,
`ThumbMeta`) fades in (0–40%) scaled to match the picture; caption
fades out in first 35%. Reverse is exact, re-targeting the card’s
*current* rect (re-measured on close, cards may have moved). Disabled
with re
...[truncated 2112 chars]