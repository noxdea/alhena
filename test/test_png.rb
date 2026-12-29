# frozen_string_literal: true

require_relative "test_helper"
require "zlib"

# Encodes images in every PNG format and compares the decoded pixels.
class PNGTest < Minitest::Test
  CHANNELS = {0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}.freeze
  FORMATS = {0 => [1, 2, 4, 8, 16], 2 => [8, 16], 3 => [1, 2, 4, 8], 4 => [8, 16], 6 => [8, 16]}.flat_map { |color, depths| depths.map { |depth| [color, depth] } }.freeze
  # The pass of every pixel in each 8 by 8 block, as the specification prints it.
  ADAM7 = %w[16462646 77777777 56565656 77777777 36463646 77777777 56565656 77777777].map { |row| row.each_char.map(&:to_i) }.freeze

  def chunk(type, bytes = "") = [bytes.bytesize].pack("N") + type.b + bytes.b + [Zlib.crc32(type.b + bytes.b)].pack("N")

  def png(*chunks) = Alhena::PNG::SIGNATURE + chunks.join.b

  def header(width, height, depth, color, compression: 0, filter: 0, interlace: 0)
    chunk("IHDR", [width, height, depth, color, compression, filter, interlace].pack("N2C5"))
  end

  # rows hold the samples of every pixel; filters go round the five types.
  def scanlines(rows, depth, channels)
    size = [channels * depth / 8, 1].max
    previous = nil
    rows.each_with_index.map do |row, y|
      bytes = [row.flatten.map { |sample| sample.to_s(2).rjust(depth, "0") }.join].pack("B*").bytes
      previous ||= [0] * bytes.length
      filtered = bytes.each_index.map do |i|
        left, up, corner = i < size ? 0 : bytes[i - size], previous[i], i < size ? 0 : previous[i - size]
        nearest = [left, up, corner].min_by.with_index { |value, order| [(left + up - corner - value).abs, order] }
        (bytes[i] - [0, left, up, (left + up) / 2, nearest][y % 5]) & 255
      end
      previous = bytes
      [y % 5, *filtered].pack("C*")
    end.join
  end

  def image(rows, depth, color, interlace:, extra: [])
    width, height = rows.first.length, rows.length
    passes = if interlace
      (1..7).map { |pass| rows.each_with_index.map { |row, y| row.each_with_index.filter_map { |pixel, x| pixel if ADAM7[y % 8][x % 8] == pass } }.reject(&:empty?) }
    else
      [rows]
    end
    data = Zlib.deflate(passes.map { |pass| scanlines(pass, depth, CHANNELS[color]) }.join)
    png(header(width, height, depth, color, interlace: interlace ? 1 : 0), *extra, chunk("IDAT", data[0, 5]), chunk("IDAT", data[5..]), chunk("IEND"))
  end

  def rgba(pixel, depth, color, palette, transparent)
    if color == 3
      [*palette[pixel[0]], transparent.fetch(pixel[0], 255)]
    else
      values = pixel.map { |sample| color.zero? ? (sample * 255.0 / (2**depth - 1)).round : sample >> depth - 8 }
      alpha = [4, 6].include?(color) ? values.pop : pixel == transparent ? 0 : 255
      [*(values.length == 1 ? values * 3 : values), alpha]
    end
  end

  def test_every_format_filter_and_pass
    random = Random.new(5)
    FORMATS.each do |color, depth|
      [[1, 1], [3, 2], [5, 9], [9, 6], [2, 8]].each_with_index do |(width, height), index|
        rows = Array.new(height) { Array.new(width) { Array.new(CHANNELS[color]) { random.rand(2**depth) } } }
        palette = Array.new(2**depth) { Array.new(3) { random.rand(256) } } if color == 3
        transparent = index.even? ? nil : color == 3 ? Array.new(2**depth / 2) { random.rand(256) } : rows[0][0]
        extra = []
        extra << chunk("PLTE", palette.flatten.pack("C*")) if palette
        extra << chunk("tRNS", transparent.pack(color == 3 ? "C*" : "n*")) if transparent && color < 4
        extra << chunk("teXt", "Comment")
        expected = rows.flatten(1).flat_map { |pixel| rgba(pixel, depth, color, palette, transparent || []) }
        [false, true].each do |interlace|
          result = Alhena::PNG.decode(image(rows, depth, color, interlace: interlace, extra: extra))
          assert_equal [width, height, expected], [*result.take(2), result.last.bytes], [color, depth, width, height, interlace].inspect
        end
      end
    end
  end

  def test_malformed_files_are_rejected
    data = chunk("IDAT", Zlib.deflate("\0\7"))
    valid = [header(1, 1, 8, 0), data, chunk("IEND")]
    assert_equal [1, 1, [7, 7, 7, 255]], Alhena::PNG.decode(png(*valid, "trailing bytes")).then { |width, height, pixels| [width, height, pixels.bytes] }
    [
      "", "GIF89a00", Alhena::PNG::SIGNATURE, png(*valid.take(2)), png(data, chunk("IEND")), png(chunk("gAMA"), *valid), png(chunk("IHDR", "\0" * 12), *valid.drop(1)),
      png(header(1, 1, 8, 0), chunk("IEND")), png(header(1, 1, 8, 0), chunk("IDAT", "garbage"), chunk("IEND")), png(header(1, 1, 8, 0), chunk("IDAT", Zlib.deflate("\0\7")[0..-2]), chunk("IEND")),
      *["\0", "\0\7\7", "\5\7", ""].map { |raw| png(header(1, 1, 8, 0), chunk("IDAT", Zlib.deflate(raw)), chunk("IEND")) }, png(*valid)[0..-2],
      png(header(0, 1, 8, 0), *valid.drop(1)), png(header(1, 0, 8, 0), *valid.drop(1)), png(header(4097, 4096, 8, 0), *valid.drop(1)),
      png(header(1, 1, 8, 3), *valid.drop(1)), png(header(1, 1, 8, 3), chunk("PLTE", "\1\2\3" * 7), *valid.drop(1)), png(header(1, 1, 8, 3), chunk("PLTE", "\1\2\3" * 7 + "\1\2"), *valid.drop(1))
    ].each { |bytes| assert_raises(Alhena::InvalidFont, bytes.inspect) { Alhena::PNG.decode(bytes.b) } }
    [
      png(valid[0], chunk("NEWC"), *valid.drop(1)), *[[4, 2], [8, 1], [16, 3], [2, 6], [1, 4], [3, 0], [8, 5]].map { |depth, color| png(header(1, 1, depth, color), *valid.drop(1)) },
      png(header(1, 1, 8, 0, compression: 1), *valid.drop(1)), png(header(1, 1, 8, 0, filter: 1), *valid.drop(1)), png(header(1, 1, 8, 0, interlace: 2), *valid.drop(1))
    ].each { |bytes| assert_raises(Alhena::UnsupportedFont, bytes.inspect) { Alhena::PNG.decode(bytes) } }
  end
end
