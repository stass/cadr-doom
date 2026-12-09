# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

# Reads one map from a Doom WAD and writes it as a map file
# for lisp/render.lisp.
#
# The record layouts are those of linuxdoom-1.10 doomdata.h (mapthing_t,
# maplinedef_t, mapsidedef_t, mapvertex_t, mapseg_t, mapsubsector_t,
# mapnode_t, mapsector_t), all little-endian. The derived seg fields
# (front and back sector) follow p_setup.c P_LoadSegs.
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

  # name => [record size, unpack directive, field names]
  RECORDS = {
    "THINGS" => [10, "s<5", %i[x y angle type flags]],
    "LINEDEFS" => [14, "S<2s<3S<2", %i[v1 v2 flags special tag right left]],
    "SIDEDEFS" => [30, "s<2a8a8a8S<", %i[xoff yoff top bottom mid sector]],
    "VERTEXES" => [4, "s<2", %i[x y]],
    "SEGS" => [12, "S<2s<S<s<2", %i[v1 v2 angle line side offset]],
    "SSECTORS" => [4, "S<2", %i[count first]],
    "NODES" => [28, "s<12S<2", %i[x y dx dy rt rb rl rr lt lb ll lr right left]],
    "SECTORS" => [26, "s<2a8a8s<3", %i[floor ceiling floorpic ceilingpic light special tag]]
  }.freeze

  NO_SIDE = 0xFFFF            # sidenum of a missing side
  SUBSECTOR_BIT = 0x8000      # NF_SUBSECTOR in a node child
  TWO_SIDED = 4               # ML_TWOSIDED linedef flag
  PLAYER1_START = 1           # thing type
  MAX_LUMPS = 65_536
  # The renderer rotates map-unit differences by sines scaled 2^10 and
  # needs every product inside a 25-bit fixnum: differences below 2^14.
  MAX_EXTENT = 16_384

  # The map as the renderer reads it: flat integer arrays.
  Map = Data.define(:name, :vertex_x, :vertex_y, :seg_v1, :seg_v2, :seg_front,
                    :seg_back, :seg_ends, :ssector_first, :ssector_count,
                    :node_x, :node_y, :node_dx, :node_dy, :node_bbox,
                    :node_child, :sector_floor, :sector_ceiling, :bsp_root,
                    :player_start)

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
  # W_GetNumForName) as a Map.
  def read_map(bytes, name)
    lumps = directory(bytes)
    marker = lumps.rindex { _1.name == name } or raise Error, "no map #{name}"
    parts = MAP_LUMPS.each_with_index.to_h do |lump_name, i|
      lump = lumps[marker + 1 + i]
      raise Error, "#{name}: expected #{lump_name}, found #{lump&.name.inspect}" unless lump&.name == lump_name

      [lump_name, records(bytes, lump)]
    end
    build_map(name, parts)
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

  def build_map(name, parts)
    vertexes, segs, ssectors, nodes, sectors = parts.values_at("VERTEXES", "SEGS", "SSECTORS", "NODES", "SECTORS")
    sides = segs.each_with_index.map { seg_sides(_1, _2, parts) }
    check_ssectors(ssectors, segs.size)
    children = nodes.each_with_index.flat_map { |node, i| node.values_at(:right, :left).map { node_child(_1, i, ssectors.size) } }
    check_depth(children)
    start = player_start(parts["THINGS"])
    check_extent(vertexes, nodes, start)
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
      bsp_root: bsp_root(nodes, ssectors),
      player_start: start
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
    front = side_sector(front_side, sides, sectors, i)
    back = line[:flags].anybits?(TWO_SIDED) && back_side != NO_SIDE ? side_sector(back_side, sides, sectors, i) : -1
    ends = [line[:v1], line[:v2]]
    SegSides.new(front: front, back: back, ends: (ends.include?(seg[:v1]) ? 1 : 0) | (ends.include?(seg[:v2]) ? 2 : 0))
  end

  def side_sector(side, sides, sectors, seg)
    sector = sides.fetch(side) { raise Error, "seg #{seg}: sidedef #{side} out of range" }[:sector]
    raise Error, "seg #{seg}: sector #{sector} out of range" unless sector < sectors.size

    sector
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

  def check_extent(vertexes, nodes, start)
    xs = vertexes.map { _1[:x] } + nodes.flat_map { _1.values_at(:x, :rl, :rr, :ll, :lr) } + [start[0]]
    ys = vertexes.map { _1[:y] } + nodes.flat_map { _1.values_at(:y, :rt, :rb, :lt, :lb) } + [start[1]]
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
