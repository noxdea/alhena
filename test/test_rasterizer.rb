# frozen_string_literal: true

require_relative "test_helper"

# Compares coverage with the area that a shape has inside every pixel.
class RasterizerTest < Minitest::Test
  def polygon(points, close: true)
    Alhena::Outline.new.move_to(*points.first).tap { |path| points.drop(1).each { |point| path.line_to(*point) }; path.close if close }
  end

  # The signed area of a polygon between x0 and x1, and y0 and y1.
  def area(points, x0, x1, y0, y1)
    [[0, x0, 1], [0, x1, -1], [1, y0, 1], [1, y1, -1]].each do |axis, limit, side|
      inside = ->(point) { (point[axis] - limit) * side >= 0 }
      points = points.each_with_index.flat_map do |point, index|
        previous = points[index - 1]
        crossing = if inside.call(point) != inside.call(previous)
          share = (limit - previous[axis]) / (point[axis] - previous[axis]).to_f
          [[0, 1].map { |i| i == axis ? limit : previous[i] + (point[i] - previous[i]) * share }]
        end
        [*crossing, *([point] if inside.call(point))]
      end
    end
    points.each_with_index.sum { |(x, y), index| points[index - 1][0] * y - x * points[index - 1][1] } / 2.0
  end

  def coverage(shapes, width, height)
    Array.new(height) { |y| Array.new(width) { |x| [shapes.sum { |points| area(points, x, x + 1, y, y + 1) }.abs, 1.0].min } }.flatten
  end

  def assert_coverage(expected, bitmap, message = nil)
    actual = bitmap.coverage.bytes
    assert_equal expected.length, actual.length
    worst = expected.zip(actual).map { |share, value| (share * 255 - value).abs }.max
    assert_operator worst || 0, :<=, 0.51, message
  end

  def test_every_pixel_of_random_polygons
    random = Random.new(1)
    300.times do |round|
      width, height = random.rand(1..7), random.rand(1..7)
      shapes = Array.new(random.rand(1..2)) do
        Array.new(random.rand(3..6)) { Array.new(2) { round.even? ? random.rand(-3..9) : random.rand * 13 - 3 } }
      end
      path = shapes.each_with_index.reduce(Alhena::Outline.new) { |all, (points, index)| all.append(polygon(points, close: index.even?)) }
      bitmap = Alhena::Rasterizer.new(width: width, height: height).fill(path, left: round, top: -round)
      assert_coverage coverage(shapes, width, height), bitmap, shapes.inspect
      assert_equal [width, height, round, -round, 1], [bitmap.width, bitmap.height, bitmap.left, bitmap.top, bitmap.channels]
    end
  end

  def test_transforms_before_filling
    points = [[0, 0], [3, 1], [1, 4]]
    matrix = [2, 0.5, -0.25, 1.5, 1, 0.75]
    moved = points.map { |x, y| [2 * x - 0.25 * y + 1, 0.5 * x + 1.5 * y + 0.75] }
    path = polygon(points)
    assert_coverage coverage([moved], 9, 9), Alhena::Rasterizer.new(width: 9, height: 9).fill(path, transform: matrix)
    assert_equal points.flatten, path.coordinates
  end

  def test_gamma_and_darkening_change_the_coverage
    points = [[0.2, 0.1], [4.7, 1.3], [2.1, 4.9]]
    plain = coverage([points], 5, 5)
    raster = Alhena::Rasterizer.new(width: 5, height: 5)
    [[1, 0.0], [1.0, 0.4], [2.2, 0], [0.5, 1.0], [1.8, 0.25]].each do |gamma, darkening|
      expected = plain.map { |value| [value * (1 + darkening), 1].min**(1.0 / gamma) }
      assert_coverage expected, raster.fill(polygon(points), gamma: gamma, darkening: darkening), [gamma, darkening].inspect
    end
    [-0.1, 1.1, Float::NAN, "1", Complex(0, 1)].each { |value| assert_raises(ArgumentError, value.inspect) { raster.fill(polygon(points), darkening: value) } }
    [0, -1, Float::INFINITY, "1"].each { |value| assert_raises(ArgumentError, value.inspect) { raster.fill(polygon(points), gamma: value) } }
  end

  def test_lcd_filters_three_parts_of_every_pixel
    points = [[0.3, 0.2], [4.6, 1.1], [3.2, 3.9], [0.9, 2.8]]
    parts = Array.new(4) { |y| Array.new(5 * 3 + 4) { |x| area(points, (x - 2) / 3.0, (x - 1) / 3.0, y, y + 1).abs * 3 } }
    expected = parts.flat_map { |row| row.each_cons(5).map { |a, b, c, d, e| (a + 2 * b + 3 * c + 2 * d + e) / 9 } }
    raster = Alhena::Rasterizer.new(width: 5, height: 4)
    bitmap = raster.fill(polygon(points), lcd: :rgb, left: 2, top: 3)
    assert_equal [5, 4, 3, 2, 3], [bitmap.width, bitmap.height, bitmap.channels, bitmap.left, bitmap.top]
    expected.zip(bitmap.coverage.bytes) { |share, value| assert_in_delta share * 255, value, 1.01 }
    assert_equal bitmap.coverage.bytes.each_slice(3).flat_map(&:reverse), raster.fill(polygon(points), lcd: :bgr).coverage.bytes
    darker = raster.fill(polygon(points), lcd: :rgb, gamma: 2.0, darkening: 0.5).coverage.bytes
    expected.zip(darker) { |share, value| assert_in_delta Math.sqrt([share * 1.5, 1].min) * 255, value, 4 }
    empty = Alhena::Rasterizer.new(width: 3, height: 0).fill(polygon(points), lcd: :rgb, left: 1, top: 2)
    assert_equal [3, 0, 3, 1, 2, ""], [empty.width, empty.height, empty.channels, empty.left, empty.top, empty.coverage]
    assert_equal 1, Alhena::Rasterizer.new(width: 0, height: 3).fill(polygon(points)).channels
  end

  def test_curves_follow_their_formulas
    random = Random.new(3)
    15.times do
      points = Array.new(4) { Array.new(2) { random.rand * 9 - 1 } }
      power = ->(t, *weights) { weights.zip(points).map { |weight, point| point.map { |value| value * weight } }.transpose.map(&:sum) }
      steps = (0..250).map { |step| step / 250.0 }
      quadratic = steps.map { |t| power.call(t, (1 - t)**2, 2 * t * (1 - t), t * t) }
      cubic = steps.map { |t| power.call(t, (1 - t)**3, 3 * t * (1 - t)**2, 3 * t * t * (1 - t), t**3) }
      raster = ->(tolerance) { Alhena::Rasterizer.new(width: 8, height: 8, tolerance: tolerance) }
      start = Alhena::Outline.new.move_to(*points[0])
      paths = [[quadratic, Alhena::Outline.new.append(start).quad_to(*points[1], *points[2])], [cubic, Alhena::Outline.new.append(start).cubic_to(*points[1], *points[2], *points[3])]]
      paths.each do |line, path|
        exact = coverage([line], 8, 8)
        [[0.0005, 1], [0.25, 0.45 * 255]].each do |tolerance, limit|
          exact.zip(raster.call(tolerance).fill(path).coverage.bytes) { |share, value| assert_in_delta share * 255, value, limit }
        end
        # The point after a curve and the one after closing it are where the next line starts.
        [path, Alhena::Outline.new.append(path).close].zip([line.last, line.first]) do |base, from|
          longer = Alhena::Outline.new.append(base).line_to(4, 9)
          shape = base.commands.last == :close ? [line, [from, [4, 9]]] : [line + [[4, 9]]]
          coverage(shape, 8, 8).zip(raster.call(0.0005).fill(longer).coverage.bytes) { |share, value| assert_in_delta share * 255, value, 1.5 }
        end
      end
    end
  end

  def test_downsampling_joins_scaled_outlines
    shapes = [[[0, 0], [20, 2], [8, 16]], [[10, 10], [30, 12], [18, 28]]]
    raster = Alhena::Rasterizer.new(width: 100, height: 100)
    paths = shapes.map { |points| polygon(points) }
    bitmap = raster.fill_downsampled(paths, scale: 0.25, width: 8, height: 7)
    assert_equal [8, 7], [bitmap.width, bitmap.height]
    assert_coverage coverage(shapes.map { |points| points.map { |point| point.map { |value| value * 0.25 } } }, 8, 7), bitmap
    assert_coverage coverage(shapes, 9, 9), raster.fill_downsampled(paths.each, scale: 1, width: 9, height: 9)
    assert_equal shapes.map(&:flatten), paths.map(&:coordinates)
    [0, -1, Float::NAN, Complex(1, 0), "1"].each { |scale| assert_raises(ArgumentError, scale.inspect) { raster.fill_downsampled(paths, scale: scale, width: 1, height: 1) } }
    assert_raises(ArgumentError) { raster.fill_downsampled(paths.first, scale: 1, width: 1, height: 1) }
    assert_raises(ArgumentError) { raster.fill_downsampled(5, scale: 1, width: 1, height: 1) }
  end

  def test_dimensions_and_tolerance_are_checked
    [[-1, 1], [1, -1], [1.5, 1], [4097, 4096], [16_777_217, 0]].each { |width, height| assert_raises(ArgumentError) { Alhena::Rasterizer.new(width: width, height: height) } }
    [0, -1, Float::NAN, Float::INFINITY, nil].each { |tolerance| assert_raises(ArgumentError) { Alhena::Rasterizer.new(width: 1, height: 1, tolerance: tolerance) } }
    assert Alhena::Rasterizer.new(width: 4096, height: 4096)
    assert Alhena::Rasterizer.new(width: 0, height: 16_777_216)
  end

  def test_outlines_check_and_describe_their_points
    path = Alhena::Outline.new
    assert_equal [0, 0, 0, 0], path.bounds
    assert_raises(ArgumentError) { path.line_to(1, 2) }
    assert_same path, path.move_to(1, 2).quad_to(3, -4, 5, 6).cubic_to(1, 9, 2, 3, 4, 5).close
    assert_equal [1.0, -4.0, 5.0, 9.0], path.bounds
    assert_equal [[:move_to, 1.0, 2.0], [:quad_to, 3.0, -4.0, 5.0, 6.0], [:cubic_to, 1.0, 9.0, 2.0, 3.0, 4.0, 5.0], :close], path.each.to_a
    assert_same path, path.each { nil }
    [Float::NAN, "1", nil].each { |value| assert_raises(ArgumentError) { path.line_to(1, value) } }
    [[1, 0, 0, 1, 0], [1, 0, 0, 1, 0, Float::NAN], [1, 0, 0, 1, 0, "1"]].each { |matrix| assert_raises(ArgumentError) { path.transform(matrix) } }
    [0, -1, Float::NAN, "1"].each { |tolerance| assert_raises(ArgumentError) { path.to_quadratic(tolerance: tolerance) } }
  end

  def test_quadratic_curves_stay_close_to_the_cubic_one
    points = [[0, 0], [100, 300], [-150, 200], [120, -40]]
    bezier = ->(t, all) { all.length == 1 ? all[0] : bezier.call(t, all.each_cons(2).map { |a, b| a.zip(b).map { |u, v| u + (v - u) * t } }) }
    cubic = (0..1_000).map { |step| bezier.call(step / 1_000.0, points) }
    distance = lambda do |x, y|
      cubic.each_cons(2).map do |(ax, ay), (bx, by)|
        share = (((x - ax) * (bx - ax) + (y - ay) * (by - ay)) / ((bx - ax)**2 + (by - ay)**2)).clamp(0, 1)
        Math.hypot(ax + (bx - ax) * share - x, ay + (by - ay) * share - y)
      end.min
    end
    path = Alhena::Outline.new.move_to(*points[0]).cubic_to(*points.drop(1).flatten).line_to(5, 5).close
    counts = [20, 0.25, 0.01].map do |tolerance|
      reduced = path.to_quadratic(tolerance: tolerance).each.to_a
      assert_equal [[:move_to, 0.0, 0.0], [:line_to, 5.0, 5.0], :close], reduced.reject { |command, *| command == :quad_to }
      curves = reduced.select { |command, *| command == :quad_to }.map { |_, *values| values.each_slice(2).to_a }
      from = points[0]
      worst = curves.map do |control, to|
        middle = [0.2, 0.5, 0.8].map { |t| bezier.call(t, [from, control, to]) }
        from = to
        middle.map { |point| distance.call(*point) }.max
      end.max
      assert_operator worst, :<=, tolerance + 0.001
      assert_equal points.last, curves.last.last
      curves.length
    end
    assert_equal counts.sort.uniq, counts
    assert_equal path.to_quadratic(tolerance: 0.25).coordinates, path.to_quadratic.coordinates
  end

  def test_bitmaps_and_caches_check_their_arguments
    [[-1, 1, "", 1], [1, 1, "", 1], [1, 1, "a", 2], [1.0, 1, "a", 1], [1, 1, "aa", 1]].each do |width, height, bytes, channels|
      assert_raises(ArgumentError) { Alhena::Bitmap.new(width: width, height: height, coverage: bytes, channels: channels) }
    end
    bitmap = Alhena::Bitmap.new(width: 3, height: 2, coverage: [0, 128, 255, 26, 60, 200].pack("C*"))
    assert_equal " +@\n.:#", bitmap.to_ascii
    assert_equal "abb\naab", bitmap.to_ascii(ramp: "ab")
    assert_equal ":@", Alhena::Bitmap.new(width: 2, height: 1, channels: 3, coverage: [0, 30, 151, 255, 255, 255].pack("C*")).to_ascii
    assert_raises(ArgumentError) { bitmap.to_ascii(ramp: "") }
    [{capacity: 0}, {capacity: 1.5}, {max_bytes: 0}, {max_bytes: 1.5}].each { |options| assert_raises(ArgumentError) { Alhena::Cache.new(**options) } }
    [Float::NAN, "1"].each { |value| assert_raises(ArgumentError) { Alhena::Cache.new.rasterize(font, 36, size: 9, subpixel_x: value) } }
  end

  def test_caches_forget_the_oldest_glyphs
    face = font
    sizes = [36, 37, 38].map { |glyph| face.rasterize(glyph, size: 20).coverage.bytesize }
    cache = Alhena::Cache.new(max_bytes: sizes[0] + sizes[1])
    first = cache.rasterize(face, 36, size: 20)
    cache.rasterize(face, 37, size: 20)
    assert_equal [2, sizes[0] + sizes[1]], [cache.size, cache.bytesize]
    cache.rasterize(face, 38, size: 20)
    refute_same first, cache.rasterize(face, 36, size: 20)
    assert_operator cache.bytesize, :<=, sizes[0] + sizes[1]
    assert_equal 4096, Alhena::Cache.new.capacity

    cache = Alhena::Cache.new
    assert_same cache, cache.prewarm(face, "AB", size: 20)
    assert_equal [2, sizes[0] + sizes[1]], [cache.size, cache.bytesize]
    [{size: 21}, {size: 20, subpixel_x: 0.5}, {size: 20, gamma: 2.0}].each { |options| cache.rasterize(face, 36, **options) }
    assert_equal 5, cache.size
    assert_equal face.rasterize(36, size: 20, subpixel_x: 0.5).coverage, cache.rasterize(face, 36, size: 20, subpixel_x: 0.45).coverage
    assert_equal 5, cache.size
    assert_equal [cache, 0, 0], [cache.clear, cache.size, cache.bytesize]
  end
end
