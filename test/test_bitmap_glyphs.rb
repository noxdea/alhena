# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/sfnt"
require "zlib"

class BitmapGlyphTest < Minitest::Test
  include SfntFixture

  def chunk(type, bytes) = [bytes.bytesize].pack("N") + type.b + bytes.b + [Zlib.crc32(type.b + bytes.b)].pack("N")

  # pixels are RGBA.
  def png(width, height, pixels)
    raw = pixels.each_slice(width).map { |row| "\0".b + row.flatten.pack("C*") }.join
    Alhena::PNG::SIGNATURE + chunk("IHDR", [width, height, 8, 6, 0, 0, 0].pack("N2C5")) + chunk("IDAT", Zlib.deflate(raw)) + chunk("IEND", "")
  end

  def pack_samples(rows, depth, aligned:)
    bits = rows.map { |row| row.map { |value| value.to_s(2).rjust(depth, "0") }.join }
    bits.map! { |row| row.ljust((row.length + 7) / 8 * 8, "0") } if aligned
    [bits.join].pack("B*")
  end

  # The CBLC index subtable for glyphs first..last with these images, and the CBDT data.
  def bitmap_index(format, first, images, image_format, metrics, base)
    offsets = images.each_with_object([0]) { |image, all| all << all.last + (image || "").bytesize }
    listed = images.each_index.select { |index| images[index] }
    body = case format
    when 1 then offsets.pack("N*")
    when 3 then offsets.pack("n*")
    when 2 then [images.first.bytesize].pack("N") + metrics
    when 5 then [images.compact.first.bytesize].pack("N") + metrics + [listed.length].pack("N") + listed.map { |index| first + index }.pack("n*")
    when 4 then [listed.length].pack("N") + [*listed.map { |index| [first + index, offsets[index]] }, [0, offsets.last]].flatten.pack("n*")
    else "\0" * 16
    end
    [[format, image_format, base].pack("n2N") + body, images.compact.join]
  end

  # strikes are [ppem, first glyph, images, index format, image format, depth].
  def bitmap_font(*strikes, metrics: [2, 3, -1, 5, 0, 0, 0, 0].pack("CCc2C4"))
    records, tables, data = [], +"".b, [3, 0].pack("n2")
    strikes.each do |ppem, first, images, index_format, image_format, depth|
      subtable, bytes = bitmap_index(index_format, first, images, image_format, metrics, data.bytesize)
      data << bytes
      last = first + images.length - 1
      list = [first, last, 8].pack("n2N") + subtable
      records << [8 + strikes.length * 48 + tables.bytesize, list.bytesize, 1, 0].pack("N4") + "\0" * 24 + [first, last, ppem, ppem, depth, 1].pack("n2C4")
      tables << list
    end
    Alhena::Font.new(sfnt_with(font, "CBLC" => [3, 0, strikes.length].pack("n2N") + records.join + tables, "CBDT" => data))
  end

  SMALL = [2, 3, -1, 5, 4].pack("CCc2C").freeze # 3 by 2 pixels
  BIG = [2, 3, -1, 5, 4, 0, 0, 0].pack("CCc2Cc2C").freeze

  def test_bitmaps_of_every_layout_and_depth
    random = Random.new(9)
    [[1, 1, SMALL], [2, 3, SMALL], [5, 2, ""], [5, 5, ""], [6, 4, BIG], [7, 1, BIG]].each do |image_format, index_format, metrics|
      [1, 2, 4, 8, 32].each do |depth|
        images = Array.new(3) do |index|
          next if index == 1 && index_format != 2

          rows = Array.new(2) { Array.new(3) { depth == 32 ? random.rand(2**32) : random.rand(2**depth) } }
          [rows, metrics + pack_samples(rows, depth, aligned: [1, 6].include?(image_format))]
        end
        face = bitmap_font([20, 40, images.map { |_, bytes| bytes }, index_format, image_format, depth])
        images.each_with_index do |(rows, _), index|
          embedded = face.embedded_bitmap(40 + index, size: 20)
          next assert_nil embedded unless rows

          expected = rows.flatten.map do |value|
            next [0, 0, 0, (value * 255.0 / (2**depth - 1)).round] if depth < 32

            blue, green, red, alpha = [value].pack("N").bytes
            [*[red, green, blue].map { |color| alpha.zero? ? 0 : [(color * 255.0 / alpha).round, 255].min }, alpha]
          end
          assert_equal [:rgba, 20, 3, 2, -1, 5, expected.flatten], [embedded.format, embedded.ppem, embedded.width, embedded.height, embedded.left, embedded.top, embedded.data.bytes], [image_format, depth].inspect
        end
        [39, 43].each { |glyph| assert_nil face.embedded_bitmap(glyph, size: 20) }
      end
    end
  end

  def test_embedded_png_images_and_their_metrics
    pixels = Array.new(6) { |index| [index * 40, 255 - index, index, 200 + index] }
    file = png(3, 2, pixels)
    [[17, SMALL, 1], [18, BIG, 3], [19, "", 2]].each do |format, metrics, index|
      face = bitmap_font([20, 40, [metrics + [file.bytesize].pack("N") + file], index, format, 32])
      embedded = face.embedded_bitmap(40, size: 20)
      assert_equal [:png, file, -1, 5, 3, 2], [embedded.format, embedded.data, embedded.left, embedded.top, embedded.width, embedded.height]
      bitmap = face.color_bitmap(40, size: 20)
      assert_equal [3, 2, -1, 5, pixels.flatten], [bitmap.width, bitmap.height, bitmap.left, bitmap.top, bitmap.rgba.bytes]
      assert_equal pixels.map(&:last), face.rasterize(40, size: 20).coverage.bytes
      double = face.color_bitmap(40, size: 40)
      assert_equal [6, 4, -2, 10], [double.width, double.height, double.left, double.top]
    end
    other = png(2, 3, pixels)
    face = bitmap_font([20, 40, [SMALL + [other.bytesize].pack("N") + other], 1, 17, 32])
    assert_raises(Alhena::InvalidFont) { face.color_bitmap(40, size: 20) }
  end

  def test_the_strike_is_the_smallest_that_is_large_enough
    strike = ->(ppem, value, first: 40) { [ppem, first, [[1, 1, 0, 0, 0, value].pack("C*")], 1, 1, 8] }
    face = bitmap_font(strike.call(30, 3), strike.call(10, 1), strike.call(20, 2), strike.call(15, 9, first: 41))
    {5 => 1, 10 => 1, 10.5 => 2, 14 => 2, 20 => 2, 21 => 3, 30 => 3, 31 => 3, 500 => 3}.each { |size, value| assert_equal value, face.embedded_bitmap(40, size: size).data.getbyte(3), size }
    assert_equal 9, face.embedded_bitmap(41, size: 100).data.getbyte(3)
    assert_raises(Alhena::InvalidFont) { bitmap_font(strike.call(0, 1)).embedded_bitmap(40, size: 10) }
  end

  def test_composites_draw_their_components_in_order
    component = ->(alphas) { [2, 2, 0, 0, 0, *alphas].pack("C*") }
    composite = ->(metrics, *parts) { metrics + [parts.length, *parts].flatten.then { |count, *rest| [count].pack("n") + rest.each_slice(3).map { |part| part.pack("nc2") }.join } }
    small = [3, 3, 1, 4, 0, 0].pack("CCc2CC")
    big = [3, 3, 1, 4, 0, 0, 0, 0].pack("CCc2C4")
    parts = [[40, 0, 0], [41, 1, 1]]
    opaque, half = [255, 128, 0, 64], [128, 255, 32, 0]
    over = ->(top, bottom) { top + bottom * (255 - top) / 255.0 }
    expected = [255, 128, 0, 0, over.call(128, 64), 255, 0, 32, 0]
    [[8, small], [9, big]].each do |format, metrics|
      list = lambda do |*pieces|
        images = [component.call(opaque), component.call(half)]
        bytes = [composite.call(metrics, *pieces)]
        # The simple images and the composite need two index subtables.
        simple, data = bitmap_index(1, 40, images, 1, "", 4)
        joined, more = bitmap_index(1, 42, bytes, format, "", 4 + data.bytesize)
        lists = [40, 41, 16, 42, 42, 16 + simple.bytesize].pack("n2Nn2N") + simple + joined
        cblc = [3, 0, 1].pack("n2N") + [56, lists.bytesize, 2, 0].pack("N4") + "\0" * 24 + [40, 42, 20, 20, 8, 1].pack("n2C4") + lists
        Alhena::Font.new(sfnt_with(font, "CBLC" => cblc, "CBDT" => [3, 0].pack("n2") + data + more))
      end
      embedded = list.call(*parts).embedded_bitmap(42, size: 20)
      assert_equal [:rgba, 3, 3, 1, 4], [embedded.format, embedded.width, embedded.height, embedded.left, embedded.top]
      expected.zip(embedded.data.bytes.each_slice(4).map(&:last)) { |value, actual| assert_in_delta value, actual, 1 }
      clipped = list.call([40, -1, -1], [40, 2, 2], [40, 5, 0]).embedded_bitmap(42, size: 20).data.bytes.each_slice(4).map(&:last)
      assert_equal [64, 0, 0, 0, 0, 0, 0, 0, 255], clipped
      [[65_000, 0, 0], [39, 0, 0], [42, 0, 0]].each { |part| assert_raises(Alhena::InvalidFont) { list.call(part).embedded_bitmap(42, size: 20) } }
    end
  end

  def test_malformed_bitmap_tables_are_rejected
    image = SMALL + "\0" * 6
    {
      Alhena::UnsupportedFont => [[20, 40, [image], 9, 1, 8], [20, 40, [image], 5, 3, 8], [20, 40, [image], 1, 1, 3]],
      Alhena::InvalidFont => [[20, 40, [image], 1, 5, 8], [20, 40, [SMALL], 1, 1, 8], [20, 40, [SMALL + [9].pack("N")], 1, 17, 8]]
    }.each { |error, strikes| strikes.each { |strike| assert_raises(error, strike.inspect) { bitmap_font(strike).embedded_bitmap(40, size: 20) } } }
    face = bitmap_font([20, 40, [image], 3, 1, 8])
    unordered = face.table("CBLC").data.dup.tap { |bytes| bytes[-4, 4] = [9, 3].pack("n2") }
    assert_raises(Alhena::InvalidFont) { Alhena::Font.new(sfnt_with(face, "CBLC" => unordered)).embedded_bitmap(40, size: 20) }
    assert_nil Alhena::Font.new(sfnt_with(font, "CBDT" => "\0" * 4)).embedded_bitmap(40, size: 20)
    [[-1, 20], [40, 0], [40, nil]].each { |glyph, size| assert_raises(ArgumentError) { face.embedded_bitmap(glyph, size: size) } }
  end

  # strikes are [ppem, {glyph => [left, bottom, format, bytes]}].
  def sbix_font(*strikes, version: 1)
    face = font
    data = strikes.map do |ppem, images|
      offsets, payload = [4 + (face.glyph_count + 1) * 4], +"".b
      face.glyph_count.times do |glyph|
        left, bottom, format, bytes = images[glyph]
        payload << [left, bottom].pack("s>2") << format << bytes if format
        offsets << offsets.first + payload.bytesize
      end
      [ppem, 72].pack("n2") + offsets.pack("N*") + payload
    end
    starts = data.each_with_object([8 + data.length * 4]) { |bytes, all| all << all.last + bytes.bytesize }
    Alhena::Font.new(sfnt_with(face, "sbix" => [version, 1, data.length].pack("n2N") + starts[0...-1].pack("N*") + data.join))
  end

  def test_sbix_images_origins_and_duplicates
    pixels = Array.new(6) { |index| [index, 2, 3, 100 + index] }
    file = png(3, 2, pixels)
    space, letter = font.glyph_id(" "), font.glyph_id("A")
    face = sbix_font([10, {space => [4, -5, "png ", png(1, 1, [[1, 2, 3, 4]])]}], [20, {space => [4, -5, "png ", file], letter => [4, -5, "png ", file], 50 => [0, 0, "dupe", [51].pack("n")],
      51 => [0, 0, "dupe", [space].pack("n")], 52 => [1, 2, "jpg ", "data"], 60 => [0, 0, "dupe", [61].pack("n")], 61 => [0, 0, "dupe", [60].pack("n")], 62 => [0, 0, "dupe", [60_000].pack("n")], 63 => [0, 0, "png ", "x" * 30]}])
    embedded = face.embedded_bitmap(space, size: 20)
    assert_equal [:png, file, 20, 4, -3, 3, 2], [embedded.format, embedded.data, embedded.ppem, embedded.left, embedded.top, embedded.width, embedded.height]
    left, bottom = face.outline(letter).bounds.take(2).map { |value| (value * 20.0 / face.units_per_em).round }
    embedded = face.embedded_bitmap(letter, size: 20)
    assert_equal [4 + left, -3 + bottom], [embedded.left, embedded.top]
    # A duplicate has the outline of its own glyph, not of the one with the image.
    origin = face.outline(50).bounds.map { |value| (value * 20.0 / face.units_per_em).round }
    assert_equal [file, 4 + origin[0], -3 + origin[1]], face.embedded_bitmap(50, size: 20).then { |found| [found.data, found.left, found.top] }
    assert_equal [1, 1], face.color_bitmap(space, size: 10).then { |bitmap| [bitmap.width, bitmap.height] }
    assert_equal pixels.flatten, face.color_bitmap(space, size: 20).rgba.bytes
    assert_equal 20, face.embedded_bitmap(letter, size: 5).ppem # Only the larger strike has it.
    photo = face.embedded_bitmap(52, size: 20)
    assert_equal [:jpg, "data", nil, nil, nil], [photo.format, photo.data, photo.width, photo.height, photo.top]
    assert_raises(Alhena::UnsupportedFont) { face.color_bitmap(52, size: 20) }
    [60, 62, 63].each { |glyph| assert_raises(Alhena::InvalidFont, glyph.to_s) { face.embedded_bitmap(glyph, size: 20) } }
    assert_nil face.color_bitmap(70, size: 20)
    refute face.rasterize(font.glyph_id("B"), size: 20).coverage.empty?
    assert_raises(Alhena::InvalidFont) { sbix_font([10, {}], version: 2).embedded_bitmap(space, size: 10) }
    assert_raises(Alhena::InvalidFont) { sbix_font([0, {}]).embedded_bitmap(space, size: 10) }
  end

  def color_font(colr, cpal) = Alhena::Font.new(sfnt_with(font, "COLR" => colr, "CPAL" => cpal))

  def test_color_layers_are_drawn_over_each_other
    base = [[36, 0, 2], [40, 2, 1], [44, 3, 0], [50, 3, 3]]
    layers = [[36, 0], [37, 1], [38, 0xffff], [3, 0], [39, 1], [38, 2]]
    colr = [0, base.length, 14, 14 + base.length * 6, layers.length].pack("n2N2n") + base.flatten.pack("n*") + layers.flatten.pack("n*")
    colors = [[10, 20, 30, 255], [200, 100, 50, 128], [0, 0, 0, 0], [1, 2, 3, 255], [4, 5, 6, 77], [7, 8, 9, 255]]
    cpal = [0, 3, 2, 6, 16, 0, 3].pack("n4Nn2") + colors.map { |red, green, blue, alpha| [blue, green, red, alpha].pack("C4") }.join
    face = color_font(colr, cpal)
    assert_equal colors.each_slice(3).to_a, face.palettes
    assert_equal [[[36, 0], [37, 1]], [[38, 0xffff]], [], layers.drop(3), nil, nil, nil], [36, 40, 44, 50, 35, 42, 51].map { |glyph| face.color_layers(glyph) }
    {36 => [0, [[36, colors[0]], [37, colors[1]]]], 50 => [1, [[39, colors[4]], [38, colors[5]]]], 40 => [0, [[38, [9, 8, 7, 100]]]]}.each do |glyph, (palette, parts)|
      bitmap = face.color_bitmap(glyph, size: 30, palette: palette, foreground: [9, 8, 7, 100], subpixel_x: 0.5)
      images = parts.map { |layer, color| [font.rasterize(layer, size: 30, subpixel_x: 0.5), color] }
      box = [images.map { |image, _| image.left }.min, images.map { |image, _| image.top }.max]
      assert_equal box, [bitmap.left, bitmap.top]
      assert_equal [images.map { |image, _| image.left + image.width }.max - box[0], box[1] - images.map { |image, _| image.top - image.height }.min], [bitmap.width, bitmap.height]
      bitmap.rgba.bytes.each_slice(4).with_index do |actual, index|
        x, y = index % bitmap.width + bitmap.left, bitmap.top - index / bitmap.width
        premultiplied = images.reduce([0.0] * 4) do |below, (image, color)|
          column, row = x - image.left, image.top - y
          inside = column.between?(0, image.width - 1) && row.between?(0, image.height - 1)
          alpha = inside ? image.coverage.getbyte(row * image.width + column) * color[3] / 65_025.0 : 0.0
          [*color.take(3), 255].zip(below).map { |value, under| value * alpha + under * (1 - alpha) }
        end
        assert_in_delta premultiplied[3], actual[3], 1.01
        3.times { |channel| assert_in_delta premultiplied[channel], actual[channel] * actual[3] / 255.0, 2 }
      end
    end
    empty = face.color_bitmap(44, size: 30)
    assert_equal [0, 0, ""], [empty.width, empty.height, empty.rgba]
    assert_raises(Alhena::InvalidFont) { color_font(colr, cpal.sub([0, 3, 2].pack("n3"), [0, 1, 2].pack("n3"))).color_bitmap(36, size: 30) }
  end

  def test_malformed_color_tables_are_rejected
    colr = [0, 1, 14, 20, 1].pack("n2N2n") + [36, 0, 1, 36, 0].pack("n5")
    cpal = [0, 1, 1, 1, 14, 0].pack("n4Nn") + "\1\2\3\4"
    assert_equal [[[3, 2, 1, 4]]], color_font(colr, cpal).palettes
    assert color_font([1].pack("n") + colr[2..], [1].pack("n") + cpal[2..]).color_bitmap(36, size: 9)
    [[[2].pack("n") + colr[2..], cpal], [colr, [2].pack("n") + cpal[2..]]].each { |tables| assert_raises(Alhena::UnsupportedFont) { color_font(*tables).color_bitmap(36, size: 9) } }
    past = colr.dup.tap { |bytes| bytes[16, 2] = [1].pack("n") }
    [[past, cpal], [colr[0..-2], cpal], [colr, cpal[0..-2]], [colr, [0, 1, 1, 1, 14, 1].pack("n4Nn") + "\1\2\3\4"]].each { |tables| assert_raises(Alhena::InvalidFont) { color_font(*tables).color_bitmap(36, size: 9) } }
    without = Alhena::Font.new(sfnt_with(font, "COLR" => colr))
    assert_empty without.palettes
    face = color_font(colr, cpal)
    [without, face].each { |source| assert_raises(ArgumentError) { source.color_bitmap(36, size: 9, palette: source == face ? 1 : 0) } }
    [{palette: -1}, {palette: 0.0}, {foreground: [0, 0, 0]}, {foreground: [0, 0, 0, 256]}, {foreground: [0, 0, 0, 1.0]}, {foreground: nil}, {size: 0}].each do |options|
      assert_raises(ArgumentError, options.inspect) { face.color_bitmap(36, **{size: 9}.merge(options)) }
    end
    [-1, face.glyph_count].each { |glyph| assert_raises(ArgumentError) { face.color_layers(glyph) } }
    assert_nil font.color_bitmap(36, size: 9)
  end

  def test_resizing_averages_premultiplied_neighbours
    random = Random.new(2)
    bitmap = Alhena::ColorBitmap.new(width: 4, height: 3, left: 3, top: -5, rgba: random.bytes(48))
    pixel = ->(x, y) { bitmap.rgba.byteslice((y.clamp(0, 2) * 4 + x.clamp(0, 3)) * 4, 4).bytes.then { |*color, alpha| [*color.map { |value| value * alpha }, alpha] } }
    [0.4, 0.5, 1.5, 2, 3.7].each do |factor|
      scaled = bitmap.resize(factor)
      assert_equal [(4 * factor).round, (3 * factor).round, (3 * factor).round, (-5 * factor).round], [scaled.width, scaled.height, scaled.left, scaled.top]
      scaled.rgba.bytes.each_slice(4).with_index do |actual, index|
        x, y = [index % scaled.width, index / scaled.width].map { |value| (value + 0.5) / factor - 0.5 }
        weights = [x.floor, x.floor + 1].product([y.floor, y.floor + 1]).map { |column, row| [(1 - (x - column).abs) * (1 - (y - row).abs), pixel.call(column, row)] }
        *color, alpha = 4.times.map { |channel| weights.sum { |weight, values| weight * values[channel] } }
        assert_in_delta alpha, actual[3], 0.51
        color.zip(actual) { |value, result| assert_in_delta(value / alpha, result, 0.51) } if alpha.positive?
      end
    end
    assert_same bitmap, bitmap.resize(1)
    clear = Alhena::ColorBitmap.new(width: 1, height: 1, rgba: "\xff\xff\xff\0".b).resize(2)
    assert_equal "\0" * 16, clear.rgba
    [0, -1, Float::NAN, "2", 3000].each { |factor| assert_raises(ArgumentError) { bitmap.resize(factor) } }
    [[1, 1, "abc"], [-1, -1, "abcd"], [1.0, 1, "abcd"], [16_777_217, 0, ""], [0, 16_777_217, ""]].each { |width, height, bytes| assert_raises(ArgumentError) { Alhena::ColorBitmap.new(width: width, height: height, rgba: bytes) } }
    assert_equal [3, -5, 4, 3], bitmap.to_bitmap.then { |plain| [plain.left, plain.top, plain.width, plain.height] }
  end
end
