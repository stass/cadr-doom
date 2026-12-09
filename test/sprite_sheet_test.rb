# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../tools/sprites"
require_relative "../tools/sprite_sheet"

class SpriteSheetTest < Minitest::Test
  def image = Sprites::Image.new(width: 2, height: 1, left: 0, top: 0, rows: [[true, false]], mask: [[true, true]])

  def test_a_cell_draws_each_picture_pixel_two_screen_pixels_square
    assert_equal [[255, 255, 0, 0]] * 2, SpriteSheet.cell(image)
    blank = image.with(mask: [[true, false]])
    assert_equal [[255, 255, 48, 48]] * 2, SpriteSheet.cell(blank)
  end

  def test_a_sheet_pads_its_rows_and_writes_a_greyscale_png
    lines = SpriteSheet.sheet([[image, image], [image]])
    assert_equal [8 + 4 + 8 + 4 + 8 + 8, 8 + 2 + 8 + 2 + 8], [lines.first.size, lines.size]
    png = SpriteSheet.png(lines)
    assert png.start_with?("\x89PNG\r\n\x1a\n".b)
    assert_equal [lines.first.size, lines.size, 8, 0], png.unpack("@16NNCC")
  end
end
