# Neutral demo and local installation acceptance

Use this checklist to verify a local source build with neutral models.

## Create your own neutral examples

With Python 3 available, paste this into Terminal. It creates a new uniquely named directory in your home folder and writes an original wedge as ASCII STL and standard 3MF. Neither file contains personal data, slicer metadata, embedded images, or printer instructions.

```sh
python3 - <<'PY'
from pathlib import Path
from tempfile import mkdtemp
from math import sqrt
from zipfile import ZipFile, ZIP_DEFLATED

folder = Path(mkdtemp(prefix="PrintPeek-demo-", dir=Path.home()))
v = [(0,0,0),(40,0,0),(40,24,0),(0,24,0),
     (0,0,8),(40,0,18),(40,24,18),(0,24,8)]
f = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),
     (0,1,5),(0,5,4),(1,2,6),(1,6,5),
     (2,3,7),(2,7,6),(3,0,4),(3,4,7)]
lines = ["solid printpeek_demo_wedge"]
for i,j,k in f:
    a,b,c = v[i],v[j],v[k]
    u = [b[n]-a[n] for n in range(3)]
    w = [c[n]-a[n] for n in range(3)]
    cross = [u[1]*w[2]-u[2]*w[1], u[2]*w[0]-u[0]*w[2],
             u[0]*w[1]-u[1]*w[0]]
    length = sqrt(sum(x*x for x in cross))
    lines += ["  facet normal " + " ".join(str(x/length) for x in cross),
              "    outer loop"]
    lines += ["      vertex " + " ".join(map(str, p)) for p in (a,b,c)]
    lines += ["    endloop", "  endfacet"]
lines.append("endsolid printpeek_demo_wedge")
(folder / "Demo-wedge.stl").write_text("\n".join(lines)+"\n", encoding="ascii")
vertices = "".join(f'<vertex x="{x}" y="{y}" z="{z}"/>' for x,y,z in v)
triangles = "".join(f'<triangle v1="{a}" v2="{b}" v3="{c}"/>' for a,b,c in f)
model = (
    '<model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">'
    '<resources><object id="1" type="model"><mesh><vertices>' + vertices +
    '</vertices><triangles>' + triangles + '</triangles></mesh></object></resources>'
    '<build><item objectid="1"/></build></model>'
)
with ZipFile(folder / "Demo-wedge.3mf", "x", compression=ZIP_DEFLATED) as z:
    z.writestr("[Content_Types].xml",
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>'
        '</Types>')
    z.writestr("_rels/.rels",
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel" '
        'Target="/3D/3dmodel.model"/></Relationships>')
    z.writestr("3D/3dmodel.model", model)
print("Demo folder:", folder)
PY
```

Open the printed folder in Finder. Expected geometry: 40 × 24 × 18 mm, 12 triangles. STL dimensions assume millimeters. This is a viewing example, not a qualified printable part.

To exercise embedded images and sliced toolpaths, import the demo STL in your own slicer, save a separate project 3MF, and export a locally sliced plate as a .gcode.3mf if supported. Do not send the job to any printer. A second plate containing another copy can exercise plate switching. Use a neutral filament color; optionally try a separate dark-filament slice. Do not publish the slicer files without inspecting their metadata for printer/profile/account details.

## Clean installation test

**Owner-reported result, 2026-12-31:** a clean installation on another Mac succeeded by following the README instructions. This is positive second-machine installation evidence, reported by the owner; the second Mac was Apple Silicon, but macOS and Xcode versions, exact checked-out revision and detailed individual check results have not been supplied. Do not infer that every functional, accessibility, resource or uninstall test below passed.

Prefer a separate fresh Mac; a fresh local macOS user account is a useful partial test but shares OS-level state. Do not uninstall a working copy merely to run this check. Record hardware architecture, macOS version, Xcode version, source revision, date and results. A second architecture/OS combination remains unverified until actually tested.

- [x] Owner reports successful clean installation on another Mac following the README. No additional fixes were reported; individual command output was not supplied.
- [ ] All tests, dependency checks, local Release build and signature/entitlement verification succeed.
- [ ] The two registered extensions point to the intended user Applications copy. No duplicate active PrintPeek bundles.
- [ ] In Finder, attempt thumbnails and Space-bar previews of the neutral STL and 3MF. A generic icon is a recorded limitation if Space still works; a failed preview is a separate result.
- [ ] Rotate and zoom, use Fit / Reset, resize Quick Look, and check that controls are usable.
- [ ] Check the locally sliced file: embedded preview, actual filament colors, layer slider, cumulative paths, zoom and fit. Record whether dark filament is readable.
- [ ] Verify the multi-plate file's selected-plate and whole-project scope against the slicer.
- [ ] Confirm no reported crashes, lag or stuck window; record actual timing and CPU/memory observations separately if measured.
- [ ] Confirm inputs remain unchanged (compare hashes before/after); check keyboard navigation and VoiceOver separately.
- [ ] On the isolated test account/Mac, follow the README uninstall and verify the intended app is removed. Do not remove the owner's working installation.

## Sharing results

Record your architecture, macOS and Xcode versions, exact revision, and actual checklist results. Share only neutral or expressly approved screenshots; omit personal paths, device names, printer configuration and unrelated files. Do not distribute ALD Hope model or G-code files.
