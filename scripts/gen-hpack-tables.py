#!/usr/bin/env python3
"""Regenerate Sources/NetBirdCore/H2/HPACKTables.swift from RFC 7541."""
import re, urllib.request, pathlib
t = urllib.request.urlopen("https://www.rfc-editor.org/rfc/rfc7541.txt").read().decode()
codes = {}
for m in re.finditer(r"\(\s*(\d+)\)\s+([|01]+)\s+([0-9a-f]+)\s+\[\s*(\d+)\]", t):
    bits = m.group(2).replace("|", "")
    assert len(bits) == int(m.group(4)) and int(bits, 2) == int(m.group(3), 16)
    codes[int(m.group(1))] = (int(m.group(3), 16), int(m.group(4)))
a = t.index("\nAppendix A.  Static Table Definition")
st = []
for m in re.finditer(r"\|\s*(\d+)\s*\|\s*(\S+)\s*\|\s*([^|]*?)\s*\|", t[a:]):
    if int(m.group(1)) == len(st) + 1:
        st.append((m.group(2), m.group(3)))
assert len(codes) == 257 and len(st) == 61
out = ["// Generated from RFC 7541 (Appendix A static table, Appendix B Huffman code).",
       "// Do not edit; see scripts/gen-hpack-tables.py.", "", "enum HPACKTables {",
       "    static let staticTable: [(name: String, value: String)] = ["]
out += [f'        ("{n}", "{v}"),' for n, v in st]
out += ["    ]", "", "    /// (code, bit length) for symbols 0...256 (256 = EOS).",
        "    static let huffman: [(code: UInt32, bits: UInt8)] = ["]
out += [f"        (0x{codes[s][0]:x}, {codes[s][1]})," for s in range(257)]
out += ["    ]", "}", ""]
p = pathlib.Path(__file__).resolve().parent.parent / "Sources/NetBirdCore/H2/HPACKTables.swift"
p.write_text("\n".join(out))
print("wrote", p)
