# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/cff"

class CFFTest < Minitest::Test
  include CFFFixture

  START = [0, 0, :rmoveto].freeze

  def machine(local = [], global = [], **options)
    Alhena::CFF::Charstring.new(local, global, default: 500, nominal: 100, **options)
  end

  def run_charstring(*items, **options) = machine(**options).outline(charstring(*items))

  # The coordinates after a start at 0, 0 of lines with two numbers and curves with six.
  def relative(*segments)
    x = y = 0.0
    [0.0, 0.0] + segments.flat_map { |values| values.each_slice(2).flat_map { |dx, dy| [x += dx, y += dy] } }
  end

  def test_arithmetic_operators
    {
      [2, 3, :and] => [1], [0, 3, :and] => [0], [2, 0, :and] => [0], [0, 3, :or] => [1], [2, 0, :or] => [1], [0, 0, :or] => [0],
      [0, :not] => [1], [5, :not] => [0], [-5, :abs] => [5], [5, :abs] => [5], [7, 3, :sub] => [4], [7, 2, :div] => [3.5],
      [5, :neg] => [-5], [4, 4, :eq] => [1], [4, 5, :eq] => [0], [6, 7, :drop] => [6], [6, 7, :mul] => [42], [16, :sqrt] => [4],
      [3, :dup] => [3, 3], [1, 2, :exch] => [2, 1], [10, 20, 1, 2, :ifelse] => [10], [10, 20, 2, 2, :ifelse] => [10],
      [10, 20, 3, 2, :ifelse] => [20], [9, 0, :put, 8, 31, :put, 0, :get, 31, :get, 7, :get] => [9, 8, 0],
      [11, 12, 13, 0, :index] => [11, 12, 13, 13], [11, 12, 13, 2, :index] => [11, 12, 13, 11],
      [11, 12, 13, -4, :index] => [11, 12, 13, 13], [11, 12, 13, 9, :index] => [11, 12, 13, 11],
      [1, 2, 3, 4, 3, 1, :roll] => [1, 4, 2, 3], [1, 2, 3, 4, 4, -1, :roll] => [2, 3, 4, 1], [1, 2, 0, 5, :roll] => [1, 2],
      [-32_768, 32_767, 1131, -1131, 108, -108, 1.25, -1.5] => [-32_768, 32_767, 1131, -1131, 108, -108, 1.25, -1.5]
    }.each do |items, expected|
      path = run_charstring(*START, *items, *([0] if expected.length.odd?), :rlineto, :endchar)
      expected += [0] if expected.length.odd?
      assert_equal relative(*expected.each_slice(2)), path.coordinates, items.inspect
    end
    first, second = 2.times.map { run_charstring(*START, :random, :random, :rlineto, :endchar).coordinates }
    assert_equal first, second
    refute_equal first[2], first[3]
    first.drop(2).each { |value| assert value.positive? && value <= 1, value }
  end

  def test_path_operators
    {
      [1, 2, 3, 4, :rlineto] => [[1, 2], [3, 4]], [1, 2, 3, :hlineto] => [[1, 0], [0, 2], [3, 0]], [1, 2, :vlineto] => [[0, 1], [2, 0]],
      [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, :rrcurveto] => [[1, 2, 3, 4, 5, 6], [7, 8, 9, 10, 11, 12]],
      [*1..14, :rcurveline] => [[1, 2, 3, 4, 5, 6], [7, 8, 9, 10, 11, 12], [13, 14]],
      [*1..10, :rlinecurve] => [[1, 2], [3, 4], [5, 6, 7, 8, 9, 10]],
      [*1..8, :vvcurveto] => [[0, 1, 2, 3, 0, 4], [0, 5, 6, 7, 0, 8]], [*1..9, :vvcurveto] => [[1, 2, 3, 4, 0, 5], [0, 6, 7, 8, 0, 9]],
      [*1..8, :hhcurveto] => [[1, 0, 2, 3, 4, 0], [5, 0, 6, 7, 8, 0]], [*1..9, :hhcurveto] => [[2, 1, 3, 4, 5, 0], [6, 0, 7, 8, 9, 0]],
      [*1..4, :vhcurveto] => [[0, 1, 2, 3, 4, 0]], [*1..9, :vhcurveto] => [[0, 1, 2, 3, 4, 0], [5, 0, 6, 7, 9, 8]],
      [*1..13, :vhcurveto] => [[0, 1, 2, 3, 4, 0], [5, 0, 6, 7, 0, 8], [0, 9, 10, 11, 12, 13]],
      [*1..4, :hvcurveto] => [[1, 0, 2, 3, 0, 4]], [*1..9, :hvcurveto] => [[1, 0, 2, 3, 0, 4], [0, 5, 6, 7, 8, 9]],
      [*1..7, :hflex] => [[1, 0, 2, 3, 4, 0], [5, 0, 6, -3, 7, 0]], [*1..13, :flex] => [[*1..6], [*7..12]],
      [*1..9, :hflex1] => [[1, 2, 3, 4, 5, 0], [6, 0, 7, 8, 9, -14]],
      [*1..11, :flex1] => [[*1..6], [7, 8, 9, 10, -25, 11]], [10, 1, 10, 1, 10, 1, 10, 1, 10, 1, 7, :flex1] => [[10, 1, 10, 1, 10, 1], [10, 1, 10, 1, 7, -5]],
      [1, 0, 1, 0, 1, 0, 1, 0, 0, 4, 7, :flex1] => [[1, 0, 1, 0, 1, 0], [1, 0, 0, 4, -4, 7]]
    }.each do |items, segments|
      path = run_charstring(*START, *items, 1, 2, :rlineto, :endchar)
      assert_equal relative(*segments, [1, 2]), path.coordinates, items.inspect
      assert_equal [:move_to, *segments.map { |values| values.length == 2 ? :line_to : :cubic_to }, :line_to, :close], path.commands, items.inspect
    end
    path = run_charstring(5, :hmoveto, 1, 1, :rlineto, 7, :vmoveto, :dotsection, 2, 2, :rlineto, 1, 1, :rmoveto, :endchar)
    assert_equal [[:move_to, 5.0, 0.0], [:line_to, 6.0, 1.0], :close, [:move_to, 6.0, 8.0], [:line_to, 8.0, 10.0], :close, [:move_to, 9.0, 11.0], :close], path.each.to_a
  end

  def test_widths_come_before_the_first_operands
    widths = {
      [:endchar] => 500, [7, :endchar] => 107, [7, 1, 2, :hstem, :endchar] => 107, [1, 2, :hstem, 5, :hmoveto, :endchar] => 500,
      [7, 1, 2, :rmoveto, :endchar] => 107, [7, 1, :hmoveto, :endchar] => 107, [7, 1, :vmoveto, :endchar] => 107, [1, :vmoveto, :endchar] => 500,
      [1, 2, :rmoveto, :endchar] => 500, [7, :hintmask, :endchar] => 107, [:cntrmask, :endchar] => 500, [7, 1, 2, :vstemhm, :hintmask, "\0", :endchar] => 107,
      [7, 1, 2, 65, 66, :endchar] => 107, [1, 2, 65, 66, :endchar] => 500
    }
    widths.each do |items, expected|
      reader = machine
      reader.outline(charstring(*items))
      assert_equal expected, reader.width, items.inspect
      assert_equal [items.include?(66) ? [1, 2, 65, 66] : nil], [reader.accent], items.inspect
    end
  end

  def test_hint_masks_have_a_bit_for_every_stem
    {8 => 1, 9 => 2, 16 => 2, 17 => 3, 96 => 12}.each do |stems, bytes|
      [%i[hstemhm hintmask], %i[vstem cntrmask]].each do |stem, mask|
        groups = Array.new(stems).each_slice(20).flat_map { |group| [*[1] * (group.length * 2), stem] }
        path = run_charstring(*groups, mask, "\x0e" * bytes, *START, 3, 4, :rlineto, mask, "\x0e" * bytes, :endchar)
        assert_equal [0.0, 0.0, 3.0, 4.0], path.coordinates, stems
        assert_raises(Alhena::InvalidFont) { run_charstring(*groups, mask, "\x0e" * (bytes - 1)) }
      end
    end
    # The operands of a mask are further vertical stems.
    assert_equal [0.0, 0.0], run_charstring(*[1] * 14, :hstemhm, 1, 2, 3, 4, :hintmask, "\x0e\x0e", *START, :endchar).coordinates
  end

  def test_subroutine_numbers_are_biased_by_their_count
    return_line = ->(value) { charstring(value, 1, :rlineto, :return) }
    {1 => 107, 1239 => 107, 1240 => 1131, 33_899 => 1131, 33_900 => 32_768}.each do |count, bias|
      subrs = Array.new(count, return_line.call(1))
      subrs[0], subrs[-1] = return_line.call(2), return_line.call(3)
      {0 => count == 1 ? 3.0 : 2.0, count - 1 => 3.0}.each do |index, expected|
        {callsubr: [subrs, []], callgsubr: [[], subrs]}.each do |operator, (local, global)|
          reader = machine(local, global)
          path = reader.outline(charstring(*START, index - bias, operator, 1, 1, :rlineto, :endchar))
          assert_equal [0.0, 0.0, expected, 1.0, expected + 1, 2.0], path.coordinates, [count, index, operator].inspect
          assert_equal [operator == :callsubr ? index : ~index], reader.calls.keys
        end
      end
      [-bias - 1, count - bias].each { |index| assert_raises(Alhena::InvalidFont) { machine(subrs).outline(charstring(*START, index, :callsubr, :endchar)) } if index >= -32_768 }
    end
    nested = Array.new(11) { |index| charstring(*(index < 10 ? [index + 1 - 107, :callsubr] : [4, 4, :rlineto]), :return) }
    assert_equal [0.0, 0.0, 4.0, 4.0], machine(nested.drop(1).each_with_index.map { |bytes, index| index < 9 ? charstring(index + 1 - 107, :callsubr, :return) : bytes }).outline(charstring(*START, -107, :callsubr, :endchar)).coordinates
    assert_raises(Alhena::InvalidFont) { machine(nested).outline(charstring(*START, -107, :callsubr, :endchar)) }
    assert_equal [0.0, 0.0], machine([charstring(:endchar)]).outline(charstring(*START, -107, :callsubr, 1, 1, :rlineto)).coordinates
  end

  def test_malformed_charstrings_are_rejected
    [
      [], [*START], [1, 1, :rlineto, :endchar], [*1..6, :rrcurveto, :endchar], [*START, :rlineto, :endchar], [*START, 1, :rlineto, :endchar], [*START, :hlineto, :endchar],
      [*START, *1..5, :rrcurveto, :endchar], [*START, 1, 2, :rcurveline, :endchar], [*START, *1..9, :rcurveline, :endchar], [*START, *1..6, :rlinecurve, :endchar],
      [*START, *1..9, :rlinecurve, :endchar], [*START, *1..6, :vvcurveto, :endchar], [*START, 1, :hhcurveto, :endchar], [*START, *1..3, :vhcurveto, :endchar],
      [*START, *1..6, :hvcurveto, :endchar], [*START, 1, :endchar], [*START, *1..5, :endchar], [*START, 1, 2, 3, :rmoveto, :endchar], [*START, :hmoveto, :endchar],
      [*START, 1, :hstem, :endchar], [*START, *1..6, :hflex, :endchar], [*START, *1..12, :flex, :endchar], [*START, *1..8, :hflex1, :endchar], [*START, *1..10, :flex1, :endchar],
      [*START, :return], [*START, 1, :vsindex, :endchar], [*START, 1, 0, 1, :blend, :endchar], ["\x02"], ["\x0c\x01"], ["\x0c"], [-1, :sqrt], [1, 32, :put], [1, -1, :put], [32, :get], [0.5, :get],
      [1, 2, 0.5, :index], [0, :index], [1, 2, 3, 1, :roll], [1, 2, -1, 1, :roll], [1, 2, 0.5, 1, :roll], [1, 2, 1, 0.5, :roll], [0.5, :callsubr], [:neg], [1, :exch], [*[32_767.0, :dup, :mul] * 5, :dup, :mul],
      [*Array.new(5) { [*[1] * 40, :hstem] }.flatten, :endchar], [*[1] * 49]
    ].each { |items| assert_raises(Alhena::InvalidFont, items.inspect) { run_charstring(*items) } }
    assert_raises(Alhena::InvalidFont) { run_charstring(*START, *[1, :drop] * 50_000, :endchar) }
    assert run_charstring(*START, *[1, :drop] * 49_990, :endchar)
  end

  def line(dx, dy) = charstring(*START, dx, dy, :rlineto, :endchar)

  def coordinates(data, glyph, **options) = Alhena::CFF.new(data, **options).outline(glyph).coordinates

  def test_index_offsets_of_every_width
    glyphs = [charstring(:endchar), line(1, 2), line(3, 4)]
    (1..4).each { |width| assert_equal [0.0, 0.0, 3.0, 4.0], coordinates(cff(glyphs, width: width), 2), width }
    [cff_index(glyphs, width: 5), "\0\1\1\2\2x", "\0\2\1\1\3\2xx", "\0\2\1\1\2\9x", "\0\1\1\1"].each do |broken|
      data = cff([""])
      at = data.data.bytesize - 7
      malformed = Alhena::Binary.new(data.data.byteslice(0, at) + broken.b)
      assert_raises(Alhena::InvalidFont, broken.inspect) { Alhena::CFF.new(malformed) }
    end
    source = Alhena::CFF.new(cff(glyphs))
    [-1, 3].each { |glyph| assert_raises(Alhena::InvalidFont) { source.outline(glyph) } }
  end

  def test_font_dictionaries_are_selected_by_glyph
    fonts = [1, 2, 3].map { |value| [{}, [charstring(value, value, :rlineto, :return)]] }
    glyphs = Array.new(6, charstring(*START, -107, :callsubr, :endchar))
    selected = [0, 2, 2, 1, 1, 0]
    ranges = [[0, 0], [1, 2], [3, 1], [5, 0]]
    {
      0 => [0, *selected].pack("C*"), 3 => [3, 4].pack("Cn") + ranges.map { |range| range.pack("nC") }.join + [6].pack("n"),
      4 => [4, 4].pack("CN") + ranges.map { |range| range.pack("Nn") }.join + [6].pack("N")
    }.each do |format, select|
      [cff(glyphs, fonts: fonts, select: select), cff2(glyphs.map { |bytes| bytes.chop }, fonts: fonts, select: select)].each do |data|
        source = Alhena::CFF.new(data)
        selected.each_with_index { |font, glyph| assert_equal [0.0, 0.0, font + 1.0, font + 1.0], source.outline(glyph).coordinates, [format, glyph].inspect }
      end
    end
    error = ->(select) { Alhena::CFF.new(cff(glyphs, fonts: fonts, select: select)).outline(5) }
    [[3, 1, 0, 0, 5].pack("CnnCn"), [3, 1, 0, 9, 6].pack("CnnCn"), [4, 1, 0, 0, 5].pack("CNNnN"), [0, 0, 0, 0, 0, 0, 3].pack("C*")].each do |select|
      assert_raises(Alhena::InvalidFont, select.inspect) { error.call(select) }
    end
    assert_raises(Alhena::UnsupportedFont) { error.call("\1") }
    assert Alhena::CFF.new(cff(glyphs, fonts: fonts, select: "\0" * 7)).cid_keyed?
    refute Alhena::CFF.new(cff(glyphs, fonts: fonts.take(1))).cid_keyed?
    refute Alhena::CFF.new(cff2(glyphs, fonts: fonts)).cid_keyed?
  end

  def test_font_matrices_and_real_numbers
    glyphs = [charstring(:endchar), line(100, 200)]
    matrix = ->(scale) { [scale, "0", "0", scale, "0", "0"] }
    {".001" => 100, "0.002" => 200, "1E-3" => 100, "1.5e-3" => 150, "2.E-3" => 200, "0.0010" => 100}.each do |scale, expected|
      assert_equal [0.0, 0.0, expected, expected * 2], coordinates(cff(glyphs, top: {1207 => matrix.call(scale)}), 1).map { |value| value.round(6) }, scale
    end
    top = cff(glyphs, top: {1207 => ["0.001", "0", "0.0005", "0.001", "-0.01", ".02"]})
    assert_equal [-20, 40, 380, 440], coordinates(top, 1, units_per_em: 2000).map { |value| value.round(6) }
    fonts = [[{}, [], [2, 0, 0, 3, 10, 0]]]
    nested = cff(glyphs, fonts: fonts, select: "\0" * 3, top: {1207 => matrix.call("0.001")})
    assert_equal [10, 0, 210, 600], coordinates(nested, 1).map { |value| value.round(6) }
    alone = cff(glyphs, fonts: [[{}, [], matrix.call("0.004")]], select: "\0" * 3)
    assert_equal [0, 0, 400, 800], coordinates(alone, 1).map { |value| value.round(6) }
    [[1, 0, 0, 1, 0], ["1.2.3", 0, 0, 1, 0, 0], ["1" * 70, 0, 0, 1, 0, 0]].each { |values| assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(cff(glyphs, top: {1207 => values})) } }
    assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(cff(glyphs, fonts: [[{}, [], [1, 0]]], select: "\0" * 3)) }
  end

  def test_malformed_dictionaries_are_rejected
    glyphs = [charstring(:endchar)]
    data = cff(glyphs).data
    replace = ->(at, bytes) { Alhena::Binary.new(data.dup.tap { |copy| copy[at, bytes.bytesize] = bytes.b }) }
    assert_raises(Alhena::UnsupportedFont) { Alhena::CFF.new(replace.call(0, "\3")) }
    assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(replace.call(2, "\3")) }
    assert_raises(Alhena::UnsupportedFont) { Alhena::CFF.new(cff(glyphs, top: {1206 => [1]})) }
    assert Alhena::CFF.new(cff(glyphs, top: {1206 => [2], 5 => [*1..48]}))
    assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(cff(glyphs, top: {5 => [*1..49]})) }
    assert_empty Alhena::CFF.new(cff(glyphs, top: {6 => [], 1206 => [], 1207 => []})).outline(0)
    plain = "\x01\x00\x04\x04".b + cff_index(["Test"])
    rest = cff_index([]) * 2
    ["", cff_dict(17 => []), cff_dict(17 => ["1.5"]), cff_dict(17 => [4]) + cff_integer(5), "\x1e\xdf\x11", "\x16", "\xff\0", cff_dict(17 => [60], 18 => [5])].each do |top|
      bytes = plain + cff_index([top.b]) + rest
      assert_raises(Alhena::InvalidFont, top.inspect) { Alhena::CFF.new(Alhena::Binary.new(bytes.ljust(60, "\0") + "\0\0")) }
    end
    assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(Alhena::Binary.new(plain + cff_index([]) + rest)) }
    [{1236 => []}, {17 => []}].each { |top| assert_raises(Alhena::InvalidFont, top.inspect) { Alhena::CFF.new(cff2(glyphs, top: top)) } }
  end

  # One axis with regions that peak at 1 and at 0.5.
  def store
    regions = [1, 2, 0, 16_384, 16_384, 0, 8_192, 16_384].pack("n*")
    items = [[0, 0, 2, 0, 1].pack("n5"), [0, 0, 1, 1].pack("n4")]
    offsets = [16 + regions.bytesize, 16 + regions.bytesize + 10]
    [1, 16, 2, *offsets].pack("nNnN2") + regions + items.join
  end

  def test_variable_charstrings_blend_their_operands
    glyph = charstring(0, 0, :rmoveto, 100, 200, 10, 20, 30, 40, 2, :blend, :rlineto)
    second = charstring(1, :vsindex, 0, 0, :rmoveto, 100, 7, 1, :blend, 5, :rlineto)
    {0 => [100, 200, 100], 0.25 => [112.5, 227.5, 103.5], 0.5 => [125, 255, 107], 0.75 => [117.5, 242.5, 103.5], 1 => [110, 230, 100]}.each do |axis, (x, y, other)|
      source = Alhena::CFF.new(cff2([glyph, second], store: store), coordinates: [axis])
      assert_equal [0.0, 0.0, x, y], source.outline(0).coordinates, axis
      assert_equal [0.0, 0.0, other, 5.0], source.outline(1).coordinates, axis
      assert_equal %i[move_to line_to close], source.outline(0).commands
      private_index = Alhena::CFF.new(cff2([second.byteslice(2..)], fonts: [[[[22, [1]], [23, [5, 6, 1]], [6, [7]]], []]], store: store), coordinates: [axis])
      assert_equal [0.0, 0.0, other, 5.0], private_index.outline(0).coordinates, axis
    end
    [[1, 2, 3, 0], [1, 2, 3, -1], [1, 2, 3, 0.5], [2, 3, 1], []].each do |values|
      assert_raises(Alhena::InvalidFont, values.inspect) { Alhena::CFF.new(cff2([charstring(*START, *values, :blend)], store: store), coordinates: [0.5]).outline(0) }
    end
    [[2, :vsindex, 1, 2, 3, 1, :blend], [-1, :vsindex], [0.5, :vsindex]].each do |items|
      assert_raises(Alhena::InvalidFont, items.inspect) { Alhena::CFF.new(cff2([charstring(*START, *items)], store: store), coordinates: [0.5]).outline(0) }
    end
    assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(cff2([charstring(*START, 1, 2, 1, :blend)])).outline(0) }
    assert Alhena::CFF.new(cff2([charstring(*START, *[1] * 512, :rlineto)])).outline(0)
    assert_empty Alhena::CFF.new(cff2([""])).outline(0)
  end

  def test_charsets_name_the_parts_of_accented_characters
    # "e" is string 70 and the acute accent string 125 of the standard ones; their codes are 101 and 194.
    glyphs = [charstring(:endchar), line(1, 1), line(2, 2), charstring(10, 20, 101, 194, :endchar), line(9, 9)]
    composed = [0.0, 0.0, 1.0, 1.0, 10.0, 20.0, 12.0, 22.0]
    {0 => [0, 70, 125, 300, 301].pack("Cn4"), 1 => [1, 70, 0, 125, 0, 300, 1].pack("CnCnCnC"), 2 => [2, 70, 0, 125, 0, 300, 1].pack("Cn*")}.each do |format, charset|
      source = Alhena::CFF.new(cff(glyphs, charset: charset))
      assert_equal composed, source.outline(3).coordinates, format
      subset = Alhena::CFF.new(Alhena::Binary.new(source.subset([0, 2, 3])))
      assert_equal [[0.0, 0.0, 2.0, 2.0], composed], [1, 2].map { |glyph| subset.outline(glyph).coordinates }
    end
    ["\3", [1, 1, 200].pack("CnC"), [2, 1, 5].pack("Cn2"), "\0"].each { |charset| assert_raises(Alhena::Error, charset.inspect) { Alhena::CFF.new(cff(glyphs, charset: charset)).outline(3) } }
    [1, 2].each { |charset| assert_raises(Alhena::UnsupportedFont) { Alhena::CFF.new(cff(glyphs, top: {15 => [charset]})).outline(3) } }
    # Without a charset, glyph numbers are string numbers.
    standard = Array.new(126, charstring(:endchar))
    standard[70], standard[125] = glyphs[1], glyphs[2]
    assert_equal composed, coordinates(cff([*standard, glyphs[3]]), 126)
    standard[125] = glyphs[3]
    assert_raises(Alhena::InvalidFont) { coordinates(cff([*standard, glyphs[3]]), 126) }
  end

  def test_subsets_keep_widths_outlines_and_used_subroutines
    subrs = [line(1, 1), line(2, 2), charstring(-105, :callgsubr)].map(&:b)
    globals = [charstring(9, 9, :rlineto, :return), charstring(8, 8, :rlineto, :return), charstring(3, 3, :rlineto, :return)]
    glyphs = [charstring(:endchar), charstring(-106, :callsubr), charstring(*START, -105, :callsubr, :endchar), line(5, 5), line(6, 6)]
    names = [34, 391, 392, 393]
    data = cff(glyphs, fonts: [[{20 => [500], 21 => [600]}, subrs]], global: globals, charset: [0, *names].pack("Cn*"), strings: %w[first second third], top: {0 => [391], 16 => [0]})
    source = Alhena::CFF.new(data)
    subset = Alhena::CFF.new(Alhena::Binary.new(source.subset([0, 2, 4, 2])))
    assert_equal [0, 2, 4].map { |glyph| source.outline(glyph).coordinates }, 3.times.map { |glyph| subset.outline(glyph).coordinates }
    assert_raises(Alhena::InvalidFont) { subset.outline(3) }
    built = source.subset_cid([0, 2, 1, 2])
    cid = Alhena::CFF.new(Alhena::Binary.new(built))
    assert cid.cid_keyed?
    assert_equal [0, 2, 1, 2].map { |glyph| source.outline(glyph).coordinates }, 4.times.map { |glyph| cid.outline(glyph).coordinates }
    assert_includes built, "first" # The version, which the top DICT names.
    %w[second third].each { |name| refute_includes built, name }
    [source.subset([0, 2]), built].each do |bytes|
      assert_includes bytes, globals[2]
      refute_includes bytes, globals[1]
    end
    refute_includes source.subset([0, 2]), subrs[0]
    [nil, [], [1], [0, 5], [0, -1], [0, "1"]].each do |list|
      assert_raises(ArgumentError, list.inspect) { source.subset(list) }
      assert_raises(ArgumentError, list.inspect) { source.subset_cid(list) }
    end
    assert_raises(ArgumentError) { source.subset_cid([0] * 65_537) }
  end

  def test_subsets_of_unusual_fonts
    glyphs = [charstring(:endchar), line(1, 1)]
    charset = [0, 34].pack("Cn")
    [cff(glyphs), cff(glyphs, top: {15 => [2]}), cff(glyphs, charset: charset, top: {16 => [50]}), cff(glyphs, select: "\0" * 3, charset: charset)].each do |data|
      assert_raises(Alhena::UnsupportedFont) { Alhena::CFF.new(data).subset([0, 1]) }
    end
    assert_raises(Alhena::InvalidFont) { Alhena::CFF.new(cff(glyphs, charset: [0, 391].pack("Cn"))).subset([0, 1]) }
    assert_equal [0.0, 0.0, 1.0, 1.0], coordinates(Alhena::Binary.new(Alhena::CFF.new(cff(glyphs, charset: [0, 390].pack("Cn"), top: {16 => [1]})).subset([0, 1])), 1)
    variable = Alhena::CFF.new(cff2(glyphs.map(&:chop)))
    assert_raises(Alhena::UnsupportedFont) { variable.subset([0]) }
    assert_raises(Alhena::UnsupportedFont) { variable.subset_cid([0]) }

    # A broken charstring keeps every subroutine and fails later as it did before.
    broken = Alhena::CFF.new(cff([glyphs[0], charstring(*START, 1, :rlineto)], fonts: [[{}, [line(7, 7)]]], charset: charset, global: [line(8, 8)]))
    [broken.subset([0, 1]), broken.subset_cid([0, 1])].each do |bytes|
      [line(7, 7), line(8, 8)].each { |subr| assert_includes bytes, subr }
      assert_raises(Alhena::InvalidFont) { coordinates(Alhena::Binary.new(bytes), 1) }
    end

    fonts = [1, 2, 3].map { |value| [{20 => [value]}, [charstring(value, value, :rlineto, :return)], [value, 0, 0, value, 0, 0]] }
    cid = Alhena::CFF.new(cff([glyphs[0], *[charstring(*START, -107, :callsubr, :endchar)] * 3], fonts: fonts, select: [0, 0, 2, 1, 2].pack("C*"), top: {1207 => ["0.001", 0, 0, "0.001", 0, 0]}))
    result = Alhena::CFF.new(Alhena::Binary.new(cid.subset_cid([0, 3, 1])))
    assert_equal [3, 1].map { |glyph| cid.outline(glyph).coordinates }, [1, 2].map { |glyph| result.outline(glyph).coordinates }
    outside = Alhena::CFF.new(cff(glyphs, fonts: fonts, select: [0, 0, 9].pack("C*")))
    assert_raises(Alhena::InvalidFont) { outside.subset_cid([0, 1]) }

    [300, 70_000].each do |size|
      long = charstring(*START, *Array.new(size / 41) { [*[1] * 40, :rlineto] }.flatten, :endchar)
      large = Alhena::CFF.new(cff([glyphs[0], long, line(4, 4)], charset: [0, 34, 35].pack("Cn2"), width: 3))
      [large.subset([0, 1, 2]), large.subset_cid([0, 1, 2])].each do |bytes|
        assert_equal [0.0, 0.0, 4.0, 4.0], coordinates(Alhena::Binary.new(bytes), 2)
      end
    end
  end
end
