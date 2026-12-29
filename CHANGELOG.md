# Changelog

## Unreleased

- Close a subpath that goes on after `Outline#close` without `move_to`. It covered the pixels to the right of its lines.
- Read numbers such as `5.` and `5.E-4` in CFF dictionaries on Ruby 3.3 and earlier, which refused the font.
- Raise `Alhena::InvalidFont` instead of `NoMethodError` for a CFF dictionary without the offset of its glyphs.

## 0.3.2 — 2026-12-28

- Read class-based `kern` subtables (formats 2 and 3), which Apple Chancery and Skia use. Their kerning was 0.
- Support version 2 of `avar`, with which moving one axis moves others.
- Draw the accented characters that fonts converted from Type 1 compose with `endchar`, also in subsets, which dropped them.
- Accept axis tags without their padding, such as `HV` for `HV  `.
- Take the outlines of a font with both `glyf` and `CFF ` from the one that its signature names.

## 0.3.1 — 2026-12-24

- Read Macintosh Roman `cmap` subtables as Mac Roman instead of Unicode, and list the last format 4 segment in `Font#cmap`.
- Expand overlapping `cmap` groups only once, so a malformed font cannot stall `Font#cmap`.
- Shift TrueType outlines onto their left side bearing, including `USE_MY_METRICS` composites, as other rasterizers do.
- Keep CFF outlines in font units when the font has no `FontMatrix`, instead of enlarging fonts whose em is not 1000 units.
- Keep the hinting programs that subset TrueType glyphs call, and drop their obsolete glyph names, which often made up most of a subset.
- Write the selected instance when subsetting a variable TrueType font. Subsets of `Font#variation` previously held default outlines with varied advances.
- Start `Subset.build_cid` programs with the `ROS` operator as CFF requires. macOS Preview left out many glyphs of PDFs that embedded them.
- Subset CID-keyed CFF1 fonts, such as Hiragino and Source Han Sans, with `Subset.build` and `Subset.build_cid`.
- Leave unused subroutines and glyph names out of CFF subsets, and state the em of `Subset.build_cid` programs that is not 1000 units.
- Rasterize glyphs with fewer allocations; LCD bitmaps gain the most.
- Add `Font#kerning` for the adjustment between two glyphs, from GPOS pair positioning or the `kern` table, including variable fonts. `Font#measure` and `#advance_width` apply it with `features: [:kern]`.

## 0.3.0 — 2026-09-23

- Expose font bounds, glyph IDs, advances, and Unicode mappings for font consumers.
- Build self-contained TrueType subsets with composite glyph dependencies and valid checksums.
- Preserve complete CFF fonts when building PDF-compatible font data.
- Convert supported static name-keyed CFF1 fonts to CID-keyed subsets for PDF embedding.

## 0.2.1 — 2026-09-21

- Add a deterministic rasterized-glyph demo image and regeneration task.

## 0.2.0 — 2026-09-15

- Added text advance and line metric measurement without rasterization.
- Added low-resolution outline rendering for minimap-style ink distribution.
- Added an asserted 10,000-row downsampling performance budget.

## 0.1.0 — 2026-09-11

- Initial release.
