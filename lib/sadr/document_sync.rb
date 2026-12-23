# frozen_string_literal: true

module Sadr
  module DocumentSync
    LINE_BREAK = /\r\n?|\n/n

    module_function

    # Lines and characters past the end clamp, as LSP defines for positions.
    def byte_range(text, range)
      bytes = text.b
      line_break = bytes.include?("\r") ? LINE_BREAK : "\n"
      first_line = skip_lines(bytes, 0, range.start.line, line_break)
      last_line = skip_lines(bytes, first_line, range.end.line - range.start.line, line_break)
      first = column_offset(text, bytes, first_line, range.start.character, line_break)
      last = column_offset(text, bytes, last_line, range.end.character, line_break)
      first...last
    end

    def skip_lines(bytes, offset, count, line_break)
      count.times do
        start = bytes.index(line_break, offset)
        return bytes.bytesize unless start

        offset = start + (bytes.getbyte(start) == 13 && bytes.getbyte(start + 1) == 10 ? 2 : 1)
      end
      offset
    end

    def column_offset(text, bytes, start, character, line_break)
      line = text.byteslice(start, (bytes.index(line_break, start) || bytes.bytesize) - start)
      return start + [character, line.bytesize].min if line.ascii_only?

      units = 0
      line.each_char do |char|
        break if units >= character

        units += char.bytesize == 4 ? 2 : 1
        start += char.bytesize
      end
      raise Error, "position splits a surrogate pair" if units > character

      start
    end

    private_class_method :skip_lines, :column_offset
  end
  private_constant :DocumentSync
end
