# frozen_string_literal: true

module SfntFixture
  # Repack table data for surgical malformed-font and format tests.
  def sfnt_with(face, replacements)
    sfnt(face.tables.to_h { |name, _| [name, replacements.fetch(name) { face.table(name).data }] }.merge(replacements))
  end

  def sfnt(tables)
    offset = 12 + tables.size * 16
    directory = [0x10000, tables.size, 0, 0, 0].pack("Nn4")
    payload = +"".b
    tables.each do |name, bytes|
      directory << name << [0, offset + payload.bytesize, bytes.bytesize].pack("N3")
      payload << bytes
      payload << "\0" until payload.bytesize % 4 == 0
    end
    directory + payload
  end

  # A font of 1000 units with these glyf entries and [advance, left side bearing] pairs.
  def small_font(glyphs, metrics: glyphs.map { [500, 0] }, axes: {}, long: true, **tables)
    offsets = glyphs.each_with_object([0]) { |bytes, all| all << all.last + bytes.bytesize }
    head = "\0".b * 54
    head[18, 2], head[50, 2] = [1000].pack("n"), [long ? 1 : 0].pack("n")
    hhea = "\0".b * 34 + [metrics.length].pack("n")
    hhea[4, 6] = [800, -200, 90].pack("s>3")
    data = {"head" => head, "hhea" => hhea, "maxp" => [0x10000, glyphs.length].pack("Nn"), "hmtx" => metrics.flatten.pack("ns>" * metrics.length),
      "loca" => long ? offsets.pack("N*") : offsets.map { |offset| offset / 2 }.pack("n*"), "glyf" => glyphs.join.b}
    Alhena::Font.new(sfnt(data.merge(tables.transform_keys { |tag| tag.to_s.ljust(4) })), axes: axes)
  end

  # contours hold [x, y, on the curve].
  def simple_glyph(contours, instructions: "")
    points = contours.flatten(1)
    xs, ys = points.map { |x, y, _| [x, y] }.transpose
    steps = [xs, ys].map { |values| values.each_with_index.map { |value, index| value - (index.zero? ? 0 : values[index - 1]) } }
    ends = contours.each_with_object([-1]) { |contour, all| all << all.last + contour.length }.drop(1)
    [contours.length, xs.min, ys.min, xs.max, ys.max].pack("s>5") + ends.pack("n*") + [instructions.bytesize].pack("n") + instructions.b +
      points.map { |_, _, on| on == false ? 0 : 1 }.pack("C*") + steps.flatten.pack("s>*")
  end

  def cmap_table(subtable, platform: 0, encoding: 4)
    [0, 1, platform, encoding, 12].pack("n4N") + subtable
  end
end
