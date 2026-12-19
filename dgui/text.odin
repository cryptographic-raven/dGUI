package darkwings_dgui

// Text: glyph atlas rasterized once at init with stb_truetype (decided
// 2026-11-15), measured and laid out by the UI, drawn as Glyph commands.
// - Coverage: printable ASCII + Latin-1 supplement (191 glyphs per font);
//   other code points render as '?'.
// - Several fonts / sizes share ONE R8 atlas (one texture, one bindless slot).
// - Horizontal 2x oversampling (stb_truetype "oversampling" notes, Sean
//   Barrett: improves glyph quality at small sizes and allows sub-pixel pen
//   positions without blur); sampled bilinearly.
// - Per-glyph data split hot/cold: `advance` (read by every text measure)
//   is separate from the quad data (read only when emitting glyphs).
// Memory: the host provides the atlas struct and the pixel buffer. stb's
// packer allocates its scratch through the C heap during
// ui_font_atlas_build only (init time, never in a frame).
// Kerning is not applied yet (stb_truetype reads only the legacy 'kern'
// table and simple GPOS pairs; to revisit with a pair table if needed).

import "core:c"
import "core:math"
import stbtt "vendor:stb/truetype"

Ui_Font :: distinct u8

UI_FONT_MAX       :: 8
UI_GLYPH_COUNT    :: 191 + len(UI_GLYPH_PUNCTUATION) // 32..126, 160..255, then typographic punctuation
// En dash, em dash, bullet and ellipsis: Latin-1 lacks them, and clean UI text
// (truncation, separators, ranges) needs them.
UI_GLYPH_PUNCTUATION := [4]rune{0x2013, 0x2014, 0x2022, 0x2026}
UI_GLYPH_FALLBACK :: '?'

// Glyph quad relative to the pen position on the baseline (pixels), and its
// atlas UVs in unorm16. 24 bytes.
Ui_Glyph_Quad :: struct {
	x0, y0, x1, y1: f32,
	uv:             [4]u16,
}

Ui_Font_Metrics :: struct {
	ascent:      f32, // baseline offset from the line top (pixels, positive)
	line_height: f32, // ascent - descent + line gap
	size:        f32, // em size in pixels
}

// Icons: glyphs of a host-given icon font (e.g. Lucide) picked by code
// point, rasterized at two sizes. A node shows one by index (Ui_Node_Desc.icon):
// no code point lookup while drawing. The library knows no icon names.
Ui_Icon :: distinct u16 // 0 = none; 1..=icon_count = the host's code point list order

Ui_Icon_Size :: enum u8 { Small, Large } // Small = UI rows, Large = e.g. viewport markers

UI_ICON_MAX :: 128
UI_ICON_GAP :: 4 // pixels between a node's icon and its text

Ui_Icon_Set_Desc :: struct {
	ttf:        []byte, // icon font file (only read during the build)
	codepoints: []rune, // icon i + 1 = codepoints[i]
	sizes:      [Ui_Icon_Size]f32, // em sizes in pixels
}

Ui_Font_Atlas :: struct {
	pixels:     []u8, // R8 coverage, width * height, host memory
	width:      i32,
	height:     i32,
	font_count: i32,
	texture:    Ui_Texture, // set by the host once it uploaded `pixels`
	metrics:    [UI_FONT_MAX]Ui_Font_Metrics,
	advance:    [UI_FONT_MAX][UI_GLYPH_COUNT]f32,           // hot: measuring
	quads:      [UI_FONT_MAX][UI_GLYPH_COUNT]Ui_Glyph_Quad, // cold: emission
	icon_count:   i32,
	icon_sizes:   [Ui_Icon_Size]f32,
	icon_advance: [Ui_Icon_Size][UI_ICON_MAX]f32,           // cell width (whole pixels)
	icon_quads:   [Ui_Icon_Size][UI_ICON_MAX]Ui_Glyph_Quad, // from the cell's top-left, whole pixels
}

