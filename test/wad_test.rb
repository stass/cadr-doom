# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../tools/wad"

# Two rooms side by side, split by a two-sided line at x = 128 that one
# node partitions: room A (sector 0) west of it, room B (sector 1) east.
class WadTest < Minitest::Test
  VERTEXES = [[0, 0], [0, 256], [128, 256], [128, 0], [256, 256], [256, 0]].freeze
  # v1 v2 flags right left
  LINES = [[0, 1, 1, 0, 0xFFFF], [1, 2, 1, 1, 0xFFFF], [3, 0, 1, 2, 0xFFFF],
           [2, 3, 4, 3, 4], [2, 4, 1, 5, 0xFFFF], [4, 5, 1, 6, 0xFFFF], [5, 3, 1, 7, 0xFFFF]].freeze
  SIDE_SECTORS = [0, 0, 0, 0, 1, 1, 1, 1].freeze
  # v1 v2 line side
  SEGS = [[0, 1, 0, 0], [1, 2, 1, 0], [2, 3, 3, 0], [3, 0, 2, 0],
          [3, 2, 3, 1], [2, 4, 4, 0], [4, 5, 5, 0], [5, 3, 6, 0]].freeze
  NODE = [128, 0, 0, 256, 256, 0, 128, 256, 256, 0, 0, 128, 0x8001, 0x8000].freeze

  def lumps(nodes: [NODE], segs: SEGS, vertexes: VERTEXES, things: [[64, 128, 90, 1, 7]])
    [["E1M1", ""],
     ["THINGS", things.map { _1.pack("s<5") }.join],
     ["LINEDEFS", LINES.map { |v1, v2, flags, r, l| [v1, v2, flags, 0, 0, r, l].pack("S<2s<3S<2") }.join],
     ["SIDEDEFS", SIDE_SECTORS.map { [0, 0, "-", "-", "-", _1].pack("s<2a8a8a8S<") }.join],
     ["VERTEXES", vertexes.map { _1.pack("s<2") }.join],
     ["SEGS", segs.map { |v1, v2, line, side| [v1, v2, 0, line, side, 0].pack("S<2s<S<s<2") }.join],
     ["SSECTORS", [[4, 0], [4, 4]].map { _1.pack("S<2") }.join],
     ["NODES", nodes.map { _1.pack("s<12S<2") }.join],
     ["SECTORS", [[0, 128], [16, 112]].map { [*_1, "FLOOR", "CEIL", 160, 0, 0].pack("s<2a8a8s<3") }.join]]
  end

  def wad(parts)
    offsets = parts.each_with_object([12]) { |(_, data), acc| acc << (acc.last + data.bytesize) }
    dir = parts.zip(offsets).map { |(name, data), pos| [pos, data.bytesize, name].pack("l<l<a8") }.join
    ["PWAD", parts.size, offsets.last].pack("a4l<l<") + parts.map(&:last).join + dir
  end

  def map(**) = Wad.read_map(wad(lumps(**)), "E1M1")

  def test_two_rooms_convert_with_sectors_on_both_sides_of_the_window
    m = map
    assert_equal [-1, -1, 1, -1, 0, -1, -1, -1], m.seg_back
    assert_equal [0, 0, 0, 0, 1, 1, 1, 1], m.seg_front
    assert_equal [3] * 8, m.seg_ends
    assert_equal [0, 16], m.sector_floor
    assert_equal [64, 128, 90], m.player_start
  end

  def test_node_children_encode_subsectors_as_negative
    m = map
    assert_equal [-2, -1], m.node_child
    assert_equal 0, m.bsp_root
    assert_equal [256, 0, 128, 256, 256, 0, 0, 128], m.node_bbox
  end

  def test_map_without_nodes_has_subsector_zero_as_root
    assert_equal(-1, map(nodes: []).bsp_root)
  end

  def test_map_file_encodes_each_table_in_three_characters_a_number
    text = Wad.to_map(map, source: "test.wad", notice: "Copyright \u00A9 2024\n")
    assert_includes text, "; Copyright (C) 2024\n"
    assert_includes text, "DOOM-MAP E1M1\n"
    # -1 + 2^17 is 31, 63, 63: "Ooo"; 1 + 2^17 is 32, 0, 1: "P01"
    assert_includes text, "*SEG-BACK* P08\nOooOooP01OooP00OooOooOoo\n"
    assert_includes text, "*BSP-ROOT* P01\nP00\n"
    assert text.ascii_only?
  end

  def test_map_file_ends_with_the_sum_the_guest_computes
    # The guest's DOOM-LOAD summed this map's numbers to 3554.
    assert_equal 3554, Wad.checksum(map)
    assert Wad.to_map(map, source: "t").end_with?("*CHECKSUM* P01\n#{Wad.encode(3554)}\n")
  end

  def test_numbers_outside_eighteen_bits_are_refused
    assert_raises(Wad::Error) { Wad.encode(1 << 17) }
    assert_equal "000", Wad.encode(-(1 << 17))
  end

  def test_node_tree_deeper_than_the_limit_is_refused
    chain = (0..Wad::MAX_DEPTH).map { |i| NODE[0..11] + [i.zero? ? 0x8000 : i - 1, 0x8001] }
    error = assert_raises(Wad::Error) { map(nodes: chain) }
    assert_match(/129 deep/, error.message)
  end

  def test_lump_of_partial_records_is_refused
    parts = lumps
    parts[4] = ["VERTEXES", parts[4][1] + "x"]
    assert_raises(Wad::Error) { Wad.read_map(wad(parts), "E1M1") }
  end

  def test_node_subsector_child_out_of_range_is_refused
    assert_raises(Wad::Error) { map(nodes: [NODE[0..11] + [0x8005, 0x8000]]) }
  end

  def test_lump_past_end_of_file_is_rejected
    bytes = wad(lumps)
    dir = bytes.unpack1("l<", offset: 8)
    bytes[dir + (5 * 16) + 4, 4] = [1_000_000].pack("l<") # the SEGS size
    error = assert_raises(Wad::Error) { Wad.read_map(bytes, "E1M1") }
    assert_match(/outside/, error.message)
  end

  def test_directory_past_end_of_file_is_rejected
    bytes = wad(lumps).byteslice(0..-2)
    assert_raises(Wad::Error) { Wad.read_map(bytes, "E1M1") }
  end

  def test_node_child_that_does_not_precede_its_parent_is_rejected
    error = assert_raises(Wad::Error) { map(nodes: [NODE[0..11] + [0, 0x8000]]) }
    assert_match(/does not precede/, error.message)
  end

  def test_seg_vertex_out_of_range_is_rejected
    assert_raises(Wad::Error) { map(segs: [[0, 9, 0, 0]] + SEGS[1..]) }
  end

  def test_map_wider_than_fixnum_rotation_allows_is_rejected
    error = assert_raises(Wad::Error) { map(vertexes: VERTEXES + [[20_000, 0]]) }
    assert_match(/across in x/, error.message)
  end

  def test_missing_player_start_is_rejected
    assert_raises(Wad::Error) { map(things: [[0, 0, 0, 2, 7]]) }
  end

  def test_missing_map_is_rejected
    assert_raises(Wad::Error) { Wad.read_map(wad(lumps), "E1M2") }
  end
end
