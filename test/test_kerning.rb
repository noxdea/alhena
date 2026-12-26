# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/sfnt"

class KerningTest < Minitest::Test
  include SfntFixture

  # Expected values come from hb-shape, comparing --features=kern with -kern.
  def test_kerning_matches_harfbuzz_for_gpos_and_kern_tables
    {
      "NotoSans-Regular.ttf" => {"AV" => -40, "To" => -70, "AA" => 0},
      "SourceHanSansJP-Regular.otf" => {"AV" => -15, "ア。" => -100},
      "Abel-Regular.ttf" => {"LT" => -53, "Ii" => -45, "AA" => 0}
    }.each do |name, pairs|
      face = font(name)
      pairs.each { |pair, expected| assert_equal expected, kerning(face, pair), "#{name} #{pair}" }
    end
  end

  def test_kerning_follows_variation_axes
    face = font("Roboto[wdth,wght].ttf")
    varied = face.variation(wght: 850, wdth: 80)

    assert_equal [-55, -57], ["гд", "Tw"].map { |pair| kerning(face, pair) }
    assert_equal [-150, -47], ["гд", "Tw"].map { |pair| kerning(varied, pair).ceil }
  end

  def test_kern_feature_adjusts_measured_text_only_when_requested
    face = font("NotoSans-Regular.ttf")
    plain = face.measure("AVA To", size: 20).width
    adjusted = plain + (-40 - 40 - 70) * 20.0 / face.units_per_em

    assert_in_delta adjusted, face.measure("AVA To", size: 20, features: [:kern]).width
    assert_in_delta adjusted, face.advance_width("AVA To".codepoints, size: 20, features: ["kern"])
    assert_in_delta(-0.8, kerning(face, "AV", size: 20))
    assert_raises(Alhena::UnsupportedFont) { face.measure("A", size: 20, features: %i[kern liga]) }
  end

  def test_kerning_is_zero_without_kerning_data
    face = font("NotoColorEmoji.ttf")
    glyph = face.glyph_id("😀")

    assert_equal 0, face.kerning(glyph, glyph)
    assert_raises(ArgumentError) { face.kerning(glyph, face.glyph_count) }
  end

  # Apple Chancery stores its pairs in format 2 and Skia in format 3.
  def test_class_based_kern_subtables
    face = font("Abel-Regular.ttf")
    a, v = face.glyph_ids("AV")
    # Two columns per row, then left classes, right classes, and the values.
    offsets = [4, 16, 22, 28].pack("n4") + [a, 1, 28 + 4].pack("n3") + [v, 1, 2].pack("n3") + [0, 0, 0, -70].pack("s>4")
    indexed = [face.glyph_count, 2, 2, 2, 0].pack("nC4") + [0, -90].pack("s>2") +
      [a, v].map { |glyph| "\0" * glyph + "\1" + "\0" * (face.glyph_count - glyph - 1) }.join + [0, 0, 0, 1].pack("C4")
    {2 => [offsets, -70], 3 => [indexed, -90]}.each do |format, (body, expected)|
      apple = [0x10000, 1, body.bytesize + 8, format, 0].pack("N3n2") + body
      kerned = Alhena::Font.new(sfnt_with(face, "kern" => apple.b))
      assert_equal [expected, 0, 0], %w[AV VA AA].map { |pair| kerning(kerned, pair) }, "format #{format}"
      cut = Alhena::Font.new(sfnt_with(face, "kern" => apple.b[0, 28]))
      assert_raises(Alhena::InvalidFont) { kerning(cut, "AV") }
    end
  end

  def test_malformed_kerning_is_bounded
    face = font("NotoSans-Regular.ttf")
    header = [1, 0, 0, 10, 24].pack("n5")
    features = [1].pack("n") + "kern" + [8].pack("n") + [0, 1, 0].pack("n3")
    lookups = [1, 4].pack("n2") + [2, 0, 65_535].pack("n3") + "\0" * 131_070
    huge = Alhena::Font.new(sfnt_with(face, "GPOS" => (header + features + lookups).b))
    truncated = Alhena::Font.new(sfnt_with(face, "GPOS" => face.table("GPOS").data.byteslice(0, 60)))

    [huge, truncated].each { |malformed| assert_raises(Alhena::InvalidFont) { kerning(malformed, "AV") } }
  end

  private

  def kerning(face, pair, **options) = face.kerning(*face.glyph_ids(pair), **options)
end
