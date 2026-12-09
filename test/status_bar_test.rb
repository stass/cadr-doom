# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../tools/sprites"

class StatusBarTest < Minitest::Test
  def test_every_big_glyph_is_eight_by_twelve_cells
    StatusBar::BIG_GLYPHS.each_value { |rows| assert_equal [12, [8]], [rows.size, rows.map(&:size).uniq] }
  end

  def test_every_small_glyph_is_five_by_seven
    StatusBar::SMALL_GLYPHS.each_value { |rows| assert_equal [7, [5]], [rows.size, rows.map(&:size).uniq] }
  end

  def test_a_big_digit_is_hollow_with_strokes_two_pixels_wide
    zero = StatusBar.big_glyph("0")
    assert_includes zero, [0, 8]   # left stem, outer stroke
    assert_includes zero, [1, 8]
    refute_includes zero, [2, 8]   # inside the stem
    refute_includes zero, [5, 8]
    assert_includes zero, [6, 8]   # left stem, inner stroke
    assert_includes zero, [7, 8]
    refute_includes zero, [8, 8]   # the counter
  end

  def test_a_dim_digit_keeps_every_other_pixel_of_the_bright_one
    bright = StatusBar.small_digit("2")
    dim = StatusBar.dim(bright)
    assert dim.pixels.subset?(bright.pixels)
    assert dim.pixels.all? { |x, y| (x + y).even? }
    assert_equal bright.pixels.size / 2, dim.pixels.size
  end

  def test_the_background_has_the_rule_and_dividers_and_stays_in_the_bar
    bar = StatusBar.background
    assert_includes bar.pixels, [StatusBar::WIDTH - 1, 0]
    StatusBar::DIVIDERS.each { assert_includes bar.pixels, [_1, StatusBar::HEIGHT - 1] }
    assert bar.pixels.all? { |x, y| x.between?(0, bar.width - 1) && y.between?(0, bar.height - 1) }
  end

  def test_numbers_clear_their_box_without_touching_the_background
    bar = StatusBar.background.pixels
    big = [[0, 3, StatusBar::BIG_PITCH, 48], [1, 3, StatusBar::BIG_PITCH, 48], [2, 3, StatusBar::BIG_PITCH, 48]]
    small = (10..17).map { [_1, 3, StatusBar::SMALL_PITCH, StatusBar::SMALL_HEIGHT] }
    (big + small).each do |field, digits, pitch, height|
      right, top = StatusBar.fields[field]
      box = StatusBar.rect(right - (digits * pitch), top, digits * pitch, height)
      assert_empty box & bar, "field #{field}"
    end
  end

  def test_the_percent_signs_stay_between_their_number_and_the_next_divider
    [StatusBar::HEALTH_RIGHT, StatusBar::ARMOR_RIGHT].each do |right|
      left = right + StatusBar::PERCENT_GAP
      divider = StatusBar::DIVIDERS.find { _1 > right }
      assert_operator left + StatusBar::PERCENT_WIDTH, :<=, divider
      assert StatusBar.percent.all? { |x, _| x.between?(0, StatusBar::PERCENT_WIDTH - 1) }
    end
  end

  # lisp/sprites.lisp names these indices: *ST-BIG* 1, *ST-SMALL* 11,
  # *ST-DIM* 19 (dim digit n at 19 + n), *ST-FACE* 27, *ST-DEAD-FACE* 32;
  # *SF-ARMS* 4, *SF-CURRENT* 10, *SF-MOST* 14, *FIELD-COUNT* 18.
  def test_pictures_and_fields_come_in_the_order_the_guest_names
    face = Sprites::Picture.new(width: 1, height: 1, left: 0, top: 0, pixels: [[100]])
    pictures = StatusBar.pictures([face] * 6)
    assert_equal 33, pictures.size
    assert_equal StatusBar.big_digit("0"), pictures[1]
    assert_equal StatusBar.small_digit("0"), pictures[11]
    assert_equal StatusBar.dim(StatusBar.small_digit("2")), pictures[19 + 2]
    assert_equal StatusBar::FACE_BOX.drop(2), [pictures[27].width, pictures[32].height]
    fields = StatusBar.fields
    assert_equal 18, fields.size
    assert_equal StatusBar::FACE_BOX.take(2), fields[3]
    assert_equal [StatusBar::TABLE_CURRENT_RIGHT, StatusBar::TABLE_MOST_RIGHT], [fields[10][0], fields[14][0]]
  end

  def test_a_face_fills_its_box
    face = Sprites::Picture.new(width: 2, height: 2, left: 0, top: -1, pixels: [[0, 255], [255, nil]])
    image = StatusBar.face(face, [face])
    assert_equal StatusBar::FACE_BOX.drop(2), [image.width, image.height]
    refute_empty image.pixels
    assert image.pixels.all? { |x, y| x < image.width && y < image.height }
  end
end
