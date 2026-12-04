# Comfy — ComfyUI auto-provisioning for rented Vast.ai GPUs

This repo provisions a **fresh, ephemeral** Vast.ai ComfyUI box (RTX 4090) on every
boot. There is **no persistent volume** — everything re-downloads each launch — and it's
driven from a phone/tablet. The goal is that a boot is **identical and unattended** every
time. If something falls apart, see the Runbook at the bottom.

Vast runs the deploy via env vars `PROVISIONING_SCRIPT` → `setup_anima.sh` (and
`PROVISIONING_COMFYUI_WORKFLOWS`). The script installs pinned custom nodes, downloads
models/LoRAs/VAEs, drops the workflow into ComfyUI, then clears `/.provisioning` and
restarts so the UI unpauses.

## Non-negotiables (do not "fix" these)

- **Tokens come from env on the box** (`CIVITAI_TOKEN`, `HF_TOKEN`). NEVER hardcode a
  token in any script or commit. The script reads them from the environment only.
- **No persistent volume.** Don't assume any file survives a reboot. Everything the box
  needs must be (re)fetched by `setup_anima.sh`. Don't pull 60 GB of alternate
  checkpoints "just in case" — only what the active workflow uses.
- **Base model is MiaoMiao Harem**, selected at top-level node **167** in
  `workflow_english.json` (`miaomiaoHaremAnima.safetensors`). The Base Model Loader's
  internal `anima-base-v1.0` is an *overridden fallback that is never used*. Confirm the
  resolved value at the **instance** (node 167), not the loader's internal default.
- **`/.provisioning` must always be cleared at the end**, even if a download failed.
  The finalize block runs unconditionally and does `rm -f /.provisioning` +
  `supervisorctl restart comfyui api-wrapper`. Do NOT reintroduce an `exit 1`-on-failure
  before the restart — that's what left the UI stuck "loading from tunnel".
- **Download hardening stays**: curl `--speed-limit 2048 --speed-time 120 --retry 5`;
  git clones use `GIT_HTTP_LOW_SPEED_LIMIT/TIME` + `timeout 900`. A stalled transfer with
  no timeout wedges provisioning.
- **Git attribution** on every commit:
  ```
  Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_012H8XacU9QHXQuB94tTydBz
  ```

## The #1 architecture trap: A-panel ⇄ LoraManager coupling

The Aaalice **"A" side panel** (the dashboard the tablet workflow relies on) is
**hard-wired to the ComfyUI-Lora-Manager node**. Proof in the Aaalice frontend:
`js/lib/controls/lora_list.js` is *"Dashboard renderer for the stateful LoRA list exposed
by LoraManager"*, and `aaalice_widget_control_adapters.js` finds LoRAs by looking for a
widget literally **named `loras`** with `getValue`/`setValue` — that is the LoraManager
loader's widget specifically. Previews/trigger-words/Civitai links all call LoraManager's
`/lm/...` API.

Consequences:
- **Do NOT replace the LoraManager loader** (e.g. with rgthree Power Lora Loader or core
  `LoraLoaderModelOnly`) unless you also fork the Aaalice frontend to add an adapter for
  the new node. Swapping the loader blanks the A-panel's LoRA section.
- The **"A icon missing / node empty / refresh roulette" symptom is version drift**, not a
  broken panel. When LoraManager's frontend fails to register (newer version vs. ComfyUI
  0.46), the dashboard that depends on it breaks too. The fix is pinning (below), not
  replacing.

## Pinned versions (why each)

The workflow + A-panel were authored around **2026-08-21**. Booting the packs' default
branch pulls newer node interfaces that have drifted (LoraManager made `loras`/`text`
required inputs; Aaalice ResolutionPreset made `resolution_json` required) → crashes.
Pins freeze the stack. Pins live in `setup_anima.sh`'s `install_nodes` via
`clone <url> <ref>`:

