# Multiedy

A simplified Photoshop-style raster editor in Flutter (Windows/Android),
built around the "calm glass" design system in `design-guide.md`
(implemented as the portable glass theme in `ui-handoff.md`).

Features:

- **Layers** — add/duplicate/delete/reorder/merge/flatten, visibility,
  lock, opacity, blend modes (Multiply, Screen, Overlay, Soft Light,
  Hard Light, Darken/Lighten, Dodge/Burn, Difference, Exclusion,
  Hue/Saturation/Color/Luminosity, …), thumbnails, rename (long-press).
- **Layer effects** — stroke (inside/center/outside), drop shadow,
  outer glow and inner glow, each with colour/opacity/size controls.
- **Selection tools** (touch- and stylus-friendly, 48dp targets):
  rectangle, ellipse, freehand lasso, magic wand (tolerance), and
  **AI tap-select** (below). Feather radius and combine modes
  (new/add/subtract/intersect); marching-ants display.
- **Selection operations** — cut to a new layer, copy to a new layer,
  delete, fill whole selection with the foreground colour, invert,
  Ctrl+A select all.
- **Painting** — pressure-sensitive brush and eraser (size, opacity,
  hardness, blend mode; stylus pressure drives size/opacity, palm
  touches are ignored while the pen is down/hovering), bucket fill,
  linear & radial gradient (custom colours, opacity, blend), colour
  picker (HSV square + hue strip + hex + eyedropper sampling the
  flattened canvas).
- **Adjustments** (active layer, or within the selection) — interactive
  **curves** editor (tap to add points, double-tap removes, presets),
  **levels** (black point / white point / gamma with live histogram),
  **tone/white balance** (temperature, tint, exposure, brightness,
  contrast, highlights, shadows, saturation), **single colours** (hue,
  saturation, brightness and contrast of reds, oranges, … magentas) and
  **colour grading** (tint and brightness of shadows, midtones and
  highlights) with a live preview.
- **Text** — tap to place text; size/colour/bold/italic; becomes an
  editable text layer (re-edit from the Layers panel).
- **Files** — New (preset/custom sizes), Open image (PNG/JPEG/WebP/…),
  Export flattened PNG. Undo/redo (Ctrl+Z / Ctrl+Y), tool shortcuts
  (B brush, E eraser, G gradient, K fill, I picker, M rect, T text,
  V move, L lasso, W wand), Ctrl+wheel zoom, pinch zoom/pan.
- Full keyboard support, system/light/dark theme cycle (persisted),
  adaptive layout from constraints (wide: dock + side panel; narrow:
  bottom dock + panel, canvas always fully visible).

## Local AI selection (MobileSAM, on-device)

Tapping an object with the AI select tool runs a real segmentation
model fully locally — no server, no uploads:

- **MobileSAM** (Segment Anything distilled for phones), exported to
  ONNX by Acly from the MobileSAM project (MIT license):
  `assets/models/mobile_sam_image_encoder.onnx` (28 MB) +
  `assets/models/sam_mask_decoder_single.onnx` (16 MB), run with the
  `onnxruntime_v2` plugin. The encoder runs once per layer content and is
  cached; each tap only re-runs the small decoder. Protocol: resize to
  1024 on the long side → encoder (raw HWC float) → decoder with the
  tap point → mask logits thresholded at 0 (verified against Python
  onnxruntime and by a Dart smoke test).
- If the model/native runtime is unavailable on a platform, the tool
  transparently falls back to a built-in smart region-growing select.

## Run / build

```powershell
flutter pub get
flutter run                      # desktop or connected Android device
flutter test                     # engine + widget + AI smoke tests
flutter analyze
flutter build windows --debug
flutter build apk --debug        # ~223 MB debug APK (bundles the 44 MB models)
```

## Limitations (simplified editor)

- Layers are full-canvas buffers (no per-layer offsets/crop), which
  keeps selection maths simple; documents are capped at 8192px and
  opened images at 2048px on the long side.
- Adjustments are destructive (applied to the active layer) with
  undo-history snapshots (last 15 steps) rather than adjustment layers.
- No project file format yet — Export produces a flattened PNG only.
- Effects are approximations (morphological dilate/erode + box blur
  silhouettes), and flattening/compositing runs on the UI isolate, so
  very large documents or huge glow radii can hitch while dragging.
- The MobileSAM path is verified on Windows (build + smoke test) and
  the Android APK builds; on-device Android inference was not run here.
