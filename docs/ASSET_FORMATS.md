# Asset formats (for Blender import)

This note says where Ghost Recon Future Soldier (Xbox 360) keeps its models,
textures and animations, and what is known about each format. It is written
for anyone building a Blender importer for the data the launcher extracts.

The details below come from reading a locally extracted copy of the game (build
string `PDC-BLD-037-GR-GRFS1`) with the parsers of
[GRFS-Blender](https://github.com/Tzeentchnet/GRFS-Blender), a Blender add-on in
a separate repository. Paths that start with `yeti/` or `importers/`, and file
names such as `big.py`, are in its `grfs_importer/` folder. The add-on implements
most of what is marked confirmed below; §4 lists its gaps.

This repository does not contain game data or the generated PowerPC code. Do not
commit extracted assets or dumps of game files (see
[CONTRIBUTING.md](../CONTRIBUTING.md#files-that-must-stay-local)).

Confidence labels used below:

- **Confirmed**: checked against the bytes and the links between entries, and
  for textures and meshes by decoding samples to images or wireframes.
- **Probable**: the structure and links fit, but the meaning is inferred.
- **Unknown**: only located, not decoded.

Sample keys are given so that each claim can be checked again. §5 lists what
this file corrects in earlier drafts.

## 1. Where the files are

After installation, the launcher's `Game/` folder
(`~/Library/Application Support/GRFS Recompiled/Game/`) holds:

| Path | Contents | Relevant to Blender |
| --- | --- | --- |
| `Yeti.big`, `Yeti.big1`–`Yeti.big3` | All world, model, texture, material and animation data (≈4.7 GB compressed, ≈7.1 GB unpacked) | **Yes, this is where everything is** |
| `newYetiShadersX360.sdf` / `.sat`, `newshaderlist.txt`, `ShaderAliases.ini` | Compiled Xenos shaders and their names | Only for working out material slots |
| `Sound_Bin_Xenon/*.sndbig` | Audio banks | No |
| `Video/*.bik`, `*.ysrt` | Bink movies and subtitles | No |
| `Language/Oasis_*.inf` | Localized text | No, but it lists the mission and map names (§3.7) |
| `COMMON/startup*.tga` | Loading-screen images (plain TGA) | Already readable |
| `Default.xex`, `AICLASS_X360_F.xex`, `UplayBrowser.xex` | Game code. Title Update 3 adds an `.xexp` beside each. | No |

Launcher 4.1.5 and later keep a single `Game/` folder for the disc and Title
Update 3. Launchers 3.1.3 to 4.1.4 kept a second copy in `Game-TU3/`. The
update's own data stays in the app, under `Contents/Resources/TU3/`, and
installed DLC goes to
`UserData/0000000000000000/55530833/00000002/<content ID>/`. Both have archives
of their own (`tu2.big`, `tu3.big`, `dlc1.big` …); see §2.4. The add-on's
[GAME_DATA.md](https://github.com/Tzeentchnet/GRFS-Blender/blob/main/docs/GAME_DATA.md)
lists every path.

The disc's archive does not store file names. Each entry has a 32-bit key and a type
byte. Editor names survive in a few places, and §3.9 shows how to reach
them from a visual: collision object names (type 86), action-set names
(type 19), loader names (type 87), rig names (type 134), bone names (type 134
skeletons and type 35 skins) and world-group names such as `Bta01_Worlds` in
12 levels (type 95, §3.7).

**Byte order.** Most asset data is little-endian, but not all of it: animation
clip values (floats and packed rotations, §3.6) are **big-endian** while the
headers around them are little-endian. Each section says which applies.

**Axes and units.** Z is up, as in Blender: props stand on z ≈ 0 and a
character's hips are about 1.0 above the ground. The units look like metres.
No axis conversion is needed.

## 2. `Yeti.big*` container (confirmed)

### 2.1 Compressed outer layer

Each `Yeti.big*` file is split into 128 KiB pages (`0x20000`). The page table
is **big-endian**:

```
u32  magic   0x0FF512ED
u32  version 1
u64  build id
u32  page_uncompressed_size[ceil(file_size / 0x20000)]
...  page data (page 0 starts right after the table)
```

A page is either:

- **Stored**: `u16 0`, then raw bytes. The table value is the page size minus 2.
- **XMemCompress LZX** (window 2^17): a sequence of frames. Each frame is either
  `u16 BE compressed_size` (holding 0x8000 uncompressed bytes, or the rest of
  the page), or `0xFF, u16 BE uncompressed, u16 BE compressed`. The LZX state
  is reset at the start of every page. Unlike CAB LZX, an uncompressed block of
  odd length is not followed by a pad byte.

Decompressing every page and joining them gives the part's **YBIG stream**.

### 2.2 YBIG stream (little-endian)

```
0x00  char[4] 'YBIG'
0x04  u16 version 0x0401 (0x0101 in title updates, §2.4), u16 part number (0..3)
0x08  u64 split size
0x10  u64 index offset (0x10000)
0x18  u64 global start, u64 global end   // this part's range of the shared address space
0x28  u64 build stamp
```

All four parts form one shared address space. A global offset belongs to the
part whose `[global start, global end)` range contains it. Inside that part it
is at `offset - global start + index offset`.

### 2.3 Index (part 0 only, at 0x10000)

```
u16 n_types (135), u16 folder slots (0; see §2.4), u32 n_entries (387,730), ...   // 0x80-byte header, includes 'PDC-BLD-…' and '/Data/'
entry[n_entries] at 0x10080:  u32 value, u32 key, u8 type, u8 is_group   // 10 bytes, packed
```

**File entries** (`is_group = 0`, 310,384 of them). `data_base` is the end of
the record table, rounded up to 8 and taken relative to `0x10000` (`0x3B2A38`
in this build). The file is at `value * 8 + data_base` in the global address
space:

```
u32 size
u32 n_deps
u32 deps[n_deps]      // keys of other entries; 0xFFFFFFFF = none
...                   // type-specific data, size - 4 - 4 * n_deps bytes
```

`size` counts everything after itself: the `n_deps` word, the dependency keys
and the payload. So a record is `4 + size` bytes long, and the next one starts
at the next multiple of 8.

- **Evidence (confirmed).** Walking the data area with this rule goes from
  record to record without a gap or an overlap over all 683,539 stored records
  (310,384 files and 373,155 group copies).
- **What was wrong before.** Earlier versions of this note took `size` to start
  after `n_deps`, which made every payload 4 bytes too long. With that reading,
  336,175 records run into the next one. The extra bytes were described as an
  unknown tail of many types. They are padding or the next record's header, and
  those tails are now gone from the layouts below (§5).
- **In the code.** `read_split()` in `big.py` still returns the 4 extra bytes,
  and two readers depend on them. `banks.read_table` subtracts 4; without the
  bytes it fails on all 46 tables it can read. `mesh.parse_buffers` expects a
  16-byte trailer after the indices (the real one is 12, §3.3). Without the bytes
  its size check fails for every buffer, and its fallback then picked a wrong
  vertex buffer start, with no error, in 254 of 400 random buffers. Change all
  three together.

The second word is the number of
dependency keys, not opaque flags: for every sampled type the first `n_deps`
words resolve to index keys (checked on 15 random files of each of 15 types).
These dependency lists are the reliable way to follow links between assets.
Related entries often have nearby keys (a texture descriptor at *k*, its
pixels at *k + 1*), but this is not a rule: a collision hull is 1 to 14 keys
away from its named object, for example.

**Group entries** (`is_group = 1`, 77,346 of them, confirmed). These are
assets stored more than once, probably once in the data of each level that
loads them: in level `0162924F`, 149 of 245 sampled group copies sit right
after the record that precedes them in the level's list (§3.7). Their key never also belongs to a file entry.
`value = (count << 27) | first` selects `count` values, starting at `first`,
from the list file at key `0x1000` (type 3, no dependencies):

```
u32 n                  // 373,155
u8  3
u32 value[n]           // starts at byte 5, so it is not 4-byte aligned
```

Each listed value is an offset encoded like a file entry's: a copy's
`u32 size, u32 n_deps` header is at `value * 8 + data_base`. Checked on all
77,346 groups for the list and on 1,500 random groups for the data: the
`(first, count)` ranges tile the list exactly (the counts add up to 373,155),
every copy of a group has the same header, and the copies' bytes are equal.
(An earlier version said that some differ in their last 1 to 4 bytes. Those
bytes are past the end of the record.) Read the first copy.

Group entries are not rare and cannot be skipped. For example, 3,775 type 25
visuals, 4,329 type 27 geometry headers, 3,501 type 30 materials and 15,500
type 13 level objects exist only as groups; reading them as missing loses a
large part of every level. An earlier reading of this list started at byte 4
instead of 5, so its values matched nothing and groups were taken to have no
data. `YetiBig.read()` and `read_split()` in `big.py` now read a group's first
copy transparently, so callers do not need to know whether a key is a file or a
group.

### 2.4 Title update archives: `tu2.big` and `tu3.big` (confirmed)

These come with the launcher's Title Update 3 support (`tu3/` in this
repository). They were read from the 4.1.6 release, after checking all 18
files against `tu3/update-assets.sha256`. The add-on does not read them.

A title update archive is a plain YBIG stream, with no page table and no LZX,
padded to a multiple of 2,048 bytes. Its index is the full form of the one in
§2.3: it keeps names, time stamps and the editor's folder tree. The disc's index
is the same thing with those removed, which is why its header has a folder
count of 0 and a `/Data/` root.

```
0x000  YBIG header: version 0x0101, part 0, split size 0xC0000000, index offset 0x800,
       global start 0, global end 0x5F38 (tu2) or 0xAEAF8 (tu3)
0x800  index header, 0x80 bytes: u16 n_types (135), u16 folder slots, u32 n_entries, …
       0x52 u16 1000 (tu2) or 1001 (tu3), 0 on the disc: probably an archive ID
       0x58 '/Data/'
0x880  entry[n_entries], 96 bytes each:
         0x00 u32 value, u32 key, u32 0
         0x0C u16 type, u16 folder index
         0x10 u32 Unix time
         0x14 u16 0, u16 15
         0x18 i32 next entry in the same folder (-1 = last)
         0x1C u32 unknown       // not the CRC-32 of the record, the payload or the name
         0x20 char name[60]
         0x5C u32 1
...    folder[folder slots], 64 bytes each:
         0x00 i32 first entry (-1 = none)
         0x04 u16 parent, u16 first child, u16 next sibling   // 0xFFFF = none
         0x0A char name[54]
...    records (§2.3), at end of folder table + value * 8
```

Unused folder slots are zero (`tu2.big` uses 29 of 52, `tu3.big` 18 of 24).
Data from earlier builds can lie before the first record, so do not walk the
records without the index.

**Contents.**

- **`tu2.big`**, built 2012-06-18, 26 entries: 23 type 13 objects, the type 40
  effect `0F20454A` (new), the type 119 effect set `0F20455A` (one dependency
  now points at `0F20454A`) and the type 79 zone `FB10DA62`. Three objects
  move: `222AD0AA` (`CON_Objective_Group3`) by (0.178, −0.086, 0.005) m, and
  `0820B14D` and `0820B14E` (`MOD-OCE-TrainyardwallsMod…`) by −0.236 m in x.
  The others change a few property bytes around payload offset 0xBF–0xD1
  (meaning unknown) and in some cases the streaming-hint dependencies.
- **`tu3.big`**, built 2012-07-26, 6 entries: the hull and collision object
  `153019AE` / `153019C0` (`c_COV-MSC-23-030-StreetBarrierBc_RT`; only the
  surface numbers of its triangles change), the new pair `2B20C451` /
  `2B20C464` (`c_PRO-MSC-IndoorMiniShops_RT`), and the menu packages `1A200231`
  (`Main`) and `1A2003C3` (`Campaign`).

**What the names confirm.** The last folder of a path is the editor's word for
the type: `Game object` (13), `Collision object` (80, 86), `Package` (112),
`Dust Fx` (40, 119) and `Zone` (79). Map folders give the map codes:
`MA02-Marketplace`, `MA04-Docks`, `MA05-CargoShip`, `MA06-OilRig`,
`MA07-SandStorm` (§3.7).

**DLC (not checked).** `dlc1.big`, `dlc2.big` and `dlc3.big` (432, 597 and
798 MB) are probably in this format too: their sizes, listed in the launcher
source, are multiples of 2,048, and `tu3.big` holds assets filed under
`/Data/- 80 - DLC1/`. No DLC file was available to confirm it.

## 3. Asset types for Blender

The type numbers are the index type byte. Counts are file entries in this
build. Group entries (§2.3) add more of most types; unless a section says
otherwise, its statistics were measured on file entries only.

### 3.1 How the types link

Followed through the dependency keys (§2.3):

```
2 level list ─► 54 level manifest (every asset the level loads)
                 ├► 95 world list (optional group names)
                 └► 4 world ─► 7 object list ─► 13 object (matrix) ─► 25 visual ...
                            └► 114 streaming grid, 6, 135, 61     ├► 28 per-instance colours
                                                                  └► 81 collision ─► 80 hull

25 visual ─► 27 geometry header ─► 115 vertex/index buffers
          │   (draw batches, bone palettes, bounding box)
          ├► 30 material (one per batch)   ─► 32 texture descriptor ─► 126 pixel chunk(s)
          │                                ├► 255 normal map ─► 32 texture descriptor
          │                                └► 38 shader graph
          └► 35 skin (the mesh's own bone list and bind matrices; otherwise 0xFFFFFFFF)

117 skeleton set ─► 134 skeleton (shared human rigs: bone names, hierarchy, rest pose)
54 level / 111 ─► 48 animation bank ─► 50 clip ─► 51 events ('.aev')
                                    └► 49 ─► 50 clips
19 action set ─► 50 clips, 13 objects
86 collision object ◄─ 80 hull ◄─ 81
13 object ─► 111 animation set ─► 48 bank   (§3.9)
13 object ─► 125 hooks (attachment points, §3.10)
13 object ─► 120 ─► 119 ─► 118 ─► 30 material   (effects, §3.8)
1 root settings ─► keys of the global files     (§3.8)
88 bank list ─► 87 loader (one per bank ID) ─► 13 objects   (§3.10)
129 data table ─► 16 curves; rows name objects by (bank ID, element ID), not by key
```

Bones are not linked by key. Skins (type 35), skeletons (type 134) and clips
(type 50) all identify a bone by the **CRC-32 of its name** (§3.5).

### 3.2 Textures: type 32 → type 126 (confirmed)

| Type | Count | Role |
| --- | --- | --- |
| 32 | 15,008 | Texture descriptor, 25–51 bytes |
| 126 | 23,923 | Pixel data for one or more mip levels, zlib-compressed |

**Descriptor (type 32).** The dependency keys are the type 126 chunks, largest
mips first. After them:

```
u32 4
u16 width, u16 height
u8  mip_count
u8  format              // see the table below; also repeated in each type 126 chunk
u8  0 or 1              // 1 seen on a few format 5/12 textures; see the note on format 5
u8  flags               // 0x00, 0x40, 0x80, 0xC0, 0x10 seen
...                     // chunk table and further keys; its layout shifts with the flags
```

The chunk table can be skipped: each type 126 chunk says which mips it holds.
Sample: `0933A0A4`, 128 × 128, format 8, 6 mips, one chunk.

**Pixel chunk (type 126).** A 14-byte header, then a zlib stream (`78 DA`):

```
u32 version (2)
u16 format
u16 4
u32 total size of the texture's full mip chain (see note on formats 39/40)
u8  first mip level in this chunk
u8  number of mip levels in this chunk
zlib data            // inflates to exactly those mips, largest first, tightly packed
```

**Uncompressed variant (confirmed).** The `u16` after the format is a storage
mode: 4 for the zlib layout above, 0 for raw data. A mode 0 chunk has a 10-byte
header and no chain total:

```
u32 version (2)
u16 format
u16 0
u8  first mip level in this chunk
u8  number of mip levels in this chunk
mip data             // raw, same packing as the inflated data above
```

384 file chunks and 45 group copies use it (formats 8, 12 and 39). The payload
is exactly `10 + mip bytes`; e.g. `771A43D2` is 10,930 bytes for a 128 × 128
DXT1 chain of 6 mips (10,920 bytes). These were the "zlib
fails at offset 14" files of the earlier notes. With both variants and format
10 (below), all 20,793 type 32 descriptors (files and groups) decode.

Large textures are split so that the top one or two mips each get their own
chunk. For example `FD70A776` (512 × 512, format 5, 10 mips) has three chunks
holding mips 0, 1 and 2–9. The inflated sizes match the mip sizes exactly.

**Formats.** All decoded formats are stored **linear (not Xenos-tiled)**. Only
format 39 needs its 16-bit words byte-swapped. Each was checked by decoding a
sample to an image (format 40: all three samples listed in its note):

| Code | Count | Meaning | Status | Sample key |
| --- | --- | --- | --- | --- |
| 8 | 9,457 | DXT1 / BC1 | Confirmed (clean image; tiled or swapped decodes are garbage) | `F121CF3D` |
| 5 | 3,897 | 32-bit colour, bytes B, G, R, A (A8R8G8B8 little-endian), **uncompressed** | Confirmed | `F121E3AE` |
| 12 | 1,372 | DXT5 / BC3 layout (8-byte alpha block, then colour block) | Confirmed. The alpha is used: 283 of 300 random textures have texels below 255 | `743115A7` |
| 39 | 221 | DXN / BC5 (ATI2) two-channel normal map, **16-bit words byte-swapped** | Confirmed | `A9269414` |
| 40 | 56 | CTX1 two-channel normal map, 0.5 byte/pixel, **not swapped** | Confirmed (clean normal maps; see below) | `0031746E`, `9F2AF66F` |
| 4 | 2 | 4 bytes/pixel | Probable 32-bit colour | `6811EAA3` |
| 15 | 2 | 1 byte/pixel, uncompressed | Probable L8 or A8 | `F420332D` |
| 10 | 1 (+1 group) | DXT3 / BC2: 8 bytes of explicit 4-bit alpha (texel *i* in byte *i*/2, low nibble first), then a DXT1 colour block in four-colour mode | Confirmed (clean images, soft alpha edges) | `3502366F`, `A82068D8` |

Notes:

- Format 5 is not DXT5, as an earlier draft said. A 128 × 128 texture with 8
  mips is exactly 87,380 bytes, which is 4 bytes/pixel.
- For formats 39 and 40 the header's total is the size the chain would have at
  4 bytes/pixel. The actual mip data is 1 and 0.5 byte/pixel.
- Format 10 was told apart from DXT5 by its alpha bytes: blocks such as
  `FF FF 44 44 00 00 00 00` are clean DXT3 rows (alpha 15, 15, 4, 0), and
  neighbouring nibbles differ by 0.7 on average (5.3 for random data). Read as
  DXT5, the same block would have equal endpoints and meaningless indices.
- `F1227A75` (256 × 256, format 5, 1 mip, the byte after the format = 1) holds
  4 × 256 × 256 pixels. That byte may mark an array, cube or atlas texture.
  This is unresolved.

**Format 40 (CTX1).** This is the Xenos two-channel normal-map block format,
which has no DXGI equivalent. Each 4 × 4 block is 8 bytes:

```
u8  x0, y0, x1, y1      // two endpoints, 0..255 maps to -1..1
u32 LE indices          // 2 bits per texel, row-major, texel 0 in bits 0-1
palette: e0, e1, (2·e0 + e1) / 3, (e0 + 2·e1) / 3   // per channel
z = sqrt(max(0, 1 - x² - y²))
```

A flat block reads `81 81 80 80 55 55 55 55` (both endpoints ≈ (0, 0), every
texel index 1). Decoding with this rule gives clean tangent-space normal maps
for `0031746E` (128 × 128, 6 mips, one chunk), `9F2AF66F` and `3E20BDFF`
(512 × 512, mip 0 alone in the first chunk). The earlier "noise" came from
trying DXT1 and BC4. All 56 format 40 textures are 64 to 2048 pixels on a side.

To write a DDS: inflate each chunk, join the mips in order, byte-swap format 39
data, and use the matching DXGI format (BC1, BC2, BC3, BC5, B8G8R8A8). Blender reads
DDS directly. For format 40, decode to RGBA8 with z rebuilt as above (exact),
or transcode each block to BC5. A BC5 transcode is approximate: each channel
becomes one BC4 block with the same endpoints, but CTX1's 1/3 and 2/3 points
fall between BC4's sevenths.

**Materials (type 30).** 3,484 files (6,985 with groups). Dependency 0 is
`0xFFFFFFFF`; then come the material's textures, as type 32 keys and type 255
normal-map entries, and last its type 38 shader graph (28 materials have none).
The payload (about 140 bytes, with a colour such as (1, 1, 1, 1) at 0x0E) is
mostly undecoded. What is known:

- **Byte 1, bit 0: the material uses its base texture's alpha (probable).**
  It is set in 92% of the 583 materials whose Tex2D labels contain "Alpha",
  and in 17% of the other 6,281. `3F200EB8` (an "Augmented Reality" distance
  marker; the shader's own comment says to draw it with additive or multiply
  blending) has it set and no label; its DXT5 texture `3F200EB5` stores alpha
  equal to brightness (correlation 0.999), so linking alpha masks the black
  background. Byte 1 is `0x42` in most opaque materials; bits 2 and 7 are set
  together in 55% of the alpha-labelled ones (alpha test against blend is a
  guess). Byte 0 is 1 in every material. Byte 3 is `0x80` in all but 28, which
  have `0x88`, `0xA0`, `0x90`, `0x84` or 0.
- **Vertex colour as opacity and tint (probable).** 677 of the 3,484 material
  files (1,053 with groups) have an `eSID_VertexColor` node in their graph; 175
  of the 677 also have byte 1 bit 0 set. The FX shaders say what the vertex
  colour does in their comments:
  `782268CB` (light smoke on a mesh, used by material `782268CA` on 18
  visuals such as `7822B442`) reads *"Stage 0: Diffuse map on UV1 using Green
  Chanel for Alpha mask. Vertex Paint: RGB: Color Tint, A: Alpha"*, and
  `9D240614` reads *"also uses vertex alpha to control opacity, if diffuse
  has no alpha channel, only vertex alpha is used"*. The data agree: the
  smoke texture `7820F528` is DXT1 (opaque) greyscale, and the vertices of
  the planes that use it have alpha 0–212 (mean 15–68), so the plane edges
  fade out. 14 graphs name a colour channel for alpha (all "Green"), 26 say
  "Color Tint", 42 say "A: Alpha".
- **Mask-only materials (probable).** `AD05D439`, on visual `AD05D43C` (a
  flat 58 × 26 m plane at ground level, so a decal), has one type 32 texture,
  labelled `Mask_Puddle` (greyscale DXT1, `AD05D440`), a normal map, byte 1
  bit 0 set and a VertexColor node; its vertex alpha is 0–127. Read as
  opacity = mask × vertex alpha. 11 materials have no colour texture and a
  texture labelled "mask" with bit 0 set.
- **Screen-space effects.** Materials with no textures whose type 38 graph
  has a vertex `eSID_CustomCodeVtx` writing `_vProjPosition` draw their quad
  in screen space. `A926EB89` (on visual `A926EB21`) blurs the frame buffer
  (`tex2D(s11, …)` over 25 taps) and outputs white otherwise, so it shows as
  a white card when imported. Nothing of it should be rendered in Blender.
- **Texture stages and samplers (probable).** The dependencies between the
  leading null and the shader are the material's texture **stages**, in
  order: type 32 keys, type 255 entries and `0xFFFFFFFF` for an empty stage.
  Shader-graph texture nodes address them by stage (below). The payload has
  one 6-byte record per stage, `02 <stage> <u> <v> <a> <b>`, preceded by the
  count: the count equals the number of stages in 6,426 of 6,985 materials.
  `u` and `v` are 1, 2 or 4 (4 on decals and trims, so probably clamp, with
  1 wrap); `a` and `b` are undecoded.
- **Material inputs (confirmed position, probable roles).** The payload ends
  with three RGBA blocks, found in all 6,985 materials:
  `a0 01 f32[4]`, `02 60 01 f32[4]`, `?? a0 01 f32[4]`. They
  are the values of the shader's `MaterialInput2`, `MaterialInput1` and
  `MaterialInput3`, i.e. of its `MaterialColor_Diffuse`, `_Emissive` and
  `_Specular` nodes. Evidence: the second block differs from (0, 0, 0, 0) in
  1,255 of the 1,760 materials whose graph has only an Emissive node, and the
  third differs from white in 279 of the 291 whose graph has Diffuse, Emissive and Specular nodes;
  vehicle material `1E03A48B` has its "VehicleColor" (a Diffuse node) red in
  the first block. Blocks the graph does not read keep stale values.

**Normal maps (type 255, confirmed).** 828 entries (286 files, 542 groups), an
empty payload and four dependencies:
`[k + 1, texture, k + 1, 0xFFFFFFFF]`, where `k + 1` resolves to nothing. The
texture is format 39 in 659, format 40 in 154 and format 12 in 11; in the other
four its key is in no index entry. Type 255
is the **only** entry that refers to the 813 format 39/40 textures, so a
material's normal map is found through its type 255 dependency, never in its
type 32 list.

**Shader graphs (type 38, layout confirmed).** 642 entries (224 files, 418
groups), all with different payloads. The payload is the engine
shader editor's whole document: up to eight sub-graphs (one per LOD), every
node with its links and parameters, and the editor's node positions. The nodes
of all 642 parse, and no link points outside its sub-graph. 639 end exactly
where the layout below says; in three old graphs (`AD00ABAE`, `AD008E73`,
`A5011DCC`) the editor layout at the end does not fit. Module: `yeti/shader.py`; the Blender
translation is `importers/shadergraph.py`.

```
u32   flags                  low byte 10 (9 in nine old graphs, 8 in three); high byte not 0 in 153
u32   stage_texture[16]      per-stage fallback type 32 keys; 0xFFFFFFFF = none
sub-graph × 8 (× 4 in the 12 old graphs):
  f32   lod_distance         0, then 10, 30, 60 m (also 35, 37, 40, 45)
  u32   0x102                version
  u32   editor counter
  u32   mode                 0x3 in sub-graphs 0–3, 0x403 in 4–7
  u32   node_count
  u32   1
  node × node_count:
    u32   name length        NUL not counted
    char  name[]             "eSID_<type>\0", zero-padded to 4 bytes (pad bytes are junk)
    u32   n_inputs
    { u32 source, u32 output, u32 swizzle } × n_inputs
    params                   fixed size per node type (table below);
                             Comment, CustomCode, CustomCodeVtx: u32 length, text, pad to 4
editor layout:
  u32 × 3
  per sub-graph: i32 view_x, i32 view_y, f32 zoom, u32 n,
                 n × 132 bytes { u32 node (1-based), i32 x, i32 y, 0 × 28, u32 1, u32 flags }
```

- **Sub-graphs.** Sub-graph 0 is the full shader. The others are LOD
  replacements: 66 graphs have nodes in sub-graph 1, 59 in 2, 8 in 3,
  5 in 4 and none in 5–7. An empty one is a lone MainOutput with nothing
  connected. Import sub-graph 0.
- **Links.** `source` is the 1-based index of a node in the same sub-graph;
  0 means not connected. `output` picks an output of a multi-output node: it
  is non-zero only on `CustomCode`/`CustomCodeVtx` (`Out2`) and
  `DiffuseCube`. `swizzle` picks components:

  | Code | Uses | Meaning |
  | --- | --- | --- |
  | 0 | 1,301 | whole value |
  | 1 | 12,159 | whole value (the editor default) |
  | 4 | 2,599 | `.r` / `.x` |
  | 5 | 1,066 | `.g` / `.y` |
  | 6 | 315 | `.b` / `.z` |
  | 7 | 956 | `.a` / `.w` |

  Evidence: in 12 graphs one Tex2D node feeds the diffuse slot with code 1
  and the alpha slot with code 7, and every link into the flags slot (15),
  which takes a scalar, is code 4. A whole value going into a scalar input
  is read as `.x`, as HLSL truncates. An unconnected input still stores a
  swizzle code, `(0, 0, 0|1|4)`.
- **Editor positions.** 99% of nodes have one; the output is on the right,
  x grows to the right and y downwards. The importer lays out the Blender
  nodes with them.

**Texture nodes** (`Tex2D`, `TexBumpTangent`, `TexBump`, `BlurTex`,
`DepthTexture`: 324 bytes; `OffsetBump`: 328) have one input, the UV, then:

```
u32   stage
char  label[64]              artist label: "Diffuse_UV1", "SMG_UV1", "Normal_UV1"; "Nodesc" = none
char  channel[4][64]         artist names of R, G, B, A, e.g. "Specular_Mask", "Gloss_Mask",
                             "Fresnel_Mask", "SelfIllu_Mask", "OpacityMask"; "N.a" = unused
```

`stage` is a **texture stage**, not a position in the type 32 list. The
texture is material dependency `1 + stage`, counting type 32 keys, type 255
normal-map entries and `0xFFFFFFFF` placeholders alike (empty stages keep
their place: `F20106B2`'s dependencies are `[null, F20106AE, null, null,
null, shader]`). Checked against every material: Tex2D lands on a type 32
key in 10,160 uses and on an empty stage in 117; TexBumpTangent lands on a
type 255 entry in 1,308 and on a plain type 32 texture in 468. A stage past
the material's list falls back to `stage_texture[stage]` of the graph header
(29 of the 39 non-null keys in all graph headers are type 32; e.g. `78216208`). Anything else is
an engine texture: `BlurTex` stage 13 is the frame buffer (67 uses) and
`DepthTexture` stage 7 the depth buffer (16). The earlier reading, "index
into the type 32 list without type 255", gives the same texture whenever the
type 255 entries come last, which most materials do.

**UV sets.** `UVSource` and `VertexUVSource` hold a u32 UV set, 0–2: the
mesh's `UV0`–`UV2`. Where one feeds a texture node directly, it agrees with the
texture's `_UVn` label in 665 of 677 cases (`_UV1` → 0: 592; `_UV2` → 1: 20;
`_UV3` → 2: 53). Where they disagree (e.g. graph `03218C2C`, "Diffuse_UV3" on set 0) the
graph is what was compiled; the importer follows the graph.

**Material inputs.** `MaterialColor_Emissive`, `_Diffuse` and `_Specular`
(and `…VTX`, their vertex-shader forms) are not lighting terms despite their
names: they are the three per-material float4 parameters that the compiled
shaders call `MaterialInput1`, `MaterialInput2` and `MaterialInput3` (2,402,
705 and 220 shaders in `newYetiShadersX360.sdf` name them). Their editor
labels say so ("Material Input 1" on Emissive nodes, "2" on Diffuse, "3" on
Specular). Params (660 bytes): five floats (an editor preview value, RGBA,
then 1), then five 128-byte strings: label and the names of R, G, B, A, which
document what each component does ("VehicleColor"; "Parameters" with R:
Specular, G: Gloss; "SpeedPanandDuDv" with SpeedU, SpeedV, DuDvIntensity).
The values come from the material (type 30, above), not from the graph's preview,
which differs from them in 2,870 of 2,940 Emissive uses. Example: material
`1E03A48B` (a vehicle) has VehicleColor = (0.39, 0.02, 0.02, 1), red; its
graph `AD00A7F3` previews white.

**MainOutput.** Node 1 of every sub-graph, with 25 inputs (24 or 23 in three
old graphs) and no params. Meanings are probable, read from what feeds each
slot across the 642 graphs, all sub-graphs:

| Slot | Uses | Usually fed by | Meaning | Blender |
| --- | --- | --- | --- | --- |
| 0 | 428 | `Normal`, `Tangent2Screen(TexBumpTangent)`, `Normalize3D` | Shading normal | Normal (through Normal Map) |
| 1 | 160 | the same as slot 0 | Second normal (same value in most graphs) | — |
| 2 | 755 | `Tex2D`, `ConstantColor`, `Blender` | Diffuse colour | Base Color |
| 3 | 389 | `DiffuseMultiplier` with nothing connected | Engine diffuse-light scale | — |
| 4 | 417 | `AmbientCube(normal)`, `PixelSH(normal)` | Ambient lighting | — |
| 5 | 463 | `MUL` of a texture and `MaterialColor`, `SpecularCubeMap` | Emissive / added light (self-illumination, FX colour, cube-map reflection) | Emission Color |
| 6 | 166 | `SpecularPowerMultiplier(Tex2D.g)` | Specular intensity (a mask channel) | Specular IOR Level |
| 7 | 163 | `SpecularGlossMultiplier(ConstantVector 500)`, mask × parameter | Gloss: a Blinn-Phong exponent | Roughness = √(2 / (gloss + 2)) |
| 8 | 26 | `LightCurve_Back`, `LightCurve_OverLap` | Lighting curve (back/wrap lighting) | — |
| 11 | 463 | `ColorSelector(Tex2D.a)`, `Tex2D.a`, `MUL(… , VertexColor.a)` | Alpha | Alpha |
| 12 | 33 | `PixelSH`, `ConstantColor` | Extra lighting term | — |
| 14 | 106 | particle alpha products, `MaterialColor_Specular.r` | Unknown (particles, vehicles) | — |
| 15 | 244 | `Force…`, `SinusFX…` (always `.r`) | Shader options and vertex animation (wind sway) | — |
| 16 | 3 | `Blender`, `ColorSelectorSmooth` | Second alpha (FX) | — |
| 18 | 13 | `ConstantColor`, "TransluscentColor" | Translucency colour | — |
| 22 | 179 | `ConstantColor (0, 0, 0, 1)`, `ConstantVector` | Unknown colour | — |
| 23 | 21 | mask channel × parameter ("Heat mask") | Heat for thermal vision | — |

Slots 9, 10, 13, 17, 19–21 and 24 are never connected. Thermal and magnetic
vision are branches inside the graph: `Blender(normal value, other value,
IsMagneticView)` and `HeatSelector` pick the other look when the game mode is
on, so treating both as 0 gives the normal look.

**Node reference.** Counts are node instances over the 642 graphs, all
sub-graphs. "In" is the number of inputs; params are the bytes after them.
Blender column: what `importers/shadergraph.py` builds.

| Node | Count | In | Params | Meaning | Blender |
| --- | --- | --- | --- | --- | --- |
| MainOutput | 5,088 | 25 | — | Shader outputs (above) | Principled BSDF |
| MUL, ADD, SUB | 2,177, 583, 27 | 2 | — | a × b, a + b, a − b, per component | Vector Math / Math |
| MUL2X | 89 | 2 | — | 2 · a · b | Vector Math ×2 |
| Blender | 419 | 3 | — | lerp(a, b, factor) | Mix |
| Combiner4D | 69 | 4 | — | float4(in1.x, in2.x, in3.x, in4.x) | Combine Color + alpha |
| Clamp | 300 | 1 | — | saturate | Math clamp / Mix clamp |
| Invert | 247 | 1 | — | 1 − x | Vector Math / Math |
| Power | 200 | 1 | f32 exponent | xᵖ | Gamma / Math power |
| Normalize3D | 203 | 1 | — | normalize | pass through |
| Luminance | 18 | 1 | — | grey value | RGB to BW |
| ConstantVector, ConstantUVWQ | 566, 22 | 0 | f32 × 4 | constant | folded |
| ConstantColor | 695 | 0 | f32 × 5 | RGBA constant, then a fifth value (0 or 1) | folded |
| ConstantMUL | 494 | 1 | f32 × 4 | x × constant | Vector Math |
| ColorSelector | 118 | 1 | i32 lo, hi | 1 where lo ≤ x·255 ≤ hi, else 0: alpha test (e.g. 120–275) | Math compare |
| ColorSelectorSmooth | 106 | 1 | i32 lo, hi, soft | the same with soft edges (probable) | Map Range (smoothstep) |
| MaterialColor_Emissive / _Diffuse / _Specular | 439 / 131 / 34 | 0 | 660 | MaterialInput1 / 2 / 3 | constant from type 30 |
| MaterialColor_EmissiveVTX / _DiffuseVTX | 12 / 1 | 0 | 660 | the same, vertex shader | constant |
| Tex2D | 1,268 | 1 (UV) | 324 | texture sample | Image Texture |
| TexBumpTangent, TexBump, OffsetBump | 201, 15, 14 | 1 | 324 / 328 | normal-map sample | Image Texture (Non-Color) |
| Tangent2Screen | 198 | 1 | — | tangent-space normal → view space | Normal Map |
| BlurTex, DepthTexture | 55, 13 | 1 | 324 | frame / depth buffer | not built |
| UVSource, VertexUVSource | 879, 89 | 0 | u32 UV set | mesh UV | UV Map `UV0`–`UV2` |
| UV_ConstantMUL | 236 | 1 | f32 × 4 | UV × (u, v): tiling | Vector Math |
| UV_ADD, UV_MUL, UV_Blender, UV_Combiner4D | 104, 52, 22, 19 | 2–4 | — | UV arithmetic | as MUL etc. |
| UVScroll, UVScrollSpeedFactor, VertexUVScroll | 107, 130, 103 | 1–2 | f32 × 4 (speeds) | UV scrolling over time | pass through |
| UV_DUDV | 39 | 3 | f32 × 4 | UV distortion by a DuDv texture | pass through |
| UVRotate, VertexUVBoxAnim | 8, 5 | 1–3 | 12 / 20 | UV rotation, flip-book | pass through |
| RGB2UV, UV2RGB, VertexUVToPixelUV | 220, 195, 135 | 1 | — | type casts | pass through |
| VertexColor | 224 | 0 | — | mesh vertex colour (`Col`) | Color Attribute |
| Normal, VertexNormal, UntransformedNormal | 355, 8, 33 | 0 | — | interpolated normal | default normal |
| Position, ViewPosition, WorldPosition | 111, 88, 20 | 0 | — | positions | 0 |
| LinearFresnel, PowFresnel | 78, 33 | 1 | — / f32 exponent | facing ratio | Layer Weight |
| DiffuseMultiplier, SpecularPowerMultiplier, SpecularGlossMultiplier | 488, 193, 137 | 1 | — | engine scales ("Graphic Watch" settings) | pass through, 1 if unconnected |
| LODMUL, LODBlender | 45, 39 | 1–2 | — | LOD fades | first input |
| AmbientCube, PixelSH, DustFXSH | 307, 111, 41 | 0–1 | — | ambient lighting | 1 |
| SpecularCubeMap, DiffuseCube | 85, 13 | 3 | — | cube-map lighting | 0 |
| IsMagneticView, HeatSelector | 86, 33 | 0 | — | vision modes | 0 |
| ElapseTime, PulseWave, SawWave | 47, 39, 31 | 0–1 | — / f32 × 2 | time | constants |
| SinusFX, SinusFX_UV2, … | 39, 31, … | 0–1 | f32 × 9 | vertex wind sway (slot 15) | — |
| Force… (VisualPrepass, NoPrepass, PerVertexFog, UltraSimpleShader) | 63, 61, 49, 4 | 0 | — | render options (slot 15) | — |
| LightCurve_Back, LightCurve_OverLap | 10, 18 | 0 | — / f32 × 4 | lighting curve (slot 8) | — |
| Comment | 532 | 0 | u32 len, text | artist notes: stages, channels, material inputs | text block |
| CustomCode, CustomCodeVtx | 228, 10 | 8 | u32 len, HLSL | HLSL with `Input1`…`Input8`, `Out1`, `Out2` | `Input1` passed through; source in the text block |

The other 45 types include `PixelViewToWorld` (113 uses, passed through),
`Vertex_UV_ConstantMUL` (61, built like `UV_ConstantMUL`), `RGB_Ramp`,
`FlatChrome`, `VolumeAlpha` and `Vertex…` variants of the nodes above. The rest
occur fewer than 50 times each. Their sizes are in `PARAM_SIZE` in
`yeti/shader.py`.

**Comments** are the most useful documentation the files hold. They name the
stages and channels, e.g. graph `0932C2AC`: "Shader for NPC. -Stage 0:
Diffuse map on UV1 -Stage 1: Encoded Mask 1 on UV1 Red channel: Specular
mask, Green channel: Gloss mask, Blue channel: Fresnel mask -Stage 2: Normal
map on UV1".

**Importer rule.** `importers/shadergraph.py` walks sub-graph 0 back from
MainOutput and builds Blender nodes: slot 2 → Base Color, 11 → Alpha, 0 →
Normal, 5 → Emission Color (strength 1), 6 → Specular IOR Level, 7 →
Roughness. Engine-only nodes become constants (lighting 1, cube maps 0,
vision modes 0, time 0), so special-vision branches fold away; UV animation
passes its UV through; CustomCode passes `Input1` through. 6,663 of the
6,985 materials build this way; the other 322 have only constants or engine
terms in their colour slots and fall back to the label rule: Base Color is
the first texture whose label contains "Diffuse", failing that the first
whose label does not say "Norm", "DuDv", "Mask", "Noise", "Wave" or "Bump";
its alpha is used when the label says "Alpha". Rendered both ways, level
`0162924F` shows textured concrete, roller doors, roofs and alpha-tested
gratings, and character `A503599A` its camouflage, vest and specular.

### 3.3 Render meshes: type 25 → 27 → 115

| Type | Count | Role |
| --- | --- | --- |
| 25 | 9,549 | Visual: ties one geometry to its materials and optional skin |
| 27 | 9,602 | Geometry header: draw batches, bone palettes, bounding box |
| 115 | 12,214 | Vertex and index buffers |
| 28 | 61,559 | Per-instance vertex colours for one placed object (`u16 count`, then 4-byte colours). Referenced from type 13, not from 25 (§3.7). |

**Visual (type 25, confirmed).** Dependencies in order: the type 27 geometry,
then the type 30 materials, then the type 35 skin data or `0xFFFFFFFF`. The
payload gives the grouping (all 13,324 visuals, files and groups, fit it
exactly):

```
u8  ?, u8 ?, u8 flags?, u8 ?
u8  0x80 | P                 // P = pieces per level of detail
u32 0
u8  L                        // levels of detail; 0 = none (one level)
u8  0
f32 (a, b) × L               // (0, 100) first, then pairs such as (10, 25), (50, 60)
u16 material slots × (P × max(L, 1))   // one count per geometry, LOD-major; the payload ends here
```

So the dependencies are `P × max(L, 1)` groups of `27 key + n material
slots`, then the skin. A material slot can be `0xFFFFFFFF` (empty), and the
batch indices count empty slots, so a reader must not stop at one
(`A50356E6`: 7 slots, the last empty; `4F3038A8`: seven pieces with empty
slots between them). Part *i* is level of detail `i // P`. Examples:
`A503599A` (a Ghost) is P = 1, L = 2: part 1 is the same body with 4,923
vertices instead of 15,504. `6C3009D6` is P = 8, L = 3 (24 parts, three runs
of the same eight material counts). `4815A821` is P = 4, L = 0. The meaning
of the floats is unknown (they look like switch distances or screen sizes).

The materials are **per batch, not per submesh**. Each type 27 batch picks its
material with its material byte: the byte after its draw records when it has
them (flag 0x80), otherwise its `x` byte (see the geometry header below). Consecutive batches with
the same `x` share a material; this happens on 88 meshes, often skinned ones
whose material is split over several palettes (`7822CDC2`: x = 0, 0, 1, 1, 2
with 3 materials). In about 113 meshes every `x` is 1; there the materials are
one per batch, in batch order (`EF702EC6`). With those two rules the material
count fits in 9,440 of the 9,445 visuals whose geometry parses. The submesh
count only matches when each batch holds one submesh, which is why an earlier
sample matched in only 440 of 592 cases. Many material slots resolve to group
entries; read those through the group list (§2.3).

**Multi-part visuals (confirmed).** In 353 visuals (files and groups) the
materials are followed by further type 27 keys, each with its own materials:
`27 30 30 27 30 30 27 30 30 35`. Each `27 + materials` group is a part with its
own type 115 buffers, and the skin at the end is shared. The payload above
says which parts are pieces and which are lower levels of detail. An earlier
version of this note said none were levels of detail; that is wrong for
every visual with L > 0. Pieces (L = 0) have different bounding boxes.
Examples of pieces:
- `4815A821` is four static pieces that do not overlap.
- `7822C6A0` is a rigged 51-bone body plus an unskinned second part whose box
  reaches 51 m below the model. That part is probably the destroyed state.

The add-on imports every part as its own object, binding the skinned parts to
the shared armature.

**Geometry header (type 27, confirmed).** Dependency 0 is the type 115 key;
skinned geometry has a second dependency, `0xFFFFFFFF`. The payload groups
consecutive submeshes into **batches**. Each batch is drawn with one bone
palette, and on static meshes there is usually one batch per submesh. Layout
(little-endian):

```
u8   batch count
u32  2
u32  id                            // unknown; see below
u8   flags                         // bit 0 = skinned; 4 static, 7 or 15 skinned
u8   unknown                       // 0 in 9,480; also 1, 2, 64, 66
u16  a; if a != 0: u16 b          // unknown; a = 16, b = 15 in 8,699; a = 0 in 514
batch[batch count]:
  u16 first vertex, u16 vertex count
  u16 first index,  u16 triangle count     // index count / 3
  u16 first submesh, u16 submesh count     // submesh = type 115 submesh block
  u8  flags                                // 0x04, or 0x84 when draw records follow
  u8  x                                    // material index, unless flags & 0x80 (then always 1)
  if flags & 0x80:
    u8  n
    n × { u16 first index, u16 triangle count, u16 first submesh, u16 submesh count }
    u8  material                           // the batch's material index
  u8  palette count
  u8  palette[palette count]               // type 35 bone index for each vertex bone slot
u8   0x20
u16  total vertices, u16 total indices, u16 0
f32  min x, y, z, max x, y, z              // bounding box of the decoded positions
u8   0xFF
if a == 18: u32 ?, f32 (1, 0, 0), f32 (1, 0, 0)   // unknown; see below
```

What is known about the header fields (all 9,596 parsed entries):

- **Flags (confirmed for bit 0).** Bit 0 is set exactly when the type 115
  buffer uses the skinned layout (9,596 of 9,596). Values: 4 static (9,279),
  7 skinned (247), 15 skinned (65), 12 static (4), 6 static (1). Bits 0x2 and
  0x8 do not follow draw records, palette size or vertex count. They are
  unknown.
- **`x` and the material byte (confirmed).** Batches without draw records
  take material `x`. All 1,808 batches with draw records have `x = 1`, and
  their material is the byte after the records instead. On `A503599A` the
  bytes are 0, 1, 1, 1, (x = 2), 3. Its batch 0 (the vest, submeshes 0–2)
  samples the 512² sheet of material 0 (`A503599F`), and its UVs land on
  painted texels there; on material 1's sheet 14–18% of samples fall on the
  empty black background instead of 0.6–6%. Across the archive, in batches
  where the two candidates' base textures differ, the byte fits better in
  491 batches and `x` in 184, and the `x` wins are batches whose textures
  have no black background, so the test cannot decide them. In `6C300FF5`
  the bytes run 0 to 6 over seven batches and seven materials. In about 40
  batches the byte is past the end of the list and simply counts batches; a
  reader can clamp it to the last material. The older rule for visuals where
  every `x` is 1 ("one material per batch, in batch order") happens to give
  the same result wherever the byte counts batches. The draw records
  themselves (sub-ranges of the batch, many of them empty) are not
  understood.
- **`id` (unknown).** Not a key in the index. Almost unique: 9,378 values in
  9,596 entries, and entries that share one are not always the same size. It is
  not the CRC-32 of any type 86 collision name (no more matches than chance), so
  it is probably a hash of a source name that is not stored in the archive.
- **`a`, `b` and the byte after the flags (unknown).** `a` is 16 (8,780 static,
  263 skinned), 0 (514), 18 or 80 (skinned only). `b` is 15 in nearly all
  entries with `a = 16`, otherwise 13–23. Neither follows mesh size, UV range or
  index count.
- **The end of the payload (confirmed).** In 13,782 of 13,931 entries (files and
  groups) the payload ends at the `0xFF` byte. The other 149 are exactly the
  entries with `a = 18`. They have 28 more bytes: a u32 from 0 to 25 (16 in
  92 of them, all with flags 15) and six floats, (1, 0, 0, 1, 0, 0) in the ones
  examined. The "last 4 bytes" of earlier versions were past the end of the
  record.

This parse accounts for every byte of all 13,931 entries. (An earlier version
gave 9,596 of 9,602 files; the statistics above are for those 9,596.) The batch fields are 16
bits and wrap on very large meshes, so check them against the type 115 submesh
table rather than trusting them alone. The six floats are the exact bounding
box of the positions once those are decoded as described below (198 of 199
sampled meshes). An earlier note said they did not match; that was because the
old position formula was wrong.

Every batch of a skinned mesh has a palette (753 batches). Static batches have
`palette count = 0`. The palette is what links a vertex's bone slot to a bone
(see "Skinned vertices" below and §3.5).

**Buffers (type 115).** No dependencies. Layout (little-endian unless noted):

```
0x00  u32 3
0x04  u32 4
0x08  u8  vertex stride                 // 32 in all 12,214 entries
0x09  u16 vertex count
0x0B  u32 index count
0x19  u8  submesh count
0x2B  u32 X                              // vertex buffer starts at X + 15 + 6 * submesh count
0x37  f32 centre x, y, z, f32 radius     // dequantization sphere
0x4F  submesh blocks, 0x80 bytes each:
        +0x00 '91 xx FF 06 04 FF 30 00'
        +0x08 u16 BE vertex count, u16 BE index count
        ...   (rest looks like Xenos fetch/draw constants)
D     vertex declaration, D = 0x4F + 0x80 * submesh count:
        D+0x00  16 bytes: 01 06 01 00 00 00 00 00 00 03 03 01 06 00 00 00
                (or 01 0c 01 00 … 00 02 03 01 0c … in 942 entries)
        D+0x10  u8 element count (7), u8 stride (0x20), u8 7, 5 × 00
        D+0x18  element[7], 8 bytes each:
                  u8 offset, u8 format, u8 components, u8 register, u8 4 (8 for position), u8 usage, u16 0
...   u16 BE offset table
VB    vertex count × 32 bytes
IB    index count × u16, triangle list
      12-byte trailer
```

- **Buffer position (confirmed).** The rule above holds for 13,913 of 13,931
  entries (files and groups; 12,207 of the 12,214 files). The payload size is
  then exactly `VB + 32 × vertices + 2 × indices + 12`. The 18 exceptions (e.g.
  `AE101FBC`) have more after the indices, up to several thousand bytes, and
  need a closer look.
- **Submesh counts (confirmed).** The per-submesh vertex and index counts add
  up to the header totals in all 12,214 entries. Submeshes are consecutive
  ranges of both the vertex and the index buffer, in block order. The batch
  start offsets in type 27 confirm this.
- **Indices (confirmed).** Little-endian u16, triangle lists, indexing the
  whole vertex buffer (the maximum index was always below the vertex count).

**Vertex layouts (stride 32, confirmed).** Only two declarations occur across
all 12,214 buffers. The element tuples are (offset, format, components,
register, usage):

| Offset | Static (11,387 buffers) | Skinned (827 buffers) |
| --- | --- | --- |
| 0x00 | (0, 5, 4, 0x20, 0) position | same |
| 0x08 | (8, 5, 2, 5, 8) UV 0 | same |
| 0x0C | (12, 5, 2, 6, 9) UV 1 | same |
| 0x10 | (16, 5, 2, 7, 10) UV 2 | (16, 4, 4, 0x22, 1) bone weights |
| 0x14 | (20, 4, 4, 9, 3) colour | (20, 7, 4, 0x21, 7) bone slots |
| 0x18 | (24, 6, 1, 0x23, 2) normal | same |
| 0x1C | (28, 6, 1, 0x24, 14) tangent | same |

Format 5 is 16-bit signed, 4 is 8-bit normalized, 7 is 8-bit integer and 6 is a
packed 32-bit word. Usage 1 marks a skinned buffer.

**Decoding each element:**

| Offset | Data | Status |
| --- | --- | --- |
| 0x00 | Position: `s16 x, y, z, w` LE. **`pos = centre + (xyz / 32767) × (w / 32767) × radius`.** One of x, y, z is always ±32767 (the vector is scaled so its largest component is full scale) and `w` carries the length. `centre` and `radius` come from type 115 offset 0x37. | Confirmed: with this formula the type 27 bounding box matches (198 of 199) and the stored normals agree with face normals (mean dot 0.965 on 399 random meshes, 211 of them above 0.99). The old formula ignored `w`. It only worked on meshes where every `w` is 32767, which is why it passed on a few samples and failed on most (mean dot 0.45). |
| 0x08 | UV 0: `s16 u, v`, **÷ 1024**. Tiling UVs go outside 0–1. | Confirmed: 1,511 buffers have a maximum of exactly 1024 and 1,072 span exactly 0–1024 (full-texture quads such as `68122E0B`). Median density is about 260 units per metre, i.e. one tile per 4 m. |
| 0x0C, 0x10 | UV 1, UV 2: same encoding. Usually 0–1 (63% and 56% of buffers lie within 0–1024) and often identical, so probably lightmap or blend UVs. | Probable role |
| 0x14 | Colour, 4 × u8 normalized, **in memory order R, G, B, A**. Usually `FF FF FF FF` or `00 00 00 FF`. Many meshes use it as mask data rather than visible colour (e.g. R = 0 with G and B around 135 on the whole of `E8215EF1`), so pass it to the material as-is. | Probable. Byte 3 is alpha: it varies independently of bytes 0–2 (correlation 0.01) and is 255 in 85% of 26.8 M static vertices, while bytes 0–2 move together (correlation 0.98). R before B: format 4 also stores the skinned weights at 0x10, and there weight byte *j* pairs with format 7 bone slot byte *j* in memory order (§ "Skinned vertices"). So format 4 is read unswizzled, not as a D3DCOLOR. Renders agree: blob decals on the ground (`04301BEB`) and roof patches on a hangar (`0430025E`) come out brown and orange, not blue. Not yet checked against the vertex shader microcode. |
| 0x18 | Normal: signed 10:10:10 in a u32 LE, x in bits 0–9, y in 10–19, z in 20–29, each `÷ 511`. Top 2 bits 0. | Confirmed: lengths vary by under 1%; flat quads give exact axes (`68122E0B` → (0, 0, 1)); 0.965 agreement once positions are decoded correctly |
| 0x1C | Tangent: same encoding as the normal. Points along +U. No handedness bit (top 2 bits are 0 in all but 12 of about 415,000 sampled vertices), so build the bitangent as `cross(N, T)` and flip it if the UVs turn out mirrored. | Confirmed: perpendicular to the normal (mean abs(N·T) = 0.002); matches dP/du with median dot 0.993 |

Blender's UV origin is bottom-left; Direct3D's is top-left. Use
`v_blender = 1 - v` (confirmed: textures land correctly on a rendered
character, `A503C11F`).

**Winding (confirmed).** The index triples are counter-clockwise seen from the
front, which is Blender's convention, so no flip is needed: the face normal
`cross(b - a, c - a)` agrees with the stored vertex normals (mean dot 0.973,
median 0.995 over 200 random visuals).

**Coverage.** With the layouts above, all 13,324 type 25 visuals (files and
groups) load, and the type 27 bounding box matches the decoded positions in
13,307 of them.

**Skinned vertices (confirmed).** In the skinned layout, 0x10 holds four
`u8` weights that always sum to 255 (checked on 122,207 vertices) and 0x14
holds four `u8` bone slots. A slot is **not** a bone index. Look it up in the
palette of the type 27 batch that contains the vertex's submesh:
`skin bone = palette[slot]`. The skin bone is an index into the mesh's type 35
bone list (§3.5). In all 1,099 skinned submeshes, no weighted slot reaches
past its batch's palette. Checked on all 31 character visuals (skins of 85–90 bones): with
the palette, vertices weighted to a single bone sit a median of 6.4 cm from
that bone; reading the slot directly as a bone index gives 74 cm, no better
than chance. For `A503C11F` (11 submeshes in 5 batches), each submesh scores
best with its own batch's palette.

The weights are stored largest first (byte 0 holds the largest weight in all
2.6 M skinned vertices), and a weight byte is 0 exactly when the slot byte at
the same position is 0. Weight byte *j* therefore belongs to slot byte *j*.

**Rigid props (confirmed).** The same palette rule holds on the 132 skinned
visuals that are not characters (doors, clamps, `Bone01`…`Bone56` rigs under
`Fbx_Root`). The bone-distance check does not work there because hinge bones
sit away from their geometry, so these tests were used instead:

- Every palette entry is used: in all 2,157 entries, at least one weighted
  vertex of the batch uses that slot. Read directly as bone indices, the slots
  would make every batch drive only the lowest bones. On multi-batch props
  the palette reaches nearly every bone, while direct indexing leaves many
  bones with no geometry (`A031A743`: 100% vs 33%; `7822C578`, 54 bones: 96% vs
  59%).
- The two leaves of a door share one skin (`Root`, `DoorLiftA1`,
  `DoorLiftB1`). Through the palette, `6B30598E` binds to `DoorLiftA1` and
  `6B305990` to `DoorLiftB1`. Read directly, both bind to `Root` and neither
  door could open. `6B305A2C` and `6B305A2E` (`DoorEntranceB02` and
  `DoorEntranceA02`) behave the same way.
- Where geometry and skin share a frame, each part is nearest its palette bone:
  in `A031A68A` the top clamp sits 6 cm from `BoneClampTop`, while direct
  indexing would give it to `BoneClampBot`, 11 m away. In `6B30598E` the frame
  is on `Root` (1 cm) and the leaf on `DoorLiftA1` (15 cm); direct indexing
  swaps them.

The second leaf of each door pair (`6B305990`, `6B305A2E`) looks mirrored
against the shared skin (its frame centroid has the opposite sign on one
axis). The mesh is probably mirrored when placed, so do not use absolute
distances to check it.

**Scene placement.** Visuals are placed in levels by type 13 objects; see
§3.7.

### 3.4 Collision meshes: type 86 ← type 80 (confirmed)

| Type | Count | Role |
| --- | --- | --- |
| 86 | 11,054 | Named collision object. `u32 0xECD70201`, then a length and a NUL-terminated ASCII name such as `c_PRO-RUS-StreetTreeBase_RT`. The prefixes include MOD (model), PRO (prop), DEG (destructible), COV (cover) and DES. |
| 80 | 11,054 | Hull. Dependency 0 is the type 86 key. Layout below. |
| 81 | 7,051 | Collision reference of a placed object (type 13, §3.7). Lists its hulls: every dependency is a type 80, usually one or two. |

**Hull layout (type 80, confirmed).** Little-endian:

```
u16  n
f32  point[n][3]
u16  t
{u16 surface, u16 i0, u16 i1, u16 i2}[t]     // triangles
f32  face normal[t][3]
16-byte entries[k]                             // k = largest surface value
38 bytes                                       // fixed tail, not decoded
```

Checked on all 16,076 hulls (files and groups): every index is below `n`, and
the size works out exactly. The triangles are counter-clockwise: the stored
face normal agrees with `cross(b − a, c − a)` within 0.99 for 98.4% of
triangles. `surface` runs from 0 to 7. In all 16,076 hulls the number of 16-byte entries
equals the largest `surface` value, so a surface of 1 … k selects an entry, and 0
selects none. The entries hold small IDs such as `0x15`,
`0x16`, `0x23` and `0x6B`, probably physics materials. They have not been
decoded. They are not simply positions in the game's list of 112 physics
materials (type 82, §3.8), because some values are larger. Title Update 3
changes only the `surface` values of one street barrier (§2.4), so the choice of
surface matters to the game, probably for bullets or cover.

The `c_` names are the only object names in the geometry data. No key leads from
a hull to a render mesh, but a placed object (type 13) depends on both, so its
visual can take the hull's name (§3.9).

### 3.5 Skeletons (type 134) and skins (type 35) (confirmed)

**Bone hash = CRC-32 of the name.** The hash that identifies a bone is the
standard CRC-32 (zlib `crc32`, no terminator) of its name:
`crc32("Hips") = 0xDED10611`, `crc32("Spine") = 0x530EC1CB`,
`crc32("Root") = 0xB6C65665`. Skins, skeletons and animation clips all use it,
and in all 2,528 skin bones whose name is also in type 134 the two hashes are
equal. So a clip track can be matched to any armature bone by
`crc32(bone.name)`.

**Skin (type 35).** 201 files and 282 groups, the last dependency of skinned
type 25 visuals. Each is a complete, self-contained skeleton for its mesh: the bone
list, the hierarchy, the rest pose and the bind matrices. All 483 parse with
this layout, and every bone's hash is the CRC-32 of its name:

```
u8   0
u8   bone count (1-99)
u8   0
bone[bone count], 196 bytes each:
  u32  name hash (crc32)
  i8   parent bone index (-1 for the root)
  u8   8
  u16  0
  f32  local translation x, y, z
  f32  4 floats, (0, 0, 0, 1) in the samples (role unknown)
  f32  local rotation x, y, z, w        // parent-relative
  f32  4 floats, (0, 0, 0, 1) in the samples (role unknown)
  f32  bind matrix 4 × 4, row-major, translation in row 3 (world space of the mesh)
  f32  inverse bind matrix 4 × 4, same convention (bind × inverse = identity)
names[bone count]: u8 length including the NUL, chars, NUL   // 'Root', 'Bone01', …
```

Character skins have 82 to 99 bones (mostly 88) and use the human names (`Hips`, `Spine`,
…). Props and vehicles have their own rigs, such as `Fbx_Root` with
`Bone01`–`Bone53`, `Root`/`DoorLiftA1`/`DoorLiftB1`, or `Hips` with `Wheel_L1`.
The bone order is the skin's own; it is what type 27 palettes index (§3.3). Skin
samples: `6614DE38` (2 bones), `6B30598D` (3), `7822C577` (54), the skin of
visual `A503C11F` (89).

**Skeleton (type 134).** Only two entries (`36300002`, `F3133331`). They are the
two shared human rigs, both with 85 bones, and differ only in four names
(`LeftFootAnchor`, `RightFootAnchor`, `Pr_Musc_LeftWrist_02`,
`Pr_Musc_RightWrist_02`). A type 117 skeleton set refers to them.

```
0x00  3 bytes (05 00 00)
0x03  bone 0, the root (40 bytes):
        u32 bone count (85, root included)
        u32 hash (0xDED10611 = crc32("Hips"))
        u32 0
        f32 translation x, y, z; f32 rotation x, y, z, w
0x2B  bones 1 … count-1, 40 bytes each:
        u32 unknown (not the name index)
        u32 hash
        u32 parent hash
        f32 translation x, y, z
        f32 rotation x, y, z, w      // parent-relative
...   other tables (122 bytes in 36300002)
      u16 name count, u16 byte length, NUL-separated names
```

**Name rule:** name *i* belongs to bone *i*. The root record is `names[0]`
(`Hips`) and the 40-byte record at `0x2B + 40 × j` is `names[j + 1]`. Checked
three ways: crc32 of each name equals that record's hash; the 84 parent links
then match the skin hierarchy (84 of 84); and the transforms match skin bones of
the same name. Only `count - 1` records follow the root; reading a 85th record
returns garbage (hash `00330002`).

**Bind matrices chain from the local transforms (confirmed).** Written as
column-vector 4 × 4 matrices (the stored row-major matrix, transposed),
`bind[i] = bind[parent] · T(translation) · R(rotation)`, with the usual
quaternion-to-matrix rule. On `A503C11F`'s 89-bone skin the largest error is
2 × 10⁻⁷. So a Blender bone whose matrix is set to the bind matrix has the
game's local rest transform relative to its parent, which is what clip
conversion (§3.6) needs.

**Group-only rigs.** Besides the two files, eight type 134 rigs exist only as
group entries (§2.3). They use the same layout and pass the CRC-32 name check:
`F313332F` (90-bone human), `3130D587` (33 bones, a four-legged walker:
`Leftfront_UpLeg`, `leftfrontjack02` …), `353014D1` (19 bones, a landing craft:
`b_LandingDoor_F`, `b_Door_L01` …) and five vehicles of 7 to 27 bones (`Wheel_L1`,
`DoorFL` …; e.g. `2532776E`, `29310267`). Each is referenced by a type 117
skeleton set (e.g. `3130D588` → `3130D587`).

**Building an armature.** For a skinned mesh, build it from its type 35 skin:
create the bones in order, parent by index, and place each bone with its bind
matrix (or by chaining the local translation and rotation). Add a vertex group
per bone and assign weights through the batch palettes (§3.3). The type 134
rigs are only needed for clips that drive bones a skin does not contain, and
for a reference human skeleton. On 27 of the 31 character visuals, the palettes use only
bones that also exist in type 134. The others add `PalmHandL`, `PalmHandR`,
`Scarf` or `Point01`.

### 3.6 Animations: types 48, 50, 51, 19

| Type | Count | Role |
| --- | --- | --- |
| 50 | 3,766 | Animation clip: per-bone tracks of keyed rotations and translations (decoded below). Two dependencies (usually `0xFFFFFFFF` and a type 51 key). Median size about 4.8 KB. |
| 51 | 2,408 (4,523 with groups) | Clip events. Payload starts with `'.aev'`. Below. |
| 48 | 174 (399 with groups) | Animation bank: lists type 50 clips, directly or through type 49. Below. |
| 49 | 146 (312 with groups) | Refers to type 50 clips; probably blend parameters. Listed by banks. |
| 111 | 234 with groups | Animation set: dependencies are type 48 banks and further type 111 sets (`B212D429`: 7 banks and one 111), a 6-byte payload (`u32 2`, or 1 in `82100055`, then a `u16` count of the type 48 dependencies, exact in all 234). Character objects (type 13) depend on them; see §3.9. |
| 144 | 7 (groups only) | Vehicle animation layers: `CHNK` chunks `askt` and `anil`, with names such as `Default`, `DoorFL` and `LeftDoors`. Listed by some banks. |
| 19 | 1,335 | Action sets: `CHNK` chunks (`SERI`, `seqn`, `tgrp`, `atmn`, `trko`) that refer to type 50 clips and type 13 objects. |

**Banks (type 48, confirmed for the clip lists).** Counting files and groups
(399 banks):
- 333 list type 50 clips directly.
- 31 list type 49 entries, whose own dependencies are clips.
- 89 also list type 144 layers, next to clips or type 49 entries.
- 4 list other banks.
- 34 list nothing that resolves.

Levels list banks directly (11,195 type 54 references). A type 111 entry lists
one bank (131 of 234) or more (103, up to 28). 4,957 of the 6,745 clips are in a
bank: 4,750 directly and 207 only through type 49. The other 1,788 are referred to only by
action sets (type 19) or levels.

A bank holds clips for one skeleton. The bone hashes of up to 20 clips per
bank were matched against the ten type 134 rigs. Of the 333 banks that list
clips:
- 257 match a human rig (`36300002` or `F313332F`) at 80% or better;
- `3130CCD6` matches the walker `3130D587` (89%);
- 71 match no rig at all, because their bones are in the type 35 skins of
  rigged props;
- 4 match a rig only in part (6% to 68%).

Over all clips there are only 226 distinct sets of bone hashes, not counting
clips without bones. The bank
payload (14 bytes to 53 KB: a small count, then 20-byte entries with
floats such as 0.2, 0.2 and 1.0) has not been decoded.

**Events (type 51, probable).** Every type 51 entry is the second dependency
of a type 50 clip. The payload is `'.aev'`, `u32 version`, `u32 event count`,
then the events. Of the 2,408 files, 1,227 are version 6, 941
version 5, 122 version 1 and 118 version 4.
- **Versions 1 and 4.** In 277 of the 393 entries (files and groups) the
  events are fixed-size records: `u8 3, u8 1 (v1) or 4 (v4), u16 0, u16 id,
  u16 2, u32 hash`, then two (v1) or three (v4) times. Each time is
  `u16 frame, u16 fraction/65536`. Read this way, 2,205 of 3,237 times fall
  within the clip, and 497 are 100.0 or 99.998, which probably means "to the
  end". An id repeats with consecutive intervals. For example, `7410620D`
  (48 frames) has id 0x74 at 0–6.24 and 34.07–end. These look like contact
  intervals. The other 116 entries have longer records. The hashes include
  bone names (`Fake_gunroot_Position` 149 uses, `RightFoot` 74, `LeftHand`
  70); 0 (413) and hashes such as `ACF32F04` and `2B7AA29E` are not bones of
  the human rig.
- **Versions 5 and 6** are packed differently. After the count comes a u32
  that grows with the payload, then words such as `82 C0 6C 00` and
  `88 81 00 00`. The hash `DFA2AFF1` appears in many of them. Not decoded.

There are no event names, only hashes, so events cannot become named
timeline markers yet.

Use the banks to group clips by skeleton. The add-on labels each clip with
its first bank. It can also filter the clip list by the bones of the active
armature: a clip fits when the armature has at least half of its bones.

**Clip layout (confirmed for all 6,745 clips, files and groups, of all three
versions).** Headers, sizes and hashes are little-endian. **Track values and
per-track key times are big-endian.**

```
0x00  u8  version (6 in 3,533 files; 4 in 221; 5 in 12)
0x01  u8  record count
0x02  u16 frame count
0x04  u8, u8 (9/0x49/0x11/… and 5 in most clips; unknown), 6 bytes 0
0x0C  u32 (grows with the clip; unknown)
0x10  record[record count]:
        u32 bone hash (crc32 of the bone name; 0 for the kind 1 record)
        u8  kind     // 2 = bone (301,788), 1 = clip root, hash 0 (5,687), 9 = camera/object (674)
        u8  track count
        track[track count]:
          u16 size       // bytes of values only
          u8  channel
          u8  format
          [key times]    // only formats 1, 2, 7, 8: n = size / value size,
                         // u8 or BE u16 each, padded to 4 bytes
          values (size bytes; padded to 4 with 0xCD, padding included in size)
u32  0, or an unknown non-zero value (see below)
u32  the clip's own archive key
u16  key count
key times: key count × u8 frame numbers (u16 if frame count > 255)
if key count > 0: u16 k; if k > 0: { u16 frame, u16 ? } × k, u16 ?     // probable
```

**Versions 4 and 5** have the same records, tracks and channels:
- **Version 4:** bytes 0x04–0x07 are the frame rate as an f32 (30.0 in all
  221 clips), and the records start at **0x13**. There is no trailer key and
  no clip-wide key table.
- **Version 5:** the records start at 0x10. It ends with
  `u32 ?, u32 own key` and has no key table.

Neither version uses the formats that need a key table (0x0B–0x0D). Every
track has its own key times, or one value per frame, or a constant.

The word before the clip's own key is 0 in 2,535 clips and non-zero in the
other 998 (612 of them longer than 255 frames; `B320FB72` has `EB EC FE 7C`).

What follows the key times was checked on 6,394 version 6 clips (files and
groups). In 5,289 it is one `u16 0`, and 1,004 have no key times and nothing
after the count. In 55, `k` is not 0; for example `B32103AE` ends with
`02 00 | 00 00 02 00 | b8 01 03 00 | b9 01`, which reads as frames 0 and 440,
then 441. That could mark cuts in a cutscene. The other 46 do not fit this
layout.
Its meaning is unknown. Find the trailer by the own key, not by a zero word:
reading it as "must be 0" loses the key table of every long cinematic clip.
With that rule, all 2,802 version 6 clips that have keyed tracks have a key
table; in all of them the first key time is 0 and the last is
`frame count - 1`.

The record whose hash is `DED10611` (`Hips`, the skeleton root) carries the
character's position and orientation. Its translation holds the hip height
(≈ 0.87–1.0).

**Formats (confirmed).** A format fixes where the key times come from and
what each value is. "Clip table" means the clip-wide key times in the trailer,
and every such track has exactly `key count` keys.

| Format | Key times | Value | Keys |
| --- | --- | --- | --- |
| 0x00 | every frame | BE `f32` | frame count |
| 0x0A | every frame | 3 × BE `f32` | frame count |
| 0x01 | own, `u8` | BE `f32` | size / 4 |
| 0x02 | own, BE `u16` | BE `f32` | size / 4 |
| 0x07 | own, `u8` | 3 × BE `f32` | size / 12 |
| 0x08 | own, BE `u16` | 3 × BE `f32` | size / 12 |
| 0x04 | — | 3 × BE `f32`, constant | 1 |
| 0x0F | — | BE `f32`, constant | 1 |
| 0x0E | — | packed quaternion (6 bytes + 2 pad), constant | 1 |
| 0x0B | clip table | packed quaternion, 6 bytes | key count |
| 0x0C | clip table | BE `f32` | key count |
| 0x0D | clip table | 3 × BE `f32` | key count |
| 0x09 | in each key | 64-bit key, below (version 4 only) | size / 8 |

The walk is exact with these rules. In every clip the record walk ends on the
trailer (version 6: on the clip's own key). Before formats 1, 2, 7 and 8 were
known, 426 version 6 files stopped part-way.

Format 1 sample: `5B11E2D3` channel 0x0C has key times 0, 1, 5, 6, 8, 9, 10
(1 pad byte) and seven values of 45.0. Format 2 key times count 0, 1, 2 … 0x22,
0x24 … in `BA2036D3`. In format 1/7 tracks with a single key, the pad bytes
after the key time are not cleared (`00 01 02 03`).

**Channels (confirmed unless marked).** These are the same for bones (kind
2), the clip root (kind 1) and cameras or objects (kind 9):

| Channel | Meaning | Evidence |
| --- | --- | --- |
| 0x0F, 0x10, 0x11 | translation x, y, z | equals rest translation (e.g. `Jaw` (0.0716, 0.0059, 0)) |
| 0x00, 0x01, 0x02 | translation x, y, z | within a median of 0.03, 0.01, 0 m of the rest translation |
| 0x0E, 0x03 | translation vector | root sample `5B11B52B`: (0.112, 0.158, 0.845); camera positions near the characters (below) |
| 0x0D | rotation, packed quaternion | below |
| 0x0A | rotation: quaternion x, y, z; w = +√(1 − x² − y² − z²) | rest-pose agreement \|dot\| 0.981 (3,985 tracks); dropping any other component gives ≤ 0.19 |
| 0x07 | rotation: y, z, w stored, x dropped | 0.907 (342 tracks), against ≤ 0.53 for the other choices |
| 0x08 | rotation: x, z, w stored, y dropped | 0.983 (33 tracks) |
| 0x09 | rotation: x, y, w stored, z dropped | Only hinge joints use it (forearms, knees, middle finger joints), where rest agreement cannot decide (0.854 against 0.979 for Euler angles). Foot contact decides: over 34 ground clips that use it on the legs, the lowest foot sits a median of 0.109 m above the ground with z dropped (28 clips within −0.05 to 0.25 m), and −0.233 m read as Euler (7 clips). |
| 0x04, 0x05, 0x06 | rotation as Euler x, y, z in radians, `q = Rz · Ry · Rx` | Probable. 0.977 against the rest pose. On the 639 tracks with an angle above 0.8 rad this order scores 0.909, and the next best order 0.891. |
| 0x0C | camera vertical field of view, degrees (25–45) | Probable for "vertical" (see cameras). Values such as 45.0 and 33.0. |
| 0x0B | rotation, format 9 keys (version 4) | below |

**Rotation keys, format 9 (version 4, confirmed).** Each key is one BE `u64`:

```
bits 63–53  frame
bits 52–51  dropped component (0 = x … 3 = w)
bits 50–0   three 17-bit values a, b, c (a highest)
value = (bit 16 ? −1 : +1) × (bits 0–15) / 65535 / √2      // sign-magnitude
the three values fill the other components in x, y, z, w order
dropped component = +√(1 − sum of squares)
```

This is the 6-byte packed quaternion at 17 bits, with the dropped index
stored explicitly. Over the 3,865 human-bone tracks:
- frames increase in every track;
- no key exceeds unit length;
- consecutive keys agree at 0.9998;
- the rest pose agrees at 0.982.

Read as offset or two's-complement values, 12.5% and 9.8% of keys are
invalid. Read as 16-bit words, the rest-pose agreement is no better than
0.84.

**Clip root record (kind 1, hash 0).** This is root motion: the character's
trajectory on the ground. Its translation follows the Hips' ground position.
The median distance in x and y is 0.12 m at the first frame and 0.15 m at the
last, in 2,821 clips that move by up to several metres. 2,075 of the 2,926
root records are keyed. The rotation is the facing, for example 180° about Z,
(0, 0, 1, 0). The Hips track already holds the movement, so do not apply the
root on top of it.

**Playing a clip in place (confirmed).** To hold a character in place, move
the Hips by `R0 · R(t)⁻¹`. Here `R(t)` is the root record's transform at time t
and `R0` the one at the first key. This takes off what the trajectory adds and
keeps the starting place and facing. Over the 2,039 clips on rig `36300002`
whose Hips travel more than 1 m in x or y, the median travel falls from
2.34 m to 0.08 m; 90% stay within 0.57 m. 80 clips that animate the Hips have
no root record.

**Cameras and cinematic objects (kind 9, confirmed).**
- **Which records are cameras.** A kind 9 record with a channel 0x0C track is
  a camera (hashes `3CB0EB33`, `933D950D`, `0A34C4B7`, `7D33F421` …); the
  others are objects. 335 of the 346 cameras have a translation.
- **Space.** Their keys are world-space.
- **View axis.** A camera **looks along its local +X**: in the 67 clips that
  also animate a character, the camera's +X points at the Hips with a mean
  cosine of 0.869, and within 45° in 91% of samples. The other axes do not
  (−0.28 and −0.22).
- **Up axis.** Local **+Y** is up: its dot with world Z averages 0.945. +Z
  averages −0.007, and +X averages −0.08.
- **In Blender:** the camera matrix is the key's matrix times
  `[[0, 0, −1], [0, 1, 0], [1, 0, 0]]`. Its columns are Blender's camera X, Y
  and Z in game axes. Renders of `F2105E67` through its cameras frame the
  character upright.

**Packed quaternion (6 bytes, confirmed).** Read three **big-endian** u16
words `a, b, c`:

```
dropped = w if no top bit is set; x if a & 0x8000; y if b & 0x8000; z if c & 0x8000
each word: value = (bit 14 ? -1 : +1) × (word & 0x3FFF) / 16383 / sqrt(2)   // sign-magnitude
the three values fill the remaining components in x, y, z, w order
dropped component = +sqrt(1 - sum of squares of the other three)
```

At most one top bit is ever set (296,756 keys checked). With this decode no
key is invalid (the three values never exceed unit length), consecutive keys
agree with median |dot| 0.9997, and the rotations are **absolute parent-relative
local rotations**. They match the type 134 rest pose with median |dot| 0.973
over 26,220 tracks; e.g. `Spine` (rest (−0.5, −0.5, −0.5, 0.5)) 0.995, `Neck` 0.977,
`Head` 0.963. Strongly animated joints (`Hips`, which carries the body's
orientation, and the forearms) match less, as expected.
Little-endian words, two's-complement values, or a 1.0 scale all fail one of
these tests.

To make a Blender action: for each record, find the bone whose
`crc32(name)` equals the hash, convert each key time to a frame, and write
`rotation_quaternion` and `location`. Blender pose channels are relative to the
rest pose, so convert: `pose_rot = rest_rot⁻¹ × key_rot` and
`pose_loc = rest_rot⁻¹ × (key_loc − rest_loc)`, provided each edit bone's matrix
is set to the game's rest matrix.

Checked in Blender with the add-on: on `A503C11F`'s armature, the lower foot
of 25 random ground clips sits a median of 0.113 m above z = 0 (rest pose:
0.126 m), and 20 of the 25 stay within 0 to 0.25 m. The others are cinematic
or climbing clips. In Blender, `armature.bones` is not in creation order, so
match bones by name when tagging them with hashes; matching by position put
the feet at hip height.
Tracks for bones missing from the armature (e.g. the 7,154 bone records whose hash
is not in type 134 belong to prop and vehicle rigs) are skipped, or matched
against the names in the relevant type 35 skin. Version 4 clips store their
frame rate (30.0 in all of them); versions 5 and 6 do not, so assume 30 fps.

Foot contact over all clip versions on rig `36300002` (forward kinematics,
lowest foot over 5 sampled frames, clips with Hips and feet): median 0.114 m
for 2,799 version 6 clips (2,246 within −0.05 to 0.25 m), 0.106 m for 62
version 4 clips and 0.091 m for 5 version 5 clips.

Samples: `3A200384` (11 frames, all tracks constant), `5B11B527` (11 frames, 6
keys), `F2103DF9` (38 frames, 8 keys), `B320FB72` (821 frames, 260 keys, u16
key times).

Samples for the newer formats: `B83006EC` (camera, format 7, 2 keys),
`5B11E2D3` (field of view, format 1), `BA2036D3` (format 2, 521 frames),
`3A200129` (version 4, format 9, 85 bones), `0B300CAE` (version 5 camera).

### 3.7 Levels: types 2, 54, 95, 4, 7, 114 and 13

A **level** (type 54) is made of **worlds** (type 4), the areas that stream in
and out. Each world has an **object list** (type 7) of placed **objects**
(type 13). An object carries a world-space matrix, its visual and its own
vertex colours. Counts below include group entries (§2.3), which are needed
here: 178 of the 678 worlds and 15,500 of the 130,142 objects exist only as
groups.

| Type | Files + groups | Role | Status |
| --- | --- | --- | --- |
| 2 | 1 + 0 | Root list of levels (key `0x1001`) | Probable |
| 54 | 220 + 0 | Level manifest: every asset the level loads, with sizes | Confirmed |
| 95 | 63 + 10 | A level's world list, with optional group names | Probable |
| 4 | 500 + 178 | World: config chunks and links to its 7, 6, 114 and 135 | Confirmed for the links |
| 7 | 500 + 178 | World object list: type 13 keys | Confirmed |
| 114 | 489 + 169 | `TDRG` streaming grid of a world | Confirmed for the header |
| 13 | 114,642 + 15,500 | Placed object: flags, matrix, visual, colours | Confirmed for matrix and links |
| 28 | 61,559 + 8,467 | Per-instance vertex colours of one object | Confirmed for the link |
| 6, 135, 61, 122, 116, 9 | — | Per-world settings and scripts (122 holds script names such as `L0Save_And_Load`; 116 is a large point list, probably navigation; 9 lists type 14 records) | Unknown, not needed |

Many `CHNK` payloads in these types begin with `'CHNK' 'SERI' u32 size,
u32 n`, where `n` is the number of dependency keys the serialized block uses
(it equals `n_deps` in the examples checked).

**Level list (type 2, probable).** One entry, key `0x1001`. Its 728
dependencies are mostly triples of (type 4 world, type 54 level, type 114 grid
or `0xFFFFFFFF`). The payload is a `SERI` chunk around an `LDB2` table of 221
records of 2D float points; its meaning is unknown. An importer does not need
it: list the 220 type 54 entries from the index instead.

**Level manifest (type 54, confirmed).** The dependencies are every asset the
level loads, in load order: worlds, object lists, objects, visuals, textures,
clips and so on (up to 22,155 keys; four tiny levels have 3 to 299). The
payload is a size table:

```
'CHNK' 'SERI' u32 size, u32 n_deps
'CHNK' 'FIA1' u32 size, u32 n_deps
u32 n                     // = n_deps
u32 record_size[n]        // the dependency's size field + 4, i.e. its whole record
```

The records are stored mostly in the order of this list, which is where the
group copies used by the level are found (§2.3). Levels have 1 to 24 worlds
(median 15) and up to 5,078 objects (median 2,483). One has no objects. They
are not all different: the 220 manifests give 213 distinct dependency lists
but only 113 distinct sets of objects. Levels with the same objects probably
differ only in game mode or scripting. The contents of a level say which
mission it belongs to; see "Which level is which" below.

**World list (type 95, probable).** The dependencies are the level's worlds
(type 4). An `IWOR` chunk holds a per-world table. In 12 of the 73 entries a
`WORG` chunk also names groups of worlds, one `WRG1` chunk per group:

```
'CHNK' 'WRG1' u32 size, u32 n
char name[]               // NUL-terminated, e.g. 'Bta01_Worlds', 'Airlock03_Worlds', 'Skydome01_World'
u32 flag                  // 0 or 1
u16 world count           // this group takes the next `count` dependency keys, in order
u32 id
```

These name parts of a level, not the level itself. They make good Blender
collection names.

**World (type 4, confirmed for the links).** The payload is `CHNK` chunks
(`GWWL`, `WCFG`, `FBK `, `WSA `, `GFX `, `COV `, `DTS `, `NAV `, `MISC`,
`PROP`) that have not been decoded. They are small (about 200 bytes) and
hold only counts and version numbers; no lighting, sun or fog values were
found in them or in the linked type 6. Among the dependencies are exactly one type
7 object list, one type 6, one type 114 grid and one type 135, and sometimes a
type 95 and a type 61. Their positions in the dependency list vary, so find
them by type.

**Object list (type 7, confirmed).** The dependencies are type 13 object
keys. The payload is 8 zero bytes, then one `u32 13` per dependency (the type
of each), and nothing else (all 678 lists). Some keys are in no index entry: in
level `0162924F` the lists name 4,268 objects, of which 2,274 resolve to nothing.
Skip those.

**Streaming grid (type 114, confirmed for the header).** 652 of 658 entries
parse as:

```
char[4] 'TDRG'
u32 2
u32 level count (1-8)
level[count], 36 bytes each:
  u32 2
  f32 origin x, origin y
  f32 1.0
  u16 level index (0, 1, 2 …), u16 0xCDCD
  u32 cells x, cells y
  f32 cell size x, cell size y
...                       // further data, not decoded
```

Level 0 of `2A302888` is 128 × 128 cells of 16 m from (−1000, −1195.6). The
levels cover the same area at coarser sizes (2,048, 2,400 or 4,096 m across in
most worlds). 94,682 of 97,236 objects (97%) in 480 sampled worlds lie inside
their world's grid, which confirms that object positions are world-space
metres.

**Object (type 13).** Little-endian:

```
0x00  u32 0
0x04  u32 flags              // see below
0x08  u32 unknown            // 0x40, 0x41, 0x60, 0x61 …; type 28, 115 and 126 refs occur only when bit 0 is set
0x0C  u8[3] unknown
0x0F  f32 matrix[4][4]       // world transform; not 4-byte aligned
0x4F  ...                    // variable: properties, some with names such as 'Auto Deactivate Time'
```

- **Matrix (confirmed).** In 130,139 of the 130,142 objects the four floats at
  0x1B, 0x2B, 0x3B and 0x4B are (0, 0, 0, 1). The first three groups of four
  floats are the world-space images of the local X, Y and Z axes, and the fourth
  is the translation. Evidence: in the 4,073 matrices whose groups have
  different lengths (non-uniform scale), the groups are mutually perpendicular
  in 4,058; read as columns they are perpendicular in only 2,446. 107,373
  matrices are pure rotations, 18,190 have uniform scale, 4,579 non-uniform
  scale, and 17 are mirrored (negative determinant). In Blender:

  ```python
  m = struct.unpack_from('<16f', payload, 0x0F)
  obj.matrix_world = Matrix((m[0:4], m[4:8], m[8:12], m[12:16])).transposed()
  ```

  Matrices are world-space, not parent-relative. No parent link has been
  found: a type 13 in dependency 0 (889 objects) is not a parent (median
  distance 272 m, and it never lists the child).
- **Flags (confirmed where marked).** The flags word works like a set of
  component bits: most bits say that a given kind of dependency is present.
  "Exact" means the bit is set on every object with that dependency and on
  no other (all 130,142 objects).

  | Bit | Meaning |
  | --- | --- |
  | 0x08 | Has a type 25 visual (all 84,903, plus 859 whose visual key is in no index entry). Bits 0x8000 and 0x80000 are almost always set with it. |
  | 0x20 | Has a type 81 collision reference (exact) |
  | 0x80 | Has a type 84 (exact) |
  | 0x800 | Has a type 78 (exact) |
  | 0x20000 | Has a type 40 (every one, plus `1B18CEEA` and `6210C3C6`, which have none) |
  | 0x10 | Has a type 111 (every type 111 object; 75% of objects with the bit) |
  | 0x400000 | Has a type 117 skeleton set (98%): an animated character |
  | 0x800000 | Has a type 52 sound-event record (96%) |
  | 0x4000000 | Has a type 125 (exact) |
  | 0x20000000 | Trigger: every object with `TriggerType` properties has it (72% of objects with the bit) |
  | 0x80000000 | Spawner: 99% of objects with `SpawnerMode` properties have it |
  | 0x100, 0x200 | Set on nearly all objects (125,792 and 129,020) |

  Other bits are unknown.

**Object dependencies (confirmed unless noted).** Resolve every key through
the group list where needed (§2.3). The component dependencies always come in
one fixed order, each present only when its flag is set:

```
template key, 84, 25 visual, 28 colours, … 78, 81 collision, 52, 40, 117, 120, 125, 14
```

No pair of these 13 types ever occurs in the opposite order in any of the
130,142 objects. (Types 111 and 19 also never conflict, but co-occur too rarely
to place exactly.) Other keys (type 115 and 126 repeats, type 13 links,
unresolved keys) are interleaved with them, so find each dependency by its
type rather than by its slot.

| Dependency | Meaning |
| --- | --- |
| 0 | A template key: all objects with the same visual share it (13,208 of 13,309 visuals). `0xFFFFFFFF` in 44,853 objects; usually not an index key, a type 13 in 889. Not needed for import. |
| 1, or 2 after a type 84 | The type 25 visual. 84,903 objects have exactly one; none has two. Objects without one are probably logic (spawners, triggers and the like). |
| type 28 | The object's own vertex colours (below). |
| type 115, 126 | Repeats of the visual's own vertex buffer (2,972 of 2,999 sampled) and of texture chunks that type 32 descriptors already list (8,397 of 8,397). They are probably streaming hints. Ignore them and follow the visual instead. |
| type 81 → 80 | Collision. The type 80 hull is in the visual's local space: in 299 of 300 samples it lies inside the visual's type 27 bounding box. Apply the object's matrix to it as well. |
| type 84, 78 → 79 | Probably a detection-zone or physics component. Objects that have them are mostly triggers and destructibles (their properties include `TriggerType`, `DetectEnterOnlyOnce` and `Hit points per piece`). Type 84 is about 45 bytes, type 78 about 10 bytes plus a type 79 key, and type 79 (4,976 files) about 127 bytes of flags and floats. Not decoded; not needed for import. |
| type 13 at later positions | Links to other objects, mostly with flag bit 0x2000000 set (313 objects). Unknown. |

**Per-instance colours (type 28).** `u16 count`, then `count` × 4 bytes, and
nothing else (all 70,026). 70,020 of the 70,026 colour arrays belong to a single object,
and 3,782 visuals are placed with more than one array, so this is per-instance
baked lighting.

- **Pairing (confirmed).** `count` equals the vertex count of the object's
  visual (2,473 of 2,473 sampled), and colour *i* belongs to vertex *i* of the
  visual's type 115 buffer. Test: vertices duplicated at UV seams (same
  position and normal) must receive the same baked light. Over 70,874 such
  pairs in 400 objects, 99% have identical RGB with this pairing (mean
  difference 0.3), against 22% when shifted by one vertex and 13% when
  reversed.
- **Channel order (probable: R, G, B, A in memory order).** In outdoor levels
  the key light (the sun) is warmer than the fill (the sky). For each level the
  dominant light direction was fitted from brightness against world-space
  normals. In the 46 levels whose light comes from overhead, the tint
  `byte 0 − byte 2` rises on surfaces facing that light in 33 levels and falls
  in 1 (median correlation +0.30). For example, in `0162923C` sun-facing
  vertices average (74, 56, 24) and those facing away (31, 28, 21): sunlight
  much warmer than the shade if byte 0 is red, cyan sunlight if it is blue.
  This matches the R, G, B, A order of the mesh colour at 0x14 (§3.3). It is
  a physical argument, not a shader read, but a strong one.
- **Scale (unknown).** Values are dark: the brightest channel has a median of
  20 and a 99th percentile of 159, and 0.34% of vertices clip at 255. The data
  is stored with headroom and the shader must multiply it up, but the factor
  is not in the archive data that was examined (world config, type 6). In
  Blender, start with a factor of 2 to 4 and adjust by eye.
- **Alpha (unknown).** 255 in 60% of vertices. It is not sun visibility: it
  does not follow facing (correlation with the light direction about 0), and
  downward faces have as much alpha 255 as upward ones. It is constant within
  345 of 600 sampled objects, equals the mesh's own 0x14 alpha in 57% of
  vertices (correlation 0.35), and is identical across two instances of the
  same visual in 98 of 200 pairs. Keep it as a separate attribute.

In Blender, store the array as a per-instance colour attribute.
Because it belongs to the object and not the mesh, a mesh shared by linked
duplicates cannot carry it: make a copy of the mesh, or keep the colours out of
the shading.

**Importing a level.**

1. Pick a type 54 level. For each type 4 world among its dependencies, make a
   Blender collection, named by the type 95 group if there is one.
2. Read the world's type 7 list, skip keys that resolve to nothing, and read
   each type 13 object, resolving groups (§2.3).
3. For each object with a visual, import the visual once (§3.3) and place a
   linked duplicate with the matrix above. Add collision from the type 81 → 80
   hull with the same matrix if wanted.
4. Type 13 objects in the manifest that no world list reaches (219 of 2,213 in
   level `0162924F`) can go in a separate collection.

In level `0162924F` this reaches 1,994 of the manifest's 2,213 objects. A
top-down point render of that level with the matrix rule above gives a
coherent plan (streets, building blocks, a curved road). It does not by itself
prove the rotation direction, because most rotations are about Z; the
perpendicularity test above does.

**Which level is which (codes confirmed, names matched by order).** The strings
in a level's sound events (type 52), sound data (61), sound areas (64), scripts
(122) and action sets (19) begin with or contain a mission code: `C` and three
letters, `MA` and two digits, or `MH` and two digits. Collecting them for all 220
manifests splits the keys into consecutive blocks:

| Level keys | Levels | Codes | Mission or map |
| --- | --- | --- | --- |
| `016291F0`–`01629201` | 17 | none | Front end; 13 load the menu packages (type 112) |
| `01629202`–`01629203` | 2 | `CSTA` | Opening, probably Able Yeoman (Bolivia) |
| `01629204`–`01629211` | 11 | `CBOL` | Nimble Guardian (Bolivia) |
| `01629212`–`01629223` | 13 | `CZAM` | Subtle Arrow (Zambia) |
| `01629224`–`01629235` | 12 | `CNIG` | Noble Tempest (Nigeria) |
| `01629236`–`01629243` | 10 | `CPES` | Tiger Dust (Peshawar) |
| `01629244`–`01629251` | 11 | `CARS`, `CARC` | Silent Talon (Barents Sea) |
| `01629252`–`01629265` | 15 | `CARP` | Firefly Rain (Russia: Airfield) |
| `01629266`–`01629278` | 13 | `CDAG` | Ember Hunt (Dagestan) |
| `01629279`–`0162928A` | 12 | `CNSE` | Deep Fire (Norwegian Sea) |
| `0162928B`–`016292A5` | 19 | `CRUS`, `CBAK` | Valiant Hammer (Russia: Caucasus) |
| `016292A6`–`016292B4` | 10 | `CSIB` | Gallant Thief (Russia: Siberia) |
| `016292B5`–`016292CF` | 16 | `CMSC` | Invisible Bear (Russia: Moscow) |
| `016292D0`–`016292DE` | 12 | `CEND` | Shattered Mountain (Russia: Dacha) |
| `016292DF`–`01629306` | 40 | `MA01`–`MA10`, four levels each | Pipeline, Market, Overpass, Harbor, Cargo, Rig, Sand Storm, Underground, Mill, Alpha |
| `01629307`–`0162930D` | 7 | `MH01`, `MH02`, `MH05`–`MH09` | Guerrilla maps |

- **Codes.** Read from the data, except `MA09`: its four levels
  (`016292FF`–`01629302`) contain no code, and its number comes from the
  sequence. Some levels also contain a few strings of another mission
  (`016292A6` has `CDAG`, `CNSE` and `CNIG` as well as `CSIB`).
- **Mission names.** `Language/Oasis_English.inf` lists place, name and result
  for each mission (string IDs 96457–96495). After Able Yeoman it has 12
  missions, in the same order as the 12 codes from `CBOL` to `CEND`, and the
  codes that abbreviate a place agree.
- **Map names.** The same file lists the ten map names together (IDs
  106726–106735). Five are confirmed by the title updates' folder names
  (`MA02-Marketplace`, `MA04-Docks`, `MA05-CargoShip`, `MA06-OilRig`,
  `MA07-SandStorm`): the objects `tu2.big` files under those folders are in the
  levels this table gives for `MA02` and `MA04` to `MA07`.

### 3.8 Other types (mostly not needed)

| Type | Files + groups | Notes |
| --- | --- | --- |
| 1 | 1 + 0 | Root settings, `02000000` (confirmed for names and keys). Names the global files: `InitialMapKey` `A210095E`, `GameMaterialListKey` `DD008657`, `SoundIniKey` `B7101620`, `AIConstFileKey` `1F10C807`, `DefaultDynamicBankListKey` `BD10946B`, `VisualShaderFileKey` `2901E65E`, `AIParamListFileKey` `8E000C31`. |
| 82, 83 | 1 + 0, 112 + 0 | Physics materials (probable). `DD008657` names and describes the properties (friction, `VisionPermeable`, `SoundID`, `BulletImpactMarkGroup` …) and depends on the 112 type 83 entries, each a list of property hashes and values. |
| 112, 113 | 5 + 98, 1 + 4 | "Fire" menu and HUD packages, and their fonts (probable). A package names its images by editor file (`ExtractedFireFiles\…png`) and depends on type 32, 113 and 112 entries. Type 113 is a font such as `Tango Charlie HUD XBOX Regular`. An earlier version guessed terrain. |
| 40, 118, 119, 120 | 3,422 + 1,660, 46 + 654, 11 + 146, 3 + 13 | Effects (probable; "Dust Fx" in §2.4). Every 120 lists 119s, every 119 lists 118s and every 118 has one type 30 material; 4,825 of 5,082 type 40 entries have a material. |
| 79 | 4,976 + 2,633 | Zone ("Zone" in §2.4). 830 of them list type 13 objects. |
| 52, 61, 62, 64 | 787 + 346, 235 + 64, 1 + 0, 58 + 12 | Sound: events (`Play_…`, `Stop_…`), per-world data that lists them, global settings (`B7101620`), and named sound areas. |
| 9, 14 | 153 + 46, 2,219 + 104 | 9 lists 14s; every 14 depends on type 13 objects and has strings such as `Start_Truck` and `BeforeCurve`. Probably paths. |
| 41 | 55 + 8 | 1,573,028 bytes each. A regular grid of packed values; probably terrain or height data. (Earlier: "393 KB", which is the number of 4-byte words.) |
| 20 | 80 + 34 | Typically 150 KB, up to 1.8 MB, padded with `ffffffff`. Possibly visibility or lightmap data. |
| 128 | 71 + 42 | 12,553 bytes each: byte triples that rise steadily. Perhaps colour-grading tables. |
| 145 | 42 + 18 | Up to 1.9 MB each. Refers to itself by key. Navigation/AI data. |
| 140 | 77 + 17 | Records of float vectors, such as spherical-harmonic or light-probe coefficients. |
| 38 | 224 | Shader graph; fully decoded (§3.2). |
| 6, 61, 135 | 500, —, 495 | Per-world `CHNK` and settings data (§3.7). |

### 3.9 Names and reverse links (probable)

Nothing names a visual directly, but editor strings name the things that use
it. All of these were read with [`yeti/links.py`](https://github.com/Tzeentchnet/GRFS-Blender/blob/main/grfs_importer/yeti/links.py).

- **Collision names.** A type 13 object that has both a type 25 visual and a
  type 81 collision gives the visual the name of its first type 86 hull
  (81 → 80 → 86, name at payload offset 8): `c_PRO-GLO-DeskC_CN` for
  `53200238`. Dropping `c_` and the `_RT`/`_CN` suffix leaves the artist's
  mesh name. This names 9,689 of the 13,324 visuals, and no visual gets two
  different names.
- **Action sets (type 19).** The name is the NUL-terminated string 10 bytes
  after the `CHNKacte` chunk tag (`acte`, u32 8, u32 1, `FF FF`, name).
  `B830149B` is `Kozak` and lists object `B830243C`, whose visual is the
  character `A503C11F`.
- **Loaders (type 87).** Lists of type 13 objects. The names belong to named
  group records inside the loader (§3.10) and are NUL-terminated; many start
  with an editor prefix `o` or `v` (`oLoader-for-All-Ghosts`,
  `vRU_Soundbank`). `61026C31` lists `A5035999`, whose visual is the Ghost
  `A503599A`. A group name describes the group, not each object in the
  loader, so it is a weak label for a visual.
- **Rigs (type 134).** The rig's name is the string after
  `EditorSectionStartHere`: `36300002` `Ghostlead`, `3130D587` `NewBigDog`,
  `29310267` `vh-BTR90-GRFS`, `F3133331` `Merc-Nigeria-Rifle` (all ten
  rigs have one).

Type 13 objects themselves hold only editor field names (`Voice - Character
Type`, `Has Dynamic Cover` …), not per-object names.

**A character's clips.** The type 13 objects that place a character can
depend on a type 111 animation set (412 of the 84,903 objects with a visual).
Following 111 → 111 … → 48 bank → 50 clip (and 48 → 49 → 50) gives the clips
the game loads for that character. The Ghost `A503599A` reaches 2,210 clips
this way, through objects such as `A5035999` → `B212D429`. Characters without
a 111 can still have clips through the type 19 action sets that list their
objects (`A503C11F` → `Kozak` → one clip). Of the 748 skinned visuals, 437
reach at least one clip.

### 3.10 Banks, data tables and weapons (probable)

Game data tables do not name objects by key. They name them by a **bank ID**
and an **element ID**, which the type 87 loaders resolve to type 13 objects.
Weapons and their Gunsmith parts are found this way. The layouts below parse
every loader and most tables. How attachments are mounted is not settled; the
type 125 hooks below are the best lead.

**Bank list (type 88).** One entry, `BD10946B`. Its 71 dependencies are all
71 type 87 loaders; the payload is one byte, 71. The order of
this list is **not** the bank ID: read the ID from each loader.

**Bank names.** The configuration file `1F10C807` (type 121) holds
`BanksIndex\<name>` strings, each NUL-terminated and followed by a `u32`
bank ID. Examples: `Weapons` 43, `WeaponsCommon` 69, `Gunsmith` 71,
`Vehicles` 41, `CharacterHeads` 56, `FXsBank` 40. There are 27 names, but
not 27 IDs: `Camera`, `CHAR_campaign_NPC` and `CHAR_campaign_PLAYER` all give
42. Bank 70 (weapon inner parts) has no name there.

**Loader (type 87).** All 71 parse as:

```
u8  bank ID                       // unique per loader
u8  record count
record[count]:
  u16 element ID
  if element ID >> 8 == 0xFE:     // a named group, not an object
    char name[]                   // NUL-terminated
  u16 link count
  { u8 bank ID, u8 element ID }[link count]
```

Each record that is not a named group takes the next dependency key in order.
That key is the type 13 object of (bank ID, element ID). In every loader the
number of such records equals the number of dependencies. The links name the
other elements the game loads with this one; a named group's links are its
members. Element IDs go above 255 (up to 1,124 in `BD109466`), but a link
stores the element in one byte. How a link reaches a larger ID is not known.

Example: `BD109460` is bank 43 (`Weapons`). It has 152 records: 142 objects
and 10 named groups (`Loader_all_W-AR`, `Loader_all_W-SNP`,
`Loader_all_underBarrel` …). `A720612B` is bank 69 (`WeaponsCommon`), with
61 objects and no groups.

**Data table (type 129).** 67 entries. Each is one table of records (one per
row), headed by its column list:

```
u32 row size in memory
u32 table size in memory          // = rows × row size
u32 column count
column[count]:
  char name[]                     // NUL-terminated, e.g. 'UniqueID', 'BankID'
  u8   type
  u32  offset in the in-memory row
row[]                             // packed in column order, NOT at the offsets above
```

Column types and their size in a stored row:

| Type | Size | Meaning |
| --- | --- | --- |
| 0 | 4 | `u32` (IDs, counts, bank and element IDs) |
| 1 | 4 | `f32` |
| 2 | 1 | boolean |
| 4 | 12 | three `f32` (offsets, centres of mass) |
| 5 | 4 | `u32` enum value |
| 7 | 0 | curve: not stored in the row. Each row takes the next dependency key (a type 16 entry), in column order. |
| 15 | 4 | not decoded |
| 6, 9, 14, 16, 100 | ? | not decoded |

All 46 tables that use only types 0, 1, 2, 4, 5, 7 and 15 parse cleanly:
the rows fill the body exactly, and the second header word
equals rows × the first. Six more with other types happen to parse if those
are taken as 4 bytes; that is not confirmed. Of the 15 that do not parse,
13 have a type 100 column.
Some column names appear twice with different offsets (`Piercing Level` in
the weapon table); they are still stored, in order.

**Tables used by the Gunsmith** (keys, row counts and the columns that matter):

| Key | Rows | Contents |
| --- | --- | --- |
| `A2100471` | 71 | Weapons. `BankID`, `ElementID` (the weapon's object), `WeaponType`, `InnerPartsBankID`/`ElementID`, `NutsAndBolts BankID`/`ElementID`/`Offset`, `Default…` attachment per slot (`Optics`, `UnderBarrel`, `SideRail`, `Muzzle`, `Magazine`, `Stock`, `Barrel`, `GasSystem`, `TriggerGroup`, also per character and for AI), 6 curves (426 dependencies). Rows are 644 bytes. |
| `29310994` | 100 | Attachment specs: `AttachmentType` (enum), `WeaponID` (−1 for 51 generic rows), name and description text IDs, stat factors. No bank or element ID. |
| `2E02E66D` | 45 | Per `Weapon ID`, one boolean per attachment kind (`GrenadeLauncher`, `Silencer`, `RedDot`, `BaseClip` …). Probably the attachments that AI weapons carry. |
| `DC202C9B` | 116 | Weapon configurations: `Weapon ID` and one value per slot (`Stock`, `Barrel`, `Muzzle`, `Sight`, `Magazine` …). Values not interpreted yet. |
| `A72061AE` | 25 | `WeaponID`, `Attachment1Type`, `Attachment2Type`: probably attachment exclusions. |
| `3E20BF1F` | ? | `Exclusion Material Key` (21 dependencies, type 6 column, does not parse): paint exclusions. |

The type 131 entry `8E000C31` names the record structures, among them
`st_WeaponAttachmentSpec` and `st_AttachmentExclusions`.

**From a weapon to its parts (confirmed for the links).** All 71 weapon rows
use bank 43, and every one resolves through `BD109460` to an object with a
skinned visual. 60 of the 71 weapon visuals have the same 11-bone rig:
`gunroot`, `h_RightHand`, `h_BrassEjectFx`, `h_LeftHand`, `h_MuzzleFlashFx`,
`h_Clip`, `h_Reload`, `h_Ejection`, `h_RightHandSYM`, `h_LeftHandSYM`,
`h_WeaponStow`, in that order. The others add bones for belts (`h_Chain01`…,
`h_CoverBoard`), reloads (`h_Reload2`, `h_ReloadPull`) or a hammer, and one
lacks `h_WeaponStow`. No weapon rig has a bone for a sight, rail or
underbarrel mount. Skinned parts in bank 69 use the 11-bone rig. Example,
weapon row 43 (`WeaponType` 2):

```
row 43: BankID 43, ElementID 110 ─► object 6101C5D6 ─► visual 6101C5D7 (the rifle)
  links: 43:235  visual 3F2002EA   weapon row 69 (WeaponType 14), linked by 9 weapons
         43:236  visual 3F20078B   weapon row 68 (WeaponType 8), linked by 9 weapons
         43:238  visual 3F2007D7   weapon row 71 (WeaponType 15), linked by 4 weapons
         69:104  visual 3E20BEAC   (only weapon 43 links it)
         70:110  visual A7205A8D   (= InnerPartsBankID/ElementID of the row)
```

The bank 43 links are weapons in their own right: weapon rows 68–72 use
elements 235–239, and other weapons link them (43:237 by 5, 43:239 by 1).
They are probably the underbarrel weapons a rifle can carry; which is which
is not confirmed. Following every weapon row's links (and its inner-parts and
nuts-and-bolts elements) reaches 146 visuals: the 71 weapons, 58 in bank 70
and 17 in bank 69.

Bank 69 (`WeaponsCommon`) holds the shared attachments. By their meshes:
elements 1–13 are small static pieces that sight records link to (record 76
links 69:10); 74–101 are sight-sized static meshes (2–16 cm); 102–116 are
weapon-length parts, some skinned to the weapon rig, each linked by exactly
one of 15 weapon records; 251–254 are a gripod and three bipods with their
own small rigs (`gripodroot` and `bipodroot`, with `h_LeftHinge`, `h_LeftFoot`
and the matching right-side bones).

**Placement (partly known).** Skinned parts are modelled in the weapon's own
space. The bounding box of `3E20BEAC` (Y 0.29 to 0.87, Z −0.07 to −0.01) lies
under the barrel of `6101C5D7` (Y 0.04 to 1.08), and the inner parts
`A7205A8D` fit inside it. Placing them at the weapon's origin and binding them
to its rig should assemble that part of the gun; this has not been tried in
Blender. Static sights and bipods, and the linked bank 43 weapons, are
modelled about their own origin (sight `3E20302C`: Y −0.05 to 0). Their mount
positions are probably the weapon's type 125 hooks (below). The type 13 matrices of loader objects are editor positions,
not mount offsets (`6101C5D6` sits at Z 0.935, `A7205A8C` at X −0.428).

**Hooks (type 125, layout confirmed).** 354 entries (155 files, 199 groups).
Objects with flag 0x4000000 depend on one, including all 71 weapon objects. The
payload is an array of 194-byte records (354 of 354 sizes are multiples of
194; 4,289 records):

```
0x00  u8         hook ID
0x01  f32        matrix[16]        // row-major, translation in row 3
0x41  u8         parent bone       // index in the visual's type 35 skin; 0xFF = model space
0x42  char[128]  name              // NUL-terminated, then 0xCD
```

- **Evidence.** All 4,289 matrices are rigid transforms. For hooks whose name
  implies a bone of the weapon rig, the parent index is that bone in 402 of 405
  cases.
- **IDs depend on the kind of object.** On weapons: 1 `HookRightHand`, 2
  `HookLeftHand`, 3 `HookLight`, 4 `HookLaser`, 5 `GrenadeLauncherLeftHand`,
  6 and 7 the `SYM` hands, 10 `HookClip`, 11 `HookReload`, 12 `HookEjection`,
  13 to 16 the left hand on `VFG` and `AFG` foregrips, 17 to 19 `HookChain01` to
  `03`, 20 `HookCoverBoard`, 25 `HookBipodLeftHand`, 30 `HookClipDualMag`, 35
  `HookGrenadeLauncherLeftHandSYM`, 50 `Hook_VisualCenter`, 90 `Hook_ARMiddle`, 91
  `Hook_ARFront`, 100 + n `Hook Group n Start`, 200 + n `Hook Group n End`
  (n = 1–6 and 8–13). On vehicles the same numbers are seats and walk-to points
  (`DriverSit0`, `NPCSit01`, `GoTo01`), on others effect points (`SmokeHook`).
- **Example.** `6101C5D6` (weapon row 43) depends on `A7205A92`. `HookLaser` is
  at (0.042, 0.716, −0.036); group 1 runs from (0, 0.287, 0.011) to
  (0, 0.287, 0.058).
- **Not tested.** The groups are probably the attachment slots, each with the
  range a part can slide along. No part has been placed with them yet.

**Open questions.**

- How the `Default…` enum values (for weapon row 43: optics 21, underbarrel
  58, side rail 57, muzzle 15, magazine 33, stock 11, barrel 43) and
  `AttachmentType` map to elements in banks 43 and 69.
- Which hook group (type 125) is which attachment slot, and whether placing a
  static sight or bipod at a group's start or end is right.
- Whether `WeaponID` in `29310994` and `2E02E66D` is the weapon row's
  `UniqueID`.
- Which slot weapon-specific parts such as `3E20BEAC` fill.

## 4. Suggested import order

The add-on implements steps 1 to 7. This
includes every texture format, all clip versions, cameras, root motion (as an
empty or taken off for in-place clips), clip banks, multi-part visuals and
collision faces. Its gaps are listed in [ROADMAP.md](https://github.com/Tzeentchnet/GRFS-Blender/blob/main/docs/ROADMAP.md):
- the meaning of a few MainOutput slots (1, 12, 14, 16, 22) and of
  CustomCode HLSL, which is passed through rather than run (§3.2);
- the type 28 brightness scale;
- the collision surface table;
- clip events (type 51);
- title update and DLC archives (§2.4), which it does not open;
- weapon attachment points (type 125, §3.10).

1. **Index browser.** Open the four parts, list file and group entries by
   type, and follow dependency keys, reading group entries through the list
   at key `0x1000` (§2.3). `big.py` does all three.
2. **Textures.** Read type 32, inflate the type 126 chunks, join the mips,
   byte-swap format 39, decode format 40 (CTX1) to RGBA, and write DDS. Load
   the DDS in Blender as an image.
3. **Static meshes.** Start from a type 25 visual. Read its type 27, then the
   type 115 buffers. Decode positions with the sphere at 0x37 **and the w
   component** (§3.3), UVs as s16 / 1024 with V flipped, and normals as
   10:10:10. Split the buffers by submesh and give each submesh the material of
   its type 27 batch (the byte after its draw records, else `x`; §3.3). Read
   the visual's payload to tell pieces from levels of detail. Read the 0x14
   colour as RGBA.
   Type 28 colours belong to placed objects, not meshes (§3.7).
4. **Materials.** Read type 30's texture stages, its material inputs and
   its type 38 graph, and rebuild the graph from MainOutput as Blender
   nodes (§3.2).
5. **Skinned meshes.** Build the armature from the visual's type 35 skin. Map
   each vertex's bone slots through its type 27 batch palette to skin bones,
   and write the weights (÷ 255) into vertex groups.
6. **Animation.** Decode type 50 clips (all versions, §3.6) into actions, and
   kind 9 records into cameras and objects. Match records to
   bones by `crc32(name)` and convert the absolute local keys to pose space.
   Use type 134 only for a reference human rig.
7. **Levels.** Pick a type 54 level, make a collection per type 4 world, and
   place each type 13 object's visual as a linked duplicate with its matrix
   (§3.7). Add the type 28 colours per instance.

Update this file as each "probable" item is confirmed, and record the sample
key you checked it against.

## 5. Corrections to earlier notes

The add-on's first format notes (`FORMATS.md`) and the first draft of this file
disagreed in places. The data settles them as follows:

- The second word of a file header is the dependency count (FORMATS.md was
  right; "flags" was wrong).
- The group list is at key `0x1000`, not key 0, and its values start at byte
  5, not 4. (`big.py` used to look it up at key 0; it now reads groups
  correctly.) The values are data offsets ÷ 8, not keys: group
  entries are assets stored several times, not missing data or loading
  bundles.
- In type 126, the two bytes after the total are the first mip and the mip
  count of that chunk, not "missing top mips" or "chunk index". Chunks whose
  `u16` after the format is 0 are stored raw (§3.2); that is the "other header
  variant" behind the zlib failures.
- Format 5 is uncompressed 32-bit colour, not DXT5; format 12 is the DXT5-style
  format; format 39 is DXN with swapped words; textures are not tiled.
- Mesh positions scale by the bounding sphere in type 115, not the type 27 box,
  **and by each vertex's w** (`xyz × w / 32767²`). Without w, normals match
  face normals at only 0.45, and the type 27 box (which is the true bounding
  box) appears not to match.
- The normal encoding (10:10:10) was right all along; the weak match came
  from the position formula. 0x1C is the tangent, not bone indices.
- UV scale is 1/1024. Texture format 40 is CTX1, not noise.
- Types 80 and 86 are collision, not sound.
- The skeleton is type 134; type 35 is per-mesh skin data.
- In type 134, the root record is bone 0 (`Hips`) and record *j* is name
  *j + 1*. The first u32 of a record is not the name index. With the right
  names, the bone hash **is** the CRC-32 of the name, and type 35 skins do
  carry the same hashes.
- Skinned vertices index a per-batch palette in type 27, not the skin's bone
  list directly. This holds for rigid props as well as characters.
- Type 25 materials are one per type 27 batch, chosen by the batch's material
  byte (below), not one per submesh.
- Type 54 is a level manifest (its dependency list plus a size table), not a
  sector holding transforms. Transforms are the world-space matrices in type
  13 at payload offset 0x0F.
- Type 28 colours belong to one placed object (type 13), not to a mesh.
- There are ten type 134 rigs, not two: eight more exist only as group
  entries (§3.5).
- The word before a clip's own key at the end of a type 50 clip is not always
  0 (§3.6).
- Type 50 tracks with formats 1, 2, 7 and 8 carry their own key times before
  the values, and `size` counts only the values. Channels 0x00–0x0A are
  translations and rotations, not unknown cinematic data. Channels 0x07–0x0A
  are quaternions with one component dropped (§3.6).
- Texture format 10 is DXT3. Type 255 holds the normal maps, and the type 38
  shader graph labels each texture's role (§3.2).
- A shader-graph texture node's index is a texture stage (material
  dependency 1 + stage, type 255 entries and nulls counted), not a position
  in the type 32 list; the two agree only when the type 255 entries come
  last (§3.2).
- Type 25 visuals can have several geometry parts, not one (§3.3). Some of
  those parts are lower levels of detail, as the visual's payload says; an
  earlier version of this note said none were.
- A type 27 batch with draw records takes its material from the byte after
  the records, not from `x` (which is then always 1).
- Banks (type 48) do not only list clips: some list type 49 entries that
  list the clips, or type 144 vehicle layers. Levels list banks directly
  (§3.6).
- A record's `size` includes the `n_deps` word (§2.3), so payloads are 4 bytes
  shorter than earlier versions said. This removes the unexplained last bytes
  of types 7, 25, 27, 28, 30, 35, 51, 54, 80, 87, 126 (raw chunks) and 129, the
  "small u32" that was the whole payload of type 255, and the differences
  between group copies. The trailer of type 115 is 12 bytes, not 16.
- The shader-graph counts were about 2.4 times too high. The 4 extra bytes made
  copies of one group look different, so 642 graphs were counted as 1,511
  (§3.2).
- Format 12 textures do use their alpha channel (§3.2).
- The first word of the index is `u16 n_types, u16 folder slots`, not a u32
  (§2.4).
- Types 112 and 113 are menu packages and fonts, not terrain (§3.8).
- Levels can be matched to missions and maps by the codes in their sound and
  script names (§3.7). An earlier version said the archive gives no clue.
