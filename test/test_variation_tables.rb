# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/sfnt"

# Compares variation tables with a plain model of what they say.
class VariationTableTest < Minitest::Test
  include SfntFixture

  def fixed(*values) = values.map { |value| (value * 65_536).round }.pack("l>*")
  def shorts(*values) = values.flatten.map { |value| (value * 16_384).round }.pack("s>*")

  # axes hold [minimum, default, maximum].
  def fvar(axes, stride: 20)
    [1, 0, 16, 2, axes.length, stride, 0, 0].pack("n8") + axes.map { |tag, (range, flags)| tag + fixed(*range) + [flags || 0, 256].pack("n2") + "\0" * (stride - 20) }.join
  end

  # One tent: the share of a region at a place, as the specification defines it.
  def share(region, place)
    region.zip(place).map do |(start, peak, finish), value|
      next 1.0 if peak.zero? || value == peak
      next 0.0 if value <= start || value >= finish
      value < peak ? (value - start) / (peak - start) : (finish - value) / (finish - peak)
    end.reduce(1.0, :*)
  end

  def region(random, axes)
    Array.new(axes) do
      side = [-1, 1].sample(random: random)
      start, peak, finish = Array.new(3) { random.rand(0..8) / 8.0 }.sort.map { |value| value * side }.then { |values| side == 1 ? values : values.reverse }
      random.rand(5).zero? ? [-1.0, 0.0, 1.0] : [start, peak, finish]
    end
  end

  # items are [region numbers, rows of deltas, count of wide columns, whether columns are 32 or 16 bits wide].
  def variation_store(axes, regions, items)
    region_list = [axes, regions.length].pack("n2") + shorts(regions)
    parts = items.map do |numbers, rows, wide, long|
      kinds = long ? %w[l> s>] : %w[s> c]
      [rows.length, wide | (long ? 0x8000 : 0), numbers.length, *numbers].pack("n*") + rows.map { |row| row.take(wide).pack("#{kinds[0]}*") + row.drop(wide).pack("#{kinds[1]}*") }.join
    end
    start = 8 + items.length * 4
    offsets = parts.each_with_object([start + region_list.bytesize]) { |bytes, all| all << all.last + bytes.bytesize }
    [1, start, items.length, *offsets[0...-1]].pack("nNnN*") + region_list + parts.join
  end

  def test_item_variation_stores
    random = Random.new(8)
    30.times do |round|
      axes = random.rand(1..3)
      regions = Array.new(random.rand(1..4)) { region(random, axes) }
      items = Array.new(random.rand(1..3)) do
        numbers = Array.new(random.rand(0..4)) { random.rand(regions.length) }
        wide, long = random.rand(0..numbers.length), random.rand(2).zero?
        rows = Array.new(random.rand(1..4)) { Array.new(numbers.length) { |column| limit = column < wide ? (long ? 100_000 : 30_000) : (long ? 30_000 : 127); random.rand(-limit..limit) } }
        [numbers, rows, wide, long]
      end
      data = Alhena::Binary.new("pad!".b + variation_store(axes, regions, items))
      10.times do
        place = Array.new(axes) { random.rand(-8..8) / 8.0 }
        store = Alhena::VariationStore.new(data, 4, place)
        items.each_with_index do |(numbers, rows, *), outer|
          shares = numbers.map { |number| share(regions[number], place) }
          assert_equal shares, store.region_scalars(outer)
          rows.each_with_index { |row, inner| assert_in_delta row.zip(shares).sum { |value, scalar| value * scalar }, store.delta(outer, inner), 1e-6, round.to_s }
          [-1, rows.length].each { |inner| assert_raises(Alhena::InvalidFont) { store.delta(outer, inner) } }
        end
        assert_equal 0, store.delta(0xffff, 0xffff)
        assert_raises(Alhena::InvalidFont) { store.delta(items.length, 0) }
        assert_raises(Alhena::InvalidFont) { store.region_scalars(items.length) }
      end
      assert_raises(Alhena::InvalidFont) { Alhena::VariationStore.new(data, 4, [0.0] * (axes + 1)) }
    end
    # Regions that are out of order, or that go over zero, have no effect.
    [[0.5, 0.25, 1.0], [0.0, 0.5, 0.25], [-0.5, 0.5, 1.0]].each do |odd|
      data = Alhena::Binary.new(variation_store(1, [[odd]], [[[0], [[10]], 1, false]]))
      [-1.0, 0.0, 0.3, 1.0].each { |place| assert_equal 10, Alhena::VariationStore.new(data, 0, [place]).delta(0, 0), [odd, place].inspect }
    end
    broken = [[[[1], [[10]], 1, false]], [[[0], [[10]], 1, false]]].map { |items| variation_store(1, [[[0.0, 1.0, 1.0]]], items) }
    assert_raises(Alhena::InvalidFont) { Alhena::VariationStore.new(Alhena::Binary.new(broken[0]), 0, [1.0]).delta(0, 0) }
    assert_raises(Alhena::InvalidFont) { Alhena::VariationStore.new(Alhena::Binary.new(broken[1].dup.tap { |bytes| bytes[-7, 2] = "\0\2" }), 0, [1.0]).delta(0, 0) }
    assert_raises(Alhena::InvalidFont) { Alhena::VariationStore.new(Alhena::Binary.new("\0\2" + broken[1][2..]), 0, [1.0]) }
  end

  def test_index_maps_of_every_width
    entries = [[0, 5], [1, 0], [3, 2], [0, 7]]
    [[3, 1], [4, 1], [8, 2], [13, 2], [16, 3], [16, 4]].each do |bits, width|
      [0, 1].each do |format|
        packed = entries.map { |outer, inner| [outer << bits | inner].pack("N")[-width, width] }.join
        data = Alhena::Binary.new("xyz".b + [format, (width - 1) << 4 | bits - 1].pack("C2") + [entries.length].pack(format.zero? ? "n" : "N") + packed)
        assert_equal [*entries, entries.last, entries.last], [0, 1, 2, 3, 4, 900].map { |glyph| Alhena::VariationStore.index(data, 3, glyph) }, [bits, width, format].inspect
      end
    end
    assert_equal [0, 9], Alhena::VariationStore.index(Alhena::Binary.new(""), 0, 9)
    assert_equal [0xffff, 0xffff], Alhena::VariationStore.index(Alhena::Binary.new("x\0\0\0\0"), 1, 9)
    assert_raises(Alhena::InvalidFont) { Alhena::VariationStore.index(Alhena::Binary.new("x\2\0\0\1\0"), 1, 0) }
  end

  AXES = {"wght" => [[100, 400, 900], 0], "wdth" => [[50, 100, 100], 1], "XY  " => [[-1, 0, 1], 2]}.freeze

  def test_axes_and_normalized_coordinates
    name = [0, 1, 18, 3, 1, 0x409, 256, 4, 0].pack("n9") + [65, 66].pack("n2")
    [20, 24].each do |stride|
      face = small_font([""], fvar: fvar(AXES, stride: stride), name: name)
      assert_equal AXES.map { |tag, ((minimum, default, maximum), flags)| [tag, {min: minimum, default: default, max: maximum, hidden: flags == 1, name: "AB"}] }.to_h, face.axes
    end
    maps = [[[-1, -1], [0, 0], [1, 1]], [], [[-1, -1], [-0.5, -0.25], [0, 0], [0.5, 0.75], [1, 1]]]
    avar = [1, 0, 0, 3].pack("n4") + maps.map { |map| [map.length].pack("n") + shorts(map) }.join
    face = small_font([""], fvar: fvar(AXES), name: name)
    bent = small_font([""], fvar: fvar(AXES), name: name, avar: avar)
    {
      {} => [[0, 0, 0]] * 2, {wght: 900, wdth: 50} => [[1, -1, 0]] * 2, {wght: 250, wdth: 75, XY: 0.5} => [[-0.5, -0.5, 0.5], [-0.5, -0.5, 0.75]],
      {wght: 1000, XY: -9} => [[1, 0, -1]] * 2, {wght: 0, wdth: 200, XY: -0.75} => [[-1, 0, -0.75], [-1, 0, -0.625]], {wght: 525, XY: 0.25} => [[0.25, 0, 0.25], [0.25, 0, 0.375]]
    }.each { |values, expected| assert_equal expected, [face, bent].map { |source| source.variation(values).normalized_coordinates }, values.inspect }
    [[[-1, -1], [1, 1]], [[-1, -1], [0, 0], [0, 0.5]], [[-0.5, -1], [0, 0], [0.5, 1]]].each do |map|
      odd = small_font([""], fvar: fvar({"XY  " => [[-1, 0, 1]]}), name: name, avar: [1, 0, 0, 1, map.length].pack("n5") + shorts(map))
      assert_raises(Alhena::InvalidFont, map.inspect) { odd.variation(XY: 0.75).normalized_coordinates }
    end
    assert_raises(Alhena::InvalidFont) { small_font([""], fvar: fvar(AXES), name: name, avar: [1, 0, 0, 2].pack("n4")).normalized_coordinates }
    assert_raises(Alhena::UnsupportedFont) { small_font([""], fvar: fvar(AXES), name: name, avar: [3, 0, 0, 3].pack("n4")).normalized_coordinates }
    [[1, 0, 2], [0, 3, 2]].each { |range| assert_raises(Alhena::InvalidFont) { small_font([""], fvar: fvar({"wght" => [range]}), name: name).axes } }
    assert_raises(Alhena::InvalidFont) { small_font([""], fvar: fvar(AXES, stride: 20).tap { |bytes| bytes[10, 2] = [18].pack("n") }, name: name).axes }
    assert_empty small_font([""]).axes
    assert_empty small_font([""]).normalized_coordinates
    ["1", nil, Float::INFINITY].each { |value| assert_raises(ArgumentError) { face.variation(wght: value).normalized_coordinates } }
  end

  def test_axes_that_move_others
    store = variation_store(2, [[[0.0, 1.0, 1.0], [-1.0, 0.0, 1.0]]], [[[0], [[-8192], [4096], [16_384]], 1, false]])
    mapping = [0, 1, 2, 2, 1].pack("C2nC2")
    axes = fvar({"aaaa" => [[-1, 0, 1]], "bbbb" => [[-1, 0, 1]]})
    make = ->(map, at, bytes) { small_font([""], fvar: axes, name: [0, 0, 6].pack("n3"), avar: [2, 0, 0, 2, 0, 0, map, at].pack("n6N2") + bytes) }
    direct, mapped, without = make.call(0, 20, store), make.call(20, 20 + mapping.bytesize, mapping + store), make.call(0, 0, "")
    {[1, 0] => [[0.5, 0.25], [1, 0.25]], [0.5, 0.5] => [[0.25, 0.625], [1, 0.625]], [0, 1] => [[0, 1], [0, 1]], [0.5, -1] => [[0.25, -0.875], [1, -0.875]]}.each do |(a, b), (first, second)|
      assert_equal [first, second, [a, b]], [direct, mapped, without].map { |face| face.variation(aaaa: a, bbbb: b).normalized_coordinates }
    end
  end

  def packed_points(points, random)
    return "\0" unless points

    steps = points.each_with_index.map { |point, index| point - (index.zero? ? 0 : points[index - 1]) }
    count = points.length < 128 && random.rand(2).zero? ? [points.length].pack("C") : [0x8000 | points.length].pack("n")
    count + runs(steps, random) { |run| run.all? { |step| step < 256 } && random.rand(2).zero? ? [run.length - 1, *run].pack("C*") : [0x80 | run.length - 1].pack("C") + run.pack("n*") }
  end

  def packed_deltas(values, random)
    runs(values, random, limit: 64) do |run|
      next [0x80 | run.length - 1].pack("C") if run.all?(&:zero?)
      run.all? { |value| value.between?(-128, 127) } ? [run.length - 1, *run].pack("Cc*") : [0x40 | run.length - 1, *run].pack("Cs>*")
    end
  end

  def runs(values, random, limit: 128)
    values.slice_when { |a, b| a.zero? != b.zero? || random.rand(6).zero? }.flat_map { |run| run.each_slice(limit).to_a }.map { |run| yield run }.join
  end

  # tuples are [region, embed the peak, points or nil for all, deltas, share the points].
  def gvar(axes, glyphs, random, long:)
    peaks = glyphs.flatten(1).reject { |tuple| tuple[1] }.map { |tuple| tuple[0].map { |tent| tent[1] } }.uniq
    data = glyphs.map do |tuples|
      next "" if tuples.empty?

      common = tuples.find(&:last)
      headers, bodies = tuples.map do |tent, embed, points, deltas, shared|
        body = (shared ? "" : packed_points(points, random)) + packed_deltas(deltas.map(&:first), random) + packed_deltas(deltas.map(&:last), random)
        plain = tent.all? { |start, peak, finish| peak.zero? || (peak.positive? ? start.zero? && finish == 1 && peak == 1 : start == -1 && finish.zero? && peak == -1) }
        peak = tent.map { |values| values[1] }
        flags = (embed ? 0x8000 : peaks.index(peak)) | (plain ? 0 : 0x4000) | (shared ? 0 : 0x2000)
        [[body.bytesize, flags].pack("n2") + (embed ? shorts(peak) : "") + (plain ? "" : shorts(tent.map(&:first), tent.map(&:last))), body]
      end.transpose
      bytes = [tuples.length | (common ? 0x8000 : 0), 4 + headers.join.bytesize].pack("n2") + headers.join + (common ? packed_points(common[2], random) : "") + bodies.join
      bytes.bytesize.odd? ? "#{bytes}\0" : bytes
    end
    offsets = data.each_with_object([0]) { |bytes, all| all << all.last + bytes.bytesize }
    table = offsets.map { |offset| long ? offset : offset / 2 }.pack(long ? "N*" : "n*")
    [1, 0, axes, peaks.length, 20 + table.bytesize, glyphs.length, long ? 1 : 0, 20 + table.bytesize + peaks.length * axes * 2].pack("n4Nn2N") + table + shorts(peaks) + data.map(&:b).join
  end

  # Moves the points that a tuple leaves out like their neighbours.
  def interpolate(points, moved, contours)
    contours.each do |range|
      known = range.select { |index| moved[index] }
      next if known.empty?

      (range.to_a - known).each do |index|
        before, after = known.reverse.find { |other| other < index } || known.last, known.find { |other| other > index } || known.first
        moved[index] = 2.times.map do |axis|
          (low, low_move), (high, high_move) = [before, after].map { |other| [points[other][axis], moved[other][axis]] }.sort_by(&:first)
          value = points[index][axis]
          next low_move == high_move || before == after ? low_move : 0 if low == high
          next low_move if value <= low
          next high_move if value >= high
          low_move + (high_move - low_move) * (value - low).fdiv(high - low)
        end
      end
    end
    moved.map { |value| value || [0, 0] }
  end

  def test_glyph_variations_move_points_and_metrics
    random = Random.new(12)
    30.times do |round|
      axes = random.rand(1..2)
      shapes = Array.new(3) { Array.new(random.rand(1..2)) { Array.new(random.rand(1..6)) { [random.rand(0..9) * 20, random.rand(0..9) * 20] } } }
      metrics = shapes.map { [random.rand(200..700), random.rand(-20..50)] }
      tuples = shapes.map do |contours|
        count = contours.sum(&:length) + 4
        common = [*0...count].sample(random.rand(1..count), random: random).sort
        Array.new(random.rand(0..3)) do
          tent = region(random, axes).map { |start, peak, finish| random.rand(2).zero? && !peak.zero? ? (peak.positive? ? [0.0, 1.0, 1.0] : [-1.0, -1.0, 0.0]) : [start, peak, finish] }
          tent = [[0.0, 0.5, 1.0]] * axes if tent.all? { |_, peak, _| peak.zero? } # It would move the default outline.
          shared = random.rand(3).zero?
          points = shared ? common : random.rand(3).zero? ? nil : [*0...count].sample(random.rand(1..count), random: random).sort
          [tent, random.rand(2).zero?, points, Array.new((points || [*0...count]).length) { Array.new(2) { random.rand(3).zero? ? 0 : random.rand([90, 900].sample(random: random)) - 45 } }, shared]
        end
      end
      tables = {fvar: fvar([*"a".."b"].take(axes).to_h { |letter| [letter * 4, [[-1, 0, 1]]] }), name: [0, 0, 6].pack("n3"), gvar: gvar(axes, tuples, random, long: round.even?)}
      upright = shapes.map { [random.rand(500..900), random.rand(-20..90)] }
      tables.merge!(vhea: "\0" * 34 + [3].pack("n"), vmtx: upright.flatten.pack("ns>" * 3)) if round % 3 == 0
      face = small_font(shapes.map { |contours| simple_glyph(contours) }, metrics: metrics, **tables)
      4.times do
        place = Array.new(axes) { random.rand(-8..8) / 8.0 }
        varied = face.variation([*"a".."b"].take(axes).zip(place).to_h { |letter, value| [letter * 4, value] })
        shapes.each_with_index do |contours, glyph|
          points = contours.flatten(1)
          starts = contours.each_with_object([0]) { |contour, all| all << all.last + contour.length }
          ranges = starts.each_cons(2).map { |a, b| a...b }
          moves = tuples[glyph].map do |tent, _, chosen, deltas, _|
            moved = Array.new(points.length + 4)
            (chosen || [*0...moved.length]).zip(deltas) { |point, delta| moved[point] = delta }
            strength = share(tent, place)
            interpolate(points, moved, ranges).map { |delta| delta.map { |value| value * strength } }
          end
          total = Array.new(points.length + 4) { |index| moves.sum(0.0) { |move| move[index][0] }.then { |x| [x, moves.sum(0.0) { |move| move[index][1] }] } }
          advance, bearing = metrics[glyph]
          shift = bearing - points.map(&:first).min - total[-4][0]
          expected = ranges.flat_map { |range| line = range.map { |index| [points[index][0] + total[index][0] + shift, points[index][1] + total[index][1]] }; [*line, line.first] }.flatten
          actual = varied.outline(glyph).coordinates
          assert_equal expected.length, actual.length
          expected.zip(actual) { |value, result| assert_in_delta value, result, 1e-6, [round, glyph, place].inspect }
          assert_in_delta advance + total[-3][0] - total[-4][0], varied.advance(glyph), 1e-6
          assert_in_delta upright[glyph][0] + total[-2][1] - total[-1][1], varied.advance(glyph, vertical: true), 1e-6 if round % 3 == 0
        end
      end
    end
  end

  LINEAR = [[0.0, 1.0, 1.0]].freeze

  def test_glyph_variations_move_components_and_empty_glyphs
    random = Random.new(1)
    square = simple_glyph([[[0, 0], [100, 0], [100, 100]]])
    pair = [-1, 0, 0, 0, 0, 2 | 32, 0, 10 << 8 | 20, 2, 0, 30 << 8 | 40].pack("n*")
    deltas = [[4, 8], [16, -32], [2, 0], [62, 0], [0, 0], [0, 0]]
    empty = [[0, 0], [70, 0], [0, 0], [0, 0]]
    table = gvar(1, [[], [[LINEAR, true, nil, deltas, false]], [[LINEAR, true, nil, empty, false]], [[LINEAR, true, nil, empty, false]]], random, long: true)
    face = small_font([square, pair, "", [0, 0, 0, 0, 0].pack("n*")], fvar: fvar({"aaaa" => [[-1, 0, 1]]}), name: [0, 0, 6].pack("n3"), gvar: table).variation(aaaa: 0.5)
    first = [[12, 24], [38, 24]].map { |x, y| [x - 1, y] }
    assert_equal [[11.0, 24.0], [111.0, 24.0], [111.0, 124.0], [11.0, 24.0], [37.0, 24.0], [137.0, 24.0], [137.0, 124.0], [37.0, 24.0]], face.outline(1).coordinates.each_slice(2).to_a
    assert_equal first.map(&:first), [11, 37]
    assert_equal [500, 530, 535, 535], 4.times.map { |glyph| face.advance(glyph) }
  end

  def test_metrics_of_variable_fonts
    axes = {fvar: fvar({"aaaa" => [[-1, 0, 1]]}), name: [0, 0, 6].pack("n3")}
    glyphs = ["", "", ""]
    store = variation_store(1, [LINEAR], [[[0], [[10], [20], [40]], 1, false]])
    maps = [0, 1, 2, 2, 0].pack("C2nC2") + [0, 1, 1, 1].pack("C2nC")
    table = ->(first, second, map = "") { [1, 0, 24 + map.bytesize, first, second, 0, 0].pack("n2N5")[0, 24].ljust(24, "\0") + map + store }
    upright = {vhea: "\0" * 34 + [3].pack("n"), vmtx: [700, 5, 800, 6, 900, 7].pack("n*")}
    face = small_font(glyphs, metrics: [[500, 1], [600, 2], [650, 3]], **axes, **upright, HVAR: table.call(0, 0), VVAR: table.call(24, 30, maps)).variation(aaaa: 0.5)
    assert_equal [[505, 1], [610, 2], [670, 3]], 3.times.map { |glyph| [face.advance(glyph), face.bearing(glyph)] }
    assert_equal [[720, 15], [805, 16], [905, 17]], 3.times.map { |glyph| [face.advance(glyph, vertical: true), face.bearing(glyph, vertical: true)] }
    still = small_font(glyphs, **axes, HVAR: table.call(0, 0))
    assert_equal 500, still.advance(1)
    assert_equal 500, small_font(glyphs, **axes).variation(aaaa: 1).advance(1)
  end

  def test_malformed_glyph_variations_are_rejected
    square = simple_glyph([[[0, 0], [100, 0], [100, 100]]])
    make = lambda do |bytes, axes: 1, count: 1, peaks: [1.0], flags: 1|
      table = [1, 0, axes, peaks.length, 28, count, flags, 28 + peaks.length * 2, 0, bytes.bytesize].pack("n4Nn2N3") + shorts(peaks) + bytes.b
      small_font([square], fvar: fvar({"aaaa" => [[-1, 0, 1]]}), name: [0, 0, 6].pack("n3"), gvar: table).variation(aaaa: 1)
    end
    tuple = ->(body, index: 0x2000) { [1, 8, body.bytesize, index].pack("n4") + body }
    valid = [1, 0, 0, 0, 5, 0, 7].pack("C*") # Point 0 moves by 5, 7.
    assert_equal [5.0, 7.0, 105.0, 7.0, 105.0, 107.0, 5.0, 7.0], make.call(tuple.call(valid)).outline(0).coordinates
    {
      "axis" => [tuple.call(valid), {axes: 2}], "count" => [tuple.call(valid), {count: 2}], "tuple" => [tuple.call(valid, index: 0x2001), {}], "overlap" => [[1, 6, 6, 0x2000].pack("n4") + valid, {}],
      "point" => [tuple.call([1, 0, 7, 0, 5, 0, 7].pack("C*")), {}], "points" => [tuple.call([1, 1, 0, 1, 0, 5, 0, 7].pack("C*")), {}], "deltas" => [tuple.call([1, 0, 0, 1, 5, 5, 0, 7].pack("C*")), {}], "short" => [tuple.call(valid[0, 5]), {}]
    }.each { |name, (bytes, options)| assert_raises(Alhena::InvalidFont, name) { make.call(bytes, **options).outline(0) } }
  end
end
