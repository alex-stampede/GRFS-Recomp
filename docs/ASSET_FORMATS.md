# Asset formats (for Blender import)

This note says where Ghost Recon Future Soldier (Xbox 360) keeps its models,
textures and animations, and what is known about each format. It is written
for anyone building a Blender importer for the data the launcher extracts.

The repository does not contain game data or the generated PowerPC code. The
details below come from reading a locally extracted copy of the game (build
string `PDC-BLD-037-GR-GRFS1`) with the reader in
`BruteForce-Blender/grfs_importer/yeti/big.py`. Do not commit extracted assets,
dumps or hashes of game files (see [ARCHITECTURE.md](ARCHITECTURE.md)).

Confidence labels used below:

- **Confirmed**: checked against the bytes and the links between entries, and
  for textures and meshes by decoding samples to images or wireframes.
- **Probable**: the structure and links fit, but no importer has used it yet.
- **Unknown**: only located, not decoded.

Sample keys are given so that each claim can be checked again. Where this file
disagrees with `BruteForce-Blender/docs/FORMATS.md`, this file is the newer
reading (see §5).

## 1. Where the files are

After installation, the launcher's `Game/` folder
(`~/Library/Application Support/GRFS Recompiled/Game/`) holds:

| Path | Contents | Relevant to Blender |
| --- | --- | --- |
| `Yeti.big`, `Yeti.big1`–`Yeti.big3` | All world, model, texture, material and animation data (≈4.7 GB compressed, ≈7.1 GB unpacked) | **Yes, this is where everything is** |
| `newYetiShadersX360.sdf` / `.sat`, `newshaderlist.txt`, `ShaderAliases.ini` | Compiled Xenos shaders and their names | Only for working out material slots |
| `Sound_Bin_Xenon/*.sndbig` | Audio banks | No |
| `Video/*.bik`, `*.ysrt` | Bink movies and subtitles | No |
| `Language/oasis_*.inf` | Localized text | No |
| `COMMON/startup*.tga` | Loading-screen images (plain TGA) | Already readable |
| `Default.xex`, `AICLASS_X360_F.xex` | Game code | No |

The archive does not store file names. Each entry has a 32-bit key and a type
byte. The only readable names in the model data are collision object names
(type 86) and bone names (type 134 skeletons and type 35 skins). Levels have
no names, apart from world-group names such as `Bta01_Worlds` in 12 of them
(type 95, §3.7).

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
0x04  u16 version 0x0401, u16 part number (0..3)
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
u32 n_types (135), u32 n_entries (387,730), ...   // 0x80-byte header, includes 'PDC-BLD-…' and '/Data/'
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
...                   // type-specific data, up to size bytes from the start of deps
```

`size` counts the dependency keys too. The second word is the number of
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
every copy of a group has the same header, and the copies' bytes are equal
except that some differ in their last 1 to 4 bytes. Read the first copy.

Group entries are not rare and cannot be skipped. For example, 3,775 type 25
visuals, 4,329 type 27 geometry headers, 3,501 type 30 materials and 15,500
type 13 level objects exist only as groups; reading them as missing loses a
large part of every level. An earlier reading of this list started at byte 4
instead of 5, so its values matched nothing and groups were taken to have no
data.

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
          │                                └► 38 shader binding
          └► 35 skin (the mesh's own bone list and bind matrices; otherwise 0xFFFFFFFF)

117 skeleton set ─► 134 skeleton (shared human rigs: bone names, hierarchy, rest pose)
48 animation bank ─► 50 clip ─► 51 events ('.aev')
19 action set ─► 50 clips, 13 objects
86 collision object ◄─ 80 hull ◄─ 81
```

Bones are not linked by key. Skins (type 35), skeletons (type 134) and clips
(type 50) all identify a bone by the **CRC-32 of its name** (§3.5).

### 3.2 Textures: type 32 → type 126 (confirmed)

