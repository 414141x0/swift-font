#!/usr/bin/env python3
"""Generates SwiftFont's Unicode property tables and syllable automata.

    python3 -I Tools/unicode/gen_unicode.py <ucd-dir> <ms-use-dir> <FontUnicode-dir> <FontShaper-dir>

Inputs are the plain-text Unicode Character Database files, plus Microsoft's Universal Shaping Engine
category overrides. Everything is emitted as `InlineArray` literals, which the Embedded Swift optimizer
places in read-only data: no lazy initialisation, no heap, no `unsafe`.
"""
import os, re, sys

UCD, MSUSE, OUT, SHAPER_OUT = sys.argv[1:5]
N = 0x110000

def rows(name, base=UCD):
    with open(os.path.join(base, name), encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line: continue
            fields = [x.strip() for x in line.split(";")]
            a, _, b = fields[0].partition("..")
            yield int(a, 16), int(b or a, 16), fields[1:]

def load(name, default, column=0, only=None, base=UCD):
    t = [default] * N
    with open(os.path.join(base, name), encoding="utf-8") as f:
        for line in f:
            m = re.match(r"# @missing: ([0-9A-F]+)\.\.([0-9A-F]+); *(\w+)", line)
            if m and only is None and column == 0:
                v = LONG.get(m[3], m[3])
                for u in range(int(m[1], 16), int(m[2], 16) + 1): t[u] = v
    for a, b, f in rows(name, base):
        if only is not None and f[0] != only: continue
        for u in range(a, b + 1): t[u] = f[column] if only is None else True
    return t

LONG = {"Left_To_Right": "L", "Right_To_Left": "R", "Arabic_Letter": "AL", "European_Terminator": "ET",
        "Boundary_Neutral": "BN", "Unassigned": "Cn", "Unknown": "Unknown"}

# ---------------------------------------------------------------- UnicodeData
gc = ["Cn"] * N; ccc = [0] * N; decomp = {}
first = None
for line in open(os.path.join(UCD, "UnicodeData.txt"), encoding="utf-8"):
    f = line.rstrip("\n").split(";"); u = int(f[0], 16)
    if f[1].endswith(", First>"): first = u; continue
    span = range(first, u + 1) if f[1].endswith(", Last>") else (u,)
    first = None
    for x in span: gc[x] = f[2]; ccc[x] = int(f[3])
    if f[5] and not f[5].startswith("<"):
        d = [int(x, 16) for x in f[5].split()]; decomp[u] = (d[0], d[1] if len(d) > 1 else 0)

scripts = load("Scripts.txt", "Unknown")
sc_alias = {}
for line in open(os.path.join(UCD, "PropertyValueAliases.txt"), encoding="utf-8"):
    f = [x.strip() for x in line.split("#")[0].split(";")]
    if f[0] == "sc": sc_alias[f[2]] = f[1]
script4 = [sc_alias[s] for s in scripts]
di_ucd = load("DerivedCoreProperties.txt", False, only="Default_Ignorable_Code_Point")
ea = load("EastAsianWidth.txt", "N"); vo = load("VerticalOrientation.txt", "R")
bidi = load("DerivedBidiClass.txt", "L"); lb = load("LineBreak.txt", "XX")
gcb = load("GraphemeBreakProperty.txt", "Other"); wb = load("WordBreakProperty.txt", "Other")
sb = load("SentenceBreakProperty.txt", "Other")
incb = ["None"] * N
for a, b, f in rows("DerivedCoreProperties.txt"):
    if f[0] == "InCB":
        for u in range(a, b + 1): incb[u] = f[1]
extpict = load("emoji-data.txt", False, only="Extended_Pictographic")
emojipres = load("emoji-data.txt", False, only="Emoji_Presentation")
emoji = load("emoji-data.txt", False, only="Emoji")
blocks = load("Blocks.txt", "No_Block")
isc = load("IndicSyllabicCategory.txt", "Other"); ipc = load("IndicPositionalCategory.txt", "NA")
ipc = ["Not_Applicable" if x == "NA" else x for x in ipc]

jt = {}
for a, b, f in rows("ArabicShaping.txt"):
    t = f[1]
    if f[2] == "ALAPH": t = "ALAPH"
    elif f[2] == "DALATH RISH": t = "DALATH_RISH"
    for u in range(a, b + 1): jt[u] = t

# ---------------------------------------------------------------- Modified combining classes
# Hebrew/Arabic/Syriac/Telugu/Thai/Lao/Tibetan classes permuted into the order fonts expect marks in.
MCC = {10:22,11:15,12:16,13:17,14:23,15:18,16:19,17:20,18:21,19:14,20:24,21:12,22:25,23:13,24:10,25:11,26:26,
       27:28,28:29,29:30,30:31,31:32,32:33,33:27,34:34,35:35,36:36,84:4,91:5,103:3,107:107,118:118,122:122,
       129:129,130:132,132:131}
def mcc(u):
    if u in (0x1A60, 0x0FC6): return 254
    if u == 0x0F39: return 127
    return MCC.get(ccc[u], ccc[u])

# Shaping hides only ignorables that never carry ink; Hangul fillers and similar stay visible.
def di_shape(u):
    return u in (0xAD, 0x34F, 0x61C, 0x17B4, 0x17B5, 0xFEFF) or 0x180B <= u <= 0x180F or 0x200B <= u <= 0x200F \
        or 0x202A <= u <= 0x202E or 0x2060 <= u <= 0x206F or 0xFE00 <= u <= 0xFE0F or 0xFFF0 <= u <= 0xFFF8 \
        or 0x1D173 <= u <= 0x1D17A or 0xE0000 <= u <= 0xE0FFF

# ---------------------------------------------------------------- Indic / Khmer / Myanmar categories
INDIC = dict(X=0, C=1, V=2, IV=2, N=3, DB=3, H=4, ZWNJ=5, ZWJ=6, M=7, SM=8, A=9, VD=9, PLACEHOLDER=10, GB=10,
             DOTTEDCIRCLE=11, RS=12, MPst=13, Repha=14, Ra=15, CM=16, Symbol=17, CS=18, VAbv=20, VBlw=21,
             VPre=22, VPst=23, Robatic=25, Xgroup=26, Ygroup=27, As=32, MH=35, MR=36, MW=37, MY=38, PT=39,
             VS=40, ML=41, SMPst=57)
POS = dict(START=0, RA_TO_BECOME_REPH=1, PRE_M=2, PRE_C=3, BASE_C=4, AFTER_MAIN=5, ABOVE_C=6, BEFORE_SUB=7,
           BELOW_C=8, AFTER_SUB=9, BEFORE_POST=10, POST_C=11, AFTER_POST=12, SMVD=13, END=14)
INDIC_BLOCKS = {"Basic Latin", "Latin-1 Supplement", "Devanagari", "Bengali", "Gurmukhi", "Gujarati", "Oriya",
    "Tamil", "Telugu", "Kannada", "Malayalam", "Myanmar", "Khmer", "Vedic Extensions", "General Punctuation",
    "Superscripts and Subscripts", "Devanagari Extended", "Myanmar Extended-B", "Myanmar Extended-A",
    "Myanmar Extended-C", "Devanagari Extended-A", "Bengali Supplement"}
CAT = dict(Other="X", Avagraha="Symbol", Bindu="SM", Brahmi_Joining_Number="PLACEHOLDER", Cantillation_Mark="A",
    Consonant="C", Consonant_Dead="C", Consonant_Final="CM", Consonant_Head_Letter="C",
    Consonant_Initial_Postfixed="C", Consonant_Killer="M", Consonant_Medial="CM",
    Consonant_Placeholder="PLACEHOLDER", Consonant_Preceding_Repha="Repha", Consonant_Prefixed="X",
    Consonant_Subjoined="CM", Consonant_Succeeding_Repha="CM", Consonant_With_Stacker="CS", Gemination_Mark="SM",
    Invisible_Stacker="H", Joiner="ZWJ", Modifying_Letter="X", Non_Joiner="ZWNJ", Nukta="N", Number="PLACEHOLDER",
    Number_Joiner="PLACEHOLDER", Pure_Killer="M", Register_Shifter="RS", Syllable_Modifier="SM", Tone_Letter="X",
    Tone_Mark="N", Virama="H", Visarga="SM", Vowel="V", Vowel_Dependent="M", Vowel_Independent="V")
PCAT = dict(Not_Applicable="END", Left="PRE_C", Top="ABOVE_C", Bottom="BELOW_C", Right="POST_C",
    Bottom_And_Right="POST_C", Left_And_Right="POST_C", Top_And_Bottom="BELOW_C", Top_And_Bottom_And_Left="BELOW_C",
    Top_And_Bottom_And_Right="POST_C", Top_And_Left="ABOVE_C", Top_And_Left_And_Right="POST_C",
    Top_And_Right="POST_C", Overstruck="AFTER_MAIN", Visual_Order_Left="PRE_M")
def many(pairs):
    out = {}
    for cat, spec in pairs.items():
        for tok in spec.split():
            a, _, b = tok.partition("-")
            for u in range(int(a, 16), int(b or a, 16) + 1): out[u] = cat
    return out
OVERRIDE = many({"VS": "FE00-FE0F",
    "PLACEHOLDER": "2015 2022 25FB-25FE 09FC 0C80 0D04 17D9 104A", "DOTTEDCIRCLE": "25CC",
    "Ra": "0930 09B0 09F0 0A30 0AB0 0B30 0BB0 0C30 0CB0 0D30 179A 1004 101B 105A",
    "SM": "0953 0954 11301-11303 1038 1087-108D 108F 109A-109C", "MPst": "0A40", "C": "0A72 0A73 104E",
    "A": "1CE2-1CE8 1CED 1032 1036", "Symbol": "A8F2-A8F7 1CE9-1CEC 1CEE-1CF1", "M": "0A51",
    "N": "1133B 1133C 0AFB 0B55", "Robatic": "17CC 17C9 17CA", "Xgroup": "17C6 17CB 17CD-17D1",
    "Ygroup": "17C7 17C8 17DD 17D3", "As": "103A", "MH": "103E", "ML": "1060", "MR": "103C", "MW": "103D 1082",
    "MY": "103B 105E 105F", "PT": "1063 1064 1069-106D AA7B"})
def matra_position(u, pos, block):
    A, P, S, B = "AFTER_SUB", "AFTER_POST", "AFTER_SUB", "BEFORE_SUB"
    if pos == "PRE_C": return "PRE_M"
    if pos == "POST_C":
        if block == "Telugu": return B if u <= 0x0C42 else A
        if block == "Kannada": return B if u < 0x0CC3 or u > 0x0CD6 else A
        return P if block in ("Bengali", "Gurmukhi", "Gujarati", "Oriya", "Tamil", "Malayalam") else A
    if pos == "ABOVE_C":
        return {"Gurmukhi": P, "Oriya": "AFTER_MAIN", "Telugu": B, "Kannada": B}.get(block, A)
    if pos == "BELOW_C":
        return {"Gurmukhi": P, "Gujarati": P, "Tamil": P, "Malayalam": P, "Telugu": B, "Kannada": B}.get(block, A)
    raise AssertionError((hex(u), pos, block))
indic = {}
for u in range(0x20000):
    listed = isc[u] != "Other" or ipc[u] != "Not_Applicable"
    ok = listed and (blocks[u] in INDIC_BLOCKS or u in (0xA0, 0x25CC))
    if not ok and u not in OVERRIDE: continue
    cat = CAT[isc[u]] if ok else "X"
    pos = PCAT[ipc[u]] if ok else "END"
    # Kept as a literal comparison against the *mapped* name's source: marks without a position are post-base.
    if cat == "SM" and ipc[u] == "Not_Applicable": cat = "SMPst"
    if u in OVERRIDE: cat = OVERRIDE[u]
    if cat not in ("CM", "SM", "RS", "H", "M", "MPst"): pos = "END"
    if cat in ("C", "CS", "Ra", "CM", "V", "PLACEHOLDER", "DOTTEDCIRCLE"): pos = "BASE_C"
    elif cat in ("M", "MPst"):
        if blocks[u].startswith(("Khmer", "Myanmar")):
            cat = {"PRE_C": "VPre", "ABOVE_C": "VAbv", "BELOW_C": "VBlw", "POST_C": "VPst"}[pos]
        else: pos = matra_position(u, pos, blocks[u])
    elif cat in ("SM", "SMPst", "VD", "A", "Symbol"): pos = "SMVD"
    if u == 0x0A51: pos = "BELOW_C"
    if u == 0x0B01: pos = "BEFORE_SUB"
    indic[u] = (INDIC[cat], POS[pos])

# ---------------------------------------------------------------- Universal Shaping Engine categories
USE = dict(O=0, B=1, N=4, GB=5, CGJ=6, SUB=11, H=12, HN=13, ZWNJ=14, WJ=16, R=18, CS=43, IS=44, Sk=48, G=49, J=50,
    SB=51, SE=52, HVM=53, HM=54, HR=55, RK=56, SP=57, FAbv=24, FBlw=25, FPst=26, MAbv=27, MBlw=28, MPst=29, MPre=30,
    CMAbv=31, CMBlw=32, VAbv=33, VBlw=34, VPst=35, VPre=22, VMAbv=37, VMBlw=38, VMPst=39, VMPre=23, SMAbv=41,
    SMBlw=42, FMAbv=45, FMBlw=46, FMPst=47)
uisc, uipc, listed = list(isc), list(ipc), set()
for name, t in (("IndicSyllabicCategory.txt", uisc), ("IndicPositionalCategory.txt", uipc)):
    for a, b, f in rows(name): listed.update(range(a, b + 1))
for a, b, f in rows("IndicSyllabicCategory-Additional.txt", MSUSE):
    v = "Syllable_Modifier" if f[0] == "Consonant_Final_Modifier" else f[0]
    for u in range(a, b + 1): uisc[u] = v; listed.add(u)
for a, b, f in rows("IndicPositionalCategory-Additional.txt", MSUSE):
    v = "Not_Applicable" if f[0] == "NA" else f[0]
    for u in range(a, b + 1): uipc[u] = v; listed.add(u)
listed.update(jt); listed.update(u for u in range(N) if di_ucd[u] or gc[u] == "Zs")
listed.update((0x2015, 0x2022, 0x25FB, 0x25FC, 0x25FD, 0x25FE))
OTHER_BASES = (0x2015, 0x2022, 0x25FB, 0x25FC, 0x25FD, 0x25FE)
UPOS = {"F": dict(Abv="Top", Blw="Bottom", Pst="Right"),
    "M": dict(Abv="Top", Blw="Bottom Bottom_And_Left Bottom_And_Right", Pst="Right", Pre="Left Top_And_Bottom_And_Left"),
    "CM": dict(Abv="Top", Blw="Bottom Overstruck"),
    "V": dict(Abv="Top Top_And_Bottom Top_And_Bottom_And_Right Top_And_Right", Blw="Bottom Overstruck Bottom_And_Right",
              Pst="Right", Pre="Left Top_And_Left Top_And_Left_And_Right Left_And_Right"),
    "VM": dict(Abv="Top", Blw="Bottom Overstruck", Pst="Right", Pre="Left"),
    "SM": dict(Abv="Top", Blw="Bottom"), "FM": dict(Abv="Top", Blw="Bottom", Pst="Not_Applicable")}
SIMPLE = dict(Brahmi_Joining_Number="N", Consonant_Succeeding_Repha="F", Syllable_Modifier="FM",
    Consonant_Initial_Postfixed="M", Nukta="CM", Gemination_Mark="CM", Consonant_Killer="CM",
    Consonant_With_Stacker="CS", Number_Joiner="HN", Hieroglyph="G", Hieroglyph_Joiner="J", Hieroglyph_Mirror="HR",
    Hieroglyph_Modifier="HM", Hieroglyph_Mark_Begin="SB", Hieroglyph_Segment_Begin="SB", Hieroglyph_Mark_End="SE",
    Hieroglyph_Segment_End="SE", Non_Joiner="ZWNJ", Reordering_Killer="RK", Consonant_Preceding_Repha="R",
    Consonant_Prefixed="R", Symbol_Modifier="SM", Pure_Killer="V", Tone_Mark="VM", Cantillation_Mark="VM",
    Register_Shifter="VM", Visarga="VM", Consonant_Placeholder="GB")
def use_category(u):
    s, p, g, j, d = uisc[u], uipc[u], gc[u], jt.get(u, "X"), di_ucd[u]
    if 0x1CE2 <= u <= 0x1CE8: s = "Cantillation_Mark"
    if 0x0F18 <= u <= 0x0F19 or 0x0F3E <= u <= 0x0F3F: s = "Vowel_Dependent"
    if u == 0x1CED: s = "Tone_Mark"
    if u in (0x11302, 0x11303, 0x114C1): p = "Top"
    joins = j in ("C", "D", "L", "R", "ALAPH", "DALATH_RISH") and s != "Joiner"
    if u == 0x0DCA: c = "HVM"
    elif u == 0x1A60: c = "Sk"
    elif s in ("Number", "Consonant", "Consonant_Head_Letter", "Tone_Letter", "Vowel_Independent") or joins or \
        (g == "Lo" and s in ("Avagraha", "Bindu", "Consonant_Final", "Consonant_Medial", "Consonant_Subjoined",
                             "Vowel", "Vowel_Dependent")): c = "B"
    elif s in SIMPLE: c = SIMPLE[s]
    elif u in OTHER_BASES: c = "GB"
    elif s == "Joiner" or (d and g in ("Mc", "Me", "Mn")): c = "CGJ"
    elif s == "Consonant_Final": c = "F"
    elif s == "Consonant_Medial": c = "M"
    elif s == "Consonant_Subjoined": c = "SUB"
    elif s == "Virama": c = "H"
    elif s == "Invisible_Stacker": c = "IS"
    elif s in ("Vowel", "Vowel_Dependent"): c = "V"
    elif s == "Bindu": c = "VM"
    elif g == "Zs": c = "SP"
    elif (d and u not in (0x115F, 0x1160, 0x3164, 0xFFA0, 0x1BCA0, 0x1BCA1, 0x1BCA2, 0x1BCA3) and s == "Other") \
        or g == "Cn": c = "WJ"
    else: c = "O"
    if c in UPOS:
        m = [k for k, v in UPOS[c].items() if p in v.split()]
        assert len(m) == 1, (hex(u), c, s, p)
        c += m[0]
    return USE[c]
NOT_USE = {"Arabic", "Lao", "Samaritan", "Syriac", "Thai"}
use = {u: use_category(u) for u in listed if scripts[u] not in NOT_USE}

# ---------------------------------------------------------------- Enumerations
GC = "Cc Cf Cn Co Cs Ll Lm Lo Lt Lu Mc Me Mn Nd Nl No Pc Pd Pe Pf Pi Po Ps Sc Sk Sm So Zl Zp Zs".split()
JT = {"U": 0, "R": 1, "L": 2, "D": 3, "C": 4, "T": 5, "ALAPH": 6, "DALATH_RISH": 7}
SCRIPT_LIST = ["Zyyy", "Zinh", "Zzzz"] + sorted(set(sc_alias.values()) - {"Zyyy", "Zinh", "Zzzz", "Hrkt"})
SCI = {s: i for i, s in enumerate(SCRIPT_LIST)}
BIDI = "L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI".split()
LB = ("AL BA BB B2 BK CB CL CM CP CR EB EM EX GL H2 H3 HH HL HY ID IN IS JL JT JV LF NL NS NU OP PO PR QU RI SP SY "
      "WJ ZW ZWJ AK AP AS VF VI SA CJ AI SG XX").split()
GCB = "Other CR LF Control Extend ZWJ Regional_Indicator Prepend SpacingMark L V T LV LVT".split()
INCB = "None Consonant Extend Linker".split()
WB = ("Other CR LF Newline Extend ZWJ Regional_Indicator Format Katakana Hebrew_Letter ALetter Single_Quote "
      "Double_Quote MidNumLet MidLetter MidNum Numeric ExtendNumLet WSegSpace").split()
SB = "Other CR LF Extend Sep Format Sp Lower Upper OLetter Numeric ATerm SContinue STerm Close".split()
EA = "N Na A H W F".split(); VO = "R Tr Tu U".split()
for k, v in (("Extended_Pictographic", None),): pass
def idx(lst, v, what, u):
    if v not in lst: raise SystemExit(f"{what} value {v!r} at U+{u:04X} is not in the generator's list")
    return lst.index(v)

mirror = {a: int(f[0], 16) for a, b, f in rows("BidiMirroring.txt")}
bracket = {a: (int(f[0], 16), f[1]) for a, b, f in rows("BidiBrackets.txt")}
excluded = load("DerivedNormalizationProps.txt", False, only="Full_Composition_Exclusion")
compose = sorted((a, b, u) for u, (a, b) in decomp.items() if b and not excluded[u])
second = {b for _, b, _ in compose} | set(range(0x1161, 0x1176)) | set(range(0x11A8, 0x11C3))
scx = {}
for a, b, f in rows("ScriptExtensions.txt"):
    for u in range(a, b + 1): scx[u] = tuple(sorted(SCI[s] for s in f[0].split()))
scx = {u: v for u, v in scx.items()}

GCI = {g: i for i, g in enumerate(GC)}
def jtype(u):
    if u in jt: return JT[jt[u]]
    return JT["T"] if gc[u] in ("Mn", "Me", "Cf") else JT["U"]
def shaping_word(u):
    ic, ip = indic.get(u, (0, POS["END"]))
    w = GCI[gc[u]] | ccc[u] << 5 | mcc(u) << 13 | SCI[script4[u]] << 21 | jtype(u) << 29 | ic << 32 | ip << 38 \
        | use.get(u, 0) << 42 | di_shape(u) << 48 | di_ucd[u] << 49 | (u in decomp or 0xAC00 <= u < 0xAC00 + 11172) << 50 \
        | (u in second) << 51 | (u in mirror) << 52 | (u in scx) << 53 | extpict[u] << 54 | emojipres[u] << 55 \
        | VO.index(vo[u]) << 56 | emoji[u] << 58
    return w
def segment_word(u):
    l = lb[u]
    # LB1 resolution that needs no language data.
    if l in ("AI", "SG", "XX"): l = "AL"
    elif l == "SA": l = "CM" if gc[u] in ("Mn", "Mc") else "SA"
    w = idx(BIDI, bidi[u], "Bidi", u) | idx(LB, l, "LB", u) << 5 | idx(GCB, gcb[u], "GCB", u) << 11 \
        | idx(INCB, incb[u], "InCB", u) << 15 | idx(WB, wb[u], "WB", u) << 17 | idx(SB, sb[u], "SB", u) << 22 \
        | idx(EA, ea[u], "EA", u) << 26 | extpict[u] << 29
    b = bracket.get(u)
    w |= (0 if not b else 1 if b[1] == "o" else 2) << 30
    return w

# ---------------------------------------------------------------- Three-stage trie
def dedupe(seq, size):
    seen, blocks_, index = {}, [], []
    for i in range(0, len(seq), size):
        k = tuple(seq[i:i + size])
        if k not in seen: seen[k] = len(blocks_); blocks_.append(k)
        index.append(seen[k])
    return index, [x for b in blocks_ for x in b]
def trie(values):
    recs = {}; ids = []
    order = [values[0]]
    recs[values[0]] = 0
    for v in values:
        if v not in recs: recs[v] = len(order); order.append(v)
        ids.append(recs[v])
    default = ids[0x10FFFF]
    end = max(u for u in range(N) if ids[u] != default) + 1
    best = None
    for a in (3, 4, 5, 6):
        for b in (3, 4, 5, 6):
            size = 1 << (a + b); lim = (end + size - 1) // size * size
            i2, s3 = dedupe(ids[:lim], 1 << a); i1, s2 = dedupe(i2, 1 << b)
            w = lambda t: len(t) * (1 if max(t) < 256 else 2)
            # Store block *numbers* so stage 1/2 stay narrow.
            cost = w(i1) + w(s2) + w(s3)
            if best is None or cost < best[0]: best = (cost, a, b, i1, s2, s3, lim)
    return best, order, default
def lit(name, vals, ty=None, vis="@usableFromInline"):
    ty = ty or ("UInt8" if max(vals) < 256 else "UInt16" if max(vals) < 65536 else "UInt32" if max(vals) < 2**32 else "UInt64")
    out = [f"    {vis} static let {name}: InlineArray<{len(vals)}, {ty}> = ["]
    line = "        "
    for v in vals:
        s = (hex(v) if ty == "UInt64" else str(v)) + ","
        if len(line) + len(s) > 118: out.append(line); line = "        "
        line += s
    out.append(line); out.append("    ]")
    return "\n".join(out)

HEADER = """// Generated by Tools/unicode/gen_unicode.py from the Unicode Character Database, version 18.0.0.
// Do not edit by hand. Unicode data files are © Unicode, Inc.; https://www.unicode.org/terms_of_use.html
"""
def emit_trie(name, doc, values):
    (cost, a, b, s1, s2, s3, lim), recs, default = trie(values)
    print(f"{name}: {len(recs)} records, trie {cost} bytes (shifts {a},{b})")
    rty = "UInt64" if max(recs) >= 2**32 else "UInt32"
    return f"""
/// {doc}
@usableFromInline enum {name} {{
{lit("stage1", s1)}
{lit("stage2", s2)}
{lit("stage3", s3)}
{lit("records", recs, rty)}

    @inline(__always) @usableFromInline static func word(_ scalar: UInt32) -> {rty} {{
        guard scalar < {lim} else {{ return records[{default}] }}
        let c = Int(truncatingIfNeeded: scalar)
        let i = Int(stage1[c &>> {a + b}]) &<< {b} | (c &>> {a}) & {(1 << b) - 1}
        let j = Int(stage2[i]) &<< {a} | c & {(1 << a) - 1}
        return records[Int(stage3[j])]
    }}
}}
"""

shaping = [shaping_word(u) for u in range(N)]
segment = [segment_word(u) for u in range(N)]
with open(os.path.join(OUT, "GeneratedPropertyTables.swift"), "w") as f:
    f.write(HEADER)
    f.write(emit_trie("ShapingData", "Packed properties read while shaping. See `ShapingProperties` for the layout.", shaping))
    f.write(emit_trie("SegmentationData", "Packed properties read by the UAX #9, #14 and #29 algorithms.", segment))

with open(os.path.join(OUT, "GeneratedMappings.swift"), "w") as f:
    f.write(HEADER)
    f.write("\n/// Canonical mappings, mirroring, brackets and script extensions, sorted for binary search.\n"
            "@usableFromInline enum MappingData {\n")
    d = sorted(decomp.items())
    f.write(lit("decomposeKeys", [u for u, _ in d], "UInt32") + "\n")
    f.write(lit("decomposeValues", [a | b << 21 for _, (a, b) in d], "UInt64") + "\n")
    f.write(lit("composeKeys", [a << 21 | b for a, b, _ in compose], "UInt64") + "\n")
    f.write(lit("composeValues", [u for _, _, u in compose], "UInt32") + "\n")
    m = sorted(mirror.items())
    f.write(lit("mirrorKeys", [u for u, _ in m], "UInt32") + "\n" + lit("mirrorValues", [v for _, v in m], "UInt32") + "\n")
    # Script extension runs: start, end, slice into a flat script list.
    runs, flat, where = [], [], {}
    for u in sorted(scx):
        if runs and runs[-1][1] == u - 1 and runs[-1][2] == scx[u]: runs[-1][1] = u
        else: runs.append([u, u, scx[u]])
    for r in runs:
        if r[2] not in where: where[r[2]] = len(flat); flat += r[2]
    f.write(lit("extensionStarts", [r[0] for r in runs], "UInt32") + "\n" + lit("extensionEnds", [r[1] for r in runs], "UInt32") + "\n")
    f.write(lit("extensionSlices", [where[r[2]] << 5 | len(r[2]) for r in runs], "UInt16") + "\n")
    f.write(lit("extensionScripts", flat, "UInt8") + "\n")
    f.write(lit("scriptTags", [int.from_bytes(s.encode(), "big") for s in SCRIPT_LIST], "UInt32") + "\n}\n")

def camel(s):
    s = re.sub(r"[^A-Za-z0-9]", "_", s); p = s.split("_")
    r = p[0].lower() + "".join(x[:1].upper() + x[1:] for x in p[1:])
    return r
inverse = {v: k for k, v in sc_alias.items()}
with open(os.path.join(OUT, "GeneratedEnumerations.swift"), "w") as f:
    f.write(HEADER)
    f.write("\nextension Script {\n")
    for i, s in enumerate(SCRIPT_LIST):
        n = {"Zyyy": "common", "Zinh": "inherited", "Zzzz": "unknown", "Nkoo": "nko", "Phag": "phagsPa"}.get(s, camel(inverse[s]))
        f.write(f"    public static let {n} = Script(index: {i}) // {s}\n")
    f.write(f"    static let count = {len(SCRIPT_LIST)}\n}}\n")
    def enum(name, doc, vals, names=None, vis="public"):
        f.write(f"\n/// {doc}\n{vis} enum {name}: UInt8, Equatable, Hashable, BitwiseCopyable, Sendable {{\n")
        for i, v in enumerate(vals):
            n = (names or {}).get(v) or (v[0].lower() + camel(v[0].upper() + v[1:])[1:] if "_" in v else v.lower())
            if n in ("is", "as", "in"): n = f"`{n}`"
            f.write(f"    case {n} = {i}\n")
        f.write("}\n")
    enum("BidiClass", "Bidi_Class (UAX #9).", BIDI)
    enum("LineBreakClass", "Line_Break after LB1 resolution (UAX #14). `sa` and `cj` stay distinct so callers can tailor them.", LB)
    enum("GraphemeBreakClass", "Grapheme_Cluster_Break (UAX #29).", GCB, {"Regional_Indicator": "regionalIndicator", "SpacingMark": "spacingMark"})
    enum("WordBreakClass", "Word_Break (UAX #29).", WB, {"ALetter": "aLetter", "MidNumLet": "midNumLet", "MidLetter": "midLetter",
        "MidNum": "midNum", "ExtendNumLet": "extendNumLet", "WSegSpace": "wSegSpace", "Hebrew_Letter": "hebrewLetter",
        "Single_Quote": "singleQuote", "Double_Quote": "doubleQuote", "Regional_Indicator": "regionalIndicator"})
    enum("SentenceBreakClass", "Sentence_Break (UAX #29).", SB, {"OLetter": "oLetter", "ATerm": "aTerm", "SContinue": "sContinue", "STerm": "sTerm"})

# ---------------------------------------------------------------- Letter case
def case_tables():
    simple = [{}, {}, {}] # upper, lower, title
    for line in open(os.path.join(UCD, "UnicodeData.txt")):
        f = line.rstrip("\n").split(";"); c = int(f[0], 16)
        for k, v in enumerate(f[12:15]):
            if v and int(v, 16) != c: simple[k][c] = int(v, 16)
    # Titlecase is mostly uppercase.
    title = {c: simple[2].get(c, c) for c in set(simple[2]) | set(simple[0]) if simple[2].get(c, c) != simple[0].get(c, c)}
    def ranges(m):
        """Runs of every or every other character that are moved by the same distance: start, length, step, distance."""
        out, keys = [], sorted(m)
        for c in keys:
            d = m[c] - c
            if out:
                s, n, step, e = out[-1]
                if e == d and n == 1 and c - s in (1, 2): out[-1] = (s, 2, c - s, d); continue
                if e == d and n > 1 and c == s + n * step: out[-1] = (s, n + 1, step, d); continue
            out.append((c, 1, 1, d))
        return [(s | (n << 21) | (step - 1 << 33) | ((d & 0x3FFFFF) << 34)) for s, n, step, d in out]
    full = {}
    for line in open(os.path.join(UCD, "SpecialCasing.txt")):
        f = [x.strip() for x in line.split("#")[0].split(";")]
        if len(f) == 5: full[int(f[0], 16)] = [[int(x, 16) for x in f[k].split()] for k in (3, 1, 2)]
    def pack(v): return sum(x << (21 * i) for i, x in enumerate(v))
    keys = sorted(full)
    return ranges(simple[0]), ranges(simple[1]), sorted(title), [title[c] for c in sorted(title)], keys, [[pack(full[c][k]) for c in keys] for k in range(3)]
cu, cl, ct, ctv, ck, cv = case_tables()
with open(os.path.join(OUT, "GeneratedCases.swift"), "w") as f:
    f.write(HEADER)
    f.write("\n/// Changes of letter case. Ranges hold a start, a length, a step and a distance; full mappings up to three characters of 21 bits.\nenum CaseData {\n")
    for name, vals, ty in [("upper", cu, "UInt64"), ("lower", cl, "UInt64"), ("titleKeys", ct, "UInt32"), ("titleValues", ctv, "UInt32"), ("fullKeys", ck, "UInt32"),
                           ("fullUpper", cv[0], "UInt64"), ("fullLower", cv[1], "UInt64"), ("fullTitle", cv[2], "UInt64")]:
        f.write(lit(name, vals, ty, "").replace("     static let", "    static let") + "\n")
    f.write("}\n")
print("case ranges", len(cu), len(cl), "full", len(ck), "title", len(ct))

# ---------------------------------------------------------------- Regular expression -> minimal DFA
class Syntax:
    """Parses the Ragel-style expressions the shaping grammars are written in and builds an NFA."""
    def __init__(self, alphabet):
        self.alphabet = alphabet; self.defs = {}; self.eps = []; self.edges = []
    def state(self):
        self.eps.append([]); self.edges.append([]); return len(self.eps) - 1
    def define(self, text):
        for stmt in text.split(";"):
            if "=" in stmt:
                k, v = stmt.split("=", 1); self.defs[k.strip()] = v.strip()
    def compile(self, text):
        self.toks = re.findall(r"\w+|[|*+?().-]", text); self.i = 0
        r = self.alt(); assert self.i == len(self.toks), (text, self.toks[self.i:]); return r
    def peek(self): return self.toks[self.i] if self.i < len(self.toks) else None
    def alt(self):
        parts = [self.cat()]
        while self.peek() == "|": self.i += 1; parts.append(self.cat())
        if len(parts) == 1: return parts[0]
        s, e = self.state(), self.state()
        for a, b in parts: self.eps[s].append(a); self.eps[b].append(e)
        return s, e
    def cat(self):
        r = self.post()
        while self.peek() not in (None, "|", ")"):
            if self.peek() == ".": self.i += 1
            n = self.post(); self.eps[r[1]].append(n[0]); r = (r[0], n[1])
        return r
    def post(self):
        r = self.atom()
        while self.peek() in ("*", "+", "?"):
            op = self.peek(); self.i += 1
            s, e = self.state(), self.state()
            self.eps[s].append(r[0]); self.eps[r[1]].append(e)
            if op in "*?": self.eps[s].append(e)
            if op in "*+": self.eps[r[1]].append(r[0])
            r = (s, e)
        return r
    def atom(self):
        t = self.toks[self.i]; self.i += 1
        if t == "(":
            r = self.alt(); assert self.peek() == ")"; self.i += 1; return r
        if t in self.defs:
            keep = self.toks, self.i; r = self.compile(self.defs[t]); self.toks, self.i = keep; return r
        s, e = self.state(), self.state()
        if t == "any": self.edges[s] += [(c, e) for c in sorted(set(self.alphabet.values()))]
        else: self.edges[s].append((self.alphabet[t], e))
        return s, e

def dfa(alphabet, definitions, tokens):
    """`tokens` is a list of (expression, action); earlier entries win ties, longest match wins overall."""
    x = Syntax(alphabet); x.define(definitions); start = x.state(); accept = {}
    for pri, (expr, act) in enumerate(tokens):
        s, e = x.compile(expr); x.eps[start].append(s); accept[e] = (pri, act)
    def closure(set_):
        st, seen = list(set_), set(set_)
        while st:
            for q in x.eps[st.pop()]:
                if q not in seen: seen.add(q); st.append(q)
        return frozenset(seen)
    symbols = sorted(set(alphabet.values()))
    s0 = closure({start}); ids = {s0: 0}; todo = [s0]; trans = []; acts = []
    while todo:
        cur = todo.pop(0); row = {}
        a = [accept[q] for q in cur if q in accept]; acts.append(min(a)[1] if a else 0)
        for c in symbols:
            t = {e for q in cur for cc, e in x.edges[q] if cc == c}
            if t:
                t = closure(t)
                if t not in ids: ids[t] = len(ids); todo.append(t)
                row[c] = ids[t]
        trans.append(row)
    # Moore minimisation; state 0 of the output is "dead", 1 is the start.
    part = list(acts)
    while True:
        sig = [(part[i], tuple(part[trans[i][c]] if c in trans[i] else -1 for c in symbols)) for i in range(len(trans))]
        names = {}; new = [names.setdefault(s, len(names)) for s in sig]
        done = len(names) == len(set(part)); part = new
        if done: break
    remap = {}
    for i in range(len(trans)): remap.setdefault(part[i], len(remap) + 1)
    n = len(remap) + 1
    # Collapse symbols whose columns are identical.
    table = [[0] * len(symbols) for _ in range(n)]; act = [0] * n
    for i, row in enumerate(trans):
        s = remap[part[i]]; act[s] = acts[i]
        for k, c in enumerate(symbols): table[s][k] = remap[part[row[c]]] if c in row else 0
    cols = {}; cmap = {}
    for k, c in enumerate(symbols): cmap[c] = cols.setdefault(tuple(r[k] for r in table), len(cols))
    other = cmap[0]
    classes = [cmap.get(c, other) for c in range(64)]
    order = sorted(cols, key=cols.get)
    flat = [order[k][s] for s in range(n) for k in range(len(order))]
    return classes, flat, act, len(order), n

def emit_dfa(name, doc, spec):
    classes, flat, act, width, n = spec
    print(f"{name}: {n} states x {width} classes")
    assert n < 256
    return f"""
/// {doc}
enum {name} {{
    static let classCount = {width}
{lit("classes", classes, "UInt8", "")}
{lit("transitions", flat, "UInt8", "")}
{lit("accepts", act, "UInt8", "")}
}}
""".replace("     static let", "    static let")

def alpha(names, src): return {k: src[k] for k in names.split()} | ({"_other": 0} if 0 not in [src[k] for k in names.split()] else {})
indic_spec = dfa(alpha("X C V N H ZWNJ ZWJ M SM A VD PLACEHOLDER DOTTEDCIRCLE RS MPst Repha Ra CM Symbol CS SMPst", INDIC), """
c = (C | Ra); n = ((ZWNJ?.RS)? (N.N?)?); z = ZWJ|ZWNJ; reph = (Ra H | Repha); sm = SM | SMPst; cn = c.ZWJ?.n?;
symbol = Symbol.N?; matra_group = z*.(M | sm? MPst).N?.H?; syllable_tail = (z?.sm.sm?.ZWNJ?)? (A | VD)*;
halant_group = (z?.H.(ZWJ.N?)?); final_halant_group = halant_group | H.ZWNJ; medial_group = CM?;
halant_or_matra_group = (final_halant_group | matra_group*);
complex_syllable_tail = (halant_group.cn)* medial_group halant_or_matra_group syllable_tail""", [
    ("(Repha|CS)? cn complex_syllable_tail", 1), ("reph? V.n? (ZWJ | complex_syllable_tail)", 2),
    ("((Repha|CS)? PLACEHOLDER | reph? DOTTEDCIRCLE).n? complex_syllable_tail", 3), ("symbol syllable_tail", 4),
    ("SMPst", 6), ("reph? n? complex_syllable_tail", 5), ("z z+", 7), ("any", 6)])
khmer_spec = dfa(alpha("X C V H ZWNJ ZWJ PLACEHOLDER DOTTEDCIRCLE Ra VAbv VBlw VPre VPst Robatic Xgroup Ygroup", INDIC), """
c = (C | Ra | V); cn = c.((ZWJ|ZWNJ)?.Robatic)?; joiner = (ZWJ | ZWNJ); xgroup = (joiner*.Xgroup)*; ygroup = Ygroup*;
matra_group = VPre? xgroup VBlw? xgroup (joiner?.VAbv)? xgroup VPst?;
syllable_tail = xgroup matra_group xgroup (H.c)? ygroup;
broken_cluster = Robatic? (H.cn)* (H | syllable_tail)""", [
    ("(cn|PLACEHOLDER|DOTTEDCIRCLE) broken_cluster", 1), ("broken_cluster", 5), ("joiner joiner+", 7), ("any", 6)])
myanmar_spec = dfa(alpha("X C IV DB H ZWNJ ZWJ SM GB DOTTEDCIRCLE A Ra CS SMPst VAbv VBlw VPre VPst As MH MR MW MY PT VS ML", INDIC), """
j = ZWJ|ZWNJ; k = (Ra As H); sm = SM | SMPst; c = C|Ra;
medial_group = MY? As? MR? ((MW MH? ML? | MH ML? | ML) As?)?; main_vowel_group = (VPre.VS?)* VAbv* VBlw* A* (DB As?)?;
post_vowel_group = VPst MH? ML? As* VAbv* A* (DB As?)?; tone_group = sm | PT A* DB? As?;
complex_syllable_tail = As* medial_group main_vowel_group post_vowel_group* tone_group* j?;
syllable_tail = (H (c|IV).VS?)* (H | complex_syllable_tail)""", [
    ("(k|CS)? (c|IV|GB|DOTTEDCIRCLE).VS? syllable_tail", 1), ("j | SMPst", 6), ("k? VS? syllable_tail", 5), ("any", 6)])
use_spec = dfa(dict(USE), """
h = H | HVM | IS | Sk; consonant_modifiers = CMAbv* CMBlw* ((h B | SUB) CMAbv* CMBlw*)*;
medial_consonants = MPre? MAbv? MBlw? MPst?; dependent_vowels = VPre* VAbv* VBlw* VPst* | H;
vowel_modifiers = HVM? VMPre* VMAbv* VMBlw* VMPst*; final_consonants = FAbv* FBlw* FPst*;
final_modifiers = FMAbv* FMBlw* | FMPst?; complex_syllable_start = (R | CS)? (B | GB);
complex_syllable_middle = consonant_modifiers medial_consonants dependent_vowels vowel_modifiers (Sk B)*;
complex_syllable_tail = complex_syllable_middle final_consonants final_modifiers;
number_joiner_terminated_cluster_tail = (HN N)* HN; numeral_cluster_tail = (HN N)+;
symbol_cluster_tail = SMAbv+ SMBlw* | SMBlw+; virama_terminated_cluster_tail = consonant_modifiers (IS | RK);
virama_terminated_cluster = complex_syllable_start virama_terminated_cluster_tail;
sakot_terminated_cluster_tail = complex_syllable_middle Sk;
sakot_terminated_cluster = complex_syllable_start sakot_terminated_cluster_tail;
standard_cluster = complex_syllable_start complex_syllable_tail;
tail = complex_syllable_tail | sakot_terminated_cluster_tail | symbol_cluster_tail | virama_terminated_cluster_tail;
broken_cluster = R? (tail | number_joiner_terminated_cluster_tail | numeral_cluster_tail);
number_joiner_terminated_cluster = N number_joiner_terminated_cluster_tail; numeral_cluster = N numeral_cluster_tail?;
symbol_cluster = (O | GB | SB+) tail?; hieroglyph_cluster = SB* G HR? HM? SE* (J SB* (G HR? HM? SE*)?)*""", [
    ("virama_terminated_cluster ZWNJ?", 1), ("sakot_terminated_cluster ZWNJ?", 2), ("standard_cluster ZWNJ?", 3),
    ("number_joiner_terminated_cluster ZWNJ?", 4), ("numeral_cluster ZWNJ?", 5), ("symbol_cluster ZWNJ?", 6),
    ("hieroglyph_cluster ZWNJ?", 7), ("FMPst", 9), ("broken_cluster ZWNJ?", 8), ("any", 9)])
os.makedirs(SHAPER_OUT, exist_ok=True)
with open(os.path.join(SHAPER_OUT, "GeneratedSyllableMachines.swift"), "w") as f:
    f.write(HEADER.replace("from the Unicode Character Database, version 18.0.0", "from the syllable grammars it contains"))
    f.write(emit_dfa("IndicSyllableMachine", "Accept values: 1 consonant, 2 vowel, 3 standalone, 4 symbol, 5 broken, 6 other, 7 joiner run.", indic_spec))
    f.write(emit_dfa("KhmerSyllableMachine", "Accept values: 1 consonant, 5 broken, 6 other, 7 joiner run.", khmer_spec))
    f.write(emit_dfa("MyanmarSyllableMachine", "Accept values: 1 consonant, 5 broken, 6 other.", myanmar_spec))
    f.write(emit_dfa("USESyllableMachine", "Accept values: 1 virama-terminated, 2 sakot-terminated, 3 standard, 4 number-joiner-terminated, 5 numeral, 6 symbol, 7 hieroglyph, 8 broken, 9 other.", use_spec))
