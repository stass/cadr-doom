# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

# The status bar's pictures for lisp/sprites.lisp, drawn here rather than
# converted from Freedoom's: Doom's layout (st_stuff.c) on the screen's
# 768 by 92 pixels under the view, one bit a screen pixel.
#
# The background holds what never changes: a rule along the top, the
# panel dividers, the labels, the percent signs, the arms panel's boxes
# and the ammo table's names and slashes. The numbers are drawn over it
# from two sets of digits: big ones, hollow, each the outline of a union
# of grid cells (so every stroke is the same clean width by
# construction), and small solid ones from a 5x7 font at twice size,
# with a dim copy (every other pixel) for the arms not owned. Only the
# faces come from the WAD: Freedoom's STFST pictures, scaled to fill
# their panel and turned to dots by ordered dither.
module StatusBar
  Bitmap = Data.define(:width, :height, :pixels)

  WIDTH = 768
  HEIGHT = 92

  # Big digits: 8 by 12 cells of BIG_CELL pixels, drawn as an outline
  # BIG_STROKE pixels wide; each picture is BIG_PITCH wide, the glyph
  # centred in it.
  BIG_CELL = 4
  BIG_STROKE = 2
  BIG_PITCH = 35
  BIG_HEIGHT = 12 * BIG_CELL
  BIG_GLYPHS = ("0".."9").zip(<<~GLYPHS.lines.map(&:split).transpose).to_h.freeze
    .######.  ..####..  .######.  #######.  ##....##  ########  .#######  ########  .######.  .######.
    ########  ..####..  ########  ########  ##....##  ########  ########  ########  ########  ########
    ##....##  ....##..  ......##  ......##  ##....##  ##......  ##......  ......##  ##....##  ##....##
    ##....##  ....##..  ......##  ......##  ##....##  ##......  ##......  ......##  ##....##  ##....##
    ##....##  ....##..  ......##  ......##  ##....##  ##......  ##......  ......##  ##....##  ##....##
    ##....##  ....##..  .#######  ..######  ########  #######.  #######.  ......##  .######.  ########
    ##....##  ....##..  #######.  ..######  ########  ########  ########  .....##.  ########  .#######
    ##....##  ....##..  ##......  ......##  ......##  ......##  ##....##  .....##.  ##....##  ......##
    ##....##  ....##..  ##......  ......##  ......##  ......##  ##....##  .....##.  ##....##  ......##
    ##....##  ....##..  ##......  ......##  ......##  ......##  ##....##  .....##.  ##....##  ......##
    ########  ..######  ########  ########  ......##  ########  ########  .....##.  ########  ########
    .######.  ..######  ########  #######.  ......##  #######.  .######.  .....##.  .######.  #######.
  GLYPHS

  # Small glyphs: 5 by 7, each pixel SMALL_SCALE square, SMALL_PITCH apart.
  SMALL_SCALE = 2
  SMALL_PITCH = 12
  SMALL_WIDTH = 5 * SMALL_SCALE
  SMALL_HEIGHT = 7 * SMALL_SCALE
  SMALL_FIGURES = "0123456789/".chars.zip(<<~GLYPHS.lines.map(&:split).transpose).to_h.freeze
    .###.  ..#..  .###.  ####.  ...#.  #####  .###.  #####  .###.  .###.  ....#
    #...#  .##..  #...#  ....#  ..##.  #....  #....  ....#  #...#  #...#  ....#
    #...#  ..#..  ....#  ....#  .#.#.  ####.  #....  ...#.  #...#  #...#  ...#.
    #...#  ..#..  ...#.  .###.  #..#.  ....#  ####.  ..#..  .###.  .####  ..#..
    #...#  ..#..  ..#..  ....#  #####  ....#  #...#  .#...  #...#  ....#  .#...
    #...#  ..#..  .#...  ....#  ...#.  #...#  #...#  .#...  #...#  ....#  #....
    .###.  .###.  #####  ####.  ...#.  .###.  .###.  .#...  .###.  .###.  #....
  GLYPHS
  SMALL_LETTERS = "ABCEHKLMORSTU".chars.zip(<<~GLYPHS.lines.map(&:split).transpose).to_h.freeze
    .###.  ####.  .###.  #####  #...#  #...#  #....  #...#  .###.  ####.  .####  #####  #...#
    #...#  #...#  #...#  #....  #...#  #..#.  #....  ##.##  #...#  #...#  #....  ..#..  #...#
    #...#  #...#  #....  #....  #...#  #.#..  #....  #.#.#  #...#  #...#  #....  ..#..  #...#
    #####  ####.  #....  ####.  #####  ##...  #....  #.#.#  #...#  ####.  .###.  ..#..  #...#
    #...#  #...#  #....  #....  #...#  #.#..  #....  #...#  #...#  #.#..  ....#  ..#..  #...#
    #...#  #...#  #...#  #....  #...#  #..#.  #....  #...#  #...#  #..#.  ....#  ..#..  #...#
    #...#  ####.  .###.  #####  #...#  #...#  #####  #...#  .###.  #...#  ####.  ..#..  .###.
  GLYPHS
  SMALL_GLYPHS = SMALL_FIGURES.merge(SMALL_LETTERS).freeze

  # The panels, left to right, by their dividers: AMMO, HEALTH, ARMS, the
  # face, ARMOR, the keys and the ammo table (Doom's at 2.4 pixels a
  # Doom pixel, nudged so the numbers fit).
  DIVIDERS = [112, 254, 346, 430, 570, 600].freeze
  RULE = 2 # the top rule's and the dividers' width
  NUMBER_TOP = 8
  LABEL_TOP = 68
  LABELS = { "AMMO" => [0, 112], "HEALTH" => [114, 254], "ARMS" => [256, 346], "ARMOR" => [432, 570] }.freeze
  AMMO_RIGHT = 108
  HEALTH_RIGHT = 221
  ARMOR_RIGHT = 538
  # The arms panel: weapons 2 to 7 in boxes, three across, two down.
  ARMS_BOX = 24
  ARMS_LEFT = [261, 289, 317].freeze
  ARMS_TOP = [6, 34].freeze
  # The keys: three slots, stacked.
  KEY_SLOTS = [[578, 10], [578, 36], [578, 62]].freeze
  KEY_SLOT_SIZE = [16, 20].freeze
  # The ammo table: per row (bullets, shells, rockets, cells), its name,
  # then current and most right-aligned with a slash between.
  TABLE_NAMES = %w[BULL SHEL RCKT CELL].freeze
  TABLE_TOPS = [6, 28, 50, 72].freeze
  TABLE_NAME_LEFT = 606
  TABLE_CURRENT_RIGHT = 698
  TABLE_SLASH_LEFT = 704
  TABLE_MOST_RIGHT = 764
  # The percent signs stand PERCENT_GAP right of HEALTH_RIGHT and
  # ARMOR_RIGHT, PERCENT_WIDTH wide.
  PERCENT_GAP = 3
  PERCENT_WIDTH = 28
  # The face: its box in the bar, and pictures scaled FACE_SCALE times.
  FACE_BOX = [348, 2, 82, 90].freeze
  FACE_SCALE = 2.8
  # Ordered dither thresholds (Bayer 4x4) over brightness 0..255.
  BAYER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
          .map { |row| row.map { (_1 * 16) + 8 } }.freeze

  module_function

  # Where lisp/sprites.lisp draws each number, in this order: the big
  # numbers by their right edge and top, the face by its box's corner,
  # the arms' digits 2 to 7 by their corner, and the ammo table's
  # current and most by their right edge and top.
  def fields
    arms = ARMS_TOP.product(ARMS_LEFT).map do |top, left|
      [left + ((ARMS_BOX - SMALL_WIDTH) / 2), top + ((ARMS_BOX - SMALL_HEIGHT) / 2)]
    end
    [[AMMO_RIGHT, NUMBER_TOP], [HEALTH_RIGHT, NUMBER_TOP], [ARMOR_RIGHT, NUMBER_TOP], FACE_BOX.take(2), *arms,
     *TABLE_TOPS.map { [TABLE_CURRENT_RIGHT, _1] }, *TABLE_TOPS.map { [TABLE_MOST_RIGHT, _1] }]
  end

  # The pictures, in the order lisp/sprites.lisp names them: the
  # background, the big digits 0 to 9, the small digits 0 to 9, the dim
  # small digits 2 to 7, and the FACES (Sprites::Picture values).
  def pictures(faces)
    [background,
     *("0".."9").map { big_digit(_1) },
     *("0".."9").map { small_digit(_1) },
     *("2".."7").map { dim(small_digit(_1)) },
     *faces.map { face(_1, faces) }]
  end

  def background
    rules = rect(0, 0, WIDTH, RULE) + DIVIDERS.map { rect(_1, 0, RULE, HEIGHT) }.reduce(:+)
    labels = LABELS.map do |text, (left, right)|
      text_at(text, left + ((right - left - text_width(text)) / 2), LABEL_TOP)
    end
    percents = [HEALTH_RIGHT, ARMOR_RIGHT].map { shift(percent, _1 + PERCENT_GAP, NUMBER_TOP) }
    arms = ARMS_TOP.product(ARMS_LEFT).map { |top, left| frame(left, top, ARMS_BOX, ARMS_BOX) }
    keys = KEY_SLOTS.map { |left, top| frame(left, top, *KEY_SLOT_SIZE) }
    table = TABLE_NAMES.zip(TABLE_TOPS).map do |name, top|
      text_at(name, TABLE_NAME_LEFT, top) + text_at("/", TABLE_SLASH_LEFT, top)
    end
    Bitmap.new(width: WIDTH, height: HEIGHT,
               pixels: [rules, *labels, *percents, *arms, *keys, *table].reduce(:+).freeze)
  end

  # The percent sign, PERCENT_WIDTH by a big digit's height: a hollow
  # 12 by 14 box at the top left and at the bottom right, and a slash
  # BIG_STROKE + 1 pixels across between the other two corners.
  def percent
    run = PERCENT_WIDTH - BIG_STROKE - 1
    slash = (0...BIG_HEIGHT).flat_map { |y| (0..BIG_STROKE).map { [run - ((y * run) / (BIG_HEIGHT - 1)) + _1, y] } }
    box = ->(left, top) { frame(left, top, 12, 14, stroke: BIG_STROKE) }
    box[0, 0] + box[PERCENT_WIDTH - 12, BIG_HEIGHT - 14] + slash.to_set
  end

  def big_digit(char) = Bitmap.new(width: BIG_PITCH, height: BIG_HEIGHT, pixels: shift(big_glyph(char), 1, 0))

  def small_digit(char) = Bitmap.new(width: SMALL_PITCH, height: SMALL_HEIGHT, pixels: small_glyph(char))

  # BITMAP with every other pixel off, in a checkerboard.
  def dim(bitmap) = bitmap.with(pixels: bitmap.pixels.select { |x, y| (x + y).even? }.to_set)

  # A face picture: brightness stretched over the range of all FACES,
  # scaled FACE_SCALE times, centred across and placed down by its top
  # offset as Doom places it (Doom's row 169 at the box's top, so a
  # taller face keeps its chin at the bottom), ordered-dithered, its
  # silhouette outlined.
  def face(picture, faces)
    shades = faces.flat_map { _1.pixels.flatten.compact }
    low, high = shades.minmax
    width, height = FACE_BOX.drop(2)
    left = (width - (picture.width * FACE_SCALE)) / 2
    top = (-picture.top - 1) * FACE_SCALE
    at = lambda do |x, y|
      sx = ((x - left) / FACE_SCALE).floor
      sy = ((y - top) / FACE_SCALE).floor
      sx.between?(0, picture.width - 1) && sy.between?(0, picture.height - 1) ? picture.pixels[sy][sx] : nil
    end
    pixels = rect(0, 0, width, height).select do |x, y|
      shade = at[x, y]
      next false unless shade

      edge = [[x - 1, y], [x + 1, y], [x, y - 1], [x, y + 1]].any? { |nx, ny| at[nx, ny].nil? }
      edge || (((shade - low) * 255) / [high - low, 1].max) > BAYER[y % 4][x % 4]
    end.to_set
    Bitmap.new(width: width, height: height, pixels: pixels)
  end

  # Bitmap rows as booleans, for Sprites.row_words.
  def rows(bitmap) = Array.new(bitmap.height) { |y| Array.new(bitmap.width) { |x| bitmap.pixels.include?([x, y]) } }

  # The pixels of big glyph CHAR: inside the union of its cells and
  # within BIG_STROKE of the outside (a square neighbourhood, so corners
  # stay square).
  def big_glyph(char)
    cells = BIG_GLYPHS.fetch(char)
    inside = ->(x, y) { x >= 0 && y >= 0 && cells[y / BIG_CELL]&.[](x / BIG_CELL) == "#" }
    near = (-BIG_STROKE..BIG_STROKE).to_a.then { _1.product(_1) }
    rect(0, 0, cells.first.size * BIG_CELL, BIG_HEIGHT).select do |x, y|
      inside[x, y] && near.any? { |dx, dy| !inside[x + dx, y + dy] }
    end.to_set
  end

  def small_glyph(char)
    rows = SMALL_GLYPHS.fetch(char)
    rect(0, 0, SMALL_WIDTH, SMALL_HEIGHT).select { |x, y| rows[y / SMALL_SCALE][x / SMALL_SCALE] == "#" }.to_set
  end

  def text_at(text, left, top) =
    text.chars.each_with_index.map { |char, i| shift(small_glyph(char), left + (i * SMALL_PITCH), top) }.reduce(:+)

  def text_width(text) = ((text.size - 1) * SMALL_PITCH) + SMALL_WIDTH

  def shift(pixels, dx, dy) = pixels.to_set { |x, y| [x + dx, y + dy] }

  def rect(left, top, width, height) = (left...(left + width)).to_a.product((top...(top + height)).to_a).to_set

  # A frame STROKE pixels wide.
  def frame(left, top, width, height, stroke: 1) =
    rect(left, top, width, height) - rect(left + stroke, top + stroke, width - (2 * stroke), height - (2 * stroke))

end
