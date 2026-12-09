# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "zlib"

# Contact sheets of converted pictures (Sprites::Image), to look at a
# conversion without running the guest: each picture pixel is drawn
# PIXEL screen pixels square, as lisp/sprites.lisp draws it, its outline
# white, the rest of its mask black, and the background dark grey so the
# mask shows. A sheet is rows of cells left to right, bottom-aligned,
# written as an 8-bit greyscale PNG.
module SpriteSheet
  PIXEL = 2
  GAP = 8
  INK = 255
  HOLE = 0
  BACK = 48

  module_function

  # The sheet of ROWS (non-empty arrays of Images) as rows of grey levels.
  def sheet(rows)
    strips = rows.map { strip(_1) }
    width = strips.map { _1.first.size }.max + (2 * GAP)
    blank = [BACK] * width
    pad = ->(line) { ([BACK] * GAP) + line + ([BACK] * (width - GAP - line.size)) }
    ([blank] * GAP) + strips.flat_map { |strip| strip.map(&pad) + ([blank] * GAP) }
  end

  # The PNG file of grey LINES (rows of 0..255, all one length).
  def png(lines)
    chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
    raw = lines.map { |line| [0, *line].pack("C*") }.join
    "\x89PNG\r\n\x1a\n".b + chunk["IHDR", [lines.first.size, lines.size, 8, 0, 0, 0, 0].pack("NNCCCCC")] +
      chunk["IDAT", Zlib::Deflate.deflate(raw, 9)] + chunk["IEND", ""]
  end

  # One row of cells as lines, the cells bottom-aligned.
  def strip(items)
    cells = items.map { cell(_1) }
    height = cells.map(&:size).max
    cells.map { |c| ([[BACK] * c.first.size] * (height - c.size)) + c }
         .transpose.map { |parts| parts.flat_map { _1 + ([BACK] * GAP) } }
  end

  def cell(image) =
    image.rows.zip(image.mask).flat_map do |row, mask|
      line = row.zip(mask).flat_map { |bit, opaque| [grey(bit, opaque)] * PIXEL }
      [line] * PIXEL
    end

  def grey(bit, opaque)
    return INK if bit

    opaque ? HOLE : BACK
  end
end
