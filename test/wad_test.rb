# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

require "minitest/autorun"
require_relative "../tools/wad"

# Two rooms side by side, split by a two-sided line at x = 128 that one
# node partitions: room A (sector 0) west of it, room B (sector 1) east.
# The split line is a door (special 1, tag 5) into room B (tag 5). The
# blockmap is two by two cells of 128 units, each list led by line 0 as
# Doom's node builders write it.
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
  # origin x, y, columns, rows; four cell offsets; the lists (cells
  # (1,0) and (1,1) share one)
  BLOCKMAP = [0, 0, 2, 2, 8, 13, 19, 13,
              0, 0, 2, 3, 0xFFFF, 0, 3, 4, 5, 6, 0xFFFF, 0, 0, 1, 3, 0xFFFF].freeze

  def lumps(nodes: [NODE], segs: SEGS, vertexes: VERTEXES, things: [[64, 128, 90, 1, 7]],
            lines: LINES, blockmap: BLOCKMAP.pack("S<*"))
    [["E1M1", ""],
     ["THINGS", things.map { _1.pack("s<5") }.join],
     ["LINEDEFS", lines.map { |v1, v2, flags, r, l| [v1, v2, flags, flags == 4 ? 1 : 0, flags == 4 ? 5 : 0, r, l].pack("S<2s<3S<2") }.join],
     ["SIDEDEFS", SIDE_SECTORS.map { [0, 0, "-", "-", "-", _1].pack("s<2a8a8a8S<") }.join],
     ["VERTEXES", vertexes.map { _1.pack("s<2") }.join],
     ["SEGS", segs.map { |v1, v2, line, side| [v1, v2, 0, line, side, 0].pack("S<2s<S<s<2") }.join],
     ["SSECTORS", [[4, 0], [4, 4]].map { _1.pack("S<2") }.join],
     ["NODES", nodes.map { _1.pack("s<12S<2") }.join],
     ["SECTORS", [[0, 128, 0, "CEIL", 0], [16, 112, 5, "F_SKY1", 9]].map { |f, c, tag, pic, special| [f, c, "FLOOR", pic, 160, special, tag].pack("s<2a8a8s<3") }.join],
     ["REJECT", ""],
     ["BLOCKMAP", blockmap]]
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

  def test_linedefs_keep_flags_specials_tags_and_both_sectors
    m = map
    assert_equal [0, 1, 3, 2, 2, 4, 5], m.line_v1
    assert_equal [1, 1, 1, 4, 1, 1, 1], m.line_flags
    assert_equal [0, 0, 0, 1, 0, 0, 0], m.line_special
    assert_equal [0, 0, 0, 5, 0, 0, 0], m.line_tag
    assert_equal [0, 0, 0, 0, 1, 1, 1], m.line_front
    assert_equal [-1, -1, -1, 1, -1, -1, -1], m.line_back
    assert_equal [0, 5], m.sector_tag
    assert_equal [0, 1], m.sector_sky
    assert_equal [0, 9], m.sector_special
  end

  def test_blockmap_lists_end_in_minus_one_and_shared_lists_stay_shared
    assert_equal [0, 0, 2, 2, 8, 13, 19, 13,
                  0, 0, 2, 3, -1, 0, 3, 4, 5, 6, -1, 0, 0, 1, 3, -1], map.blockmap
  end

  def test_blockmap_lists_stored_out_of_order_and_apart_get_their_own_starts
    # Cells 0 and 2 share the list at 11, cell 1 has the one at 8; a word
    # nobody reads lies between the cell offsets and the lists.
    lump = [0, 0, 3, 1, 11, 8, 11, 0x1234, 0, 1, 0xFFFF, 0, 0xFFFF]
    assert_equal [0, 0, 3, 1, 7, 9, 7, 0, -1, 0, 1, -1], map(blockmap: lump.pack("S<*")).blockmap
  end

  def test_blockmap_of_too_many_words_is_refused
    error = assert_raises(Wad::Error) { map(blockmap: (BLOCKMAP + [0] * Wad::BIAS).pack("S<*")) }
    assert_match(/words/, error.message)
  end

  def test_blockmap_list_without_end_is_refused
    error = assert_raises(Wad::Error) { map(blockmap: BLOCKMAP[0..-2].pack("S<*")) }
    assert_match(/does not end/, error.message)
  end

  def test_blockmap_naming_a_missing_linedef_is_refused
    error = assert_raises(Wad::Error) { map(blockmap: (BLOCKMAP[0..8] + [7] + BLOCKMAP[10..]).pack("S<*")) }
    assert_match(/linedef 7/, error.message)
  end

  def test_blockmap_cell_offset_past_the_lump_is_refused
    assert_raises(Wad::Error) { map(blockmap: (BLOCKMAP[0..3] + [99] + BLOCKMAP[5..]).pack("S<*")) }
  end

  def test_blockmap_grid_larger_than_the_lump_is_refused
    assert_raises(Wad::Error) { map(blockmap: ([0, 0, 40, 40] + BLOCKMAP[4..]).pack("S<*")) }
  end

  def test_missing_blockmap_is_refused
    parts = lumps
    parts.pop
    error = assert_raises(Wad::Error) { Wad.read_map(wad(parts), "E1M1") }
    assert_match(/BLOCKMAP/, error.message)
  end

  def test_linedef_without_a_right_side_is_refused
    error = assert_raises(Wad::Error) { map(lines: [[0, 1, 1, 0xFFFF, 0xFFFF]] + LINES[1..]) }
    assert_match(/right side/, error.message)
  end

  def test_linedef_vertex_out_of_range_is_refused
    assert_raises(Wad::Error) { map(lines: [[0, 9, 1, 0, 0xFFFF]] + LINES[1..]) }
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
    assert_equal 3699, Wad.checksum(map)
    assert Wad.to_map(map, source: "t").end_with?("*CHECKSUM* P01\n#{Wad.encode(3699)}\n")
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

  # x y angle type flags
  THINGS = [[64, 128, 90, 1, 7], [32, 32, 45, 3004, 7], [40, 40, 0, 3001, 4], [48, 48, 0, 9, 2],
            [56, 56, 0, 2014, 1], [60, 60, 0, 2007, 7 | 16], [70, 70, 0, 11, 7], [80, 80, 0, 2, 7],
            [90, 90, 270, 3002, 8 | 2]].freeze

  def test_things_of_every_skill_skip_only_starts_and_multiplayer
    m = map(things: THINGS)
    assert_equal [3004, 3001, 9, 2014, 3002], m.thing_type
    assert_equal [7, 4, 2, 1, 10], m.thing_flags
  end

  def test_things_for_hurt_me_plenty_skip_starts_multiplayer_and_other_skills
    m = Wad.read_map(wad(lumps(things: THINGS)), "E1M1", skill: Wad::SK_MEDIUM)
    assert_equal [3004, 9, 3002], m.thing_type
    assert_equal [32, 48, 90], m.thing_x
    assert_equal [32, 48, 90], m.thing_y
    assert_equal [45, 0, 270], m.thing_angle
    assert_equal [7, 2, 10], m.thing_flags
  end

  def test_things_follow_the_skill_bits_of_p_spawn_map_thing
    types = ->(skill) { Wad.read_map(wad(lumps(things: THINGS)), "E1M1", skill: skill).thing_type }
    assert_equal [3004, 2014], types.call(Wad::SK_BABY)
    assert_equal [3004, 2014], types.call(1)
    assert_equal [3004, 3001], types.call(3)
    assert_equal [3004, 3001], types.call(Wad::SK_NIGHTMARE)
  end

  def test_unknown_skill_is_refused
    assert_raises(Wad::Error) { Wad.read_map(wad(lumps), "E1M1", skill: 5) }
  end

  def test_things_reach_the_map_file_and_its_checksum
    m = Wad.read_map(wad(lumps(things: THINGS)), "E1M1", skill: Wad::SK_MEDIUM)
    text = Wad.to_map(m, source: "t")
    assert_includes text, "*THING-TYPE* #{Wad.encode(3)}\n#{[3004, 9, 3002].map { Wad.encode(_1) }.join}\n"
    assert_equal 3699 + [3004, 9, 3002, 32, 48, 90, 32, 48, 90, 45, 0, 270, 7, 2, 10].sum, Wad.checksum(m)
  end

  def test_thing_outside_the_extent_is_refused
    error = assert_raises(Wad::Error) { map(things: [[64, 128, 90, 1, 7], [-20_000, 0, 0, 3004, 7]]) }
    assert_match(/units across in x/, error.message)
  end

  def test_starts_outside_the_skill_still_give_the_player_start
    assert_equal [64, 128, 90], map(things: [[64, 128, 90, 1, 0]]).player_start
  end

  def test_missing_player_start_is_rejected
    assert_raises(Wad::Error) { map(things: [[0, 0, 0, 2, 7]]) }
  end

  def test_missing_map_is_rejected
    assert_raises(Wad::Error) { Wad.read_map(wad(lumps), "E1M2") }
  end
end