| Type | Count | Role |
| --- | --- | --- |
| 32 | 15,008 | Texture descriptor, 35–59 bytes |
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
| 12 | 1,372 | DXT5 / BC3 layout (8-byte alpha block, then colour block) | Confirmed for colour; alpha seen only as opaque | `743115A7` |
| 39 | 221 | DXN / BC5 (ATI2) two-channel normal map, **16-bit words byte-swapped** | Confirmed | `A9269414` |
| 40 | 56 | CTX1 two-channel normal map, 0.5 byte/pixel, **not swapped** | Confirmed (clean normal maps; see below) | `0031746E`, `9F2AF66F` |
| 4 | 2 | 4 bytes/pixel | Probable 32-bit colour | `6811EAA3` |
| 15 | 2 | 1 byte/pixel, uncompressed | Probable L8 or A8 | `F420332D` |
| 10 | 1 | — | Unknown | `3502366F` |

Notes:

- Format 5 is not DXT5, as an earlier draft said. A 128 × 128 texture with 8
  mips is exactly 87,380 bytes, which is 4 bytes/pixel.
- For formats 39 and 40 the header's total is the size the chain would have at
  4 bytes/pixel. The actual mip data is 1 and 0.5 byte/pixel.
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
data, and use the matching DXGI format (BC1, BC3, BC5, B8G8R8A8). Blender reads
DDS directly. For format 40, decode to RGBA8 with z rebuilt as above (exact),
or transcode each block to BC5. A BC5 transcode is approximate: each channel
becomes one BC4 block with the same endpoints, but CTX1's 1/3 and 2/3 points
fall between BC4's sevenths.

**Materials (type 30, probable).** 3,484 entries. Their dependencies are type
32 textures and a type 38 shader binding (which contains `eSID_MainOutput`).
Use them to work out which textures make up a material. The slot of each
texture (diffuse, normal from format 39, baked lighting) has not been mapped.
Format 8 greyscale textures that look like baked room lighting are common.

### 3.3 Render meshes: type 25 → 27 → 115

| Type | Count | Role |
| --- | --- | --- |
| 25 | 9,549 | Visual: ties one geometry to its materials and optional skin |
| 27 | 9,602 | Geometry header: draw batches, bone palettes, bounding box |
| 115 | 12,214 | Vertex and index buffers |
| 28 | 61,559 | Per-instance vertex colours for one placed object (`u16 count`, then 4-byte colours). Referenced from type 13, not from 25 (§3.7). |

**Visual (type 25, confirmed).** Dependencies in order: the type 27 geometry,
then the type 30 materials, then the type 35 skin data or `0xFFFFFFFF`. The
materials are **per batch, not per submesh**. Each type 27 batch picks its
material with its `x` byte: `material = materials[x]`. Consecutive batches with
the same `x` share a material; this happens on 88 meshes, often skinned ones
whose material is split over several palettes (`7822CDC2`: x = 0, 0, 1, 1, 2
with 3 materials). In about 113 meshes every `x` is 1; there the materials are
one per batch, in batch order (`EF702EC6`). With those two rules the material
count fits in 9,440 of the 9,445 visuals whose geometry parses. The submesh
count only matches when each batch holds one submesh, which is why an earlier
sample matched in only 440 of 592 cases. Many material slots resolve to group
entries; read those through the group list (§2.3). In 99 visuals the
materials are followed by a further type 27 key and more materials; these have not been looked at.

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
  u8  x                                    // material index into the type 25 visual
  if flags & 0x80:
    u8  n
    n × { u16 first index, u16 triangle count, u16 first submesh, u16 submesh count }
    u8  unknown (0..7)
  u8  palette count
  u8  palette[palette count]               // type 35 bone index for each vertex bone slot