// Quad of `icon` at `size`, relative to the top-left of its size x size cell.
ui_icon_quad :: #force_inline proc "contextless" (atlas: ^Ui_Font_Atlas, icon: Ui_Icon, size: Ui_Icon_Size) -> (quad: Ui_Glyph_Quad, ok: bool) {
	if atlas == nil || icon == 0 || i32(icon) > atlas.icon_count do return {}, false

	return atlas.icon_quads[size][icon - 1], true
}

Ui_Font_Desc :: struct {
	ttf:  []byte, // TrueType file contents (only read during the build)
	size: f32,    // em size in pixels, as CSS / Qt `font-size: 13px`
}

// Glyph slot of a code point (fallback '?' outside the covered ranges).
ui_glyph_slot :: #force_inline proc "contextless" (codepoint: rune) -> int {
	switch codepoint {
	case 32 ..= 126:  return int(codepoint) - 32
	case 160 ..= 255: return int(codepoint) - 160 + 95
	case 0x2013:      return 191
	case 0x2014:      return 192
	case 0x2022:      return 193
	case 0x2026:      return 194
	}

	return int(UI_GLYPH_FALLBACK) - 32
}

// Rasterizes every font of `fonts` into `pixels` (width * height bytes) and
// fills the per-glyph tables. Font i of `fonts` becomes Ui_Font(i). `icons`
// (optional) adds an icon set at its two sizes. Returns false when a font is
// invalid, an icon code point has no glyph, or the atlas is too small.
ui_font_atlas_build :: proc(atlas: ^Ui_Font_Atlas, pixels: []u8, width, height: i32, fonts: []Ui_Font_Desc, icons: ^Ui_Icon_Set_Desc = nil) -> bool {
	// Size in int: width * height in i32 wraps (65536 x 65536 = 0) and stb would write past `pixels`.
	if len(fonts) == 0 || len(fonts) > UI_FONT_MAX || width <= 0 || height <= 0 || len(pixels) < int(width) * int(height) do return false

	for desc in fonts do if !(desc.size > 0) || math.is_inf(desc.size) do return false // NaN / infinite / non-positive em
	atlas^ = {}
	atlas.pixels = pixels[:int(width) * int(height)]
	atlas.width, atlas.height = width, height

	pack_context: stbtt.pack_context
	if !stbtt.PackBegin(&pack_context, raw_data(atlas.pixels), c.int(width), c.int(height), 0, 1, nil) do return false

	defer stbtt.PackEnd(&pack_context)
	stbtt.PackSetOversampling(&pack_context, 2, 1)

	chars: [UI_GLYPH_COUNT]stbtt.packedchar

	for desc, font_index in fonts {
		info: stbtt.fontinfo
		if len(desc.ttf) == 0 || !stbtt.InitFont(&info, raw_data(desc.ttf), stbtt.GetFontOffsetForIndex(raw_data(desc.ttf), 0)) do return false

		ranges := [3]stbtt.pack_range{
			// Negative size = em size (STBTT_POINT_SIZE convention).
			{font_size = -desc.size, first_unicode_codepoint_in_range = 32,  num_chars = 95, chardata_for_range = &chars[0]},
			{font_size = -desc.size, first_unicode_codepoint_in_range = 160, num_chars = 96, chardata_for_range = &chars[95]},
			{font_size = -desc.size, array_of_unicode_codepoints = raw_data(UI_GLYPH_PUNCTUATION[:]), num_chars = len(UI_GLYPH_PUNCTUATION), chardata_for_range = &chars[191]},
		}

		if !stbtt.PackFontRanges(&pack_context, raw_data(desc.ttf), 0, &ranges[0], len(ranges)) do return false

		ascent, descent, gap: c.int
		stbtt.GetFontVMetrics(&info, &ascent, &descent, &gap)

		scale := stbtt.ScaleForMappingEmToPixels(&info, desc.size)

		atlas.metrics[font_index] = Ui_Font_Metrics{
			ascent      = f32(ascent) * scale,
			line_height = f32(ascent - descent + gap) * scale,
			size        = desc.size,
		}

		for glyph in 0 ..< UI_GLYPH_COUNT {
			x, y: f32
			quad: stbtt.aligned_quad
			stbtt.GetPackedQuad(&chars[0], c.int(width), c.int(height), c.int(glyph), &x, &y, &quad, false)
			atlas.advance[font_index][glyph] = x
			// Blank glyphs (space, NBSP) keep a zero quad: no draw command.
			codepoint := rune(glyph + 32) if glyph < 95 else rune(glyph - 95 + 160)
			if stbtt.IsGlyphEmpty(&info, stbtt.FindGlyphIndex(&info, codepoint)) do continue

			atlas.quads[font_index][glyph] = Ui_Glyph_Quad{
				x0 = quad.x0, y0 = quad.y0, x1 = quad.x1, y1 = quad.y1,
				uv = ui_uv_unorm16({quad.s0, quad.t0, quad.s1, quad.t1}),
			}
		}

		atlas.font_count += 1
	}

	if icons != nil && len(icons.codepoints) > 0 && !ui_icon_set_build(atlas, &pack_context, icons) do return false

	return true
}

