"""Split ELF64 x86-64 GAS objects at section boundaries, preserving relocations."""
import collections
import struct

HEADER = struct.Struct("<16sHHIQQQIHHHHHH")
SECTION = struct.Struct("<IIQQQQIIQQ")
SYMBOL = struct.Struct("<IBBHQQ")
RELA = struct.Struct("<QQq")
FRAME_HEADER = struct.Struct("<II")
ORDINARY_SECTIONS = (b".text", b".rodata", b".data", b".bss")
SHF_MERGE = 0x10
SHF_STRINGS = 0x20
SHF_TLS = 0x400

def records(layout, data):
    return list(layout.iter_unpack(data))

def string(table, offset):
    return table[offset:table.index(0, offset)]


def split_frames(data, relocations, text_section):
    """Group GNU x86-64 FDEs by text section, with the CIEs each group uses."""
    relocations = sorted(relocations)
    position = 0
    cursor = 0
    cies = {}
    groups = collections.defaultdict(list)
    while position + FRAME_HEADER.size <= len(data):
        size, cie_id = FRAME_HEADER.unpack_from(data, position)
        end = position + 4 + size
        if size < 4 or size == 0xffffffff or end > len(data):
            return {}
        entries = []
        while cursor < len(relocations) and relocations[cursor][0] < end:
            offset, _, _ = relocations[cursor]
            if offset < position + FRAME_HEADER.size:
                return {}
            entries.append(relocations[cursor])
            cursor += 1
        entry = position, end, entries
        if cie_id == 0:
            cies[position] = entry
        else:
            cie = position + 4 - cie_id
            if cie not in cies or not entries or entries[0][0] != position + FRAME_HEADER.size:
                return {}
            _, info, _ = entries[0]
            if not (section := text_section(info)):
                return {}
            groups[section].append((entry, cie))
        position = end
    if position != len(data) or cursor != len(relocations) or len(groups) < 2:
        return {}

    result = {}
    for section, frames in groups.items():
        section_data = bytearray()
        section_relas = bytearray()
        placed_cies = {}

        def append(entry):
            start, end, entries = entry
            offset = len(section_data) - start
            section_data.extend(data[start:end])
            for at, info, addend in entries:
                section_relas.extend(RELA.pack(at + offset, info, addend))

        for entry, cie in frames:
            if cie not in placed_cies:
                placed_cies[cie] = len(section_data)
                append(cies[cie])
            start = len(section_data)
            append(entry)
            struct.pack_into("<I", section_data, start + 4, start + 4 - placed_cies[cie])
        result[section] = bytes(section_data), bytes(section_relas)
    return result


class Strings:
    def __init__(self):
        self.data = bytearray(b"\0")
        self.offsets = {b"": 0}

    def add(self, value):
        if value not in self.offsets:
            self.offsets[value] = len(self.data)
            self.data.extend(value + b"\0")
        return self.offsets[value]

