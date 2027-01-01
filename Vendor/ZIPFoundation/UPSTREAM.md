# ZIPFoundation provenance
Source: https://github.com/weichsel/ZIPFoundation/tree/e7048f0569f0ba37df26f8357f560b9d25e9a284 (0.9.21), MIT; original LICENSE retained.
Production source and privacy manifest vendored, not upstream tests. Local package manifest retains Darwin and Linux library targets.
Changes: close the in-memory FILE on failed archive initialization (read/update); release the retained cookie if stream creation fails.
Do not remove the patch or update the source without independent review and regression tests. No upstream security advisory identifier is claimed.

Round 2 exposes a read-only declared entry count so the app can reject incomplete ZIP iteration. CI records the reviewed vendor blob hashes in Config/vendor-blobs.json.

Round 3 adds a strict, bounded memory-directory validator that checks central directory extent, record count, structural boundaries and single-disk trailer consistency. It is called before PrintPeek consumes entries; the normal ZIPFoundation iterator remains unchanged. Extra central-directory records or trailing bytes are rejected by this application policy.

Round 5 validates unique, non-overlapping local-record extents, local/central metadata agreement, descriptors and bounded aggregate central/local metadata before iteration. The Apple Compression path explicitly finalizes at declared input exhaustion, rejects short reads and enforces forward progress. Linux decoder is unchanged. The strict package policy may reject unusual ZIP variants; real slicer compatibility remains a release gate.

Round 6 restores consumer checkpoints on every successful Apple Compression iteration, including empty output. Independent central/local metadata limits may be tightened by callers but cannot exceed the existing 8 MiB ceilings. No upstream release change.