u8   0x20
u16  total vertices, u16 total indices, u16 0
f32  min x, y, z, max x, y, z              // bounding box of the decoded positions
u8   0xFF (0 in 27 entries)
u8   unknown[4]                            // see below
```

What is known about the header fields (all 9,596 parsed entries):

- **Flags (confirmed for bit 0).** Bit 0 is set exactly when the type 115
  buffer uses the skinned layout (9,596 of 9,596). Values: 4 static (9,279),
  7 skinned (247), 15 skinned (65), 12 static (4), 6 static (1). Bits 0x2 and
  0x8 do not follow draw records, palette size or vertex count. They are
  unknown.
- **`x` (confirmed).** The batch's material index; see "Visual" above. It
  starts at 0 and never decreases from one batch to the next (3,475 of the 3,478
  meshes with more than one value). It is not a LOD level: the groups have
  different bounding boxes and their triangle counts do not fall as `x`
  rises.
- **`id` (unknown).** Not a key in the index. Almost unique: 9,378 values in
  9,596 entries, and entries that share one are not always the same size. It is
  not the CRC-32 of any type 86 collision name (no more matches than chance), so
  it is probably a hash of a source name that is not stored in the archive.
- **`a`, `b` and the byte after the flags (unknown).** `a` is 16 (8,780 static,
  263 skinned), 0 (514), 18 or 80 (skinned only). `b` is 15 in nearly all
  entries with `a = 16`, otherwise 13–23. Neither follows mesh size, UV range or
  index count.
- **The last 4 bytes (unknown).** All zero in 7,767 entries. Otherwise usually
  one byte is set (0x44, 0x64, 0x8B, 0x46, 0x95, …), and its position rises with
  the batch count but not strictly. `A9269545` has `44 00 00 00`.

This parse reaches the `0x20` trailer in 9,596 of 9,602 entries. The other six
are 4 with a missing buffer, `15301F1C` and `AD048116`. The batch fields are 16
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
      16-byte trailer
```

- **Buffer position (confirmed).** The rule above holds for 12,207 of 12,214
  entries; the size is then exactly `VB + 32 × vertices + 2 × indices + 16`.
  The 7 exceptions (e.g. `AE101FBC`) have extra data and need a closer look.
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
`v_blender = 1 - v` as usual for Xbox 360 data. This has not been checked
against a rendered texture yet.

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
| 80 | 11,054 | Hull. Dependency 0 is the type 86 key. Then `u16 vertex_count`, little-endian float3 positions, then face data (u16 indices; layout not decoded). |
| 81 | 7,051 | Refers to type 80 hulls. Role unknown. |

The `c_` names are the only object names in the geometry data. They are a
useful label for a nearby render mesh, but the link from collision to render
mesh has not been found.

### 3.5 Skeletons (type 134) and skins (type 35) (confirmed)

**Bone hash = CRC-32 of the name.** The hash that identifies a bone is the
standard CRC-32 (zlib `crc32`, no terminator) of its name:
`crc32("Hips") = 0xDED10611`, `crc32("Spine") = 0x530EC1CB`,
`crc32("Root") = 0xB6C65665`. Skins, skeletons and animation clips all use it,
and in all 2,528 skin bones whose name is also in type 134 the two hashes are
equal. So a clip track can be matched to any armature bone by
`crc32(bone.name)`.

**Skin (type 35).** 201 entries, the last dependency of skinned type 25
visuals. Each is a complete, self-contained skeleton for its mesh: the bone
list, the hierarchy, the rest pose and the bind matrices. All 201 parse with
this layout:

```
u8   0
u8   bone count (1-90)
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
4 bytes (00 00 00 00 or 00 00 00 46 seen)
```

