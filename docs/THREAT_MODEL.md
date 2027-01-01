# Threat model

Untrusted 3MF files may reach Finder automatically. The trust boundary includes the ZIP library, ImageIO decoder, XML/JSON/numeric parsers, CPU rasterizers, host OS and both Quick Look extensions.

## Design
- Read regular file snapshot through one read-only descriptor; refuse final-component symlinks and special files, bound reads and check descriptor size and timestamps before/after. OS-provided file access remains authoritative.
- No network entitlement, process launch, archive extraction to disk, external network/filesystem references, HTML or scripting. G-code is parsed only as bounded numeric visualization data, never executed or sent to a printer.
- Only exact ASCII plate PNG paths and the standard thumbnail path are considered. Reject duplicate recognized paths and duplicate plate IDs; ignore unrelated archive members. No path is used to construct a filesystem destination.
- Cap scanned entries (4,096), recognized plates (16), per-image uncompressed bytes (8 MiB), total retained compressed-image payload (32 MiB), declared pixel dimensions (4,096 per axis; 16 million pixels), 32 million aggregate source pixels, displayed raster (800 px; 512 px thumbnails).
- Check length, stream limit, and CRC before ImageIO. Validate PNG type, single image and dimensions before decoding. Downsample and disable eager caching of the source.
- Sandboxed host and extensions; OS-provided Quick Look access only (runtime acceptance required); no app groups, shared caches, Spotlight indexing or Finder Sync extension. No automatic updates.
- Fail closed on archive errors and unsupported previews. Failure never means the model is safe to print.

## Geometry (explicit 3D and bounded automatic previews)
- Reuse the bounded file snapshot. Geometry accepts internal ASCII model references under 3D/ only, rejects path escapes, cycles, missing resources and conflicting units. No member is written to disk.
- UTF-8 XML only; reject malformed processing-instruction targets before native parsing, DTD and entity declarations, disable all external entity resolution, bound depth, element count, attributes and bytes. Only recognized model/metadata structures are interpreted; geometry is never evaluated as code.
- Caps: 32 model files, 48 MiB total extracted data, 32 MiB per model XML, 400k vertices, 300k triangles (source and expanded), 16 reference depth, 8,192 visits, 2,048 rendered meshes. Finite coordinates and transforms; validated indices. Bambu JSON size and nesting bounded, XML metadata capped at 2 MiB. Color is strictly six hexadecimal digits.
- SceneKit sees only bounded numeric mesh buffers and validated colors, never a vendor scene file. No scene import, embedded textures, shaders or arbitrary scripts. Release remains gated on resource profiling and target testing.

## STL and print metadata
- STL: 16 MiB input ceiling, exact binary length/count checks; strict ASCII token grammar, bounded names and token lengths; finite coordinates; maximum 133,333 triangles. No third-party STL decoder. CPU-only thumbnail path limited to 25,000 faces. No external material or texture loading.
- Print estimates: only exact Metadata/slice_info.config, 512 KiB cap, CRC/size check, existing bounded XML parser, 10,000 elements, 16 unique plates and 64 unique filament slots per plate. Only allowlisted finite bounded numbers and short printable labels; raw G-code, URLs and other metadata are ignored. No printer actions. Missing or ambiguous fields are never replaced with fabricated estimates.
- File snapshot cancellation checked per read chunk. Synthetic malformed data tests supplement, not replace, review of parser/resource limits.

## Toolpaths (explicit viewer action and automatic standalone thumbnails)
- Exact numeric plate member names, read-only archive access, checksum and size checks; no unpacking to filesystem. Standalone file shares descriptor validation. One plate parsed at a time, 32 MiB source, 1.2 million lines, 65,536 bytes per line, 48 numeric words per command, bounded coordinate values, 250k segments, 4,096 height groups and 512 tessellation steps per arc.
- No firmware interpreter, shell, transport, external references, scripts, real-time device state, tool changes on hardware or printer configuration. Unrecognized movement clears uncertain position or is omitted; unsupported arcs aren't represented by made-up straight lines.
- Native CPU drawing receives only finite bounded geometry. Layer slider and cumulative view reuse stored data. Embedded plate filament colors are used where valid; other colors are illustrative. A dark neutral canvas preserves grey tones, with a narrow contour only for near-black paths. No printability or safety conclusion may be drawn.
- Source-level review improved descriptor race handling, but timestamps cannot guarantee no concurrent modification. OS-provided Quick Look scope, OS sandbox and signed binary validation still matter.

## Automatic work
- Browsing a folder invokes embedded image decoding and, on missing supported embedded images, bounded CPU geometry parsing/rasterization; STL and standalone G-code can also be parsed automatically. Opening a Quick Look preview may initiate a bounded geometry fallback. No user click is required for these paths.
- Separate embedded-image, mesh-generation and standalone G-code thumbnail admission lanes; at most one active job in each (three total), 15 waiters per lane with a 1.5-second maximum wait. Mesh and G-code work have a cooperative one-second deadline. Automatic standalone G-code parsing has its own bounded core admission; automatic geometry and explicit viewer reads retain the existing shared core gate. STL thumbnail work does not use either parser gate. The provider still admits at most three thumbnail jobs per process; parser admission is nested within these lanes. Native calls cannot be forcibly interrupted. Geometry automation is capped at 8 MiB snapshot, 4 MiB per model, 8 MiB extracted total, 50k vertices and 25k triangles; standalone G-code snapshot capped at 8 MiB. Explicit viewer limits remain separate.
- Plate mapping bounded to 128 plate records and 8,192 instance records; ambiguous duplicate mappings refused, stale entries in unrelated plates do not poison valid selected plates.

## Remaining risks and gates
Third-party parser and platform image-decoder defects remain possible. Bounds are policy limits, not hard process CPU/memory quotas. ZIP parsing itself is delegated to ZIPFoundation. Tests must cover malformed files plus availability under concurrent Finder requests. In particular, descriptor checks do not create an atomic filesystem snapshot; OS sandbox and bounded reads are independent controls. No permission to use real private print files in CI.
