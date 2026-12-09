# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "set"
require_relative "wad"
require_relative "status_bar"

# Outline pictures of a WAD's sprites for lisp/sprites.lisp: each picture
# (the patch format of linuxdoom-1.10 r_defs.h, patch_t and post_t) is
# smoothed, scaled to a few sizes and turned into a 1-bit outline: the
# boundary of its opaque pixels plus a few lines inside, where its
# brightness crosses from one of LEVELS bands to another, which give a
# body its limbs and a gun the hand holding it. Bands are cut at the
# picture's own brightness quantiles, and regions of one band too small
# to read at a size are merged into their neighbours first, so the lines
# are those of the picture's large dark and light areas, not its
# texture. The guest draws the set bits white on the black view.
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
  # The brightness bands a picture is cut into.
  LEVELS = 2
  # A region of one band is merged into its neighbours when it is under
  # MIN_REGION pixels or 1 / REGION_SHARE of the scaled picture's box.
  MIN_REGION = 6
  REGION_SHARE = 72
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
  # The status bar's faces (st_stuff.c), in the order lisp/sprites.lisp
  # names them: at each pain level looking ahead, and dead. The rest of
  # the bar is drawn by tools/status_bar.rb.
  FACE_PICTURES = ((0..4).map { "STFST#{_1}1" } + %w[STFDEAD0]).freeze

  module_function

  # The sprite file for the thing types of MAP (a Wad::Map) and the
  # monsters, read from the WAD BYTES.
  def sprite_file(bytes, map, source:, notice: nil)
    lumps = Wad.directory(bytes)
    shades = brightness(bytes, find_lump(lumps, "PLAYPAL"))
    types = figure_types(map)
    names = figure_names(map)
    images = names.flat_map { picture_images(read_picture(bytes, find_lump(lumps, _1), shades), _1) }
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

  # The thing types of MAP that have pictures, and the monsters.
  def figure_types(map) = (MONSTERS + map.thing_type.uniq.select { TYPE_PICTURES.key?(_1) }).uniq.sort

  # The names of the pictures for MAP, in the sprite file's order.
  def figure_names(map) = (figure_types(map).flat_map { TYPE_PICTURES.fetch(_1) } + WEAPON).uniq

  # PICTURE (named NAME) converted at each of SCALES.
  def picture_images(picture, name)
    smooth = median(picture)
    cuts = level_cuts(smooth)
    SCALES.map { outline(checked_size(scale(smooth, _1), name), cuts) }
  end

  # The status bar's pictures (StatusBar.pictures, with FACE_PICTURES)
  # as image tables named ST_..., one bit a screen pixel, and where its
  # fields go (StatusBar.fields).
  def status_tables(bytes, lumps, shades)
    faces = FACE_PICTURES.map { read_picture(bytes, find_lump(lumps, _1), shades) }
    images = StatusBar.pictures(faces)
    words = images.map { |image| StatusBar.rows(image).flat_map { row_words(_1) } }
    {
      st_width: images.map(&:width), st_height: images.map(&:height),
      st_start: words.map(&:size).each_with_object([0]) { |n, starts| starts << (starts.last + n) }[0...-1],
      st_bits: words.flatten,
      **%i[st_field_x st_field_y].zip(StatusBar.fields.transpose).to_h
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
  # where at least half the picture's pixels it covers are, with their
  # mean brightness.
  def scale(picture, scale)
    width = [(picture.width * scale).round, 1].max
    height = [(picture.height * scale * ASPECT).round, 1].max
    pixels = Array.new(height) do |y|
      ys = source_span(y, height, picture.height)
      Array.new(width) do |x|
        xs = source_span(x, width, picture.width)
        covered = ys.flat_map { |sy| xs.map { |sx| picture.pixels[sy][sx] } }
        opaque = covered.compact
        opaque.sum / opaque.size if opaque.size * 2 >= covered.size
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

  NEAR4 = [[-1, 0], [1, 0], [0, -1], [0, 1]].freeze
  NEAR8 = [[-1, -1], [0, -1], [1, -1], [-1, 0], [1, 0], [-1, 1], [0, 1], [1, 1]].freeze

  # The value of GRID (rows) at X, Y, nil outside it.
  def at(grid, x, y) = y.between?(0, grid.size - 1) && x.between?(0, grid[y].size - 1) ? grid[y][x] : nil

  # PICTURE with each opaque pixel the median brightness of the opaque
  # pixels in its 3x3 neighbourhood: texture goes, large areas stay.
  def median(picture)
    pixels = Array.new(picture.height) do |y|
      Array.new(picture.width) do |x|
        next unless picture.pixels[y][x]

        window = [[0, 0], *NEAR8].filter_map { |dx, dy| at(picture.pixels, x + dx, y + dy) }.sort
        window[window.size / 2]
      end
    end
    picture.with(pixels: pixels)
  end

  # The brightnesses that cut PICTURE's opaque pixels into LEVELS bands
  # of equal count.
  def level_cuts(picture)
    shades = picture.pixels.flatten.compact.sort
    (1...LEVELS).map { shades[(shades.size * _1) / LEVELS] }
  end

  # The outline of PICTURE (and its mask), its brightness cut into bands
  # at CUTS. A lone opaque pixel (no opaque pixel around it) is dropped
  # from the mask. A mask pixel is set where a 4-neighbour is transparent
  # or in a brighter band, once merge_small_regions has removed the
  # regions too small to read at this size.
  def outline(picture, cuts)
    opaque = Array.new(picture.height) do |y|
      Array.new(picture.width) { |x| !picture.pixels[y][x].nil? && NEAR8.any? { |dx, dy| at(picture.pixels, x + dx, y + dy) } }
    end
    banded = picture.pixels.each_with_index.map do |row, y|
      row.each_with_index.map { |shade, x| cuts.count { shade >= _1 } if opaque[y][x] }
    end
    bands = merge_small_regions(banded, [MIN_REGION, (picture.width * picture.height) / REGION_SHARE].max)
    rows = Array.new(picture.height) { |y| Array.new(picture.width) { |x| bands[y][x] ? line?(bands, x, y) : false } }
    Image.new(width: picture.width, height: picture.height, left: picture.left, top: picture.top,
              rows: rows, mask: opaque)
  end

  # Whether the opaque pixel X, Y of BANDS is on a line: next to a
  # transparent pixel (or the picture's edge), or on the dark side of a
  # boundary between bands.
  def line?(bands, x, y) =
    NEAR4.any? { |dx, dy| at(bands, x + dx, y + dy).then { |near| near.nil? || near > bands[y][x] } }

  # BANDS (rows of band numbers, nil where transparent) with every region
  # (4-connected, one band) under MIN pixels that touches another band
  # given the band most common around it, pass after pass until no such
  # region is left. Each merge joins a region to a neighbour, so the
  # regions grow fewer and the passes end.
  def merge_small_regions(bands, min)
    loop do
      merged = merge_pass(bands, min)
      return bands if merged == bands

      bands = merged
    end
  end

  # One pass of merge_small_regions, smallest regions first. A region
  # next to one merged in this pass waits for the next pass, as its
  # neighbours' bands have changed.
  def merge_pass(bands, min)
    out = bands.map(&:dup)
    merged = Set.new
    regions(bands).select { _1.size < min }.sort_by(&:size).each do |region|
      border = region.flat_map { |x, y| NEAR4.map { |dx, dy| [x + dx, y + dy] } }.uniq - region
      around = border.filter_map { |x, y| at(bands, x, y) }
      next if around.empty? || border.any? { merged.include?(_1) }

      band = around.tally.max_by { |_, n| n }.first
      region.each { |x, y| out[y][x] = band }
      merged.merge(region)
    end
    out
  end

  # The regions of BANDS: lists of the pixels of each 4-connected run of
  # one band.
  def regions(bands)
    seen = bands.map { |row| row.map(&:nil?) }
    bands.each_index.flat_map do |y|
      bands[y].each_index.filter_map { |x| flood(bands, seen, x, y) unless seen[y][x] }
    end
  end

  # The pixels of the region of BANDS at X, Y, marked in SEEN (owned by
  # regions) as they are found.
  def flood(bands, seen, x, y)
    seen[y][x] = true
    stack = [[x, y]]
    region = []
    until stack.empty?
      cx, cy = stack.pop
      region << [cx, cy]
      NEAR4.each do |dx, dy|
        nx = cx + dx
        ny = cy + dy
        next unless at(bands, nx, ny) == bands[y][x] && !seen[ny][nx]

        seen[ny][nx] = true
        stack << [nx, ny]
      end
    end
    region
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
