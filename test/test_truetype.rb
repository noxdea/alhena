# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/sfnt"

class TrueTypeTest < Minitest::Test
  include SfntFixture

  SQUARE = [[0, 0], [100, 0], [100, 100], [0, 100]].freeze

  def shape(font, glyph) = font.outline(glyph).each.to_a

  def test_curves_between_points_on_and_off_the_outline
    {
      [[0, 0], [10, 0], [10, 10]] => [[:move_to, 0, 0], [:line_to, 10, 0], [:line_to, 10, 10], [:line_to, 0, 0]],
      [[0, 0], [10, 0, false], [10, 10]] => [[:move_to, 0, 0], [:quad_to, 10, 0, 10, 10], [:line_to, 0, 0]],
      [[0, 0], [10, 0, false], [20, 10, false], [0, 30]] => [[:move_to, 0, 0], [:quad_to, 10, 0, 15, 5], [:quad_to, 20, 10, 0, 30], [:line_to, 0, 0]],
      [[0, 0], [10, 0], [10, 11, false]] => [[:move_to, 0, 0], [:line_to, 10, 0], [:quad_to, 10, 11, 0, 0]],
      [[0, 0, false], [10, 0], [10, 10]] => [[:move_to, 10, 10], [:quad_to, 0, 0, 10, 0], [:line_to, 10, 10]],
      [[0, 0, false], [10, 1, false], [10, 10, false]] => [[:move_to, 5, 5], [:quad_to, 0, 0, 5, 0.5], [:quad_to, 10, 1, 10, 5.5], [:quad_to, 10, 10, 5, 5]],
      [[0, 0]] => [[:move_to, 0, 0], [:line_to, 0, 0]]
    }.each { |points, expected| assert_equal [*expected, :close], shape(small_font([simple_glyph([points])]), 0), points.inspect }
    two = small_font([simple_glyph([[[0, 0], [5, 0], [5, 5]], [[7, 7], [8, 7, false], [9, 9]]], instructions: "\1\2\3")])
    assert_equal [[:move_to, 0, 0], [:line_to, 5, 0], [:line_to, 5, 5], [:line_to, 0, 0], :close, [:move_to, 7, 7], [:quad_to, 8, 7, 9, 9], [:line_to, 7, 7], :close], shape(two, 0)
  end

  def test_compressed_flags_and_coordinates
    # Short positive, short negative, unchanged, and long steps, and a flag for three points.
    flags = [1 | 2 | 16 | 4, 1 | 8 | 16 | 32, 2, 1 | 2 | 16 | 32, 1 | 2 | 4 | 32].pack("C*")
    xs = [10].pack("C") + [255].pack("C") + [9].pack("C")
    ys = [20].pack("C") + [255].pack("C")
    glyph = ->(ends) { [1, 0, 0, 0, 0, ends, 0].pack("n*") }
    face = small_font([glyph.call(5) + flags + xs + ys], metrics: [[500, 0]])
    assert_equal [10, -20] * 4 + [265, -20, 256, 235] + [10, -20], face.outline(0).coordinates
    assert_raises(Alhena::InvalidFont) { small_font([glyph.call(1) + flags + xs + ys]).outline(0) }
    assert_raises(Alhena::InvalidFont) { small_font([glyph.call(5) + flags + xs + ys[0]]).outline(0) }
    assert_raises(Alhena::InvalidFont) { small_font([[2, 0, 0, 0, 0, 3, 3, 0].pack("n*") + flags + xs + ys]).outline(0) }
    assert_raises(Alhena::InvalidFont) { small_font([[1, 0, 0, 0, 0, 0, 90].pack("n*") + flags + xs + ys]).outline(0) }
  end

  def test_locations_of_glyphs
    glyphs = [simple_glyph([SQUARE]), "", [0, 0, 0, 0, 0].pack("n*"), simple_glyph([SQUARE.take(3)])].map { |bytes| bytes.bytesize.odd? ? "#{bytes}\0" : bytes }
    [true, false].each do |long|
      face = small_font(glyphs, long: long)
      assert_equal [6, 0, 0, 5], 4.times.map { |glyph| face.outline(glyph).commands.length }
      assert_equal [500, 0], [face.advance(1), face.bearing(1)]
      [-1, 4, 1.0].each { |glyph| assert_raises(ArgumentError) { face.outline(glyph) } }
    end
    head = small_font(glyphs).table("head").data.dup
    head[50, 2] = [2].pack("n")
    assert_raises(Alhena::InvalidFont) { small_font(glyphs, head: head).outline(0) }
    assert_raises(Alhena::InvalidFont) { small_font([simple_glyph([SQUARE])], loca: [9, 3].pack("N2")).outline(0) }
    assert_raises(Alhena::InvalidFont) { small_font(["\0\0\0"]).outline(0) }
  end

  # components are [flags, glyph, *arguments, *scales].
  def composite(*components, tail: "")
    [-1, 0, 0, 0, 0].pack("s>5") + components.each_with_index.map do |(flags, glyph, first, second, *scales), index|
      flags |= 32 if index < components.length - 1
      [flags, glyph].pack("n2") + [first, second].pack(flags & 1 != 0 ? "s>2" : "c2") + scales.map { |scale| (scale * 16_384).round }.pack("s>*")
    end.join.b + tail
  end

  def test_composites_place_and_scale_their_components
    square, bar = simple_glyph([SQUARE]), simple_glyph([[[0, 0], [30, 0], [30, 10]]])
    place = lambda do |*components, **options|
      small_font([square, bar, composite(*components, **options)]).outline(2).coordinates.each_slice(2).to_a
    end
    closed = [*SQUARE, SQUARE.first]
    moved = ->(points, a, b, c, d, x, y) { points.map { |px, py| [a * px + c * py + x, b * px + d * py + y] } }
    flat = [[0, 0], [30, 0], [30, 10], [0, 0]]
    {
      [[2, 0, 5, -6]] => moved.call(closed, 1, 0, 0, 1, 5, -6), [[3, 0, 300, -400]] => moved.call(closed, 1, 0, 0, 1, 300, -400),
      [[2, 0, 5, 6], [2, 1, 7, 8]] => moved.call(closed, 1, 0, 0, 1, 5, 6) + moved.call(flat, 1, 0, 0, 1, 7, 8),
      [[2 | 8, 0, 5, 6, 0.5]] => moved.call(closed, 0.5, 0, 0, 0.5, 5, 6), [[2 | 64, 0, 5, 6, 0.5, -1.5]] => moved.call(closed, 0.5, 0, 0, -1.5, 5, 6),
      [[2 | 128, 0, 5, 6, 0.5, 0.25, -1, 1.5]] => moved.call(closed, 0.5, 0.25, -1, 1.5, 5, 6),
      [[2 | 128 | 0x800, 0, 10, 20, 0.5, 0.25, -1, 1.5]] => moved.call(closed, 0.5, 0.25, -1, 1.5, 5 - 20, 2.5 + 30),
      [[2 | 0x800, 0, 10, 20]] => moved.call(closed, 1, 0, 0, 1, 10, 20),
      # The second component's point 1 sits on point 2 of what is there.
      [[2, 0, 5, 6], [0, 1, 2, 1]] => moved.call(closed, 1, 0, 0, 1, 5, 6) + moved.call(flat, 1, 0, 0, 1, 75, 106),
      [[2, 1, 0, 0], [2, 0, 1, 1], [1 | 8, 1, 6, 2, 1.5]] => flat + moved.call(closed, 1, 0, 0, 1, 1, 1) + moved.call(flat, 1.5, 0, 0, 1.5, -44, 86)
    }.each { |components, expected| assert_equal expected, place.call(*components), components.inspect }
    assert_equal closed, place.call([2 | 256, 0, 0, 0], tail: [2, 7, 7].pack("nC2"))
    assert_raises(Alhena::InvalidFont) { place.call([2 | 256, 0, 0, 0], tail: [3, 7, 7].pack("nC2")) }
    [[[0, 0, 0, 0]], [[2, 0, 0, 0], [0, 1, 4, 0]], [[2, 0, 0, 0], [0, 1, 0, 3]], [[2, 3, 0, 0]], [[2, 2, 0, 0]]].each do |components|
      assert_raises(Alhena::InvalidFont, components.inspect) { place.call(*components) }
    end
    assert_raises(Alhena::InvalidFont) { small_font([square, composite([2, 0, 0, 0])[0, 14]]).outline(1) }
  end

  def test_composites_take_their_origin_from_a_component_that_shares_its_metrics
    square = simple_glyph([SQUARE.map { |x, y| [x + 20, y] }])
    parts = [composite([2, 0, 3, 0]), composite([2 | 0x200, 0, 3, 0])]
    face = small_font([square, *parts], metrics: [[500, 50], [600, 7], [600, 7]])
    assert_equal [50, 30, 53], 3.times.map { |glyph| face.outline(glyph).bounds.first }
  end

  def test_composites_nest_six_deep
    chain = ->(count) { small_font([simple_glyph([SQUARE]), *Array.new(count) { |index| composite([2, index, 1, 0]) }]) }
    assert_equal 5, chain.call(5).outline(5).bounds.first
    assert_raises(Alhena::InvalidFont) { chain.call(6).outline(6) }
    wide = simple_glyph([Array.new(8_192) { |index| [index % 100, index / 100] }])
    many = ->(count, last) { small_font([wide, simple_glyph([last]), composite(*[[2, 0, 0, 0]] * count, [2, 1, 0, 0])]) }
    assert_equal 65_536, many.call(7, Array.new(8_192) { |index| [index % 9, index] }).send(:truetype_glyph, 2, [])[1].length
    assert_raises(Alhena::InvalidFont) { many.call(8, [[0, 0]]).outline(2) }
  end

  def test_subsets_keep_composites_of_every_shape
    square, bar = simple_glyph([SQUARE], instructions: "\1"), simple_glyph([[[0, 0], [30, 0], [30, 11]]])
    parts = [[2, 3, 1, 2], [3, 4, 300, 2], [2 | 8, 3, 1, 2, 0.5], [2 | 64, 4, 1, 2, 0.5, 1], [2 | 128 | 256, 3, 1, 2, 0.5, 1, 0, 1]]
    cmap = [0, 1, 3, 10, 12, 12, 0, 40, 0, 2, 65, 70, 0, 0x1f600, 0x1f601, 5].pack("n4Nn2N9")
    [true, false].each do |long|
      glyphs = ["", "", composite([2, 5, 0, 0]), square, bar, composite(*parts, tail: "\0\2\1\2"), square].map { |bytes| bytes.bytesize.odd? ? "#{bytes}\0" : bytes }
      face = small_font(glyphs, metrics: glyphs.each_index.map { |index| [500 + index, index] }, long: long, cmap: cmap)
      result = Alhena::Font.new(Alhena::Subset.build(face, [2, 6]))
      kept = [0, 2, 3, 4, 5, 6]
      assert_equal kept.map { |glyph| [shape(face, glyph), face.advance(glyph), face.bearing(glyph)] }, 6.times.map { |glyph| [shape(result, glyph), result.advance(glyph), result.bearing(glyph)] }
      assert_equal({67 => 1, 68 => 2, 69 => 3, 70 => 4, 0x1f600 => 4, 0x1f601 => 5}, result.cmap)
      result.tables.each { |tag, (offset, size)| assert_equal 0, offset % 4, [tag, size].inspect }
      assert_equal [0, 0], [face, result].map { |source| source.table("glyf").size.odd? ? 1 : 0 }
    end
    assert_raises(Alhena::InvalidFont) { Alhena::Subset.build(small_font([square, composite([2, 0, 0, 0])[0, 13]], cmap: cmap), [1]) }
    [[nil], "A"].each { |list| assert_raises(ArgumentError) { Alhena::Subset.build(small_font([square], cmap: cmap), list) } }
  end
end
