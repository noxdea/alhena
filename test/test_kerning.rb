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

  def test_pair_positioning_of_every_format
    random = Random.new(4)
    face = font
    glyphs = [*30..60]
    40.times do |round|
      # Fields before the advance and fields of the second glyph have to be skipped.
      first, second = [0x04, 0x05, 0x07, 0x0f, 0xf4, 0x03][round % 6], [0, 0x04, 0x35][round % 3]
      value = -> { random.rand(-300..300) }
      record = lambda do |advance|
        [first, second].flat_map.with_index { |format, index| 8.times.filter_map { |bit| next if format[bit].zero?; index.zero? && bit == 2 ? advance : bit > 3 ? 0 : 77 } }.pack("s>*")
      end
      lookups = Array.new(random.rand(1..3)) do
        Array.new(random.rand(1..2)) do
          lefts = glyphs.sample(random.rand(1..8), random: random).sort
          pairs = lefts.to_h { |left| [left, glyphs.sample(random.rand(0..6), random: random).sort.to_h { |right| [right, value.call] }] }
          next [[1, pairs], pair_sets(pairs, first, second, record, ranges: random.rand(2).zero?)] if random.rand(2).zero?

          classes = [glyphs.to_h { |glyph| [glyph, random.rand(3)] }, glyphs.to_h { |glyph| [glyph, random.rand(4)] }]
          values = Array.new(3) { Array.new(4) { value.call } }
          [[2, lefts, classes, values], class_pairs(lefts, classes, values, first, second, record, ranges: random.rand(2).zero?)]
        end
      end
      kerned = Alhena::Font.new(sfnt_with(face, "GPOS" => gpos(lookups.map { |subtables| subtables.map(&:last) }, extension: round.odd?)))
      200.times do
        left, right = random.rand(29..61), random.rand(29..61)
        expected = lookups.sum do |subtables|
          found = subtables.map(&:first).filter_map do |kind, covered, classes, values|
            next covered.dig(left, right) if kind == 1
            values[classes[0].fetch(left, 0)][classes[1].fetch(right, 0)] if covered.include?(left)
          end
          found.first || 0
        end
        assert_equal first & 4 == 0 ? 0 : expected, kerned.kerning(left, right), [round, left, right].inspect
      end
    end
  end

  def test_only_the_lookups_of_the_kern_feature_apply
    pair = ->(value) { pair_sets({40 => {41 => value}}, 4, 0, ->(advance) { [advance].pack("s>") }) }
    kerned = ->(table, **tables) { Alhena::Font.new(sfnt_with(font, {"GPOS" => table}.merge(tables.transform_keys { |tag| tag.to_s.ljust(4) }))).kerning(40, 41) }
    lookups = [[pair.call(5)], [pair.call(7)], [pair.call(11)]]
    assert_equal 23, kerned.call(gpos(lookups))
    assert_equal 12, kerned.call(gpos(lookups, features: [["kern", [1]], ["cpsp", [0, 2]], ["kern", [0, 1]]]))
    assert_equal 5, kerned.call(gpos(lookups, features: [["kern", [0]], ["liga", [1]]]))
    assert_raises(Alhena::InvalidFont) { kerned.call(gpos(lookups, features: [["kern", [3]]])) }
    # A kern table counts only when GPOS has no pairs at all.
    legacy = [0, 1, 0, 20, 1, 1, 0, 0, 0, 40, 41, 99].pack("n*")
    assert_equal 99, kerned.call(gpos(lookups, features: [["liga", [0]]]), kern: legacy)
    assert_equal 5, kerned.call(gpos(lookups, features: [["kern", [0]]]), kern: legacy)
  end

  def test_listed_pairs_of_microsoft_and_apple_tables
    random = Random.new(6)
    pairs = Array.new(40) { [random.rand(30..45), random.rand(30..45)] }.uniq.sort.to_h { |pair| [pair, random.rand(-500..500)] }
    body = [pairs.length, 0, 0, 0].pack("n4") + pairs.flat_map { |(left, right), value| [left, right, value] }.pack("s>*")
    small = [1, 0, 0, 0].pack("n4") + [30, 30, 1000].pack("s>3")
    microsoft = ->(coverage, bytes) { [0, bytes.bytesize + 6, coverage].pack("n3") + bytes }
    apple = ->(coverage, bytes) { [bytes.bytesize + 8, coverage, 0].pack("Nn2") + bytes }
    {
      [0, 1].pack("n2") + microsoft.call(1, body) => [pairs, 0], [0, 2].pack("n2") + microsoft.call(1, body) + microsoft.call(1, small) => [pairs, 1000],
      # Vertical, minimum, and cross-stream values and unknown formats do not count.
      [0, 5].pack("n2") + [0, 3, 5, 0x401].map { |coverage| microsoft.call(coverage, small) }.join + microsoft.call(9, small) => [{}, 1000],
      [0x10000, 1].pack("N2") + apple.call(0, body) => [pairs, 0], [0x10000, 5].pack("N2") + [0x8000, 0x4000, 0x2000, 1].map { |coverage| apple.call(coverage, small) }.join + apple.call(0, small) => [{}, 1000]
    }.each do |table, (expected, extra)|
      kerned = Alhena::Font.new(sfnt_with(font, "kern" => table))
      (29..46).to_a.product((29..46).to_a) { |pair| assert_equal expected.fetch(pair, 0) + (pair == [30, 30] ? extra : 0), kerned.kerning(*pair), [table[0, 14], pair].inspect }
    end
    assert_raises(Alhena::InvalidFont) { Alhena::Font.new(sfnt_with(font, "kern" => [0x10000, 16_385].pack("N2") + "\0" * 200_000)).kerning(30, 30) }
  end

  def test_classes_outside_a_legacy_table_have_no_kerning
    # Classes of format 3 that exceed the counts in the header, and glyphs after its last one.
    lookup = ->(index, left_class, right_class) { [50, 2, 2, 2, 0, 0, -90].pack("nC4s>2") + "\0" * 40 + [left_class].pack("C") + "\0" * 9 + "\0" * 40 + [right_class].pack("C") + "\0" * 9 + [0, 0, 0, index].pack("C4") }
    {[1, 1, 1] => -90, [2, 1, 1] => 0, [1, 2, 1] => 0, [1, 1, 2] => 0}.each do |values, expected|
      body = lookup.call(*values)
      kerned = Alhena::Font.new(sfnt_with(font, "kern" => [0, 1, 0, body.bytesize + 6, 0x301].pack("n5") + body))
      assert_equal [expected, 0, 0, 0, 0], [[40, 40], [40, 50], [50, 40], [40, 41], [41, 40]].map { |pair| kerned.kerning(*pair) }, values.inspect
    end
  end

  private

  def coverage(glyphs, ranges:)
    return [1, glyphs.length, *glyphs].pack("n*") unless ranges

    runs = glyphs.slice_when { |a, b| b != a + 1 }.to_a
    [2, runs.length, *runs.each_with_index.flat_map { |run, index| [run.first, run.last, runs.take(index).sum(&:length)] }].pack("n*")
  end

  def class_definition(classes, ranges:)
    return [1, classes.keys.first, classes.length, *classes.values].pack("n*") unless ranges

    runs = classes.reject { |_, number| number.zero? }.to_a.slice_when { |a, b| b != [a[0] + 1, a[1]] }.to_a
    [2, runs.length, *runs.flat_map { |run| [run.first[0], run.last[0], run.first[1]] }].pack("n*")
  end

  def pair_sets(pairs, first, second, record, ranges: false)
    sets = pairs.values.map { |rights| [rights.length].pack("n") + rights.map { |right, value| [right].pack("n") + record.call(value) }.join }
    start = 10 + sets.length * 2
    offsets = sets.each_with_object([start]) { |bytes, all| all << all.last + bytes.bytesize }
    [1, offsets.last, first, second, sets.length, *offsets[0...-1]].pack("n*") + sets.join + coverage(pairs.keys, ranges: ranges)
  end

  def class_pairs(lefts, classes, values, first, second, record, ranges: false)
    body = values.flatten.map { |value| record.call(value) }.join
    definitions = classes.map { |map| class_definition(map, ranges: ranges) }
    at = 16 + body.bytesize
    offsets = [at, at + definitions[0].bytesize, at + definitions.join.bytesize]
    [2, offsets[2], first, second, *offsets.take(2), values.length, values.first.length].pack("n*") + body + definitions.join + coverage(lefts, ranges: ranges)
  end

  # features are [tag, lookup numbers].
  def gpos(lookups, features: [["kern", [*0...lookups.length]]], extension: false)
    tables = features.map { |_, list| [0, list.length, *list].pack("n*") }
    starts = tables.each_with_object([2 + features.length * 6]) { |bytes, all| all << all.last + bytes.bytesize }
    feature_list = [features.length].pack("n") + features.each_with_index.map { |(tag, _), index| tag + [starts[index]].pack("n") }.join + tables.join
    bodies = lookups.map do |subtables|
      wrapped = extension ? subtables.map { |bytes| [1, 2, 8].pack("n2N") + bytes } : subtables
      offsets = wrapped.each_with_object([6 + subtables.length * 2]) { |bytes, all| all << all.last + bytes.bytesize }
      [extension ? 9 : 2, 0, subtables.length, *offsets[0...-1]].pack("n*") + wrapped.join
    end
    offsets = bodies.each_with_object([2 + lookups.length * 2]) { |bytes, all| all << all.last + bytes.bytesize }
    [1, 0, 0, 10, 10 + feature_list.bytesize].pack("n5") + feature_list + [lookups.length, *offsets[0...-1]].pack("n*") + bodies.join
  end

  def kerning(face, pair, **options) = face.kerning(*face.glyph_ids(pair), **options)
end
