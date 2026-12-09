# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

# Reads one map from a Doom WAD and writes it as a map file
# for lisp/render.lisp.
#
# The record layouts are those of linuxdoom-1.10 doomdata.h (mapthing_t,
# maplinedef_t, mapsidedef_t, mapvertex_t, mapseg_t, mapsubsector_t,
# mapnode_t, mapsector_t), all little-endian. The derived seg fields
# (front and back sector) follow p_setup.c P_LoadSegs, the linedef
# sectors P_LoadLineDefs, the blockmap P_LoadBlockMap, and the things
# written are those p_mobj.c P_SpawnMapThing spawns.
#
# A WAD is untrusted input: every lump offset and size, record count and
# cross-reference is checked before use, and a map that breaks a check
# raises Wad::Error instead of producing a data file the renderer could
# misread.
module Wad
  class Error < StandardError; end

  Lump = Data.define(:name, :offset, :size)

  # The lumps after a map marker, in order (doomdata.h ML_THINGS..).
  MAP_LUMPS = %w[THINGS LINEDEFS SIDEDEFS VERTEXES SEGS SSECTORS NODES SECTORS].freeze
  # Then REJECT (not used) and BLOCKMAP, which is not a table of records.
  BLOCKMAP_AT = MAP_LUMPS.size + 2

  # name => [record size, unpack directive, field names]
  RECORDS = {
    "THINGS" => [10, "s<5", %i[x y angle type flags]],
    "LINEDEFS" => [14, "S<2s<3S<2", %i[v1 v2 flags special tag right left]],
    "SIDEDEFS" => [30, "s<2a8a8a8S<", %i[xoff yoff top bottom mid sector]],
    "VERTEXES" => [4, "s<2", %i[x y]],
    "SEGS" => [12, "S<2s<S<s<2", %i[v1 v2 angle line side offset]],
    "SSECTORS" => [4, "S<2", %i[count first]],
    "NODES" => [28, "s<12S<2", %i[x y dx dy rt rb rl rr lt lb ll lr right left]],
    "SECTORS" => [26, "s<2Z8Z8s<3", %i[floor ceiling floorpic ceilingpic light special tag]]
  }.freeze

  NO_SIDE = 0xFFFF            # sidenum of a missing side
  SUBSECTOR_BIT = 0x8000      # NF_SUBSECTOR in a node child
  # The ceiling flat that shows the sky (r_sky.c's skyflatnum, F_SKY1).
  SKY_FLAT = "F_SKY1"
  TWO_SIDED = 4               # ML_TWOSIDED linedef flag
  PLAYER1_START = 1           # thing type
  # Thing types P_SpawnMapThing does not spawn as things: the player
  # starts (1-4) and the deathmatch starts (11).
  START_TYPES = [1, 2, 3, 4, 11].freeze
  MTF_NOTSINGLE = 16          # a thing only for multiplayer games
  # gameskill values (doomdef.h skill_t); the menu's third skill, "Hurt
  # me plenty", is sk_medium.
  SK_BABY = 0
  SK_MEDIUM = 2
  SK_NIGHTMARE = 4
  MAX_LUMPS = 65_536
  # The renderer rotates map-unit differences by sines scaled 2^10 and
  # needs every product inside a 25-bit fixnum: differences below 2^14.
  MAX_EXTENT = 16_384
  # Blockmap cells (128 units square) across and down: more than the
  # largest map needs.
  MAX_BLOCKS = 256

  # The map as the renderer reads it: flat integer arrays.
  Map = Data.define(:name, :vertex_x, :vertex_y, :seg_v1, :seg_v2, :seg_front,
                    :seg_back, :seg_ends, :ssector_first, :ssector_count,
                    :node_x, :node_y, :node_dx, :node_dy, :node_bbox,
                    :node_child, :sector_floor, :sector_ceiling, :sector_tag, :sector_sky,
                    :line_v1, :line_v2, :line_flags, :line_special, :line_tag,
                    :line_front, :line_back, :blockmap, :bsp_root, :player_start,
                    :thing_type, :thing_x, :thing_y, :thing_angle, :thing_flags, :sector_special)

  module_function

  def directory(bytes)
    raise Error, "file too short for a WAD header" if bytes.bytesize < 12

    id, count, offset = bytes.unpack("a4l<l<")
    raise Error, "not a WAD: #{id.inspect}" unless %w[IWAD PWAD].include?(id)
    raise Error, "bad lump count #{count}" unless (0..MAX_LUMPS).cover?(count)

    check_range(bytes, offset, count * 16, "directory")
    (0...count).map do
      pos, size, name = bytes.unpack("l<l<Z8", offset: offset + (_1 * 16))
      Lump.new(name: name, offset: pos, size: size)
    end
  end

  # The map named NAME (the last marker of that name wins, as in Doom's
  # W_GetNumForName) as a Map, with the things spawned at SKILL, or with
  # those of every skill when SKILL is nil (the guest picks by their
  # flags).
  def read_map(bytes, name, skill: nil)
    lumps = directory(bytes)
    marker = lumps.rindex { _1.name == name } or raise Error, "no map #{name}"
    parts = MAP_LUMPS.each_with_index.to_h do |lump_name, i|
      lump = lumps[marker + 1 + i]
      raise Error, "#{name}: expected #{lump_name}, found #{lump&.name.inspect}" unless lump&.name == lump_name

      [lump_name, records(bytes, lump)]
    end
    lump = lumps[marker + BLOCKMAP_AT]
    raise Error, "#{name}: expected BLOCKMAP, found #{lump&.name.inspect}" unless lump&.name == "BLOCKMAP"

    build_map(name, parts, blockmap(bytes, lump, parts["LINEDEFS"].size), skill)
  end

  def records(bytes, lump)
    size, directive, fields = RECORDS.fetch(lump.name)
    check_range(bytes, lump.offset, lump.size, lump.name)
    raise Error, "#{lump.name}: size #{lump.size} is not a multiple of #{size}" unless (lump.size % size).zero?

    (0...(lump.size / size)).map do
      fields.zip(bytes.unpack(directive, offset: lump.offset + (_1 * size))).to_h
    end
  end

  def check_range(bytes, offset, size, what)
    return if offset >= 0 && size >= 0 && offset + size <= bytes.bytesize

    raise Error, "#{what}: bytes #{offset}+#{size} outside the #{bytes.bytesize}-byte file"
  end

  def build_map(name, parts, blockmap, skill)
    vertexes, segs, ssectors, nodes, sectors = parts.values_at("VERTEXES", "SEGS", "SSECTORS", "NODES", "SECTORS")
    lines = parts["LINEDEFS"].each_with_index.map { line_sides(_1, _2, parts) }
    sides = segs.each_with_index.map { seg_sides(_1, _2, parts) }
    check_ssectors(ssectors, segs.size)
    children = nodes.each_with_index.flat_map { |node, i| node.values_at(:right, :left).map { node_child(_1, i, ssectors.size) } }
    check_depth(children)
    start = player_start(parts["THINGS"])
    things = spawned_things(parts["THINGS"], skill)
    check_extent(vertexes, nodes, [start] + things.map { _1.values_at(:x, :y) })
    Map.new(
      name: name,
      vertex_x: vertexes.map { _1[:x] }, vertex_y: vertexes.map { _1[:y] },
      seg_v1: segs.map { _1[:v1] }, seg_v2: segs.map { _1[:v2] },
      seg_front: sides.map(&:front), seg_back: sides.map(&:back), seg_ends: sides.map(&:ends),
      ssector_first: ssectors.map { _1[:first] }, ssector_count: ssectors.map { _1[:count] },
      node_x: nodes.map { _1[:x] }, node_y: nodes.map { _1[:y] },
      node_dx: nodes.map { _1[:dx] }, node_dy: nodes.map { _1[:dy] },
      node_bbox: nodes.flat_map { _1.values_at(:rt, :rb, :rl, :rr, :lt, :lb, :ll, :lr) },
      node_child: children,
      sector_floor: sectors.map { _1[:floor] }, sector_ceiling: sectors.map { _1[:ceiling] },
      sector_tag: sectors.map { _1[:tag] },
      sector_sky: sectors.map { _1[:ceilingpic].upcase == SKY_FLAT ? 1 : 0 },
      line_v1: parts["LINEDEFS"].map { _1[:v1] }, line_v2: parts["LINEDEFS"].map { _1[:v2] },
      line_flags: parts["LINEDEFS"].map { _1[:flags] }, line_special: parts["LINEDEFS"].map { _1[:special] },
      line_tag: parts["LINEDEFS"].map { _1[:tag] },
      line_front: lines.map(&:first), line_back: lines.map(&:last),
      blockmap: blockmap,
      bsp_root: bsp_root(nodes, ssectors),
      player_start: start,
      thing_type: things.map { _1[:type] }, thing_x: things.map { _1[:x] }, thing_y: things.map { _1[:y] },
      thing_angle: things.map { _1[:angle] }, thing_flags: things.map { _1[:flags] },
      sector_special: sectors.map { _1[:special] }
    )
  end

  # A seg's sectors: FRONT on its side, BACK on the other or -1; ENDS has
  # bit 0 set when its first vertex is an end of its linedef, bit 1 for
  # its second.
  SegSides = Data.define(:front, :back, :ends)

  def seg_sides(seg, i, parts)
    lines, sides, vertexes, sectors = parts.values_at("LINEDEFS", "SIDEDEFS", "VERTEXES", "SECTORS")
    raise Error, "seg #{i}: vertex out of range" unless [seg[:v1], seg[:v2]].all? { _1 < vertexes.size }
    raise Error, "seg #{i}: side #{seg[:side]}" unless [0, 1].include?(seg[:side])

    line = lines.fetch(seg[:line]) { raise Error, "seg #{i}: linedef #{seg[:line]} out of range" }
    front_side, back_side = seg[:side].zero? ? line.values_at(:right, :left) : line.values_at(:left, :right)
    front = side_sector(front_side, sides, sectors, "seg #{i}")
    back = line[:flags].anybits?(TWO_SIDED) && back_side != NO_SIDE ? side_sector(back_side, sides, sectors, "seg #{i}") : -1
    ends = [line[:v1], line[:v2]]
    SegSides.new(front: front, back: back, ends: (ends.include?(seg[:v1]) ? 1 : 0) | (ends.include?(seg[:v2]) ? 2 : 0))
  end

  # A linedef's sectors as [front, back]: back is the left side's sector,
  # or -1 without a left side, whatever the two-sided flag says (the game
  # code's backsector, as P_LoadLineDefs sets it). Doom needs a right side.
  def line_sides(line, i, parts)
    sides, vertexes, sectors = parts.values_at("SIDEDEFS", "VERTEXES", "SECTORS")
    raise Error, "linedef #{i}: vertex out of range" unless [line[:v1], line[:v2]].all? { _1 < vertexes.size }
    raise Error, "linedef #{i}: no right side" if line[:right] == NO_SIDE

    [side_sector(line[:right], sides, sectors, "linedef #{i}"),
     line[:left] == NO_SIDE ? -1 : side_sector(line[:left], sides, sectors, "linedef #{i}")]
  end

  def side_sector(side, sides, sectors, what)
    sector = sides.fetch(side) { raise Error, "#{what}: sidedef #{side} out of range" }[:sector]
    raise Error, "#{what}: sector #{sector} out of range" unless sector < sectors.size

    sector
  end

  # The BLOCKMAP lump, 16-bit words: origin x and y, columns, rows, then a
  # word per cell (row by row from the bottom left) giving where in the
  # lump its list starts, and the lists: linedef numbers ended by 0xFFFF.
  # The guest gets the same shape, each list ended by -1, with every
  # offset inside the table and every list ending in it and naming only
  # linedefs of the map; cells that shared a list still share it. Lists
  # keep the 0 node builders put first, which P_BlockLinesIterator reads
  # as linedef 0.
  def blockmap(bytes, lump, line_count)
    check_range(bytes, lump.offset, lump.size, "BLOCKMAP")
    words = bytes.byteslice(lump.offset, lump.size & ~1).unpack("S<*")
    raise Error, "BLOCKMAP: no header" if words.size < 4
    raise Error, "BLOCKMAP: #{words.size} words, limit #{BIAS - 1}" if words.size >= BIAS

    origin = words[0, 2].pack("S<2").unpack("s<2")
    columns, rows = words[2, 2]
    cells = columns * rows
    unless (1..MAX_BLOCKS).cover?(columns) && (1..MAX_BLOCKS).cover?(rows) && 4 + cells <= words.size
      raise Error, "BLOCKMAP: #{columns} by #{rows} cells in #{words.size} words"
    end

    offsets = words[4, cells]
    # Lists are read until the table would pass BIAS words, so a lump
    # whose cells share long lists cannot make the converter copy them
    # without end.
    size = 4 + cells
    lists = offsets.uniq.to_h do |offset|
      list = block_list(words, offset, line_count)
      size += list.size
      raise Error, "BLOCKMAP: more than #{BIAS - 1} words" if size >= BIAS

      [offset, list]
    end
    # Each list's start in the table written: after the header, the cell
    # offsets and the lists before it.
    ends = lists.values.map(&:size).each_with_object([4 + cells]) { |length, acc| acc << (acc.last + length) }
    starts = lists.keys.zip(ends).to_h
    origin + [columns, rows] + offsets.map { starts.fetch(_1) } + lists.values.flatten
  end

  def block_list(words, offset, line_count)
    raise Error, "BLOCKMAP: a cell's list at #{offset} is outside the lump" unless offset < words.size

    stop = (offset...words.size).find { words[_1] == 0xFFFF } or raise Error, "BLOCKMAP: the list at #{offset} does not end"
    list = words[offset...stop]
    bad = list.find { _1 >= line_count } and raise Error, "BLOCKMAP: the list at #{offset} names linedef #{bad}"
    list + [-1]
  end

  def check_ssectors(ssectors, seg_count)
    ssectors.each_with_index do |ss, i|
      next if ss[:count].positive? && ss[:first] + ss[:count] <= seg_count

      raise Error, "subsector #{i}: segs #{ss[:first]}+#{ss[:count]} outside #{seg_count}"
    end
  end

  # A child that is a node must come before its parent, as node builders
  # write them: the renderer's descent then always ends.
  def node_child(child, node, ssector_count)
    if child.anybits?(SUBSECTOR_BIT)
      ss = child & ~SUBSECTOR_BIT
      raise Error, "node #{node}: subsector #{ss} out of range" unless ss < ssector_count

      -1 - ss
    else
      raise Error, "node #{node}: child node #{child} does not precede it" unless child < node

      child
    end
  end

  # The renderer descends the tree recursively; Freedoom's maps are 19 to
  # 43 nodes deep. CHILDREN are the encoded children, two a node; a child
  # node precedes its parent, so one pass in order finds every depth.
  MAX_DEPTH = 128

  def check_depth(children)
    depths = children.each_slice(2).each_with_object([]) do |pair, acc|
      acc << (1 + pair.map { _1.negative? ? 0 : acc[_1] }.max)
    end
    raise Error, "the node tree is #{depths.max} deep, limit #{MAX_DEPTH}" if depths.any? { _1 > MAX_DEPTH }
  end

  # Nodes are written children first, so the root is the last; a map
  # without nodes is the one subsector 0 (r_main.c R_RenderView).
  def bsp_root(nodes, ssectors)
    return nodes.size - 1 unless nodes.empty?
    raise Error, "map has no subsectors" if ssectors.empty?

    -1
  end

  # Player 1's start as [x, y, angle in degrees]. Doom spawns the player at
  # each start in turn, so the last one is where play begins.
  def player_start(things)
    thing = things.reverse.find { _1[:type] == PLAYER1_START } or raise Error, "no player 1 start"
    thing.values_at(:x, :y, :angle)
  end

  # The things P_SpawnMapThing spawns in a single-player game at SKILL:
  # not the starts, not the multiplayer-only ones, and only those whose
  # option bits name the skill (bit 1 for sk_baby and sk_easy, 2 for
  # sk_medium, 4 for sk_hard and sk_nightmare); with SKILL nil, those of
  # any skill. The guest decides what each type is.
  def spawned_things(things, skill)
    raise Error, "skill #{skill.inspect}" unless skill.nil? || (SK_BABY..SK_NIGHTMARE).cover?(skill)

    bit = skill.nil? ? 7 : skill_bit(skill)
    things.reject { START_TYPES.include?(_1[:type]) || _1[:flags].anybits?(MTF_NOTSINGLE) || _1[:flags].nobits?(bit) }
  end

  def skill_bit(skill)
    case skill
    in SK_BABY then 1
    in SK_NIGHTMARE then 4
    else 1 << (skill - 1)
    end
  end

  # POINTS: [x, y] pairs that must lie inside the extent too (the player
  # start and the things).
  def check_extent(vertexes, nodes, points)
    xs = vertexes.map { _1[:x] } + nodes.flat_map { _1.values_at(:x, :rl, :rr, :ll, :lr) } + points.map(&:first)
    ys = vertexes.map { _1[:y] } + nodes.flat_map { _1.values_at(:y, :rt, :rb, :lt, :lb) } + points.map(&:last)
    [xs, ys].zip(%w[x y]).each do |values, axis|
      extent = values.max - values.min
      raise Error, "map is #{extent} units across in #{axis}, limit #{MAX_EXTENT - 1}" if extent >= MAX_EXTENT
    end
  end

  # ASCII spellings of the non-ASCII characters in Freedoom's COPYING.
  ASCII = { "\u00A9" => "(C)", "\u201C" => %q("), "\u201D" => %q("), "\u2018" => "'", "\u2019" => "'",
            "\uFEFF" => "", "\r" => "" }.freeze

  def ascii_notice(text)
    folded = text.gsub(/[^\n -~]/) { |c| ASCII.fetch(c) { raise Error, "notice: no ASCII for #{c.inspect}" } }
    folded.lines.map { _1.strip.empty? ? ";\n" : "; #{_1.rstrip}\n" }.join
  end

  # The map file lisp/render.lisp's DOOM-LOAD reads. The Lisp reader takes
  # about 1100 macroinstructions a number, so this is not Lisp: after
  # comment lines (starting with ";") come the line "DOOM-MAP name", then
  # for each table in TABLES a line "*NAME* count" and the numbers, 64 to
  # a line, and last the table *CHECKSUM*: the sum of all the numbers
  # modulo 2^17. A number is three characters "0".."o", six bits each,
  # high first, of the number plus 2^17; a count is one such number.
  TABLES = (Map.members - [:name]).freeze
  BIAS = 1 << 17
  PER_LINE = 64

  def to_map(map, source:, notice: nil)
    header = "; Map #{map.name} from #{source}, converted by tools/wad2map for lisp/render.lisp.\n"
    licence = notice ? ";\n#{ascii_notice(notice)}" : ""
    raise Error, "map name #{map.name.inspect}" unless map.name.match?(/\A[A-Z0-9]{1,8}\z/)
    raise Error, "source name #{source.inspect}" unless source.match?(/\A[ -~]*\z/)

    tables = TABLES.map { table_lines(_1, Array(map.public_send(_1))) }
    header + licence + "DOOM-MAP #{map.name}\n" + tables.join + table_lines(:checksum, [checksum(map) % BIAS])
  end

  def table_lines(field, values)
    name = "*#{field.to_s.tr("_", "-").upcase}*"
    "#{name} #{encode(values.size)}\n" + values.each_slice(PER_LINE).map { "#{_1.map { |v| encode(v) }.join}\n" }.join
  end

  def encode(value)
    biased = value + BIAS
    raise Error, "value #{value} does not fit the map file" unless (0...(1 << 18)).cover?(biased)

    [12, 6, 0].map { (48 + ((biased >> _1) & 63)).chr }.join
  end

  # The sum of every number in the file, as DOOM-LOAD reports it.
  def checksum(map) = TABLES.sum { Array(map.public_send(_1)).sum }
end
