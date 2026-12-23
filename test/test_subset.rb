# frozen_string_literal: true

require_relative "test_helper"

class SubsetTest < Minitest::Test
  def test_true_type_subset_keeps_requested_glyphs_and_composite_dependencies
    source = font("NotoSans-Regular.ttf")
    glyph = source.glyph_id("é")
    subset = Alhena::Font.new(Alhena::Subset.build(source, [glyph]))

    assert_operator subset.glyph_count, :<, source.glyph_count
    assert_equal [glyph], source.glyph_ids("é")
    assert_equal "é".ord, subset.unicode_for_glyph(subset.glyph_id("é"))
    assert_equal source.outline(glyph).commands, subset.outline(subset.glyph_id("é")).commands
    assert_in_delta source.advance_width(glyph), subset.advance_width(subset.glyph_id("é"))
    assert_equal source.bbox, subset.bbox
    assert_equal 0xb1b0afba, checksum(subset.data)
  end

  def test_true_type_subset_keeps_hinting_programs_and_drops_source_glyph_names
    source = font("NotoSans-Regular.ttf")
    subset = Alhena::Font.new(Alhena::Subset.build(source, [source.glyph_id("A")]))

    ["cvt ", "fpgm", "prep", "gasp"].each { |tag| assert_equal source.table(tag).data, subset.table(tag).data }
    assert_equal 32, subset.table("post").size
    assert_equal source.post.merge(version: 3.0), subset.post
  end

  def test_variable_true_type_subset_contains_the_selected_instance
    source = Alhena::Font.open(font_path("Roboto[wdth,wght].ttf"), axes: {wght: 900})
    characters = "Agé8 "
    subset = Alhena::Font.new(Alhena::Subset.build(source, source.glyph_ids(characters)))

    assert_empty subset.axes
    characters.each_char do |character|
      expected, actual = source.glyph_id(character), subset.glyph_id(character)
      assert_equal source.advance(expected).round, subset.advance(actual)
      assert_operator bitmap_error(source.rasterize(expected, size: 48), subset.rasterize(actual, size: 48)), :<=, 0.5, character
    end
  end

  def test_name_keyed_cff_font_is_really_subset_with_metrics_and_cmap_preserved
    source = font("SourceSans3-Regular.otf")
    glyph = source.glyph_id("A")
    bytes = Alhena::Subset.build(source, [glyph])
    subset = Alhena::Font.new(bytes)
    subset_glyph = subset.glyph_id("A")

    assert subset.cff?
    assert_operator subset.glyph_count, :<, source.glyph_count
    assert_equal 2, subset.glyph_count
    assert_equal source.outline(glyph).commands, subset.outline(subset_glyph).commands
    assert_in_delta source.advance_width(glyph), subset.advance_width(subset_glyph)
    assert_in_delta source.bearing(glyph), subset.bearing(subset_glyph)
    assert_equal source.cmap.filter_map { |codepoint, id| [codepoint, 1] if id == glyph }.to_h, subset.cmap
    assert_operator subset.table("CFF ").size, :<, source.table("CFF ").size
    assert_equal 0xb1b0afba, checksum(bytes)
  end

  def test_name_keyed_cff_can_be_repacked_as_cid_keyed_in_requested_order
    source = font("SourceSans3-Regular.otf")
    glyph = source.glyph_id("A")
    bytes = Alhena::Subset.build_cid(source, [0, glyph, glyph])
    subset = Alhena::CFF.new(Alhena::Binary.new(bytes))

    assert_equal source.outline(glyph).commands, subset.outline(1).commands
    assert_equal source.outline(glyph).commands, subset.outline(2).commands
    assert_equal 1230, subset.instance_variable_get(:@top_dictionary_entries).first.first, "Quartz drops glyphs unless ROS comes first"
    assert_operator bytes.bytesize, :<, source.table("CFF ").size
    assert_raises(ArgumentError) { Alhena::Subset.build_cid(source, [glyph]) }
  end

  def test_cid_subset_drops_unused_subroutines_and_glyph_names
    source = font("SourceSans3-Regular.otf")
    glyphs = [0, *source.glyph_ids("Quarterly report")].uniq
    bytes = Alhena::Subset.build_cid(source, glyphs)
    subset = Alhena::CFF.new(Alhena::Binary.new(bytes))

    glyphs.each_with_index { |glyph, cid| assert_equal source.outline(glyph).coordinates, subset.outline(cid).coordinates }
    assert_operator bytes.bytesize, :<, 10_000
    assert_includes bytes, "Source Sans 3"
    refute_includes bytes, "Aringacute"
    assert_empty subset.instance_variable_get(:@global_subrs).select(&:empty?), "Quartz rejects empty subroutines"
  end

  def test_cid_keyed_cff_is_subset_across_font_dictionaries
    source = font("SourceHanSansJP-Regular.otf")
    text = "四半期報告です。Report 2026"
    glyphs = [0, *source.glyph_ids(text)].uniq
    cid = Alhena::CFF.new(Alhena::Binary.new(Alhena::Subset.build_cid(source, glyphs)))
    glyphs.each_with_index { |glyph, index| assert_equal source.outline(glyph).coordinates, cid.outline(index).coordinates }

    bytes = Alhena::Subset.build(source, glyphs)
    subset = Alhena::Font.new(bytes)
    assert_operator bytes.bytesize * 50, :<, source.data.bytesize
    assert_equal glyphs.length, subset.glyph_count
    text.each_char do |character|
      expected, actual = source.glyph_id(character), subset.glyph_id(character)
      assert_equal source.outline(expected).coordinates, subset.outline(actual).coordinates
      assert_equal source.advance(expected), subset.advance(actual)
    end
  end

  def test_cid_subset_states_an_em_other_than_1000_units
    table = font("SourceSans3-Regular.otf").table("CFF ")
    source = Alhena::CFF.new(table, units_per_em: 2048)
    subset = Alhena::CFF.new(Alhena::Binary.new(source.subset_cid([0, 35])), units_per_em: 2048)
    source.outline(35).coordinates.zip(subset.outline(1).coordinates) { |expected, actual| assert_in_delta expected, actual, 0.01 }
    scaled = Alhena::CFF.new(Alhena::Binary.new(source.subset_cid([0, 35])))
    assert_in_delta source.outline(35).bounds[3] * 1000 / 2048, scaled.outline(1).bounds[3], 0.01
  end

  def test_unsupported_cff_variants_are_rejected_instead_of_returning_the_source
    cff2 = font("SourceSerif4Variable-Roman.otf")

    assert_raises(Alhena::UnsupportedFont) { Alhena::Subset.build(cff2, [cff2.glyph_id("A")]) }
    assert_raises(Alhena::UnsupportedFont) { Alhena::Subset.build_cid(cff2, [0, cff2.glyph_id("A")]) }
  end

  def test_subset_input_is_validated
    source = font("SourceSans3-Regular.otf")

    assert_raises(ArgumentError) { Alhena::Subset.build(source, [source.glyph_count]) }
    assert_raises(ArgumentError) { Alhena::Subset.build(Object.new, []) }
  end

  private

  def checksum(data)
    padded = data.dup
    padded << "\0" until padded.bytesize % 4 == 0
    padded.unpack("N*").sum & 0xffffffff
  end
end