class Object:
    def __init__(self, data):
        self.header = HEADER.unpack_from(data)
        ident, kind, machine, _, _, _, start, _, _, _, _, size, count, names = self.header
        if ident[:7] != b"\x7fELF\x02\x01\x01" or (kind, machine, size) != (1, 62, SECTION.size):
            raise ValueError("expected relocatable little-endian x86-64 ELF")
        self.sections = records(SECTION, data[start:start + count * size])
        self.data = [data[s[4]:s[4] + s[5]] if s[1] != 8 else b"" for s in self.sections]
        self.names = [string(self.data[names], s[0]) for s in self.sections]
        symtab, = (i for i, s in enumerate(self.sections) if s[1] == 2)
        self.symbols = records(SYMBOL, self.data[symtab])
        strings = self.data[self.sections[symtab][6]]
        self.symbol_names = [string(strings, s[0]) for s in self.symbols]
        self.alloc = {i for i, s in enumerate(self.sections) if s[2] & 2 and s[5]}
        # Extraction reads the selected sections without walking the full object.
        self.groups = {}
        self.section_groups = collections.defaultdict(list)
        self.relocations = collections.defaultdict(list)
        for i, section in enumerate(self.sections):
            if section[1] == 17:
                members = self.groups[i] = [n for n, in struct.iter_unpack("<I", self.data[i])]
                for member in members[1:]:
                    self.section_groups[member].append(i)
            if section[1] == 4 and section[7] in self.alloc:
                self.relocations[section[7]].append(i)
            if section[1] == 9 and section[7] in self.alloc:
                raise ValueError("unsupported ELF REL relocation")
        self.group_signatures = {self.sections[group][7] for group in self.groups}
        self.merge_anchors = set()
        self.section_symbols = collections.defaultdict(list)
        for i, symbol in enumerate(self.symbols):
            if symbol[3] in self.alloc:
                self.section_symbols[symbol[3]].append(i)
        self.exports = {
            self.symbol_names[i].decode(): s[3] for i, s in enumerate(self.symbols)
            if s[1] >> 4 in (1, 2) and s[3] in self.alloc and s[2] & 3 != 1
        }

    def split_unwind_frames(self):
        for index in sorted(self.alloc):
            header = self.sections[index]
            if (self.names[index] != b".eh_frame" or self.section_groups[index]
                    or header[6] or header[7]):
                continue
            if any(self.symbols[s][1] != 3 for s in self.section_symbols[index]):
                continue
            relocation_sections = self.relocations[index]
            if len(relocation_sections) != 1:
                continue
            rel = relocation_sections[0]
            if any(self.symbols[info >> 32][3] == index
                   for entries in self.relocations.values() for other in entries
                   for _, info, _ in records(RELA, self.data[other])):
                continue

            def text_section(info):
                symbol = self.symbols[info >> 32]
                section = symbol[3]
                # R_X86_64_64, R_X86_64_PC32, R_X86_64_PC64
                if (info & 0xffffffff) in (1, 2, 24) and section in self.alloc and self.sections[section][2] & 4:
                    return section
                return None

            fragments = split_frames(self.data[index], records(RELA, self.data[rel]), text_section)
            if not fragments:
                continue
            self.alloc.remove(index)
            del self.relocations[index]
            for data, relas in fragments.values():
                frame = len(self.sections)
                link = self.sections[rel][6]
                self.sections.extend([
                    (*header[:5], len(data), *header[6:]),
                    (*self.sections[rel][:5], len(relas), link, frame, 8, RELA.size),
                ])
                self.names.extend((self.names[index], self.names[rel]))
                self.data.extend((data, relas))
                self.alloc.add(frame)
                self.relocations[frame].append(frame + 1)

    def partition(self, split_locals=False):
        links = {i: set() for i in self.alloc}

        def tie(sections):
            sections = sorted(set(sections) & self.alloc)
            for a, b in zip(sections, sections[1:]):
                links[a].add(b)
                links[b].add(a)

        for members in self.groups.values():
            tie(members[1:])
        for i in self.alloc:
            section = self.sections[i]
            if section[2] & 0x80:
                tie((i, section[6]))
            for reloc in self.relocations[i]:
                for _, info, _ in records(RELA, self.data[reloc]):
                    index = info >> 32
                    symbol = self.symbols[index]
                    if symbol[1] >> 4 == 0:
                        if not (split_locals and self.can_split_local(i, index)):
                            tie((i, symbol[3]))
                    elif symbol[2] & 3 in (1, 2):
                        tie((i, symbol[3]))
        pending = set(self.alloc)
        for start in sorted(self.alloc):
            if start not in pending:
                continue
            component = set()
            todo = [start]
            while todo:
                i = todo.pop()
                if i in pending:
                    pending.remove(i)
                    component.add(i)
                    todo.extend(links[i])
            yield component

    def split_merge_constants(self):
        # A hidden alias keeps the entry's address. Addends must stay inside
        # that entry, since the linker can move its neighbors when merging.
        sections = {i: section[9] for i in self.alloc
                    if (section := self.sections[i])[1] == 1 and section[2] == (2 | SHF_MERGE)
                    and section[9] and section[5] % section[9] == 0 and not self.relocations[i]}
        accepted, rejected = set(), set()
        for entries in self.relocations.values():
            for rel in entries:
                for _, info, addend in records(RELA, self.data[rel]):
                    index = info >> 32
                    _, kind, _, section, offset, size = self.symbols[index]
                    stride = sections.get(section)
                    if stride is None:
                        continue
                    # x86-64 PC32 RIP-relative references subtract four bytes.
                    adjust = {1: 0, 2: 4}.get(info & 0xffffffff)
                    if (kind in (0, 1) and self.symbol_names[index] and offset % stride == 0
                            and offset < self.sections[section][5] and size <= stride
                            and adjust is not None and 0 <= addend + adjust < stride):
                        accepted.add(index)
                    else:
                        rejected.add(index)
        self.merge_anchors = accepted - rejected
        unsafe_sections = {self.symbols[index][3] for index in rejected}
        compacted = False
        for section, stride in sorted(sections.items()):
            if section not in unsafe_sections:
                if self.compact_merge_constants(section, stride):
                    compacted = True
        return compacted

    def compact_merge_constants(self, section, stride):
        header = self.sections[section]
        if header[6] or header[7] or self.section_groups[section] or stride % max(header[8], 1):
            return
        anchors = self.section_symbols[section]
        used = set()
        for index in anchors:
            _, kind, _, _, offset, size = self.symbols[index]
            if kind == 3:  # Unreferenced STT_SECTION uses the section base.
                if offset or size:
                    return False
                continue
            if kind not in (0, 1) or offset >= header[5] or offset % stride + size > stride:
                return
            used.add(offset // stride * stride)
        if not used:
            return

        unique = {}
        destinations = {}
        data = bytearray()
        for offset in sorted(used):
            entry = self.data[section][offset:offset + stride]
            if entry not in unique:
                unique[entry] = len(data)
                data.extend(entry)
            destinations[offset] = unique[entry]
        if len(data) == header[5]:
            return

        # A merge entry's neighbors are not part of its identity. Preserve
        # the displacement of every local symbol within its own entry.
        for index in anchors:
            name, kind, visibility, _, offset, size = self.symbols[index]
            if kind != 3:
                value = destinations[offset // stride * stride] + offset % stride
                self.symbols[index] = name, kind, visibility, section, value, size
        self.sections[section] = (*header[:5], len(data), *header[6:])
        self.data[section] = bytes(data)
        return True

    def can_split_local(self, source, symbol):
        target = self.symbols[symbol][3]
        if target not in self.alloc or symbol in self.group_signatures:
            return False

        def ordinary(i):
            return (not (self.sections[i][2] & (SHF_MERGE | SHF_STRINGS | SHF_TLS)) and
                    any(self.names[i] == prefix or self.names[i].startswith(prefix + b".")
                        for prefix in ORDINARY_SECTIONS))

        return ordinary(source) and (ordinary(target) or symbol in self.merge_anchors)

    def local_references(self, alloc):
        for section in sorted(alloc):
            for relocation in self.relocations[section]:
                for _, info, _ in records(RELA, self.data[relocation]):
                    index = info >> 32
                    symbol = self.symbols[index]
                    if symbol[1] >> 4 == 0 and self.can_split_local(section, index):
                        yield index

    def local_units(self, units, namespace):
        section_unit = {section: i for i, unit in enumerate(units) for section in unit}
        edges = [set() for _ in units]
        cross_unit_symbols = set()
        for i, unit in enumerate(units):
            for symbol in self.local_references(unit):
                target = section_unit[self.symbols[symbol][3]]
                if target != i:
                    edges[i].add(target)
                    cross_unit_symbols.add(symbol)
        # Unrelated ELF entries such as GAS include guards must not change aliases.
        promoted = {symbol: f"__asmr_private_{namespace}_{ordinal}".encode()
                    for ordinal, symbol in enumerate(sorted(cross_unit_symbols))}
        if promoted and not set(promoted.values()).isdisjoint(self.symbol_names):
            raise ValueError("sparse private alias conflicts with an input ELF symbol")
        return edges, promoted

    def extract(self, alloc, promoted=None):
        promoted = promoted or {}
        relocs = {reloc for i in alloc for reloc in self.relocations[i]}
        groups = {group for i in alloc for group in self.section_groups[i]}
        selected = sorted(alloc | relocs | groups)
        section_map = {old: new for new, old in enumerate(selected, 1)}
        used = {info >> 32 for i in relocs for _, info, _ in records(RELA, self.data[i])}
        used.update(self.sections[i][7] for i in groups)
        used.update(i for section in alloc for i in self.section_symbols[section]
                    if self.symbols[i][1] >> 4)
        used.update(i for section in alloc for i in self.section_symbols[section] if i in promoted)
        used.discard(0)
        ids = sorted(used, key=lambda i: (i in promoted or self.symbols[i][1] >> 4 != 0,
                                          self.symbol_names[i], self.symbols[i][3]))
        symbol_map = {old: new for new, old in enumerate(ids, 1)}
        symbol_map[0] = 0
        strings = Strings()
        sections = Strings()
        symbols = bytearray(SYMBOL.size)
        unresolved = set()
        weak = set()
        locals_count = 1
        for i in ids:
            _, info, visibility, section, value, size = self.symbols[i]
            name = self.symbol_names[i]
            if i in promoted:
                name = promoted[i]
                # Use a hidden STB_GLOBAL alias for relocations between files.
                info = 0x10
                visibility = 2
            if info >> 4 == 0:
                locals_count += 1
            if section in section_map:
                section = section_map[section]
            elif section < 0xff00:
                if info >> 4 == 0:
                    raise ValueError("unresolved local ELF symbol")
                section, value, size = 0, 0, 0
                if i not in promoted:
                    (weak if info >> 4 == 2 else unresolved).add(name.decode())
            symbols.extend(SYMBOL.pack(strings.add(name), info, visibility, section, value, size))
        payload = bytearray(HEADER.size)
        headers = [bytes(SECTION.size)]
        symtab = len(selected) + 1

        def append(name, kind, flags, data, size, link=0, info=0, align=1, entsize=0):
            payload.extend(bytes(-len(payload) % max(align, 1)))
            headers.append(SECTION.pack(sections.add(name), kind, flags, 0, len(payload),
                                        size, link, info, align, entsize))
            payload.extend(data)

        for i in selected:
            _, kind, flags, _, _, size, link, info, align, entsize = self.sections[i]
            data = self.data[i]
            if kind == 4:
                data = b"".join(RELA.pack(off, (symbol_map[r >> 32] << 32) | (r & 0xffffffff), add)
                                for off, r, add in records(RELA, data))
                link, info = symtab, section_map[info]
            elif kind == 17:
                members = self.groups[i]
                values = [members[0]] + [section_map[m] for m in members[1:] if m in section_map]
                data = struct.pack(f"<{len(values)}I", *values)
                size, link, info = len(data), symtab, symbol_map[info]
            elif link:
                if link not in section_map:
                    raise ValueError(f"unsupported section link for {self.names[i]!r}")
                link = section_map[link]
            append(self.names[i], kind, flags, data, size, link, info, align, entsize)
        append(b".symtab", 2, 0, symbols, len(symbols), symtab + 1, locals_count, 8, SYMBOL.size)
        append(b".strtab", 3, 0, strings.data, len(strings.data))
        append(b".note.GNU-stack", 1, 0, b"", 0)
        sections.add(b".shstrtab")
        append(b".shstrtab", 3, 0, sections.data, len(sections.data))
        payload.extend(bytes(-len(payload) % 8))
        start = len(payload)
        payload.extend(b"".join(headers))
        payload[:HEADER.size] = HEADER.pack(
            *self.header[:6], start, self.header[7], HEADER.size, 0, 0,
            SECTION.size, len(headers), len(headers) - 1,
        )
        return bytes(payload), sorted(unresolved), sorted(weak)