// Icons are placed by their em box (not their ink): every icon of a set
// shares one baseline and stays aligned with its neighbours.
@(private = "file")
ui_icon_set_build :: proc(atlas: ^Ui_Font_Atlas, pack_context: ^stbtt.pack_context, icons: ^Ui_Icon_Set_Desc) -> bool {
	count := len(icons.codepoints)
	if count > UI_ICON_MAX || len(icons.ttf) == 0 do return false

	info: stbtt.fontinfo
	if !stbtt.InitFont(&info, raw_data(icons.ttf), stbtt.GetFontOffsetForIndex(raw_data(icons.ttf), 0)) do return false

	for codepoint in icons.codepoints do if stbtt.FindGlyphIndex(&info, codepoint) == 0 do return false

	ascent, descent, gap: c.int
	stbtt.GetFontVMetrics(&info, &ascent, &descent, &gap)

	chars: [UI_ICON_MAX]stbtt.packedchar

	for size in Ui_Icon_Size {
		em := icons.sizes[size]
		if !(em > 0) || math.is_inf(em) do return false

		range := stbtt.pack_range{font_size = -em, array_of_unicode_codepoints = raw_data(icons.codepoints), num_chars = c.int(count), chardata_for_range = &chars[0]}
		if !stbtt.PackFontRanges(pack_context, raw_data(icons.ttf), 0, &range, 1) do return false

		scale := stbtt.ScaleForMappingEmToPixels(&info, em)
		// Baseline inside the cell: the font's ascent..descent box centered on the em.
		baseline := (em - f32(ascent - descent) * scale) * 0.5 + f32(ascent) * scale

		for i in 0 ..< count {
			x, y: f32
			quad: stbtt.aligned_quad
			stbtt.GetPackedQuad(&chars[0], c.int(atlas.width), c.int(atlas.height), c.int(i), &x, &y, &quad, false)
			// Cell = em square (or the advance when wider); the advance box is
			// centered in it, so narrower glyphs are not stuck to the left.
			cell := math.round(max(x, em))
			x0 := math.round((cell - x) * 0.5 + quad.x0)
			y0 := math.round(baseline + quad.y0)
			atlas.icon_quads[size][i] = Ui_Glyph_Quad{x0 = x0, y0 = y0, x1 = x0 + (quad.x1 - quad.x0), y1 = y0 + (quad.y1 - quad.y0),
			                                          uv = ui_uv_unorm16({quad.s0, quad.t0, quad.s1, quad.t1})}
			atlas.icon_advance[size][i] = cell
		}

		atlas.icon_sizes[size] = em
	}

	atlas.icon_count = i32(count)

	return true
}

// Width in pixels of a single line of UTF-8 text.
ui_text_width :: proc "contextless" (atlas: ^Ui_Font_Atlas, font: Ui_Font, text: string) -> f32 {
	if atlas == nil || i32(font) >= atlas.font_count do return 0

	advance := &atlas.advance[font]
	width := f32(0)
	for codepoint in text do width += advance[ui_glyph_slot(codepoint)]

	return width
}

ui_font_line_height :: #force_inline proc "contextless" (atlas: ^Ui_Font_Atlas, font: Ui_Font) -> f32 {
	if atlas == nil || i32(font) >= atlas.font_count do return 0

	return atlas.metrics[font].line_height
}