Character skins have 85 to 90 bones and use the human names (`Hips`, `Spine`,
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
| 51 | 2,408 | Clip events. Payload starts with `'.aev'`. |
| 48 | 174 | Animation bank: its dependencies are lists of type 50 clips (up to 768). |
| 49 | 146 | Refers to type 50 clips; probably blend parameters. |
| 19 | 1,335 | Action sets: `CHNK` chunks (`SERI`, `seqn`, `tgrp`, `atmn`, `trko`) that refer to type 50 clips and type 13 objects. |

Use the banks (type 48) and action sets (type 19) to group clips by character.

**Clip layout, version 6 (confirmed for 2,832 of 3,533 version 6 clips).**
Headers, sizes and hashes are little-endian. **Track values are big-endian.**

```
0x00  u8  version (6; 4 in 221 clips, 5 in 12 — not decoded)
0x01  u8  record count
0x02  u16 frame count
0x04  u8, u8 (9/0x49/0x11/… and 5 in most clips; unknown), 6 bytes 0
0x0C  u32 (grows with the clip; unknown)
0x10  record[record count]:
        u32 bone hash (crc32 of the bone name; 0 for the kind 1 record)
        u8  kind     // 2 = bone (132,174), 1 = clip root, hash 0 (2,509), 9 = camera/object (235)
        u8  track count
        track[track count]:
          u16 data size
          u8  channel
          u8  format
          data (size bytes; padded to 4 with 0xCD, padding included in size)
u32  0
u32  the clip's own archive key
u16  key count
key times: key count × u8 frame numbers (u16 if frame count > 255)
```

The record whose hash is `DED10611` (`Hips`, the skeleton root) carries the
character's position and orientation. Its translation holds the hip height
(≈ 0.87–1.0).

**Channels and formats.** One table of key times serves every keyed track in
the clip. In all 2,052 clips that have keyed tracks, every keyed track has
exactly `key count` keys. The first key time is 0, and the last is
`frame count - 1` in 1,957 of them.

| Channel | Format | Data | Count | Status |
| --- | --- | --- | --- | --- |
| 0x0D rotation | 0x0E | one packed quaternion (6 bytes + 2 pad): constant | 48,616 | Confirmed |
| 0x0D rotation | 0x0B | `key count` packed quaternions, 6 bytes each | 83,973 | Confirmed |
| 0x0F / 0x10 / 0x11 translation x / y / z | 0x0F | one BE `f32`: constant | 7,452–8,406 each | Confirmed: equals the type 134 rest translation (e.g. `Jaw` (0.0716, 0.0059, 0)) |
| 0x0F / 0x10 / 0x11 | 0x0C | `key count` BE `f32` | 410–1,364 each | Confirmed (smooth values, count matches) |
| 0x0E translation vector | 0x0D | `key count` × 3 BE `f32` (x, y, z) | 5,297 | Confirmed on the root (e.g. `5B11B52B`: (0.112, 0.158, 0.845) …) |
| 0x00–0x02, 0x04–0x06 | 0x00 | one BE `f32` per **frame** (no key table) | 1,010 (0x00–0x02) and 2,147 (0x04–0x06) each | Probable: two triples, probably translation and rotation (Euler?) of cinematic objects (`B320F270`, 401 frames) |
| 0x0C | 0x00 | one BE `f32` per frame, values 25–40 | 181 | Probable: camera field of view (kind 9 records, hash `3CB0EB33`) |
| 0x03, 0x07–0x0A | 0x0A | — | < 140 each | Unknown |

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
Tracks for bones missing from the armature (e.g. the 7,154 bone records whose hash
is not in type 134 belong to prop and vehicle rigs) are skipped, or matched
against the names in the relevant type 35 skin. The frame rate is not stored
in an obvious field. Assume 30 fps until checked.

Samples: `3A200384` (11 frames, all tracks constant), `5B11B527` (11 frames, 6
keys), `F2103DF9` (38 frames, 8 keys), `B320FB72` (821 frames, 260 keys, u16
key times).

**Not yet decoded:** clip versions 4 and 5. Version 5 seems to carry a key
table per track (`A22001CE`). Also undecoded: version 6 clips whose records use
format 7 or a different track header, such as camera clips `B83006EC`… with
`18 00 03 07 00 01 cd cd`. That makes 934 clips in all, versions 4 and 5 included. The record walker stops at the
first record it cannot read, so an importer can still use the bones before it.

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
u32 record_size[n]        // the dependency's size field + 4
u32 0
```

The records are stored mostly in the order of this list, which is where the
group copies used by the level are found (§2.3). Levels have 1 to 24 worlds
(median 15) and up to 5,078 objects (median 2,483). One has no objects. They
are not all different: the 220 manifests give 213 distinct dependency lists
but only 113 distinct sets of objects. Levels with the same objects probably
differ only in game mode or scripting. The keys say nothing about which mission
a level is; label levels by key and, where present, by their type 95 group
names.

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

The group names are the only level names in the archive. They make good
Blender collection names.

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
of each), then 4 bytes (all 678 lists). Some keys are in no index entry: in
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
  | 0x20000 | Has a type 40 (exact) |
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

**Per-instance colours (type 28).** `u16 count`, then `count` × 4 bytes,
then 4 bytes. 70,020 of the 70,026 colour arrays belong to a single object,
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
4. Type 13 objects in the manifest that no world list reaches (215 of 2,213 in
   level `0162924F`) can go in a separate collection.

In level `0162924F` this reaches 1,998 of the manifest's 2,213 objects. A
top-down point render of that level with the matrix rule above gives a
coherent plan (streets, building blocks, a curved road). It does not by itself
prove the rotation direction, because most rotations are about Z; the
perpendicularity test above does.

### 3.8 Other large types (unknown, likely not needed)

| Type | Count | Notes |
| --- | --- | --- |
| 41 | 55 | About 393 KB each. A regular grid of packed values; probably terrain or height data. |
| 20 | 80 | 200–360 KB each, padded with `ffffffff`. Possibly visibility or lightmap data. |
| 112, 113 | 5, 1 | Large, refer to textures; possibly terrain. |
| 145 | 42 | Up to 900 KB each. Refers to itself by key. Navigation/AI data. |
| 140 | 77 | Records of float vectors, such as spherical-harmonic or light-probe coefficients. |
| 38 | 224 | Shader binding (`eSID_MainOutput`). |
| 6, 61, 135 | 500, —, 495 | Per-world `CHNK` and settings data (§3.7). |

## 4. Suggested import order

1. **Index browser.** Open the four parts, list file and group entries by
   type, and follow dependency keys, reading group entries through the list
   at key `0x1000` (§2.3). `big.py` already does the first two, but its
   `group_members()` reads the wrong key and offset.
2. **Textures.** Read type 32, inflate the type 126 chunks, join the mips,
   byte-swap format 39, decode format 40 (CTX1) to RGBA, and write DDS. Load
   the DDS in Blender as an image.
3. **Static meshes.** Start from a type 25 visual. Read its type 27, then the
   type 115 buffers. Decode positions with the sphere at 0x37 **and the w
   component** (§3.3), UVs as s16 / 1024 with V flipped, and normals as
   10:10:10. Split the buffers by submesh and give each submesh the material of
   its type 27 batch (`materials[x]`, §3.3). Read the 0x14 colour as RGBA.
   Add type 28 colours once their link to a mesh is known.
4. **Materials.** Use type 30 to connect textures to Principled BSDF slots.
5. **Skinned meshes.** Build the armature from the visual's type 35 skin. Map
   each vertex's bone slots through its type 27 batch palette to skin bones,
   and write the weights (÷ 255) into vertex groups.
6. **Animation.** Decode version 6 type 50 clips into actions. Match records to
   bones by `crc32(name)` and convert the absolute local keys to pose space.
   Use type 134 only for a reference human rig.
7. **Levels.** Pick a type 54 level, make a collection per type 4 world, and
   place each type 13 object's visual as a linked duplicate with its matrix
   (§3.7). Add the type 28 colours per instance.

Update this file as each "probable" item is confirmed, and record the sample
key you checked it against.

## 5. Corrections to earlier notes

`BruteForce-Blender/docs/FORMATS.md` and the first draft of this file
disagreed in places. The data settles them as follows:

- The second word of a file header is the dependency count (FORMATS.md was
  right; "flags" was wrong).
- The group list is at key `0x1000`, not key 0, and its values start at byte
  5, not 4. `YetiBig.group_members()` in `big.py` looks it up at key 0 and so
  returns empty lists. The values are data offsets ÷ 8, not keys: group
  entries are assets stored several times, not missing data or loading
  bundles.
- In type 126, the two bytes after the total are the first mip and the mip
  count of that chunk, not "missing top mips" or "chunk index".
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
- Type 25 materials are one per type 27 batch, chosen by the batch's `x`
  byte, not one per submesh.
- Type 54 is a level manifest (its dependency list plus a size table), not a
  sector holding transforms. Transforms are the world-space matrices in type
  13 at payload offset 0x0F.
- Type 28 colours belong to one placed object (type 13), not to a mesh.