| Pack | Pin | Why |
|---|---|---|
| ComfyUI-Lora-Manager | **tag `v1.2.1`** | The version the workflow nodes are stamped against (loader stamp `0ec7eaf` 07-26, trigger `c11f4b5` 08-07, metadata `ef3e7d7` 08-15; v1.2.1 is the first release containing all three). `main` (v1.3.0-era) drifts and crashes. |
| ComfyUI-Aaalice-Nodes | **commit `24a879a8`** (2026-08-21) | Newest node stamp present in the workflow. Later commits changed ResolutionPreset's interface. |
| ComfyUI-Aaalice-Image-Picker | **commit `42df5d3b`** | The stamp the workflow carries. |
| ComfyUI-Aaalice-Workflow-Hub | **commit `941a9ea0`** (~08-31) | Determinism; the Hub is a toolbar tool, not interface-coupled, so approximate is fine. |
| Comfyui-Anima-Tools | **commit `0aeab652`** (v3.4.2) | Zero-dependency pack used by the animatools workflow variant (pickers + Multi LoRA Loader). Pinned like everything else. |
| ComfyUI-Easy-Use | **commit `f141539`** (2026-11-20) | Drives `workflow_english_xyplot.json`: `easy diffusionModelLoader` (the Anima/Qwen loader) + `easy XYPlotAdvanced` + `easy fullkSampler`. Pinned to a recent commit (it's independent of the authored-2026-08 stack; needs a version new enough to have the Anima diffusion-model loader). |

How to re-derive a pin if the workflow is ever rebuilt: read each node's
`properties.ver` (a commit SHA) in the workflow JSON, map SHAs→dates in that pack's git
history, and pin to the **newest** stamp (for LoraManager, the first release tag containing
it). The pinned-clone path shallow-fetches the exact tag/commit (`git fetch --depth 1
origin <ref>`; GitHub allows fetch-by-SHA) and falls back to the default branch with a loud
warning if the ref can't be fetched.

Still unpinned (pin later when a fully-clean boot is confirmed): the Vast image tag
(`vastai/comfy:v0.46.0-cuda-13.2-py312`), the ComfyUI frontend version, and the model set.

## Workflow variants (pick in the UI — no Vast env change)

One deploy (`setup_anima.sh all`) installs everything and ships the shipped workflows into
`user/default/workflows`, so you switch in ComfyUI's Workflows panel, never by editing
Vast env vars. **Shipped: `workflow_english_animatools.json` (main) + `workflow_english_xyplot.json`.**

- **`workflow_english.json`** — the original: Aaalice + pinned LoraManager + full A panel
  (rich LoRA card). **NO LONGER SHIPPED** (removed from `install_workflows` 2026-12-05 —
  deemed unstable). Kept in the repo for reference; not deployed.
- **`workflow_english_xyplot.json`** — A1111-style XY parameter grid on the same
  MiaoMiao/Anima base, driven by **ComfyUI-Easy-Use** (pinned). 5 nodes:
  `easy diffusionModelLoader` (model `miaomiaoHaremAnima.safetensors`, vae `qwen_image_vae.safetensors`,
  clip `qwen_3_06b_base.safetensors`) → `easy XYPlotAdvanced` (X = `easy XYInputs: CFG Scale`,
  Y = `easy XYInputs: Steps`) → `easy fullkSampler` (image_output `Save`). The sampler reads
  the xyplot out of the pipe (`pipe.loader_settings["xyplot"]`, see Easy-Use `samplers.py`),
  so wiring is loader→XYPlotAdvanced→sampler. Defaults match the main workflow's base
  sampler (euler/simple, 20 steps, CFG 8); edit the prompt in the loader and the sweep
  ranges in the X/Y nodes. Separate from the Anima graph on purpose: the XY packs only plot
  through their own sampler, which can't drive the Aaalice DualSampler subgraph.
- **`workflow_english_animatools.json`** — LoraManager removed; **Anima-Tools** drives it:
  - LoRAs via **two `Anima Multi LoRA Loader` nodes** (one per dual pass) feeding the
    existing `Model_Lora_1` / `Model_Lora_2` channels, so the dual-pass split still works.
    ⚠️ The Anima loader is **MODEL-only** — it doesn't touch CLIP, so `Clip_Lora_1/2`
    carry the base CLIP and LoRA *clip-side* training won't apply (negligible for most
    anime LoRAs). The LoRA trigger/syntax channels are fed empty strings.
  - Prompt via a chain of **Anima tag selectors** (Artist→Character→Clothing→Background→
    Pose) inserted between node **168** (the free-text box, which keeps the **default
    prompt**) and `Set_[Prompt]MainPrompt-Positive`. The old Aaalice prompt selectors
    (724/725/1194), BooruGallery (734) and its preview sinks (419/420) were **removed**;
    their orphaned string channels are rewired to a single empty-string node (FixedWords-
    Prefix/Suffix, GalleryPrompt, the OC `value` input). The `[Image]GalleryImage` channel
    (Set 171 + its Get 984) was removed entirely: it had only been an *override* on slot 0
    of the Interrogation subgraph's rgthree Any Switch. With it gone, the interrogator
    reads the image piped into the subgraph (`ImagePass`, slot 1) — i.e. it **still works**,
    on the real image, exactly as it did whenever no gallery image was picked.
  - The only LoraManager node left is the benign **Metadata Overwrite** (1350) in Face
    Refine, fed empty — it just stamps PNG metadata, never touches generation.
  - **A panel:** the rich LoRA card can't show the Anima loader (card is LoraManager-only).
    The Anima nodes bind to quick-access only as plain controls via the generic adapter,
    and that binding is best created live on the box (the panel's own "add control"),
    not hand-authored — a malformed `extra.aaaliceSidebar` can disturb the panel.

The old **bg-composite** path (`ENABLE_BG_COMPOSITE`, `workflow_english_bgcomposite.json`,
the Krea2 extras) and the **pose-selector** startup (`setup_anima_advanced.sh` /
`AnimaAdvancedV10_PosePicker.json`) were retired from startup. Those files stay in the repo
but are no longer deployed.

## LoRA stacks & the dual-pass split

Two LoRA stacks exist: **LoraStack_1** (node 72) writes the `[Pipeline]Model_Lora_1` /
`[Pipeline]Clip_Lora_1` channels; **LoraStack_2** (node 243) writes `..._Lora_2`.

**Dual-pass split (configured):** The DualSampler (`BaseImage Gen (DualSampler)`, node 701)
has per-pass model inputs `model` (pass 1) and `model_1` (pass 2), plus per-pass
`cfg`/`sampler_name`/`scheduler` (and `_1`). Each pass's model is chosen by a
`ComfySwitchNode`: `on_false`=Stack_1, `on_true`=Stack_2, driven by that pass's
**"Use LoraStack_2"** boolean (the subgraph instance's `value` input, widgets_values[1]).

- Pass 1 (node 1010) `value=false` → **Stack_1** loras.
- Pass 2 (node 1026) `value=true`  → **Stack_2** loras.  ← set this way on purpose.

So in dual mode: **put pass-1 LoRAs in Stack_1, pass-2 LoRAs in Stack_2.** To go back to
"same LoRAs both passes", set node 1026 `value` back to `false`. This only affects dual
mode; single mode uses the `BaseImage Gen` subgraph and ignores `model_1`/node 1026.

Dual mode also supports **two different checkpoints** (one per pass): feed a second
Base Model Loader / UNETLoader into the DualSampler's `model_1`. Both checkpoints must be
the **same architecture family** (share `qwen_3_06b_base` encoder + `qwen_image_vae`), so
two Anima-family checkpoints work; mixing Anima + Krea2/SDXL/Flux does not.

## Line style without a LoRA

The Bold / Line-Thickness-Tweaker LoRAs are sliders (no trigger words). For a soft/light
line look via prompt instead: `no lineart` (closest single tag), a medium tag
(`watercolor (medium)`, `colored pencil (medium)`, `pastel (medium)`), `sketch`,
`pale color`; push `thick lineart`/`bold lines`/`heavy outlines`/`high contrast` to the
negative. Tags change the whole render, not just line weight — the LoRA at low strength is
the precise tool.

## Repo files

- `setup_anima.sh` — the single deploy. `all | nodes | models | workflows`. Pins live in
  `install_nodes`; `install_workflows` ships BOTH variants (no env flags anymore).
- `workflow_english.json` — original variant (Aaalice + LoraManager + A panel), MiaoMiao base.
  **Kept in repo but no longer shipped** (removed from `install_workflows`, unstable).
- `workflow_english_animatools.json` — Anima-Tools variant, the shipped main workflow.
- `workflow_english_xyplot.json` — A1111-style XY parameter grid (Easy-Use), shipped.
- `setup_anima_advanced.sh`, `AnimaAdvancedV10*.json`, `workflow_english_bgcomposite.json`,
  `PromptSwitch_EN.json` — retired from startup; kept in repo for reference, not deployed.

## Runbook — when a boot breaks

1. **Grab the right log.** The real running instance is `comfyui_18188.log` (RTX 4090,
   CUDA, port 18188). Ignore `comfyui_11404.log` / anything under `/opt/workspace-internal`
   — that's the template's build-time ComfyUI, not yours.
2. **UI stuck "loading from tunnel"** = `/.provisioning` never cleared (a download hung) or
   the cloudflare tunnel. From the box: `rm -f /.provisioning && supervisorctl restart
   comfyui api-wrapper`.
3. **Restart ComfyUI** (one line): `supervisorctl restart comfyui api-wrapper`
   (or `supervisorctl restart all`).
4. **Kill / restart the instance** (CLI is preinstalled with the instance key):
   `vastai stop instance $CONTAINER_ID` / `vastai destroy instance $CONTAINER_ID`.
5. **LoRA "FileNotFoundError"** → the stack references an exact filename; the download name
   must match (e.g. `Anima Bold v1.safetensors`). Fix the civitai download name in
   `setup_anima.sh`.
6. **"missing loras/text" / "resolution_json required" / A-icon gone** → a pin slipped
   (pack booted its default branch). Re-check the pins above.
7. **Re-download LoRAs deleted by accident** (skips existing, pulls only the missing):
   `cd models/loras` then re-run the `civitai_lora` download lines; `-OJ
   --remote-header-name` refuses to overwrite existing files.
8. **DLSS / NvidiaUpscale group** is Windows/RTX-desktop only — leave it muted; it won't
   run on a Linux cloud GPU and is intentionally not installed.
9. **animatools: `StringConcatenate` → "sequence item 0: expected str instance, NoneType
   found"** (base gen fine, but latent-upscale / face-refine / seedvr pass crashes). Root
   cause is NOT the empty-string source node — a *direct* `GetNode` of an empty channel
   returns `""` (that's why the base pass and FixedWords work). The culprit is the
   `ComfySwitchNode` the workflow puts between each per-pass `Get_[Prompt]LoraTrigger_*`
   and its "append trigger words" `StringConcatenate`: its `switch` boolean is a subgraph
   input (`-10:20`, the per-pass "Use LoraStack_2" bool) that is **unconnected at the
   instance**, so the switch emits `None`, and the concat chokes. Because the animatools
   variant has no trigger words, the whole append-trigger branch is dead weight. Fix =
   bypass it per sampler/refine subgraph: repoint the concat's *output consumer* straight
   to that subgraph's `Get_[Prompt]FinalPositive` (the real prompt), which orphans the
   concat + switch + trigger Gets (ComfyUI prunes orphans, so they stop executing). Done
   for all 6 passes (Pipeline Get instances `884e842d`/`c0e10b06`/`72e27bb9`/`3a0b7095`/
   `9d26e6ff` + Face Refine `c7e61d3a`; the base `7ec58db4` was handled earlier). The one
   non-concat consumer, Face-Refine Metadata Overwrite (1350) `loras` slot, was repointed
   past switch 1360 to the direct `Get_[Pipeline]LoraStackSyntax_1` (→ `""`). Re-derive
   with: find every live `StringConcatenate` whose input traces through a `ComfySwitchNode`
   to a dead-channel Get, and bypass it.

When a boot is fully clean end-to-end, that's the moment to freeze the remaining unpinned
pieces (image tag, frontend, models) and this file becomes the single source of truth.
