# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../tools/front"

class FrontTest < Minitest::Test
  def picture(pixels) = Sprites::Picture.new(width: pixels[0].size, height: pixels.size, left: 0, top: 0, pixels: pixels)

  def test_names_match_the_guests_list_then_the_font
    source = File.read(File.join(__dir__, "../lisp/menu.lisp"))
    names = source[/\(defconst \*front-names\*\s+'\((.*?)\)/m, 1].split.map(&:upcase)
    assert_equal names + (33..95).map { format("STCFN%03d", _1) }, Front::NAMES
  end

  def test_ink_is_white_above_a_share_of_the_brightest_and_never_where_transparent
    image = Front.ink(picture([[100, 20, nil], [23, 22, 0]]))
    assert_equal [[true, false, false], [true, false, false]], image.pixels
    assert_equal [[true, false, false], [false, false, false]], Front.ink(picture([[100, 20, nil], [23, 22, 0]]), share: 0.5).pixels
  end

  def test_dither_stretches_dark_pictures_to_black_and_white
    dark = picture(Array.new(8) { Array.new(8) { |x| x < 4 ? 10 : 30 } })
    rows = Front.dither(dark).pixels
    assert(rows.all? { |row| row[0, 4].none? })
    assert(rows.all? { |row| row[4, 4].all? })
  end

  def test_dither_gives_a_middle_shade_about_half_its_pixels
    grey = picture(Array.new(8) { |y| Array.new(8, { 0 => 0, 7 => 255 }.fetch(y, 128)) })
    white = Front.dither(grey).pixels[1..6].flatten.count(true)
    assert_includes 20..36, white
  end

  def test_tables_put_each_pictures_rows_after_the_last
    images = [picture([[true] * 17]), picture([[false], [true]])]
    t = Front.tables(images)
    assert_equal [17, 1], t[:fr_width]
    assert_equal [0, 2], t[:fr_start]
    assert_equal [0xFFFF, 0x8000, 0, 0x8000], t[:fr_bits]
  end

  def test_file_starts_with_its_name_and_ends_with_the_sum
    text = Front.encode({ fr_width: [3], fr_bits: [5] }, "t", nil)
    assert_includes text, "DOOM-FRONT\n*FR-WIDTH* #{Wad.encode(1)}\n#{Wad.encode(3)}\n"
    assert text.end_with?("*CHECKSUM* #{Wad.encode(1)}\n#{Wad.encode(8)}\n")
  end

  def test_unprintable_source_names_are_refused
    assert_raises(Wad::Error) { Front.encode({}, "a\nb", nil) }
  end
end
