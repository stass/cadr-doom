# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "wad"
require_relative "sprites"

# The front end's pictures (lisp/menu.lisp): the title screen, the menus'
# and the intermission's words, and Doom's small font, read from a WAD and
# made one bit deep at the screen's own pixels.
#
# Doom draws these on a 320x200 screen; the view is that screen scaled by
# SCALE across and SCALE * Sprites::ASPECT down (768x576), so a picture
# is scaled the same way and drawn at its scaled place. The title is
# dithered (an ordered dither of its brightness, stretched to the full
# range); the words, bright on a dark shadow, are white where they are
# brighter than INK of the picture's brightest, and the small font's
# letters, whose strokes are thinner, where brighter than FONT_INK.
#
# Every picture but the title also has a halo: a mask of the pixels
# within HALO of a letter, on a box HALO larger on each side. The guest
# draws the mask black and then the letters white, so the letters read on
# the title's dither and the rest of the picture's box stays transparent.
module Front
  SCALE = 2.4
  INK = 0.22
  FONT_INK = 0.5
  GAMMA = 0.8
  HALO = 2
  BAYER = [[0, 32, 8, 40, 2, 34, 10, 42], [48, 16, 56, 24, 50, 18, 58, 26],
           [12, 44, 4, 36, 14, 46, 6, 38], [60, 28, 52, 20, 62, 30, 54, 22],
           [3, 35, 11, 43, 1, 33, 9, 41], [51, 19, 59, 27, 49, 17, 57, 25],
           [15, 47, 7, 39, 13, 45, 5, 37], [63, 31, 55, 23, 61, 29, 53, 21]].freeze
  DITHERED = %w[TITLEPIC].freeze
  # The pictures in the order lisp/menu.lisp's *FRONT-NAMES* has them:
  # the title, the main, skill and options menus, the intermission, and
  # the font's characters "!" to "_" (STCFN033 to STCFN095).
  NAMES = (%w[TITLEPIC M_DOOM M_NGAME M_OPTION M_RDTHIS M_QUITG M_NEWG M_SKILL
              M_JKILL M_ROUGH M_HURT M_ULTRA M_NMARE M_SKULL1 M_SKULL2
              M_OPTTTL M_ENDGAM M_MESSG M_MSGON M_MSGOFF
              WIF WIENTER WIOSTK WIOSTI WISCRT2 WITIME WIPAR WIPCNT WICOLON] +
           (0..9).map { "WINUM#{_1}" } + (0..8).map { "WILV0#{_1}" } +
           (33..95).map { format("STCFN%03d", _1) }).freeze
  MAX_WIDTH = 768
  MAX_HEIGHT = 576

  module_function

  # The front file for lisp/menu.lisp from the WAD BYTES.
  def front_file(bytes, source:, notice: nil)
    lumps = Wad.directory(bytes)
    shades = Sprites.brightness(bytes, Sprites.find_lump(lumps, "PLAYPAL"))
    images = NAMES.map do |name|
      picture = Sprites.scale(Sprites.read_picture(bytes, Sprites.find_lump(lumps, name), shades), SCALE)
      raise Wad::Error, "#{name}: #{picture.width}x#{picture.height} scaled, over the view" if
        picture.width > MAX_WIDTH || picture.height > MAX_HEIGHT

      if DITHERED.include?(name) then dither(picture)
      else ink(picture, share: name.start_with?("STCFN") ? FONT_INK : INK)
      end
    end
    encode(tables(images, halos: NAMES.map { DITHERED.include?(_1) ? 0 : HALO }), source, notice)
  end

  # PICTURE's rows of bits: an ordered dither of its brightness, stretched
  # so its darkest 2 percent are black and its brightest 1 percent white,
  # then lifted by GAMMA (the title is mostly dark).
  def dither(picture)
    shades = picture.pixels.flatten.compact.sort
    low = shades[shades.size / 50]
    span = [shades[shades.size * 99 / 100] - low, 1].max
    rows = picture.pixels.each_with_index.map do |row, y|
      row.each_with_index.map do |shade, x|
        !shade.nil? && (((shade - low).clamp(0, span).fdiv(span)**GAMMA) * 64) > BAYER[y % 8][x % 8] + 0.5
      end
    end
    picture.with(pixels: rows)
  end

  # PICTURE's rows of bits: white where it is brighter than SHARE of its
  # brightest.
  def ink(picture, share: INK)
    high = picture.pixels.flatten.compact.max || 0
    picture.with(pixels: picture.pixels.map { |row| row.map { !_1.nil? && _1 > high * share } })
  end

  # The halo of PICTURE's letters (bits): a picture WIDTH larger on each
  # side, true where a letter's pixel is within WIDTH of it, false
  # elsewhere, however large the letters' box. "Within" is a distance
  # squared up to WIDTH squared plus 1: for 2 that is a 5x5 square
  # without its corners, for 1 the whole 3x3 square.
  def halo(picture, width: HALO)
    reach = (-width..width).to_a.product((-width..width).to_a).select { |dx, dy| dx * dx + dy * dy <= width * width + 1 }
    letters = picture.pixels.each_with_index.flat_map { |row, y| row.each_index.select { row[_1] }.map { [_1, y] } }.to_set
    rows = Array.new(picture.height + 2 * width) do |y|
      Array.new(picture.width + 2 * width) do |x|
        reach.any? { |dx, dy| letters.include?([x - width + dx, y - width + dy]) }
      end
    end
    picture.with(width: picture.width + 2 * width, height: picture.height + 2 * width,
                 left: picture.left + width, top: picture.top + width, pixels: rows)
  end

  # The tables: per picture its size, its offsets (scaled), its halo's
  # width (0 for none) and where its rows start in FR_BITS: its letters'
  # rows, then its halo's, each row in numbers of Sprites::ROW_BITS bits.
  def tables(images, halos: Array.new(images.size, 0))
    words = images.zip(halos).map do |image, width|
      [image, (halo(image, width:) if width.positive?)].compact.flat_map { |picture| picture.pixels.flat_map { Sprites.row_words(_1) } }
    end
    {
      fr_width: images.map(&:width), fr_height: images.map(&:height),
      fr_left: images.map(&:left), fr_top: images.map(&:top), fr_halo: halos,
      fr_start: words.map(&:size).each_with_object([0]) { |n, starts| starts << (starts.last + n) }[0...-1],
      fr_bits: words.flatten
    }
  end

  # The file lisp/menu.lisp reads: comment lines, "DOOM-FRONT", then the
  # tables and *CHECKSUM* as in a map file (Wad.to_map).
  def encode(tables, source, notice)
    raise Wad::Error, "source name #{source.inspect}" unless source.match?(/\A[ -~]*\z/)

    header = "; Front-end pictures from #{source}, converted by tools/wad2front for lisp/menu.lisp.\n"
    licence = notice ? ";\n#{Wad.ascii_notice(notice)}" : ""
    sum = tables.values.sum(&:sum)
    header + licence + "DOOM-FRONT\n" + tables.map { |name, values| Wad.table_lines(name, values) }.join +
      Wad.table_lines(:checksum, [sum % Wad::BIAS])
  end
end
