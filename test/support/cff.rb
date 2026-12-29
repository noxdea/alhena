# frozen_string_literal: true

# Builds small CFF programs, so that a test can choose every table in them.
module CFFFixture
  OPERATORS = {hstem: 1, vstem: 3, vmoveto: 4, rlineto: 5, hlineto: 6, vlineto: 7, rrcurveto: 8, callsubr: 10, return: 11,
    endchar: 14, vsindex: 15, blend: 16, hstemhm: 18, hintmask: 19, cntrmask: 20, rmoveto: 21, hmoveto: 22, vstemhm: 23,
    rcurveline: 24, rlinecurve: 25, vvcurveto: 26, hhcurveto: 27, callgsubr: 29, vhcurveto: 30, hvcurveto: 31,
    dotsection: 1200, and: 1203, or: 1204, not: 1205, abs: 1209, add: 1210, sub: 1211, div: 1212, neg: 1214, eq: 1215,
    drop: 1218, put: 1220, get: 1221, ifelse: 1222, random: 1223, mul: 1224, sqrt: 1226, dup: 1227, exch: 1228, index: 1229,
    roll: 1230, hflex: 1234, flex: 1235, hflex1: 1236, flex1: 1237}.freeze

  # A Type 2 charstring of numbers, operator names, and strings with raw bytes.
  def charstring(*items)
    items.map do |item|
      case item
      when Symbol then cff_operator(OPERATORS.fetch(item))
      when String then item.b
      when Float then "\xff".b + [(item * 65_536).round].pack("l>")
      else cff_integer(item)
      end
    end.join.b
  end

  def cff_operator(number) = (number >= 1200 ? [12, number - 1200] : [number]).pack("C*")

  def cff_integer(value)
    case value
    when -107..107 then [value + 139].pack("C")
    when 108..1131 then [247 + (value - 108) / 256, (value - 108) % 256].pack("C2")
    when -1131..-108 then [251 + (-value - 108) / 256, (-value - 108) % 256].pack("C2")
    when -32_768..32_767 then "\x1c".b + [value].pack("s>")
    else "\x1d".b + [value].pack("l>")
    end
  end

  # Strings are real numbers, whose digits are written as they are.
  def cff_real(text)
    digits = "#{text.downcase.gsub("e-", "c").tr("e.", "ba").tr("-", "e")}f"
    "\x1e".b + [digits.length.odd? ? "#{digits}f" : digits].pack("H*")
  end

  def cff_dict(entries)
    entries.map { |operator, operands| operands.map { |value| value.is_a?(String) ? cff_real(value) : cff_integer(value) }.join.b + cff_operator(operator) }.join.b
  end

  def cff_index(items, width: 2, count: "n")
    return [0].pack(count) if items.empty?

    offsets = items.each_with_object([1]) { |item, all| all << all.last + item.bytesize }
    [items.length].pack(count) + [width].pack("C") + offsets.map { |offset| [offset].pack("N")[-width, width] }.join + items.join.b
  end

  # fonts are [private DICT, local subroutines, FontMatrix]. More than one, or select, makes a CID-keyed font.
  def cff(glyphs, fonts: [[{}, []]], select: nil, charset: nil, global: [], top: {}, strings: [], width: 2)
    cid = !!select
    offsets = Hash.new(100_000) # Above 32,767, so that the size of the DICT never changes.
    2.times do
      entries = (cid ? {1230 => [391, 392, 0]} : {}).merge(top)
      entries = {15 => [offsets[:charset]]}.merge(entries) if charset
      entries[17] = [offsets[:glyphs]]
      entries.merge!(1236 => [offsets[:fonts]], 1237 => [offsets[:select]]) if cid
      entries[18] = [offsets[:size0], offsets[:private0]] unless cid
      data = "\x01\x00\x04\x04".b + cff_index(["Test"]) + cff_index([cff_dict(entries)]) + cff_index(strings) + cff_index(global)
      add_cff_tables(data.ljust(40_000, "\0"), offsets, fonts, charset: charset, select: select, dicts: cid) { cff_index(glyphs, width: width) }
      @cff = data.ljust(40_000, "\0") + @tables
    end
    Alhena::Binary.new(@cff)
  end

  # A CFF2 table; store is an item variation store.
  def cff2(glyphs, fonts: [[{}, []]], select: nil, global: [], top: {}, store: nil)
    offsets = Hash.new(100_000)
    2.times do
      entries = {17 => [offsets[:glyphs]], 1236 => [offsets[:fonts]]}.merge(top)
      entries[1237] = [offsets[:select]] if select
      entries[24] = [offsets[:store]] if store
      dictionary = cff_dict(entries)
      data = [2, 0, 5, dictionary.bytesize].pack("C3n") + dictionary + cff_index(global, count: "N")
      add_cff_tables(data.ljust(40_000, "\0"), offsets, fonts, count: "N", select: select, store: store && [store.bytesize].pack("n") + store, dicts: true) { cff_index(glyphs, count: "N") }
      @cff = data.ljust(40_000, "\0") + @tables
    end
    Alhena::Binary.new(@cff)
  end

  private

  def add_cff_tables(data, offsets, fonts, dicts:, count: "n", **tables)
    @tables = +"".b
    add = lambda do |key, bytes|
      offsets[key] = data.bytesize + @tables.bytesize
      @tables << bytes
    end
    fonts.each_with_index do |(settings, subrs), index|
      plain = cff_dict(settings)
      subrs_offset = "\x1c".b + [plain.bytesize + 4].pack("n") + "\x13".b
      offsets[:"size#{index}"] = plain.bytesize + (subrs.empty? ? 0 : 4)
      add.call(:"private#{index}", subrs.empty? ? plain : plain + subrs_offset)
      @tables << cff_index(subrs, count: count) unless subrs.empty?
    end
    tables.each { |key, bytes| add.call(key, bytes) if bytes }
    if dicts
      entries = fonts.each_with_index.map do |(_, _, matrix), index|
        cff_dict({1207 => matrix, 18 => [offsets[:"size#{index}"], offsets[:"private#{index}"]]}.compact)
      end
      add.call(:fonts, cff_index(entries, count: count))
    end
    add.call(:glyphs, yield)
  end
end
