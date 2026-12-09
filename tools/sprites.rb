# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require_relative "wad"

# Outline pictures of a WAD's sprites for lisp/sprites.lisp: each picture
# (the patch format of linuxdoom-1.10 r_defs.h, patch_t and post_t) is
# scaled to a few sizes and turned into a 1-bit outline: the boundary of
# its opaque pixels plus the places where the brightness changes sharply
# inside, which give a face or a gun its detail. The guest draws the set
# bits white on the black view.
#
# Sizes are horizontal scales (view pixels per picture pixel); heights
# scale by ASPECT more, as the view's rows do (lisp/render.lisp). The
# guest draws a thing with the size nearest its scale on screen.
#
# Pictures come from an untrusted WAD: every offset, size and post is
# checked, and a bad picture raises Wad::Error.
module Sprites
  Picture = Data.define(:width, :height, :left, :top, :pixels)
  Image = Data.define(:width, :height, :left, :top, :rows, :mask)

  SCALES = [1.2, 0.85, 0.6, 0.42, 0.3, 0.21].freeze
  ASPECT = 1.2
  # The brightness step (0..255) inside a picture that makes an edge.
  EDGE_STEP = 40
  MAX_SIDE = 512
  ROW_BITS = 16

  # Per thing type lisp/things.lisp spawns, its picture standing and, for
  # a monster, dead: the spawn state's sprite of info.c, rotation 1 (the
  # front) or 0, and the last frame of the death sequence.
  TYPE_PICTURES = {
    3004 => %w[POSSA1 POSSL0], 9 => %w[SPOSA1 SPOSL0], 3001 => %w[TROOA1 TROOM0],
    3002 => %w[SARGA1 SARGN0], 58 => %w[SARGA1 SARGN0],
    2014 => %w[BON1A0], 2011 => %w[STIMA0], 2012 => %w[MEDIA0], 2007 => %w[CLIPA0], 2048 => %w[AMMOA0],
    2001 => %w[SHOTA0], 2002 => %w[MGUNA0], 2003 => %w[LAUNA0], 2004 => %w[PLASA0], 2005 => %w[CSAWA0],
    2006 => %w[BFUGA0], 2008 => %w[SHELA0], 2010 => %w[ROCKA0], 2013 => %w[SOULA0], 2015 => %w[BON2A0],
    2018 => %w[ARM1A0], 2019 => %w[ARM2A0], 2022 => %w[PINVA0], 2023 => %w[PSTRA0], 2024 => %w[PINSA0],
    2026 => %w[PMAPA0], 2045 => %w[PVISA0], 2046 => %w[BROKA0], 2047 => %w[CELLA0], 2049 => %w[SBOXA0],
    5 => %w[BKEYA0], 6 => %w[YKEYA0], 13 => %w[RKEYA0], 38 => %w[RSKUA0], 39 => %w[YSKUA0],
    40 => %w[BSKUA0], 8 => %w[BPAKA0],
    2035 => %w[BAR1A0], 26 => %w[POL6A0], 43 => %w[TRE1A0], 47 => %w[SMITA0], 48 => %w[ELECA0],
    2028 => %w[COLUA0], 54 => %w[TRE2A0]
  }.freeze
  MONSTERS = [3004, 9, 3001, 3002, 58].freeze
  # The pistol and its flash (p_pspr.c's S_PISTOL and S_PISTOLFLASH).
  WEAPON = %w[PISGA0 PISFA0].freeze
  # The status bar's pictures (st_stuff.c), in the order lisp/sprites.lisp
  # names them: the bar, the big digits and percent sign, the small
  # yellow and grey digits, the arms panel, the face at each pain level
  # looking ahead, and dead. They are drawn at the view's first size.
  STATUS_PICTURES = (%w[STBAR] + (0..9).map { "STTNUM#{_1}" } + %w[STTPRCNT] +
                     (0..9).map { "STYSNUM#{_1}" } + (2..7).map { "STGNUM#{_1}" } + %w[STARMS] +
                     (0..4).map { "STFST#{_1}1" } + %w[STFDEAD0]).freeze

  module_function

  # The sprite file for the thing types of MAP (a Wad::Map) and the
  # monsters, read from the WAD BYTES.
  def sprite_file(bytes, map, source:, notice: nil)
    lumps = Wad.directory(bytes)
    shades = brightness(bytes, find_lump(lumps, "PLAYPAL"))
    types = (MONSTERS + map.thing_type.uniq.select { TYPE_PICTURES.key?(_1) }).uniq.sort
    names = (types.flat_map { TYPE_PICTURES.fetch(_1) } + WEAPON).uniq
    images = names.flat_map do |name|
      picture = read_picture(bytes, find_lump(lumps, name), shades)
      SCALES.map { outline(checked_size(scale(picture, _1), name)) }
    end
    figure = names.each_with_index.to_h
    tables = {
      scale_count: [SCALES.size],
      sprite_type: types,
      sprite_figure: types.map { figure.fetch(TYPE_PICTURES[_1][0]) },
      sprite_dead: types.map { (dead = TYPE_PICTURES[_1][1]) ? figure.fetch(dead) : -1 },
      weapon_figures: WEAPON.map { figure.fetch(_1) },
      **image_tables(images),
      **status_tables(bytes, lumps, shades)
    }
    encode(tables, source, notice)
  end

  # STATUS_PICTURES as image tables named ST_..., outlines only.
  def status_tables(bytes, lumps, shades)
    images = STATUS_PICTURES.map do |name|
      outline(checked_size(scale(read_picture(bytes, find_lump(lumps, name), shades), SCALES.first), name))
    end
    words = images.map { |image| image.rows.flat_map { row_words(_1) } }
    {
      st_width: images.map(&:width), st_height: images.map(&:height),
      st_left: images.map(&:left), st_top: images.map(&:top),
      st_start: words.map(&:size).each_with_object([0]) { |n, starts| starts << (starts.last + n) }[0...-1],
      st_bits: words.flatten
    }
  end

  def find_lump(lumps, name)
    lumps.reverse.find { _1.name == name } || raise(Wad::Error, "no lump #{name}")
  end

  # The brightness (0..255) of each of PLAYPAL's first palette's colours.
  def brightness(bytes, lump)
    Wad.check_range(bytes, lump.offset, lump.size, lump.name)
    raise Wad::Error, "PLAYPAL: #{lump.size} bytes, under a palette" if lump.size < 768

    bytes.byteslice(lump.offset, 768).unpack("C*").each_slice(3).map { |r, g, b| ((r * 299) + (g * 587) + (b * 114)) / 1000 }
  end

  # A picture as rows of brightness, nil where transparent.
  def read_picture(bytes, lump, shades)
    Wad.check_range(bytes, lump.offset, lump.size, lump.name)
    raise Wad::Error, "#{lump.name}: too short for a picture" if lump.size < 8

    width, height, left, top = bytes.unpack("S<S<s<s<", offset: lump.offset)
    unless (1..MAX_SIDE).cover?(width) && (1..MAX_SIDE).cover?(height) && lump.size >= 8 + (4 * width)
      raise Wad::Error, "#{lump.name}: bad size #{width}x#{height}"
    end

    pixels = Array.new(height) { Array.new(width) }
    bytes.unpack("L<#{width}", offset: lump.offset + 8).each_with_index do |start, x|
      read_column(bytes, lump, start, height) { |y, colour| pixels[y][x] = shades[colour] }
    end
    Picture.new(width: width, height: height, left: left, top: top, pixels: pixels)
  end

  # Yields each pixel (row, colour) of the column at START in LUMP: posts
  # of (topdelta, length, pad, LENGTH colours, pad) up to topdelta 255.
  def read_column(bytes, lump, start, height)
    pos = start
    loop do
      raise Wad::Error, "#{lump.name}: column runs past the picture" unless pos >= 0 && pos < lump.size

      top = bytes.getbyte(lump.offset + pos)
      break if top == 255
      raise Wad::Error, "#{lump.name}: post runs past the picture" if pos + 4 > lump.size

      length = bytes.getbyte(lump.offset + pos + 1)
      raise Wad::Error, "#{lump.name}: post runs past the picture" if pos + 4 + length > lump.size

      length.times do |i|
        y = top + i
        yield y, bytes.getbyte(lump.offset + pos + 3 + i) if y < height
      end
      pos += length + 4
    end
  end

  # PICTURE at SCALE across and SCALE * ASPECT down: a pixel is opaque
  # where the picture's pixel at its centre is, with the mean brightness
  # of the opaque pixels it covers.
  def scale(picture, scale)
    width = [(picture.width * scale).round, 1].max
    height = [(picture.height * scale * ASPECT).round, 1].max
    pixels = Array.new(height) do |y|
      ys = source_span(y, height, picture.height)
      Array.new(width) do |x|
        xs = source_span(x, width, picture.width)
        next nil unless picture.pixels[(ys.begin + ys.end) / 2][(xs.begin + xs.end) / 2]

        covered = ys.flat_map { |sy| xs.filter_map { |sx| picture.pixels[sy][sx] } }
        covered.sum / covered.size
      end
    end
    Picture.new(width: width, height: height, left: (picture.left * scale).round,
                top: (picture.top * scale * ASPECT).round, pixels: pixels)
  end

  # The guest takes pictures up to MAX_SIDE each way.
  def checked_size(picture, name)
    return picture if picture.width <= MAX_SIDE && picture.height <= MAX_SIDE

    raise Wad::Error, "#{name}: #{picture.width}x#{picture.height} scaled, over #{MAX_SIDE}"
  end

  # The source pixels (an inclusive range) under pixel I of N across a
  # picture SIZE wide.
  def source_span(i, n, size) = ((i * size) / n)..([(((i + 1) * size) - 1) / n, (i * size) / n].max)

  # The outline of PICTURE (and its mask): opaque pixels next to a transparent one (or
  # the picture's edge), and those whose brightness differs from the
  # pixel to their right or below by EDGE_STEP or more.
  def outline(picture)
    px = picture.pixels
    at = ->(x, y) { y.between?(0, picture.height - 1) && x.between?(0, picture.width - 1) ? px[y][x] : nil }
    rows = Array.new(picture.height) do |y|
      Array.new(picture.width) do |x|
        shade = px[y][x]
        next false unless shade

        neighbours = [at[x - 1, y], at[x + 1, y], at[x, y - 1], at[x, y + 1]]
        neighbours.any?(&:nil?) || [at[x + 1, y], at[x, y + 1]].any? { (_1 - shade).abs >= EDGE_STEP }
      end
    end
    mask = px.map { |row| row.map { !_1.nil? } }
    Image.new(width: picture.width, height: picture.height, left: picture.left, top: picture.top,
              rows: rows, mask: mask)
  end

  # The images as tables: sizes, offsets, where each starts in
  # IMAGE_BITS, and the bits: the outline's rows, then the mask's (the
  # opaque pixels, which hide what is behind), each row in numbers of
  # ROW_BITS bits, the leftmost pixel in a number's high bit.
  def image_tables(images)
    words = images.map { |image| (image.rows + image.mask).flat_map { row_words(_1) } }
    {
      image_width: images.map(&:width), image_height: images.map(&:height),
      image_left: images.map(&:left), image_top: images.map(&:top),
      image_start: words.map(&:size).each_with_object([0]) { |n, starts| starts << (starts.last + n) }[0...-1],
      image_bits: words.flatten
    }
  end

  def row_words(row) =
    row.each_slice(ROW_BITS).map { |bits| bits.each_with_index.sum { |bit, i| bit ? 1 << (ROW_BITS - 1 - i) : 0 } }

  # The file lisp/sprites.lisp reads: comment lines, "DOOM-SPRITES", then
  # the tables and *CHECKSUM* as in a map file (Wad.to_map).
  def encode(tables, source, notice)
    raise Wad::Error, "source name #{source.inspect}" unless source.match?(/\A[ -~]*\z/)

    header = "; Sprites from #{source}, converted by tools/wad2sprites for lisp/sprites.lisp.\n"
    licence = notice ? ";\n#{Wad.ascii_notice(notice)}" : ""
    sum = tables.values.sum(&:sum)
    header + licence + "DOOM-SPRITES\n" + tables.map { |name, values| Wad.table_lines(name, values) }.join +
      Wad.table_lines(:checksum, [sum % Wad::BIAS])
  end
end
