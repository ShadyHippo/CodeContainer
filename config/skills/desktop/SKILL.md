---
name: desktop
description: Use the throwaway virtual desktop (Blender, FreeCAD, OpenSCAD, slicers) with a real pointer and live visual feedback, or install/update those apps without a container rebuild. Use for GUI-only work, 3D modeling, CAD, 3D printing, preparing STL/3MF files, or whenever a task needs an app window on screen rather than a headless CLI.
---

# Virtual desktop and 3D apps

The container has no physical display. `desktop` starts a throwaway X session
(Xvfb + openbox + x11vnc) served through noVNC, so you get a real pointer and
screenshots to steer by in a Preview tab. Rendered GL is software (Mesa
llvmpipe): Workbench/solid viewports are usable; Cycles/Eevee renders are slow.
Blender 5.x defaults to its Vulkan backend and fails to start on llvmpipe here
(`Unable to parse built-ins`); launch it with `--gpu-backend opengl`. Blender
4.5 LTS works without the flag.

The apps themselves live under `~/.local/opt` (a bind mount, survives rebuilds)
and are never baked into the image.

## Start, drive, clean up

1. `desktop start` (optional `--name NAME`, `--size 1600x1000`). It prints
   `URL=...` - an auto-connect noVNC link with a random per-session password in
   the URL fragment - plus `DISPLAY=:N`. Open the URL in a normal browser/Preview
   tab using the Preview tools your harness provides (in T3 Code: a preview tab;
   not `html_preview`).
2. Run an app on that display: `desktop run -- blender --gpu-backend opengl
   model.blend` (or any command; it gets `DISPLAY` set). Use a background/tmux
   shell for long-running apps. `--gpu-backend opengl` is required for Blender
   5.x here and accepted by 4.5 LTS; see the note above.
3. Drive it: take a screenshot/snapshot, then click, type or drag at
   coordinates with the Preview/browser page tools (`preview_snapshot`,
   `preview_act` in T3 Code) and re-snapshot after each action. Each action is a
   round-trip: fine for menus, orbiting, numeric entry and short drags, too slow
   for freehand sculpting. For scripted input inside the session,
   `desktop run -- xdotool ...` and `xclip` are available.
   For precision, type exact values or script the geometry (Blender Python,
   OpenSCAD, CadQuery in a project `uv` venv) and use the viewport to verify.
4. `desktop stop` (or `--name NAME`) stops Xvfb/openbox/x11vnc/websockify; apps
   lose their X connection and normally exit when their display disappears
   (anything that ignores that must be killed explicitly). `desktop stop --all`
   clears every session; `desktop status` shows the URL/display. State lives in
   `/tmp/codecontainer-desktop` and is wiped on container restart. Sessions are
   plain HTTP with only the random password, so keep them short-lived: always
   stop sessions you started, then close the Preview tab. A launcher killed
   with SIGKILL mid-start cannot clean up after itself; its strays clear on
   container restart.

## Apps: install or update without a rebuild

```
install-3d list
install-3d blender        # latest Blender release -> ~/.local/opt/blender-<ver>
install-3d orcaslicer     # latest stable OrcaSlicer AppImage
install-3d openscad       # latest published OpenSCAD AppImage (currently a prerelease)
install-3d freecad        # latest stable FreeCAD AppImage
```

Each writes `/root/.local/bin/<name>` (already first on PATH), extracts the
AppImage (no FUSE needed) and keeps the previous version for rollback. Do not
`apt-get install` GUI apps and do not add them to the image; the image ships
only the X/VNC plumbing. Run `install-3d <tool>` when a task needs a newer
version - never edit the image for that.

## Working on printable models

- Study high-resolution references first; make crops and orthographic boards,
  and compare renders from matching camera angles rather than from memory.
- Iterate in the live viewport at blockout, detail and joint stages. Inspect
  joints with a cutaway and move the part in the viewport: a ball floating in a
  hollow passes extents math and fails to print.
- Validate printability in a slicer (OrcaSlicer): slice it, inspect supports
  and the layer preview, and export G-code. Never claim "prints without
  supports" from a render alone.
- Finish with manifold/watertight/interference checks on the exported mesh
  (`trimesh`, `manifold3d`, `pymeshlab` in a project venv). Report clearly that
  a design is geometrically verified, not physically test-printed.
