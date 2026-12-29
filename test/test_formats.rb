# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/sfnt"
require "timeout"

class FormatTest < Minitest::Test
  include SfntFixture

  def test_cmap_0_6_12_13_and_missing_characters
    source = font
    bytes = Array.new(256, 0)
    bytes[65] = 36
    format0 = [0, 262, 0].pack("n3") + bytes.pack("C*")
    format6 = [6, 14, 0, 65, 2, 36, 37].pack("n7")
    [format0, format6].each do |subtable|
      parsed = Alhena::Font.new(sfnt_with(source, "cmap" => cmap_table(subtable)))
      assert_equal 36, parsed.glyph_id(65)
      assert_equal 0, parsed.glyph_id(0x10000)
    end
    [12, 13].each do |format|
      subtable = [format, 0, 28, 0, 1, 0x1f600, 0x1f601, 36].pack("n2N6")
      parsed = Alhena::Font.new(sfnt_with(source, "cmap" => cmap_table(subtable)))
      assert_equal 36, parsed.glyph_id(0x1f600)
      assert_equal format == 12 ? 37 : 36, parsed.glyph_id(0x1f601)
      assert_equal 0, parsed.glyph_id(0x1f602)
    end
  end

  # Segments are [first, last, delta] or [first, last, glyphs].
  def cmap_four(segments)
    count, extra = segments.length, []
    offsets = segments.each_with_index.map do |(_, _, glyphs), index|
      next 0 if glyphs.is_a?(Integer)

      ((count - index + extra.length) * 2).tap { extra.concat(glyphs) }
    end
    body = [*segments.map { |segment| segment[1] }, 0, *segments.map(&:first), *segments.map { |_, _, glyphs| glyphs.is_a?(Integer) ? glyphs & 0xffff : 0 }, *offsets, *extra]
    [4, 14 + body.length * 2, 0, count * 2, 0, 0, 0, *body].pack("n*")
  end

  def test_every_character_of_random_cmaps
    random = Random.new(7)
    source = font
    20.times do
      starts = Array.new(8) { random.rand(40..2_000) }.uniq.sort
      ranges = starts.each_cons(2).map { |first, limit| [first, random.rand(first...limit)] }.map { |first, last| [first, [last, first + 40].min] }
      groups = ranges.map { |first, last| [first, last, random.rand(1..200)] }
      segments = groups.map { |first, last, glyph| random.rand(2).zero? ? [first, last, glyph - first] : [first, last, Array.new(last - first + 1) { random.rand(0..300) }] }
      expected = {4 => segments.each_with_object({}) { |(first, last, glyphs), map| (first..last).each { |code| map[code] = glyphs.is_a?(Integer) ? code + glyphs : glyphs[code - first] } },
        12 => groups.each_with_object({}) { |(first, last, glyph), map| (first..last).each { |code| map[code] = glyph + code - first } },
        13 => groups.each_with_object({}) { |(first, last, glyph), map| (first..last).each { |code| map[code] = glyph } }}
      tables = {4 => cmap_four([*segments, [0xffff, 0xffff, 1]]), 12 => [12, 0, 16 + groups.length * 12, 0, groups.length, *groups.flatten].pack("n2N*"), 13 => [13, 0, 16 + groups.length * 12, 0, groups.length, *groups.flatten].pack("n2N*")}
      tables.each do |format, table|
        parsed = Alhena::Font.new(sfnt_with(source, "cmap" => cmap_table(table)))
        glyphs = expected[format].select { |_, glyph| glyph.positive? && glyph < source.glyph_count }
        assert_equal Array.new(2_100) { |code| glyphs.fetch(code, 0) }, Array.new(2_100) { |code| parsed.glyph_id(code) }, format
        [0xfffe, 0xffff, 0x10000, 0x10ffff].each { |code| assert_equal 0, parsed.glyph_id(code) }
        next assert_equal groups.to_h { |first, _, glyph| [first, glyph] }, parsed.cmap if format == 13
        assert_equal glyphs, parsed.cmap, format
        source.glyph_count.times { |glyph| assert_includes glyphs.value?(glyph) ? glyphs.select { |_, id| id == glyph }.keys : [nil], parsed.unicode_for_glyph(glyph) }
      end
    end
  end

  # tables are [platform, encoding, subtable].
  def cmap_of(*tables)
    offsets = tables.each_with_object([4 + tables.length * 8]) { |(_, _, bytes), all| all << all.last + bytes.bytesize }
    [0, tables.length].pack("n2") + tables.each_with_index.map { |(platform, encoding, _), index| [platform, encoding, offsets[index]].pack("n2N") }.join + tables.map(&:last).join
  end

  def test_the_best_unicode_subtable_comes_first
    trimmed = ->(code, *glyphs) { [6, 10 + glyphs.length * 2, 0, code, glyphs.length, *glyphs].pack("n*") }
    wide = ->(code, glyph) { [12, 0, 28, 0, 1, code, code, glyph].pack("n2N*") }
    segmented = ->(code, glyph) { cmap_four([[code, code, glyph - code], [0xffff, 0xffff, 1]]) }
    glyph = ->(*tables, code: 65) { Alhena::Font.new(sfnt_with(font, "cmap" => cmap_of(*tables))).then { |face| [face.glyph_id(code), face.cmap.fetch(code, 0)].uniq } }
    mac, unicode, symbol = [1, 0, trimmed.call(65, 1)], [0, 3, trimmed.call(65, 2)], [3, 0, trimmed.call(65, 3)]
    bmp, full = [3, 1, segmented.call(65, 4)], [3, 10, wide.call(65, 5)]
    assert_equal [5], glyph.call(mac, unicode, symbol, bmp, full)
    assert_equal [4], glyph.call(mac, bmp, unicode, symbol)
    assert_equal [2], glyph.call(symbol, mac, unicode)
    assert_equal [3], glyph.call(mac, symbol)
    assert_equal [1], glyph.call(mac)
    # Later subtables fill the gaps of the better ones; unknown platforms, encodings, and formats do not count.
    assert_equal [2], glyph.call([3, 10, wide.call(66, 5)], unicode)
    assert_equal [2], glyph.call([3, 10, wide.call(65, 60_000)], unicode)
    [[2, 1], [3, 2], [1, 1], [4, 0]].each { |platform, encoding| assert_equal [0], glyph.call([platform, encoding, trimmed.call(65, 9)]) }
    assert_equal [2], glyph.call([3, 1, [2, 4].pack("n2")], unicode)
    assert_equal [7], glyph.call([0, 3, trimmed.call(65, 6, 7)], code: 66)
    assert_equal [0], glyph.call([0, 3, trimmed.call(65, 6, 7)], code: 64)
    assert_equal [0], glyph.call([0, 3, trimmed.call(65, 6, 7)], code: 67)
    surrogates = Alhena::Font.new(sfnt_with(font, "cmap" => cmap_of([3, 10, [12, 0, 28, 0, 1, 0xd7ff, 0xe000, 1].pack("n2N*")])))
    assert_equal [0xd7ff], surrogates.cmap.keys.select { |code| code < 0xe000 } & [0xd7ff, 0xd800, 0xdfff]
  end

  # records are [platform, encoding, language, name, text].
  def name_table(*records)
    storage = +"".b
    list = records.map do |platform, encoding, language, name, text|
      bytes = platform == 1 ? text.encode("macRoman").b : text.encode("UTF-16BE").b
      [platform, encoding, language, name, bytes.bytesize, storage.bytesize].pack("n6").tap { storage << bytes }
    end
    [0, records.length, 6 + records.length * 12].pack("n3") + list.join + storage
  end

  def test_names_prefer_english_and_unicode
    names = ->(*records) { Alhena::Font.new(sfnt_with(font, "name" => name_table(*records))).names }
    english, french, unicode, mac, other = [3, 1, 0x409, 1, "English"], [3, 1, 0x40c, 1, "Français"], [0, 3, 0, 1, "Unicode"], [1, 0, 0, 1, "Macé"], [2, 0, 0, 1, "ISO"]
    [english, french, unicode, mac].permutation { |order| assert_equal({1 => "English"}, names.call(*order)) }
    [french, unicode, mac].permutation { |order| assert_equal({1 => "Unicode"}, names.call(*order)) }
    assert_equal({1 => "Français"}, names.call(french, mac))
    assert_equal({1 => "Macé"}, names.call(mac, french))
    assert_empty names.call(other)
    family = ->(*records) { Alhena::Font.new(sfnt_with(font, "name" => name_table(*records))).family }
    assert_equal "Family", family.call([3, 1, 0x409, 1, "Family Light"], [3, 1, 0x409, 16, "Family"])
    assert_nil family.call([3, 1, 0x409, 2, "Bold"])
  end

  def test_header_tables
    os2 = [4, 0, 650, 7].pack("n4") + "\0" * 60 + [900, -300, 50, 1_100, 400].pack("s>5")
    post = [2 << 16, -12 << 16, -150, 60, 1].pack("l>2s>2N")
    face = Alhena::Font.new(sfnt_with(font, "OS/2" => os2, "post" => post))
    assert_equal({version: 4, weight: 650, width: 7, typo_ascent: 900, typo_descent: -300, typo_line_gap: 50, win_ascent: 1_100, win_descent: 400}, face.os2)
    assert_equal({version: 2.0, italic_angle: -12.0, underline_position: -150, underline_thickness: 60, fixed_pitch: true}, face.post)
    head = face.table("head").data
    {15 => false, 16 => true, 16_384 => true, 16_385 => false}.each do |units, valid|
      changed = Alhena::Font.new(sfnt_with(font, "head" => head.dup.tap { |bytes| bytes[18, 2] = [units].pack("n") }))
      valid ? assert_equal(units, changed.units_per_em) : assert_raises(Alhena::InvalidFont) { changed.units_per_em }
    end
    boxed = Alhena::Font.new(sfnt_with(font, "head" => head.dup.tap { |bytes| bytes[36, 8] = [-1, -2, 3, 4].pack("s>4") }))
    assert_equal [-1, -2, 3, 4], boxed.bbox
  end

  def test_containers
    bytes = File.binread(font_path)
    assert_equal "Abel", Alhena::Font.new("true".b + bytes[4..]).family
    ["wOFF", "\0\2\0\0"].each { |signature| assert_raises(Alhena::UnsupportedFont) { Alhena::Font.new(signature.b + bytes[4..]) } }
    assert_raises(Alhena::InvalidFont) { Alhena::Font.new(bytes, index: 1) }
    [-1, 0.0, nil, "0"].each { |index| assert_raises(ArgumentError) { Alhena::Font.new(bytes, index: index) } }
    twice = bytes.dup.tap { |copy| copy[28, 4] = copy[12, 4] }
    assert_raises(Alhena::InvalidFont) { Alhena::Font.new(twice) }
    assert_raises(Alhena::InvalidFont) { font.table("none") }
    assert_equal bytes, font.data
    assert_raises(Alhena::UnsupportedFont) { small_font([""]).then { |face| Alhena::Font.new(sfnt(face.tables.keys.reject { |tag| %w[glyf loca].include?(tag) }.to_h { |tag| [tag, face.table(tag).data] })) }.outline(0) }
    # The signature decides when a font has both kinds of outlines.
    both = sfnt_with(small_font([simple_glyph([[[0, 0], [5, 0], [5, 5]]])]), "CFF " => "")
    refute Alhena::Font.new(both).cff?
    assert Alhena::Font.new("OTTO".b + both[4..]).cff?
  end

  def test_metrics_of_text
    face = font("NotoSans-Regular.ttf")
    ids = [65, 0x301, 66].map { |code| face.glyph_id(code) }
    assert_equal ids, face.glyph_ids("A\u0301B")
    widths = ids.map { |glyph| face.advance(glyph) }
    assert_equal widths.sum * 0.5, face.advance_width([65, 0x301, 66], size: 500)
    assert_equal [widths[0], widths[0] * 0.02], [face.advance_width(ids[0]), face.advance_width(ids[0], size: 20)]
    assert_equal widths[0] * 0.02, face.advance_width([65, 0xe0100], size: 20)
    assert_equal 0, face.advance_width([0xfe0f], size: 20)
    metrics = face.measure("AB", size: 100, features: [:kern])
    assert_equal [106.9, -29.3, 0.0], [metrics.ascent, metrics.descent, metrics.line_gap].map { |value| value.round(3) }
    assert_raises(ArgumentError) { face.advance_width([65]) }
    assert_raises(ArgumentError) { face.advance_width([65], size: 9, features: :kern) }
    [nil, 5, "A".encode("UTF-16LE"), "\xff"].each { |text| assert_raises(ArgumentError) { face.measure(text, size: 9) } }
    assert_raises(ArgumentError) { face.glyph_ids(65) }
  end

  def test_rasterized_glyphs_sit_on_the_pixel_grid
    face = small_font([simple_glyph([[[100, -50], [350, -50], [350, 225], [100, 225]]])], metrics: [[500, 100]])
    plain = face.rasterize(0, size: 20)
    assert_equal [2, 5, 5, 6], [plain.left, plain.top, plain.width, plain.height]
    assert_in_delta 250 * 275 * 0.0004, plain.coverage.bytes.sum / 255.0, 0.05
    shifted = face.rasterize(0, size: 20, subpixel_x: 0.5)
    assert_equal [2, 6], [shifted.left, shifted.width]
    assert_equal 128, shifted.coverage.getbyte(shifted.width * 2)
    colored = face.rasterize(0, size: 20, lcd: :rgb)
    assert_equal [1, 7, 3], [colored.left, colored.width, colored.channels]
    [Float::NAN, "0"].each { |value| assert_raises(ArgumentError) { face.rasterize(0, size: 20, subpixel_x: value) } }
  end

  def test_macintosh_cmap_codes_are_mac_roman_not_unicode
    bytes = Array.new(256, 0)
    bytes[0x41], bytes[0x8a], bytes[0xca], bytes[0xdb] = 36, 37, 3, 38
    subtable = [0, 262, 0].pack("n3") + bytes.pack("C*")
    parsed = Alhena::Font.new(sfnt_with(font, "cmap" => cmap_table(subtable, platform: 1, encoding: 0)))
    assert_equal [36, 37, 3, 38], "Aä\u00a0€".each_char.map { |character| parsed.glyph_id(character) }
    assert_equal [0, 0, 0], [0x8a, 0xca, 0x65e5].map { |code| parsed.glyph_id(code) }
    assert_equal({0x41 => 36, 0xe4 => 37, 0xa0 => 3, 0x20ac => 38}, parsed.cmap)
  end

  def test_cmap_enumeration_agrees_with_lookup_and_expands_overlapping_groups_once
    last_segment = [4, 32, 0, 4, 4, 1, 0, 0x41, 0xffff, 0, 0x41, 0xfff0, 0xffff & -5, 0x10000 - 0xffb0, 0, 0].pack("n*")
    parsed = Alhena::Font.new(sfnt_with(font, "cmap" => cmap_table(last_segment)))
    assert_equal 0xfff0 - 0xffb0, parsed.glyph_id(0xfff0)
    assert_equal 0xfff0 - 0xffb0, parsed.cmap[0xfff0]

    source = font("NotoSans-Regular.ttf")
    count = 100_000
    groups = ([0, 0x10ffff, 1].pack("N3") * count).b
    subtable = [12, 0, 16 + groups.bytesize, 0, count].pack("n2N3") + groups
    parsed = Alhena::Font.new(sfnt_with(source, "cmap" => cmap_table(subtable)))
    Timeout.timeout(20) { assert_equal source.glyph_count - 1, parsed.cmap.length }
  end

  def test_cmap_variation_default_nondefault_and_unsupported
    source = font
    # One UVS record: default A, non-default B -> glyph 99.
    variation = [14, 38, 1].pack("nN2") + [0xfe, 0x0f].pack("nC") + [21, 29].pack("N2")
    variation << [1].pack("N") << "\x00\x00\x41\x00" << [1].pack("N") << "\x00\x00\x42" << [99].pack("n")
    bmp = [6, 14, 0, 65, 2, 36, 37].pack("n7")
    cmap = [0, 2, 0, 5, 20, 0, 3, 20 + variation.bytesize].pack("n4Nn2N") + variation + bmp
    parsed = Alhena::Font.new(sfnt_with(source, "cmap" => cmap))
    assert_equal 36, parsed.glyph_id("A", variation_selector: 0xfe0f)
    assert_equal 99, parsed.glyph_id("B", variation_selector: 0xfe0f)
    assert_equal 0, parsed.glyph_id("C", variation_selector: 0xfe0f)
    assert_equal 0, parsed.glyph_id("A", variation_selector: 0xfe0e)
    assert_in_delta parsed.advance(36, size: 12), parsed.advance_width(["A".ord, 0xfe0f], size: 12)
    assert_in_delta parsed.advance(99, size: 12), parsed.advance_width(["B".ord, 0xfe0f], size: 12)
    assert_in_delta parsed.advance(36, size: 12), parsed.advance_width(["A".ord, 0xfe0e], size: 12)
    3.times do
      assert_equal 36, parsed.glyph_id("A")
      assert_equal 37, parsed.glyph_id("B")
      assert_equal 36, parsed.glyph_id("A", variation_selector: "\ufe0f")
      assert_equal 99, parsed.glyph_id("B", variation_selector: "\ufe0f")
      assert_equal 0, parsed.glyph_id("C", variation_selector: 0xfe0f)
    end
  end

  def test_ttc_indexes_and_absolute_table_offsets
    bytes = File.binread(font_path)
    count = bytes.unpack1("n", offset: 4)
    count.times do |i|
      at = 12 + i * 16 + 8
      bytes[at, 4] = [bytes.unpack1("N", offset: at) + 20].pack("N")
    end
    collection = "ttcf" + [0x10000, 2, 20, 20].pack("N4") + bytes
    assert_equal "Abel", Alhena::Font.new(collection, index: 0).family
    assert_equal 36, Alhena::Font.new(collection, index: 1).glyph_id("A")
    assert_raises(Alhena::InvalidFont) { Alhena::Font.new(collection, index: 2) }
  end

  def test_composite_cycle_and_glyph_offset_bounds
    source = font("NotoSans-Regular.ttf")
    glyph = source.glyph_id("é")
    short = source.table("head").i16(50).zero?
    offset = short ? source.table("loca").u16(glyph * 2) * 2 : source.table("loca").u32(glyph * 4)
    glyf = source.table("glyf").data.dup
    assert_operator glyf.unpack1("s>", offset: offset), :<, 0
    glyf[offset + 12, 2] = [glyph].pack("n")
    parsed = Alhena::Font.new(sfnt_with(source, "glyf" => glyf))
    assert_raises(Alhena::InvalidFont) { parsed.outline(glyph) }
    loca = source.table("loca").data.dup
    loca[0, short ? 2 : 4] = short ? [65535].pack("n") : [0xffffffff].pack("N")
    parsed = Alhena::Font.new(sfnt_with(source, "loca" => loca))
    assert_raises(Alhena::InvalidFont) { parsed.outline(0) }
  end

  def test_outlines_start_at_the_left_side_bearing
    source = font("NotoSans-Regular.ttf")
    base, composite = source.glyph_id("e"), source.glyph_id("é")
    metrics = source.table("hmtx").data.dup
    metrics[base * 4 + 2, 2] = [200].pack("s>")
    parsed = Alhena::Font.new(sfnt_with(source, "hmtx" => metrics))
    assert_equal 200, parsed.outline(base).bounds.first
    # The accented glyph takes its metrics from the base (USE_MY_METRICS).
    [base, composite].each do |glyph|
      expected = source.outline(glyph).transform([1, 0, 0, 1, 200 - source.bearing(base), 0])
      assert_equal expected.coordinates, parsed.outline(glyph).coordinates
    end
  end

  def test_hmtx_reuses_last_advance_and_reads_trailing_bearings
    source = font
    hhea = source.table("hhea").data.dup
    hhea[34, 2] = [1].pack("n")
    metrics = [1000, 10, *Array.new(source.glyph_count - 1) { |i| i + 20 }].pack("n*")
    parsed = Alhena::Font.new(sfnt_with(source, "hhea" => hhea, "hmtx" => metrics))
    assert_equal 1000, parsed.advance(25)
    assert_equal 44, parsed.bearing(25)
  end
end
