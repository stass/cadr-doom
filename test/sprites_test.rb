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

  def picture(pixels) = Sprites::Picture.new(width: pixels[0].size, height: pixels.size, left: 0, top: 0, pixels: pixels)

  def bits(rows) = rows.map { |r| r.map { _1 ? 1 : 0 }.join }

  def test_the_outline_keeps_the_boundary_and_the_dark_side_of_a_band_change
    pixels = Array.new(8) { |y| Array.new(8) { |x| x == 7 ? nil : (y < 4 ? 200 : 0) } }
    image = Sprites.outline(picture(pixels), [100])
    assert_equal %w[11111110 10000010 10000010 10000010 11111110 10000010 10000010 11111110], bits(image.rows)
    assert_equal ["11111110"] * 8, bits(image.mask)
  end

  def test_a_band_region_too_small_to_read_draws_no_line
    pixels = Array.new(8) { |y| Array.new(8) { |x| [3, 4].include?(x) && y == 3 ? 0 : 200 } }
    image = Sprites.outline(picture(pixels), [100])
    assert_equal %w[11111111] + (["10000001"] * 6) + %w[11111111], bits(image.rows)
  end

  # A bright pixel with four one-pixel dark arms in a bright field: the
  # arms merge into the field, and then the centre, left alone, merges too.
  def test_small_regions_merge_until_none_is_left
    bands = Array.new(9) { |y| Array.new(9) { |x| [[4, 3], [4, 5], [3, 4], [5, 4]].include?([x, y]) ? 0 : 1 } }
    assert_equal [[1] * 9] * 9, Sprites.merge_small_regions(bands, 6)
  end

  def test_the_outline_is_booleans_where_the_picture_is_transparent
    image = Sprites.outline(picture([[nil, 100, 100], [nil, 100, 100]]), [100])
    assert_equal [[false, true, true], [false, true, true]], image.rows
    assert_equal [[false, true, true], [false, true, true]], image.mask
  end

  def test_a_lone_opaque_pixel_is_dropped
    pixels = Array.new(5) { |y| Array.new(5) { |x| x == 2 && y == 2 ? 100 : nil } }
    image = Sprites.outline(picture(pixels), [100])
    assert_equal ["00000"] * 5, bits(image.mask)
    assert_equal ["00000"] * 5, bits(image.rows)
  end

  def test_scaling_keeps_a_pixel_opaque_where_half_it_covers_is
    half = Sprites.scale(picture([[100, nil], [nil, 50]]), 0.5)
    assert_equal [[75]], half.pixels
    assert_equal [[nil]], Sprites.scale(picture([[100, nil], [nil, nil]]), 0.5).pixels
  end

  def test_the_median_drops_a_lone_bright_pixel
    pixels = Array.new(3) { |y| Array.new(3) { |x| x == 1 && y == 1 ? 255 : 10 } }
    assert_equal [[10] * 3] * 3, Sprites.median(picture(pixels)).pixels
  end

  def test_the_cuts_split_the_opaque_pixels_into_equal_bands
    assert_equal [30], Sprites.level_cuts(picture([[10, 20, nil], [30, 40, nil]]))
  end

  # A noisy blob: every converted size has a closed silhouette, no lone
  # set pixel, and no set pixel outside its mask.
  def test_converted_pictures_are_closed_clean_and_inside_their_mask
    random = Random.new(1)
    pixels = Array.new(60) do |y|
      Array.new(40) { |x| ((x - 20)**2) + ((y - 30)**2 / 2) < 300 + random.rand(60) ? random.rand(256) : nil }
    end
    Sprites.picture_images(picture(pixels), "TEST").each do |image|
      set = ->(x, y) { Sprites.at(image.rows, x, y) }
      image.height.times do |y|
        image.width.times do |x|
          assert !set[x, y] || image.mask[y][x], "set outside the mask at #{x},#{y}"
          assert !set[x, y] || Sprites::NEAR8.any? { |dx, dy| set[x + dx, y + dy] }, "lone pixel at #{x},#{y}"
          edge = image.mask[y][x] && Sprites::NEAR4.any? { |dx, dy| !Sprites.at(image.mask, x + dx, y + dy) }
          assert !edge || set[x, y], "open silhouette at #{x},#{y}"
        end
      end
    end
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
