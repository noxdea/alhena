# frozen_string_literal: true

module Alhena
  class CFF
    class Subsetter
      STRING_OPERATORS = [0, 1, 2, 3, 4, 1200, 1221, 1222, 1238].freeze
      private_constant :STRING_OPERATORS

      def initialize(glyphs, data:, version:, top:, top_dictionary_entries:, name_objects:, strings:,
                     global_subrs:, charstrings:, private_records:, font_dictionaries:, units_per_em:,
                     font_dict_index:, subroutine_calls:)
        @glyphs, @data, @version, @top = glyphs, data, version, top
        @top_dictionary_entries, @name_objects, @strings = top_dictionary_entries, name_objects, strings
        @global_subrs, @charstrings, @private_records = global_subrs, charstrings, private_records
        @font_dictionaries, @units_per_em = font_dictionaries, units_per_em
        @font_dict_index, @subroutine_calls = font_dict_index, subroutine_calls
      end

      def build
        raise UnsupportedFont, "CFF subsetting requires CFF1" unless @version == 1
        raise UnsupportedFont, "CID-keyed CFF subsetting is unsupported" if @top.key?(1230) || @top.key?(1236) || @top.key?(1237)
        raise UnsupportedFont, "CFF predefined charsets cannot be subset" if @top.fetch(15, [0]).first < 3
        raise UnsupportedFont, "custom CFF encodings cannot be subset" if @top.fetch(16, [0]).first > 1
        raise ArgumentError, "glyphs must be a nonempty Array" unless @glyphs.is_a?(Array) && !@glyphs.empty?
        raise ArgumentError, "CFF glyph out of range" unless @glyphs.all? { |glyph| glyph.is_a?(Integer) && glyph.between?(0, @charstrings.length - 1) }

        glyphs = @glyphs.uniq.sort
        raise ArgumentError, "CFF subset must include glyph 0" unless glyphs.first.zero?
        private_record = @private_records.first
        name_index, string_index = encode_index(@name_objects), encode_index(@strings)
        used_globals, used_locals = used_subroutines(glyphs)
        global_subrs_index = encode_index(prune(@global_subrs, used_globals))
        charstrings_index = encode_index(glyphs.map { |glyph| @charstrings.fetch(glyph) })
        charset = subset_charset(glyphs)
        local_subrs = private_record ? prune(private_record[:subrs], used_locals[0]) : []
        has_local_subrs = private_record && private_record[:entries].any? { |operator, _| operator == 19 }
        local_subrs_index = has_local_subrs ? encode_index(local_subrs) : "".b
        private_dictionary = encode_private_dictionary(private_record, has_local_subrs)
        header = @data.bytes(0, @data.u8(2))
        base_offset = header.bytesize + name_index.bytesize + string_index.bytesize + global_subrs_index.bytesize
        charset_offset = charstrings_offset = private_offset = 0

        12.times do
          top_index = encode_index([encode_top_dictionary(charset_offset, charstrings_offset, private_offset, private_dictionary.bytesize)])
          offsets = [base_offset + top_index.bytesize]
          offsets << offsets[0] + charset.bytesize
          offsets << offsets[1] + charstrings_index.bytesize
          break if offsets == [charset_offset, charstrings_offset, private_offset]

          charset_offset, charstrings_offset, private_offset = offsets
        end

        top_index = encode_index([encode_top_dictionary(charset_offset, charstrings_offset, private_offset, private_dictionary.bytesize)])
        offsets = [base_offset + top_index.bytesize]
        offsets << offsets[0] + charset.bytesize
        offsets << offsets[1] + charstrings_index.bytesize
        raise InvalidFont, "CFF subset offsets did not converge" unless offsets == [charset_offset, charstrings_offset, private_offset]

        header + name_index + top_index + string_index + global_subrs_index + charset +
          charstrings_index + private_dictionary + local_subrs_index
      end

      def build_cid
        raise UnsupportedFont, "CFF CID conversion requires CFF1" unless @version == 1
        raise ArgumentError, "glyphs must be a nonempty Array" unless @glyphs.is_a?(Array) && !@glyphs.empty?
        raise ArgumentError, "CFF glyph out of range" unless @glyphs.all? { |glyph| glyph.is_a?(Integer) && glyph.between?(0, @charstrings.length - 1) }
        raise ArgumentError, "CID 0 must map to glyph 0" unless @glyphs.first.zero?
        raise ArgumentError, "CID font cannot exceed 65,536 glyphs" if @glyphs.length > 65_536

        used_globals, used_locals = used_subroutines(@glyphs)
        font_dicts = used_locals.keys.sort
        privates = font_dicts.map { |index| cid_private(index, used_locals[index]) }
        charset = [0].pack("C") + (1...@glyphs.length).to_a.pack("n*")
        charstrings_index = encode_index(@glyphs.map { |glyph| @charstrings.fetch(glyph) })
        selected = font_dicts.each_with_index.to_h
        fd_select = "\0".b + @glyphs.map { |glyph| selected.fetch(@font_dict_index.call(glyph)) }.pack("C*")
        header = @data.bytes(0, @data.u8(2))
        name_index = encode_index(@name_objects)
        string_index = encode_index(dictionary_strings + ["Adobe", "Identity"])
        global_subrs_index = encode_index(prune(@global_subrs, used_globals))
        base_offset = header.bytesize + name_index.bytesize + string_index.bytesize + global_subrs_index.bytesize
        body = [charset, charstrings_index, fd_select]
        offsets = Array.new(5, 0)

        16.times do
          top_index = encode_index([encode_cid_top_dictionary(offsets)])
          fd_array = encode_cid_font_dictionaries(font_dicts, privates, offsets.last)
          current = [base_offset + top_index.bytesize]
          [*body, fd_array].each { |part| current << current.last + part.bytesize }
          return [header, name_index, top_index, string_index, global_subrs_index, *body, fd_array, *privates.flatten].join.b if current == offsets

          offsets = current
        end
        raise InvalidFont, "CFF CID subset offsets did not converge"
      end

      private

      # Subroutine numbers are biased by the INDEX size, so unused entries shrink
      # to a lone return: macOS Quartz drops glyphs when entries are empty.
      # Unreadable charstrings keep every entry.
      def used_subroutines(glyphs)
        globals, locals = {}, {}
        glyphs.uniq.each do |glyph|
          local = (locals[@font_dict_index.call(glyph)] ||= {})
          @subroutine_calls.call(glyph).each { |index| index.negative? ? globals[~index] = true : local[index] = true }
        end
        [globals, locals]
      rescue Error
        locals = glyphs.to_h { |glyph| [@font_dict_index.call(glyph), nil] }
        [nil, locals]
      end

      def prune(subroutines, used)
        return subroutines unless used

        subroutines.each_with_index.map { |bytes, index| used[index] ? bytes : "\x0b".b }
      end

      # CIDs replace glyph names; keep only the strings that dictionaries reference.
      def dictionary_strings
        entries = @top_dictionary_entries + @font_dictionaries.to_a.flatten(1)
        used = entries.filter_map { |operator, operands| operands.last&.last if STRING_OPERATORS.include?(operator) }
        @strings.each_with_index.map { |string, index| used.include?(391 + index) ? string : "".b }
      end

      def cid_private(index, used)
        record = @private_records.fetch(index) { raise InvalidFont, "invalid FDSelect index" }
        has_subrs = record[:entries].any? { |operator, _| operator == 19 }
        [encode_private_dictionary(record, has_subrs), has_subrs ? encode_index(prune(record[:subrs], used)) : "".b]
      end

      def encode_cid_font_dictionaries(indexes, privates, offset)
        encode_index(indexes.zip(privates).map do |index, (dictionary, subrs)|
          entries = @font_dictionaries ? @font_dictionaries.fetch(index) : []
          encoded = encode_dictionary(entries, {18 => [dictionary.bytesize, offset]})
          offset += dictionary.bytesize + subrs.bytesize
          encoded
        end)
      end

      def encode_private_dictionary(record, has_subrs)
        return "".b unless record
        return encode_dictionary(record[:entries], {}) unless has_subrs

        relative_offset = 0
        8.times do
          bytes = encode_dictionary(record[:entries], {19 => [relative_offset]})
          return bytes if bytes.bytesize == relative_offset

          relative_offset = bytes.bytesize
        end
        raise InvalidFont, "CFF private subroutine offset did not converge"
      end

      def encode_dictionary(entries, replacements)
        present = {}
        output = +"".b
        entries.each do |operator, operands|
          if replacements.key?(operator)
            output << replacements.fetch(operator).map { |value| encode_number(value) }.join.b
            present[operator] = true
          else
            operands.each { |raw, _value| output << raw }
          end
          output << encode_operator(operator)
        end
        replacements.each do |operator, values|
          next if present[operator]

          output << values.map { |value| encode_number(value) }.join.b
          output << encode_operator(operator)
        end
        output
      end

      def encode_operator(operator)
        operator >= 1200 ? [12, operator - 1200].pack("C2") : [operator].pack("C")
      end

      def encode_number(value)
        raise InvalidFont, "invalid CFF offset" unless value.is_a?(Integer) && value >= 0
        case value
        when 0..107 then [value + 139].pack("C")
        when 108..1131 then [247 + (value - 108) / 256, (value - 108) % 256].pack("C2")
        when 1132..32767 then [28, value].pack("Cn")
        when 32768..0x7fff_ffff then [29, value].pack("CN")
        else raise InvalidFont, "CFF offset exceeds DICT integer range"
        end
      end

      def encode_index(objects)
        raise UnsupportedFont, "too many CFF INDEX entries" if objects.length > 0xffff
        return [0].pack("n") if objects.empty?

        offsets = [1]
        objects.each { |object| offsets << offsets.last + object.bytesize }
        raise UnsupportedFont, "CFF INDEX exceeds 32-bit offsets" if offsets.last > 0xffff_ffff
        width = offsets.last <= 0xff ? 1 : offsets.last <= 0xffff ? 2 : offsets.last <= 0xff_ffff ? 3 : 4
        encoded_offsets = offsets.map do |offset|
          width.times.map { |index| (offset >> ((width - index - 1) * 8)) & 0xff }.pack("C*")
        end.join.b
        [objects.length].pack("n") + [width].pack("C") + encoded_offsets + objects.join.b
      end

      def subset_charset(glyphs)
        offset = @top.fetch(15).first
        format = @data.u8(offset)
        source_sids = [0]
        glyph = 1
        case format
        when 0
          @data.validate_bounds(offset + 1, (@charstrings.length - 1) * 2)
          source_sids.concat((@charstrings.length - 1).times.map { |index| @data.u16(offset + 1 + index * 2) })
        when 1, 2
          cursor = offset + 1
          while glyph < @charstrings.length
            first = @data.u16(cursor)
            cursor += 2
            left = format == 1 ? @data.u8(cursor) : @data.u16(cursor)
            cursor += format == 1 ? 1 : 2
            (left + 1).times { |index| source_sids[glyph] = first + index; glyph += 1 }
            raise InvalidFont, "CFF charset range exceeds glyph count" if glyph > @charstrings.length
          end
        else
          raise UnsupportedFont, "unsupported CFF charset format"
        end
        raise InvalidFont, "CFF charset does not cover glyphs" unless source_sids.length == @charstrings.length

        selected_sids = glyphs.drop(1).map { |glyph_id| source_sids.fetch(glyph_id) }
        unless selected_sids.all? { |sid| sid.between?(0, 390) || (sid >= 391 && sid - 391 < @strings.length) }
          raise InvalidFont, "CFF charset references an invalid SID"
        end
        [0].pack("C") + selected_sids.pack("n*")
      end

      def encode_top_dictionary(charset_offset, charstrings_offset, private_offset, private_size)
        replacements = {15 => [charset_offset], 17 => [charstrings_offset]}
        replacements[18] = [private_size, private_offset] if @top.key?(18)
        replacements[16] = [@top.fetch(16, [0]).first] if @top.key?(16)
        encode_dictionary(@top_dictionary_entries, replacements)
      end

      def encode_cid_top_dictionary(offsets)
        charset_offset, charstrings_offset, fd_select_offset, fd_array_offset = offsets
        entries = @top_dictionary_entries.reject { |operator, _| [15, 16, 17, 18, 1230, 1234, 1235, 1236, 1237].include?(operator) }
        ros_registry = 391 + @strings.length
        replacements = {15 => [charset_offset], 17 => [charstrings_offset], 1230 => [ros_registry, ros_registry + 1, 0],
          1234 => [@glyphs.length], 1236 => [fd_array_offset], 1237 => [fd_select_offset]}
        # A bare CFF has no head table, so its em must be stated when it is not 1000.
        if @units_per_em != 1000 && !@top.key?(1207) && @font_dictionaries.to_a.flatten(1).none? { |operator, _| operator == 1207 }
          entries += [[1207, [1.0 / @units_per_em, 0, 0, 1.0 / @units_per_em, 0, 0].map { |value| [encode_real(value), value] }]]
        end
        # ROS must be the first operator of a CID-keyed font.
        encode_dictionary([[1230, []], *entries], replacements)
      end

      def encode_real(value)
        digits = format("%.12f", value).sub(/\.?0+\z/, "").tr(".", "a") + "f"
        digits += "f" if digits.length.odd?
        "\x1e".b + [digits].pack("H*")
      end
    end
  end
end
