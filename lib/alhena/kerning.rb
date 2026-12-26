# frozen_string_literal: true

module Alhena
  # Horizontal pair adjustments from the GPOS kern feature or the older kern table.
  class Kerning
    # Malformed offsets may overlap, so table sizes alone do not bound the work.
    MAX_ENTRIES = 16_384
    X_ADVANCE = 0x0004
    X_ADVANCE_DEVICE = 0x0040
    private_constant :MAX_ENTRIES, :X_ADVANCE, :X_ADVANCE_DEVICE

    def initialize(gpos: nil, kern: nil, store: nil)
      @data, @store = gpos || kern, store
      # Every script's lookups apply; they cover the glyphs of that script only.
      @lookups = gpos ? pair_lookups : []
      @legacy = kern && @lookups.empty?
      @data = kern if @legacy
      @lookups = legacy_subtables if @legacy
    end

    def empty? = @lookups.empty?

    # The change in the left glyph's advance, in font units.
    def value(left, right)
      return @lookups.sum { |subtable| legacy_value(subtable, left, right) } if @legacy

      @lookups.sum { |subtables| first_value(subtables, left, right) }
    end

    private

    def entries(offset, count)
      @entries = (@entries || 0) + count
      raise InvalidFont, "kerning table exceeds work limit" if @entries > MAX_ENTRIES
      @data.validate_bounds(offset, count * 2)
      count.times.map { |index| @data.u16(offset + index * 2) }
    end

    def pair_lookups
      features, lookups = @data.u16(6), @data.u16(8)
      count = @data.u16(features)
      @data.validate_bounds(features + 2, count * 6)
      indexes = count.times.flat_map do |index|
        at = features + 2 + index * 6
        next [] unless @data.bytes(at, 4) == "kern"
        feature = features + @data.u16(at + 4)
        entries(feature + 4, @data.u16(feature + 2))
      end
      indexes.uniq.sort.filter_map do |index|
        raise InvalidFont, "kerning lookup out of range" if index >= @data.u16(lookups)
        lookup = lookups + @data.u16(lookups + 2 + index * 2)
        type = @data.u16(lookup)
        next unless [2, 9].include?(type)
        subtables = entries(lookup + 6, @data.u16(lookup + 4)).map { |offset| lookup + offset }
        subtables = subtables.filter_map { |at| at + @data.u32(at + 4) if @data.u16(at + 2) == 2 } if type == 9
        subtables unless subtables.empty?
      end
    end

    def first_value(subtables, left, right)
      subtables.each do |offset|
        value = pair_value(offset, left, right)
        return value if value
      end
      0
    end

    # nil when the subtable does not cover the pair, so that the next one applies.
    def pair_value(at, left, right)
      format, coverage, first, second = @data.u16(at), @data.u16(at + 2), @data.u16(at + 4), @data.u16(at + 6)
      index = coverage_index(at + coverage, left) or return
      first_size, stride = value_size(first), value_size(first) + value_size(second)
      # Device offsets start at the pair set in format 1 and at the subtable in format 2.
      base = at
      record = case format
      when 1
        return if index >= @data.u16(at + 8)
        base = at + @data.u16(at + 10 + index * 2)
        pair = search(base + 2, @data.u16(base), 2 + stride, right) or return
        pair + 2
      when 2
        classes = @data.u16(at + 14)
        row, column = glyph_class(at + @data.u16(at + 8), left), glyph_class(at + @data.u16(at + 10), right)
        return if row >= @data.u16(at + 12) || column >= classes
        at + 16 + (row * classes + column) * stride
      else return
      end
      first_size.zero? ? 0 : advance(base, record, first)
    end

    def value_size(format) = (format & 0xff).digits(2).sum * 2

    def advance(base, record, format)
      value = format & X_ADVANCE == 0 ? 0 : @data.i16(record + value_size(format & (X_ADVANCE - 1)))
      return value unless @store && format & X_ADVANCE_DEVICE != 0

      device = @data.u16(record + value_size(format & (X_ADVANCE_DEVICE - 1)))
      return value if device.zero? || @data.u16(base + device + 4) != 0x8000
      value + @store.delta(@data.u16(base + device), @data.u16(base + device + 2))
    end

    def coverage_index(at, glyph)
      if @data.u16(at) == 1
        found = search(at + 4, @data.u16(at + 2), 2, glyph)
        found && (found - at - 4) / 2
      else
        range = search_range(at + 4, @data.u16(at + 2), glyph)
        range && @data.u16(range + 4) + glyph - @data.u16(range)
      end
    end

    def glyph_class(at, glyph)
      if @data.u16(at) == 1
        index = glyph - @data.u16(at + 2)
        index.between?(0, @data.u16(at + 4) - 1) ? @data.u16(at + 6 + index * 2) : 0
      else
        range = search_range(at + 4, @data.u16(at + 2), glyph)
        range ? @data.u16(range + 4) : 0
      end
    end

    # The offset of the record whose first field is the key.
    def search(at, count, stride, key)
      index = (0...count).bsearch { |entry| @data.u16(at + entry * stride) >= key } or return
      record = at + index * stride
      record if @data.u16(record) == key
    end

    def search_range(at, count, glyph)
      index = (0...count).bsearch { |entry| @data.u16(at + entry * 6 + 2) >= glyph } or return
      record = at + index * 6
      record if @data.u16(record) <= glyph
    end

    # Microsoft and Apple tables differ only in their headers.
    def legacy_subtables
      apple = @data.u16(0) == 1
      count, at = apple ? [@data.u32(4), 8] : [@data.u16(2), 4]
      raise InvalidFont, "kerning table exceeds work limit" if count > MAX_ENTRIES
      count.times.filter_map do
        length, coverage = apple ? [@data.u32(at), @data.u16(at + 4)] : [@data.u16(at + 2), @data.u16(at + 4)]
        # Horizontal values that are not minimums, cross-stream, or varied.
        plain = apple ? coverage & 0xe000 == 0 : coverage & 0x0007 == 1
        format = apple ? coverage & 0xff : coverage >> 8
        start, header = at, apple ? 8 : 6
        at += length
        [format, start, start + header] if plain && [0, 2, 3].include?(format)
      end
    end

    def legacy_value((format, start, at), left, right)
      case format
      when 0 then listed_value(at + 8, @data.u16(at), left << 16 | right)
      when 2
        # Class values are byte offsets from the start of the subtable.
        offset = class_offset(start + @data.u16(at + 2), left) + class_offset(start + @data.u16(at + 4), right)
        offset < @data.u16(at + 6) ? 0 : @data.i16(start + offset)
      else indexed_value(at, left, right)
      end
    end

    def listed_value(at, count, key)
      index = (0...count).bsearch { |entry| @data.u32(at + entry * 6) >= key }
      index && @data.u32(at + index * 6) == key ? @data.i16(at + index * 6 + 4) : 0
    end

    def class_offset(at, glyph)
      index = glyph - @data.u16(at)
      index.between?(0, @data.u16(at + 2) - 1) ? @data.u16(at + 4 + index * 2) : 0
    end

    # One byte per glyph names its class, and one per pair of classes names the value.
    def indexed_value(at, left, right)
      glyphs, values, lefts, rights = @data.u16(at), @data.u8(at + 2), @data.u8(at + 3), @data.u8(at + 4)
      return 0 if left >= glyphs || right >= glyphs
      classes = at + 6 + values * 2
      row, column = @data.u8(classes + left), @data.u8(classes + glyphs + right)
      return 0 if row >= lefts || column >= rights
      index = @data.u8(classes + glyphs * 2 + row * rights + column)
      index < values ? @data.i16(at + 6 + index * 2) : 0
    end
  end

  class Font
    # The adjustment between two glyphs, usually negative: 0 without kerning data.
    def kerning(left, right, size: units_per_em)
      validate_glyph(left)
      validate_glyph(right)
      pair_kerning(left, right) * scale_factor(size)
    end

    private

    def pair_kerning(left, right)
      cache = (@pair_kerning ||= {})
      key = left << 16 | right
      cached = cache[key]
      return cached if cached
      result = kerning_table.empty? ? 0 : kerning_table.value(left, right)
      cache.shift if cache.length >= LOOKUP_CACHE_SIZE
      cache[key] = result
    end

    def kerning_table
      @kerning_table ||= begin
        gpos, kern = %w[GPOS kern].map { |tag| table(tag) if @tables.key?(tag) }
        gdef = table("GDEF") if gpos && variable? && @tables.key?("GDEF")
        store = gdef.u32(14) if gdef && gdef.u16(2) >= 3
        Kerning.new(gpos: gpos, kern: kern,
          store: store&.positive? ? VariationStore.new(gdef, store, normalized_coordinates) : nil)
      end
    end
  end
end
