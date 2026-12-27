# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/sfnt"

class VariationTest < Minitest::Test
  include SfntFixture

  def test_axes_normalization_clamping_and_persistent_instances
    base = font("Roboto[wdth,wght].ttf")
    assert_equal %w[wght wdth], base.axes.keys
    assert_equal [0, 0], base.normalized_coordinates
    light = base.variation(wght: 100)
    heavy = base.variation(wght: 900)
    assert_equal [-1, 0], light.normalized_coordinates
    assert_equal [1, 0], heavy.normalized_coordinates
    assert_equal [1, 0], base.variation(wght: 2000).normalized_coordinates
    glyph = base.glyph_id("A")
    refute_equal light.outline(glyph).coordinates, heavy.outline(glyph).coordinates
    assert_equal [0, 0], base.normalized_coordinates
    refute_equal light.advance(glyph), heavy.advance(glyph)
    assert_raises(ArgumentError) { base.variation(wght: Float::NAN) }
    assert_raises(ArgumentError) { base.variation(XXXX: 0) }
  end

  def test_cff2_blends_and_default_instance
    base = font("SourceSerif4Variable-Roman.otf")
    glyph = base.glyph_id("A")
    refute_empty base.outline(glyph).coordinates
    refute_equal base.outline(glyph).coordinates, base.variation(wght: 900).outline(glyph).coordinates
    assert_equal base.advance(glyph), base.variation(wght: 400).advance(glyph)
  end

  def test_version_2_of_avar_lets_an_axis_move_another
    regions = [2, 1, 0, 1 << 14, 1 << 14, 0, 0, 0].pack("n*")
    deltas = [2, 1, 1, 0, 0, -8192].pack("n4s>2")
    store = [1, 12, 1, 12 + regions.bytesize].pack("nNnN") + regions + deltas
    face = font("Roboto[wdth,wght].ttf")
    linked = Alhena::Font.new(sfnt_with(face, "avar" => [2, 0, 0, 2, 0, 0, 0, 20].pack("n6N2") + store))

    assert_equal [0, 0], linked.normalized_coordinates
    assert_equal [1, -0.5], linked.variation(wght: 900).normalized_coordinates
    assert_equal [0.5, -0.25], linked.variation(wght: 650).normalized_coordinates
  end

  def test_axis_tags_shorter_than_four_characters
    face = font("Roboto[wdth,wght].ttf")
    renamed = Alhena::Font.new(sfnt_with(face, "fvar" => face.table("fvar").data.sub("wdth", "W   ")))

    assert_equal ["wght", "W   "], renamed.axes.keys
    assert_equal [0, -1], renamed.variation(W: 75).normalized_coordinates
    assert_equal [0, -1], renamed.variation("W   " => 75).normalized_coordinates
  end
end
