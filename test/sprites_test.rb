# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../tools/sprites"

class SpritesTest < Minitest::Test
  # A 4x3 picture: a 4x2 block of colour 1 over colour 2 in its left
  # column only, with column 3 transparent in the top row.
  def patch
    columns = [[[0, [1, 1, 2]]], [[0, [1, 1]]], [[0, [1, 1]]], [[1, [1]]]]
    bodies = columns.map { |posts| posts.map { |top, px| [top, px.size, 0, *px, 0].pack("C*") }.join + [255].pack("C") }
    offsets = bodies.each_with_object([8 + 16]) { |b, o| o << (o.last + b.bytesize) }[0...-1]
    [4, 3, 2, 3].pack("S<S<s<s<") + offsets.pack("L<*") + bodies.join
  end

  def lump(bytes) = Wad::Lump.new(name: "TEST", offset: 0, size: bytes.bytesize)

  def test_a_picture_reads_its_posts_as_rows_of_brightness
    pic = Sprites.read_picture(patch, lump(patch), [0, 200, 10])
    assert_equal [[200, 200, 200, nil], [200, 200, 200, 200], [10, nil, nil, nil]], pic.pixels
    assert_equal [4, 3, 2, 3], [pic.width, pic.height, pic.left, pic.top]
  end

  def test_the_outline_keeps_the_boundary_and_sharp_inner_changes
    pixels = Array.new(4) { |y| Array.new(5) { |x| x == 4 ? nil : (y == 3 ? 0 : 200) } }
    pic = Sprites::Picture.new(width: 5, height: 4, left: 0, top: 0, pixels: pixels)
    image = Sprites.outline(pic)
    assert_equal %w[11110 10010 11110 11110], image.rows.map { |r| r.map { _1 ? 1 : 0 }.join }
    assert_equal %w[11110 11110 11110 11110], image.mask.map { |r| r.map { _1 ? 1 : 0 }.join }
  end

  def test_scaling_halves_across_and_scales_rows_by_the_aspect
    pic = Sprites::Picture.new(width: 4, height: 10, left: 4, top: 10, pixels: Array.new(10) { [100] * 4 })
    half = Sprites.scale(pic, 0.5)
    assert_equal [2, 6, 2, 6], [half.width, half.height, half.left, half.top]
  end

  def test_a_column_past_the_lump_is_refused
    bad = patch.byteslice(0, 30)
    assert_raises(Wad::Error) { Sprites.read_picture(bad, lump(bad), [0, 200, 10]) }
  end

  def test_rows_pack_sixteen_pixels_to_a_number_high_bit_first
    assert_equal [0x8001, 0x4000], Sprites.row_words([true] + ([false] * 14) + [true, false, true])
  end

  def test_status_tables_hold_the_drawn_pictures_then_the_faces_and_the_fields
    bytes = patch
    lumps = Sprites::FACE_PICTURES.map { Wad::Lump.new(name: _1, offset: 0, size: bytes.bytesize) }
    tables = Sprites.status_tables(bytes, lumps, [0, 200, 10])
    assert_equal 33, tables[:st_width].size
    assert_equal [StatusBar::WIDTH, StatusBar::HEIGHT], [tables[:st_width][0], tables[:st_height][0]]
    assert_equal [StatusBar::FACE_BOX[2]] * 6, tables[:st_width].last(6)
    words = tables[:st_width].zip(tables[:st_height]).map { |w, h| h * ((w + 15) / 16) }
    assert_equal words.each_with_object([0]) { |n, starts| starts << (starts.last + n) }[0...-1], tables[:st_start]
    assert_equal words.sum, tables[:st_bits].size
    assert_equal 18, tables[:st_field_x].size
  end
end
