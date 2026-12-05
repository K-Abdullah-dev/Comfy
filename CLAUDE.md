# Comfy — ComfyUI auto-provisioning for rented Vast.ai GPUs

This repo provisions a **fresh, ephemeral** Vast.ai ComfyUI box (RTX 4090) on every
boot. There is **no persistent volume** — everything re-downloads each launch — and it's
driven from a **phone/tablet**. The goal is that a boot is **identical and unattended** every
time ("one-tap launch"). If something falls apart, see the Runbook at the bottom.

Vast runs the deploy via env vars `PROVISIONING_SCRIPT` → `setup_anima.sh` (and
`PROVISIONING_COMFYUI_WORKFLOWS`). The script installs pinned custom nodes, downloads
models/LoRAs/VAEs, drops the workflows into ComfyUI, then clears `/.provisioning` and
restarts so the UI unpauses.

## How to work with this user (read first)

- **Explain, then wait for "yes", then push.** Before any push or release to this repo,
  say exactly what will change and why; push only after the user confirms. Committing
  locally first is fine. (A direct "push it" in the message counts as the confirmation.)
- **Verify from source, never from memory.** Before stating how a node/pack/model works,
  check its repo, README or code (clone it to `/tmp`, read `INPUT_TYPES`, check tags). Say
  what was verified and what wasn't. Workflow JSON you author **cannot be queue-tested
  here** — say so every time; structural validation is not a runtime test (the
  StringConcatenate-None bug passed structural checks and still crashed).
- **Never destructive on the box.** No `rm -rf <pack>` then clone. Use clone-to-temp-then-
  swap: `git clone … X_new && rm -rf X && mv X_new X`.
- **Phone-first.** Commands must be copy-paste one-liners; workflows must open ready to
  run; prefer files sent in chat (open via ComfyUI *Workflows → Open* or drag onto the
  canvas) over terminal steps, because the Jupyter tunnel is often flaky.
- Don't present hand-drawn mockups as if they were the real UI. Label diagrams as maps.
- The user has strong opinions and limited patience for repeated crashes: fix whole bug
  *classes* (scan the whole graph), not one error per round-trip.

## Non-negotiables (do not "fix" these)

- **Tokens come from env on the box** (`CIVITAI_TOKEN`, `HF_TOKEN`). NEVER hardcode a
  token in any script or commit. The script reads them from the environment only.
- **No persistent volume.** Don't assume any file survives a reboot. Everything the box
  needs must be (re)fetched by `setup_anima.sh`. Don't pull 60 GB of alternate
  checkpoints "just in case" — only what the shipped workflows use.
- **Base model is MiaoMiao Harem** (`diffusion_models/miaomiaoHaremAnima.safetensors`),
  Anima family: CLIP `text_encoders/qwen_3_06b_base.safetensors` (Qwen3-0.6B) + VAE
  `vae/qwen_image_vae.safetensors` (**16-channel** Wan 2.1 VAE). In `workflow_english.json`
  it's selected at top-level node **167**; the Base Model Loader's internal
  `anima-base-v1.0` is an *overridden fallback that is never used*.
- **`/.provisioning` must always be cleared at the end**, even if a download failed.
  The finalize block runs unconditionally and does `rm -f /.provisioning` +
  `supervisorctl restart comfyui api-wrapper`. Do NOT reintroduce an `exit 1`-on-failure
  before the restart — that's what left the UI stuck "loading from tunnel".
- **Download hardening stays**: curl `--speed-limit 2048 --speed-time 120 --retry 5`;
  git clones use `GIT_HTTP_LOW_SPEED_LIMIT/TIME` + `timeout 900`. A stalled transfer with
  no timeout wedges provisioning.
- **Git attribution** on every commit (model line follows the model actually running):
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_012H8XacU9QHXQuB94tTydBz
  ```

## The box (facts verified from its logs)

- Image `vastai/comfy:v0.46.0-cuda-13.2-py312` (ai-dock based). `COMFY_ROOT=/workspace/ComfyUI`,
  Python venv `/venv/main` (pip = `/venv/main/bin/python -m pip`), ComfyUI on port **18188**,
  services via `supervisorctl` (`comfyui`, `api-wrapper`).
- The template's **`provisioner_comfyui`** reads `PROVISIONING_COMFYUI_WORKFLOWS`, scans the
  workflow, and on its own **downloads every model it references** and **clones its nodes
  from the default branch (unpinned)** — *before* our script runs. That's why `clone()`
  re-pins packs that already exist (see `/var/log/onstart.log`: an old `SKIP (exists)` was
  the root cause of pin drift). It's also why boots pull ~15 GB (krea2 etc. referenced by
  the workflow even when muted) — slimming referenced models speeds boot.
- trycloudflare tunnel URLs **change every boot**. If the Jupyter/terminal tunnel says "bad
  connection", use the Vast **Instance Portal → Open** buttons or SSH instead.
- Real log = `comfyui_18188.log`. Ignore `comfyui_11404.log` / `/opt/workspace-internal`
  (the template's build-time CPU ComfyUI).
- The Vast CLI is preinstalled with the instance key (`vastai stop|destroy instance $CONTAINER_ID`).

## The #1 architecture trap: A-panel ⇄ LoraManager coupling

The Aaalice **"A" side panel** is **hard-wired to the ComfyUI-Lora-Manager node**.
`js/lib/controls/lora_list.js` is *"Dashboard renderer for the stateful LoRA list exposed
by LoraManager"*, and `aaalice_widget_control_adapters.js` finds LoRAs by a widget literally
**named `loras`** with `getValue`/`setValue`. Previews/trigger-words/Civitai links call
LoraManager's `/lm/...` API. The dashboard lives in `extra.aaaliceSidebar`.

- **Do NOT replace the LoraManager loader** in `workflow_english.json` unless you also fork
  the Aaalice frontend. Any non-LoraManager LoRA node (Anima-Tools, HaDeS, rgthree…) can only
  appear in the panel as plain quick-access widgets, never the rich LoRA card.
- "A icon missing / node empty / refresh roulette" = **version drift**, fixed by pinning.
- Hand-authoring `extra.aaaliceSidebar` is risky; bind controls live via the panel's
  "add control".

## Pinned versions (why each)

The original workflow + A-panel were authored around **2026-08-21**; packs' default branches
drifted (LoraManager made `loras`/`text` required; Aaalice ResolutionPreset made
`resolution_json` required) → crashes. Pins live in `setup_anima.sh` `install_nodes` via
`clone <url> <ref>`; existing dirs are force-re-pinned (`git fetch --depth 1 origin <ref>`).

| Pack | Pin | Why |
|---|---|---|
| ComfyUI-Lora-Manager | **tag `v1.2.1`** | First release containing all workflow stamps (loader `0ec7eaf`, trigger `c11f4b5`, metadata `ef3e7d7`). `main` drifts and crashes. |
| ComfyUI-Aaalice-Nodes | **`24a879a8`** (2026-08-21) | Newest node stamp in the workflow; later commits changed ResolutionPreset. |
| ComfyUI-Aaalice-Image-Picker | **`42df5d3b`** | The stamp the workflow carries. |
| ComfyUI-Aaalice-Workflow-Hub | **`941a9ea0`** (~08-31) | Determinism (toolbar tool, not interface-coupled). |
| Comfyui-Anima-Tools | **`0aeab652`** (v3.4.2) | Animatools variant (pickers + MODEL-only Multi LoRA Loader). |
| ComfyUI-Easy-Use | **`f141539`** (2026-11-20) | XY plot (`easy diffusionModelLoader` = the Anima/Qwen loader, `easy XYPlotAdvanced`, `easy fullkSampler`) **and** `easy imageChooser` (hades confirm gate). |
| ComfyUI-Impact-Pack | **`e41e6cd7`** (v9.5, 2026-12-05) | FaceDetailer + SAMLoader for hades detailers. Repo has *no release tags* and many commits per day → pin a SHA. Needs ComfyUI ≥ 0.3.63. |
| ComfyUI-Impact-Subpack | **tag `1.3.6`** | `UltralyticsDetectorProvider` lives HERE, not in Impact Pack. Requires `ultralytics>=8.3.162`. |
| cg-image-filter | **`51d00ab9`** (1.9.3, 2026-11-03) | `Image Filter` = hades confirm gate. Shows a **DOM popup** (Send / Cancel buttons), not canvas drawing. No pip deps. Cancel / no pick → `InterruptProcessingException` (run stops). |
| HaDeS-Anima-Suite | **`3c0a6036`** (v0.4.7, 2026-11-03) | Core of the hades workflow. Pre-1.0 → interfaces may still move; keep pinned. |
| `nodes/comfy_beta57` (repo-owned) | fetched from this repo's `main` | Registers scheduler **`beta57`** (= core `beta_scheduler` α0.5 β0.7) in ComfyUI's global list so KSampler/KSamplerAdvanced dropdowns have it. Same 3 lines RES4LYF uses (`__init__.py` L28-30; RES4LYF not installed — big pack, extra deps). HaDeS's `anima_beta57` is the same curve but exists only inside HaDeS samplers. Never run here (no torch) — verified by reading. |

Re-deriving a pin: read each node's `properties.ver` (commit SHA) in the workflow JSON, map
to dates in the pack's history, pin the **newest** stamp (LoraManager: first release tag
containing it). Still unpinned: KJNodes, rgthree, Manager, Forbidden-Vision, LanPaint,
Inpaint-CropAndStitch, the Vast image tag, the ComfyUI frontend, the model set.

## Shipped workflows (pick in ComfyUI's Workflows panel — no Vast env change)

`install_workflows` ships: **`workflow_english_animatools.json`**, **`workflow_english_hades.json`**,
**`workflow_english_xyplot.json`**. `workflow_english.json` is kept in the repo but **no longer
shipped** (removed 2026-12-05, user deemed it unstable). Backup of the pre-2026-12-05 state:
commit `2b85983` (also local tag `backup-2026-12-05-pre-fix`; the remote tag push was refused
by the session proxy, but the commit is in `main`'s history).

### workflow_english_animatools.json (the Aaalice graph, LoraManager removed)
- LoRAs via **two `Anima Multi LoRA Loader`** nodes (1584 pass 1 / 1585 pass 2, both `[]` by
  default) feeding `Model_Lora_1/2`. **MODEL-only**: CLIP-side LoRA weights are ignored.
- Prompt: node **168** (free text, holds the **default prompt**) → Anima tag selectors
  (Artist 1586 → Character → Clothing → Background → Pose 1590) → `Set_[Prompt]MainPrompt-Positive`.
  Old Aaalice selectors/BooruGallery/previews and the `[Image]GalleryImage` channel were
  removed; orphaned string channels fed by one empty-string node (1583).
- Only LoraManager node left: benign **Metadata Overwrite** (1350) in Face Refine.
- **Default prompt = the user's Rebecca/cyberpunk prompt (2026-12-05), spread over the chain in Anima
  tag order** ([quality/meta/safety] [1girl] [character] [series] [artist] [general]). Chain (rewired):
  **168 → Character 1587 → Artist 1586 → General tags (StringConcatenate 1599, text in its 2nd box)
  → Clothing 1588 → Background 1589 → Pose 1590 → `Set_[Prompt]MainPrompt-Positive`**. 168 = quality/
  safety/meta (no score tags) + `1girl`; Character `extra_text` = `rebecca \(cyberpunk\), cyberpunk: edgerunners`; Artist =
  `@Cyicheng, @Haneru, @haku89`; General = body/face/hair/tattoos/skin + style effects (glitch art,
  chromatic aberration…); Clothing = `black jacket`; Background = room + lighting + `depth of field`;
  Pose = `full body`. Duplicates (`high contrast`, `best quality`) kept once; underscores → spaces
  (except `score_*`). The picker field `<section>_tags` is left empty on purpose (the picker restores
  its selection from that text and can drop non-catalog tags); `extra_text` is never rewritten.
  Corrected per user: `@haku89`, `depth of field`, `twintails`, character = `rebecca \(cyberpunk\),
  cyberpunk: edgerunners` (parens escaped so ComfyUI doesn't read them as weights; HaDeS escapes itself),
  **no score tags in the positive** (kept in the negative), conflicting skin tags removed (`fair/realistic/
  detailed skin`, `high contrast`) — the skin look comes from the pass-2 extra prompt, pass 1 sets the
  ground via artist tags. Negative (node 250, and HaDeS) gained `plastic skin, waxy skin, glossy skin,
  oily skin, specular highlights, airbrushed` against the plasticky/sloppy surface.
  Selector widgets_values = `[<section>_tags, extra_text]`; nodes laid out in two columns beside 168.
- `<lora:Anima Bold v1:-2.00>` was plain text since LoraManager left (it did nothing). It's now a
  real entry in **both** Anima Multi LoRA Loaders (1584 pass 1, 1585 pass 2):
  `[{"name":"Anima Bold v1.safetensors","strength_model":-2.0,"enabled":true}]` (MODEL-only).
- **Pass-2-only prompt.** Group *Pass 2 extra prompt (Dual Sampler Hi-Res Fix only)* (outside every
  other group on purpose — a muted group would mute its Set nodes and pass 2 would get None) has
  two text boxes → `Set_[Prompt]Pass2ExtraPositive/Negative`. Inside the pass-2 Pipeline Get
  subgraph (`c0e10b06`, used only by node 1026) the encoders' text = StringConcatenate(FinalPositive
  or FinalNegative, extra). Default extras = the user's soft-shading / film-grain skin look and
  `shiny skin, oily skin, sweat, glossy, specular highlights`. **CFG 4.6 on both passes**
  (user, 2026-12-05) and **Zero-out Negative Cond off on both** Pipeline Gets (1010 pass 1, 1026
  pass 2 `switch` False — on, it replaces the negative with zeros). Baseline preset 0 synced.
- Runbook #9 bug (StringConcatenate None) is fixed in all 7 sampler/refine passes (`548eea4`).
- **Dual Sampler Hi-Res Fix (node 701; renamed 2026-12-05 from `BaseImage Gen (DualSampler)`; group `[🎨Txt2Img]Dual Sampler Hi-Res Fix (pick one)`, A-panel page `🎨Dual Sampler Hi-Res Fix`)** — instance widgets: `value` = **Total Steps** (inner
  PrimitiveInt 801), `value_1` = **Sampler Switch Step** (802). Inner KSamplerAdvanced 1245
  (pass 1) runs steps 0 → Total (its `end_at_step` is wired to Total, so pass 1 finishes the
  image); the latent is upscaled ×`scale` (SesquiLatentUpscale, instance `scale` = 1.35) and 1246
  (pass 2, **add_noise on**) re-noises it to the switch step's noise level and denoises switch → Total
  — a hi-res fix whose strength is set by the switch step (lower = more change). Authored this way
  by Aaalice (same wiring in `workflow_english.json`). User defaults set 2026-12-05: **46 total, pass 2
  from 35; pass 1 `seeds_3` / `sgm_uniform`; pass 2 `er_sde` / `beta57`**; **CFG 4.6 on both
  passes** (authored as 1; at CFG 1 the negative prompt has no effect). `seeds_3` costs ~3 model
  calls per step, so pass 1 is the slow part. The A-panel **baseline preset 0**
  (`Default-Anima-2.9B-Turbo-Silvermoon`) was synced to these values so applying it doesn't revert
  them; presets 1 (Silvermoon) and 2 (Krea2) left as the user had them.
- **Pass-2 scheduler sets pass-2 strength.** KSamplerAdvanced builds the full 46-step schedule
  and pass 2 starts at the switch step, so the noise it re-adds = that scheduler's σ at the switch
  step (Anima = flow, shift 3.0; computed by re-implementing ComfyUI's scheduler code):
  at step 35/46 → **beta57 22.7 %**, beta 37 %, sgm_uniform ≈49 %, simple 49 %, normal 47 %,
  karras ≈2 % (useless here). beta57 switch-step guide: 38→13 %, 35→23 %, 32→33 %, 30→40 %,
  28→47 %, 25→57 %. beta57 also spends its last steps at very low noise (final σ 0.006 vs 0.07
  for sgm_uniform) = crisp fine detail. HaDeS's Anima-tuned dual presets pair pass 2 with
  `anima_beta57` (= beta57) and `er_sde` / `euler_ancestral` / `euler`.

### workflow_english_hades.json (new, 2026-12-05 — NOT yet queue-tested)
HaDeS-Anima-Suite core + the parts the user actually uses. No A-panel, no LoraManager, no
interrogator/gallery, no ComfySwitch subgraphs. 58 nodes, 11 groups:
- **Control center = backend toggles (2026-12-05)** — works with no custom JS. 8 core `PrimitiveBoolean`
  nodes (BASE, CONFIRM, FACE, EYES, HANDS on; SEEDVR2, INPAINT, OUTPAINT off) drive logic nodes in the
  group *Toggle wiring*: **`ImpactConditionalBranch`** (lazy tt/ff → a skipped detailer never runs;
  CONFIRM chooses Image Filter vs raw base, FACE/EYES/HANDS choose detailer output vs pass-through)
  and **`ImpactControlBridge` behavior Stop** (BASE after the gate; SEEDVR2/INPAINT/OUTPAINT at each
  branch's start): off → `ExecutionBlocker`, downstream save/comparers are silently skipped. All nodes
  mode 0; groups are just labels ("Stage …"). Verified by reading Impact `logics.py` at the pin; not
  queue-tested. The first try (`Fast Groups Bypasser (rgthree)`) is **frontend-only** and was sent to
  the server → `missing_node_type` (Runbook #14) — don't use rgthree frontend-only nodes here.
- **Loaders (always on)**: `HaDeSAnimaModelLoader` (flow_shift 3.0), `HaDeSAnimaCLIPLoader`,
  `HaDeSAnimaVAELoader`, **LoRA A** and **LoRA B** (`HaDeSAnimaUniversalLoraLoader`, both
  `Anima Bold v1.safetensors` @ **-2.0**, strength_clip 0.0 = same as the old MODEL-only
  behaviour), `SAMLoader` (sam_vit_b).
- **Prompt + canvas**: `HaDeSAnimaPromptStudio` (variant "Anima Base 2B (Keep Quality Tags)",
  style "Standard Anime / Illustration", the user's default prompt in its fields —
  `character_tag` / `artist_tag` / positive — and the original negative) fed by LoRA A's CLIP; `EmptySD3LatentImage` 896×1152 (16-ch).
- **STAGE 1 Base + confirm**: `HaDeSAnimaDualPassKSampler` (LoRA A → `model`, LoRA B →
  `model_pass2`; HiRes-Standard values: 30 steps er_sde/normal cfg **4.6** → ×1.5 VP-bicubic →
  16 steps er_sde/anima_beta57 cfg **4.6** denoise 0.42 shift 3.6) → **`Image Filter`** (cg-image-filter,
  node 10; timeout 3600 s, on timeout `send none`; widgets_values order (as the box renders it) = `timeout, ontimeout,
  graph_id, tip, extra1-3, pick_list_start, pick_list, video_frames, audiofile` (V3 `advanced=True`
  inputs go last). **graph_id must equal the workflow's top-level `id`** (a UUID): the popup ignores
  messages whose graph_id != `app.graph.id` (`popup.js`). The pack's JS normally sets it on load; on the
  box it didn't (field stayed visible with stale text), so it's pre-filled with the workflow `id`): a popup shows the base image — tap it + **Send** =
  continue to the detailers; **Cancel** = discard (run stops), press Run again → new seed (seed is
  `randomize`). Replaced `easy imageChooser` on 2026-12-05: on the box it drew neither the image nor
  its buttons (Nodes 2.0 was OFF — not the cause; Easy-Use's chooser JS draws onto the canvas and
  its node setup evidently never ran; root cause not determined).
- **STAGE 2/3/4 Face / Eyes / Hands**: Impact `FaceDetailer` ×3 in a chain. Detectors:
  `bbox/face_yolov9c.pt`, `segm/Anzhc Eyes -seg-hd.pt` (segm → bbox+segm), `bbox/hand_yolov9c.pt`;
  SAM on face+hands. **Base-prompt recognition**: each detailer's `wildcard` input =
  `StringConcatenate(PromptStudio.positive_string, "<region detail suffix>")`, which Impact
  re-encodes with the LoRA'd CLIP — so the region is re-rendered with the base prompt + a
  short detail suffix. (Impact also supports a `[CONCAT]` wildcard prefix that concats with the
  base conditioning — deliberately not used: concat of Anima/Qwen conditioning is unverified.)
  Detailer settings: guide 1024 (eyes 768), 24 steps er_sde/normal cfg 4.5, denoise 0.40/0.35/0.40.
- **Result (always on)**: `SaveImage` `HaDeS/result` + `Image Comparer` base vs detailed.
- **STAGE 5 SeedVR2 ×2** (default OFF): node chain copied verbatim from the proven animatools
  `SeedVR2Upscale` subgraph (core SeedVR2 nodes, `seedvr2_3b_int8_convrot` + `ema_vae_fp16`),
  minus notify/VRAM-debug/conditional-save. Save + comparer.
- **STAGE 6 Inpaint / STAGE 7 Outpaint** (default OFF): `LoadImage` (mask via MaskEditor) or
  `ImagePadForOutpaint` → `InpaintCropImproved` → `VAEEncode` → `SetLatentNoiseMask` →
  `HaDeSAnimaKSampler` (denoise 0.6 / 1.0) → `InpaintStitchImproved` → save + comparer.
  The HaDeS sampler **honors `noise_mask`** (reads it and passes it to `comfy.sample.sample`;
  re-interpolates it when upscaling) — verified in `anima_ksampler_nodes.py`.
- Inpaint/outpaint-only run: BASE false (blocks base + everything after it), INPAINT/OUTPAINT true.
- Built by a script that copies proven serialized nodes and validates: 104 links type-checked,
  no unconnected required sockets, no node/group overlaps. Widget orders were taken from each
  pack's `INPUT_TYPES` at the pinned commit (seed widgets get a `control_after_generate` value).
- **Open risks**: (1) Impact detailers on the Anima/Qwen model are model-agnostic and support
  16-ch latents but are **untested on Anima** — fallback is `ForbiddenVisionFaceProcessorIntegrated`
  (works on this stack). (2) Easy-Use / Impact JS might add or reorder widgets vs. what was
  serialized — check widget values on first open. (3) Subpack whitelist (below) must be present.

### workflow_english_xyplot.json (Easy-Use XY grid, not yet queue-tested)
6 nodes: `easy diffusionModelLoader` (miaomiao + qwen_image_vae + qwen_3_06b_base) →
`easy XYPlotAdvanced` (X = `easy XYInputs: CFG Scale` 5→9, Y = `easy XYInputs: Steps` 15→25) →
`easy fullkSampler` (euler/simple, Save) + a READ ME note with the manual Easy-Use install
command. The sampler reads `pipe.loader_settings["xyplot"]` (Easy-Use `samplers.py`). XY packs
only plot through their own sampler, so this is a separate workflow by design.

## HaDeS-Anima-Suite (Devildonia) — verified notes

- 25 nodes for the Anima family (MiniTrainDIT + Qwen3-0.6B + llm_adapter + 16-ch Wan 2.1 VAE):
  loaders (validate headers: reject the 64-ch Qwen-Image 2.1 VAE and non-1024-dim encoders),
  model/CLIP/LoRA mergers, LoRA extractor/resizer/block-weight, model saver, Prompt Studio +
  Artist/Character picker (local catalog), NAG, single / dual / triple-pass samplers,
  corner-mark removal, metadata, telemetry. Deps: `safetensors`, `scipy`. MIT.
- LoRA nodes carry **CLIP through** (unlike Anima-Tools' MODEL-only loader); the clip-side
  only matters if the LoRA'd CLIP feeds the prompt encoder. `HaDeSAnimaPredictiveMultiLoraLoader`
  = up to 4 LoRAs; `HaDeSAnimaLoraBlockWeight` = per-block.
- `HaDeSAnimaDualPassKSampler` optional `model_pass2` = per-pass LoRA split (replaces the
  ComfySwitch Stack_1/Stack_2 machinery). Outputs `final_latent`, `pass1_latent`,
  `decoded_image` (if `vae` connected), `info`.
- No detailer, no upscale-model node, no inpaint crop/stitch — those come from Impact,
  SeedVR2 core nodes and Inpaint-CropAndStitch.

## Detection models for detailers (verified 2026-12)

- **BBOX** = rectangle (crop + re-render the box; fine for faces/hands). **SEGM** = shaped
  mask (tighter, better blending; eyes/hair/body/clothes).
- Bingsu `adetailer` (2D + realistic): `face_yolov9c.pt` (best face, mAP50 0.748),
  `hand_yolov9c.pt` (0.810), `person_yolov8m-seg.pt`, `deepfashion2_yolov8s-seg.pt`.
- Anzhc `Anzhcs_YOLOs` (anime specialist): `Anzhc Eyes -seg-hd.pt`,
  `Anzhc Face seg 640 v4 y11n.pt` (newest face, yolo11), `Anzhc HeadHair seg y8m.pt`, …
- AnimaV10 used `face_yolov9c`, `hand_yolov9c`, `ForbiddenVision_face_segment_v1`,
  `ntd11_anime_nsfw_segm_v5-variant1`.
- Folders: `models/ultralytics/bbox`, `models/ultralytics/segm`, `models/sams`.
- **Subpack whitelist**: `.pt` yolo pickles fail torch `weights_only` loading unless their
  **basename** is in `user/default/ComfyUI-Impact-Subpack/model-whitelist.txt`.
  `setup_anima.sh` writes exactly the three it downloads.
- Ultralytics **8.3.217** changed mask handling and broke Anzhc masks in the A1111 ADetailer
  extension (fixed there later). If segm masks look wrong, try `ultralytics<=8.3.216`.

## Pause / confirm gates ("chooser" nodes)

A chooser node **halts the run at a preview** until you pick/approve images. Options:
`Image Filter` (cg-image-filter — used here, DOM popup), `easy imageChooser` (Easy-Use — failed on the box: blank node, no buttons), `cg-image-picker` (**deprecated**),
its successor `cg-image-filter` (chrisgoringe), `image-chooser-classic`. You can't change
other widgets while paused. Alternative without a pause: toggle-gating (run base only,
then enable the next stage and re-queue) — that's how AnimaV10 gated.

## Reference: AnimaAdvancedV10.json (retired, kept in repo)

Rich SDXL-era workflow: "Control Center" with 2× Fast Groups Bypasser, Face/Eyes/Hand/NSFW
ADetailers (UltralyticsDetectorProvider + SAMLoader + DetailerForEach / FaceDetailerPipe),
SAM 3.1 "Any Detailer", 9 Image Comparers, Ultimate SD Upscaler, regional prompting,
ControlNet LLLite, CLIP NegPip, many post-FX groups. Use it as a UX reference; its
ControlNet/NegPip parts don't apply to Anima.

## LoRA stacks & the dual-pass split (animatools / original graph)

**LoraStack_1** (node 72) writes `[Pipeline]Model_Lora_1` / `Clip_Lora_1`; **LoraStack_2**
(node 243) writes `…_Lora_2`. The DualSampler (node 701) picks each pass's model with a
`ComfySwitchNode` driven by that pass's "Use LoraStack_2" boolean:
- Pass 1 (node 1010) `value=false` → Stack_1; Pass 2 (node 1026) `value=true` → Stack_2 (on purpose).
- Put pass-1 LoRAs in Stack_1, pass-2 LoRAs in Stack_2; set 1026 back to `false` for "same
  LoRAs both passes". Single mode ignores this.
- Two checkpoints (one per pass) must share the Anima family (qwen_3_06b_base + qwen_image_vae).

## Line style without a LoRA

The Bold / Line-Thickness-Tweaker LoRAs are sliders (no trigger words; **negative strength =
thinner lines**). Via prompt: `no lineart` (closest single tag), a medium tag
(`watercolor (medium)`, `colored pencil (medium)`, `pastel (medium)`, `marker (medium)`),
`sketch`, `faux traditional media`, `soft shading`, `pale color`/`muted colors`, `thin lineart`;
negatives `thick lineart`, `bold lines`, `heavy outlines`, `thick outline`, `high contrast`,
`dark outline`. Tags change the whole render; the LoRA at low strength is the precise tool.
Lower CFG also softens edges.

## Repo files

- `setup_anima.sh` — the single deploy. `all | nodes | models | workflows`.
- `workflow_english_animatools.json` — Aaalice graph with Anima-Tools (shipped).
- `workflow_english_hades.json` — HaDeS rebuild (shipped).
- `workflow_english_xyplot.json` — XY parameter grid (shipped).
- `workflow_english.json` — original Aaalice + LoraManager + A-panel (kept, not shipped).
- `setup_anima_advanced.sh`, `AnimaAdvancedV10*.json`, `workflow_english_bgcomposite.json`,
  `PromptSwitch_EN.json` — retired; reference only.

## Runbook — when a boot breaks

1. **Grab the right log**: `comfyui_18188.log` (not 11404).
2. **UI stuck "loading from tunnel"** = `/.provisioning` never cleared or the tunnel. From the
   box: `rm -f /.provisioning && supervisorctl restart comfyui api-wrapper`.
3. **Restart ComfyUI**: `supervisorctl restart comfyui api-wrapper` (or `restart all`).
   After restarting / updating nodes, **hard-refresh the browser** — "I see nothing" after a
   Manager update was browser cache, not a dead server.
4. **Kill / restart the instance**: `vastai stop instance $CONTAINER_ID` / `vastai destroy …`.
5. **LoRA "FileNotFoundError"** → the download name must match exactly (e.g.
   `Anima Bold v1.safetensors`). Fix the civitai line in `setup_anima.sh`.
6. **"missing loras/text" / "resolution_json required" / A-icon gone** → a pin slipped.
7. **Re-download deleted LoRAs**: `cd models/loras` and re-run the `civitai_lora` lines
   (`-OJ --remote-header-name` won't overwrite existing files).
8. **DLSS / NvidiaUpscale** is Windows/RTX-desktop only — leave muted, not installed.
9. **animatools `StringConcatenate` → "expected str instance, NoneType found"** (base OK, but
   latent-upscale / dual-sampler / face-refine / SeedVR2 crash). A *direct* GetNode of an
   empty channel returns `""`; the culprit is the `ComfySwitchNode` between each per-pass
   `Get_[Prompt]LoraTrigger_*` and its append-trigger concat — its `switch` bool is an
   **unconnected subgraph input (`-10:20`)**, so it emits `None`. Fix (done, `548eea4`):
   repoint each concat's output consumer to that subgraph's `Get_[Prompt]FinalPositive`,
   orphaning concat+switch+trigger Gets (ComfyUI prunes orphans). Also repointed Face-Refine
   Metadata Overwrite (1350) `loras` past switch 1360. Re-derive: find every live
   `StringConcatenate` whose input traces through a `ComfySwitchNode` to a dead-channel Get.
10. **Load an updated workflow without a terminal**: download the JSON (from chat or
    `raw.githubusercontent.com/K-Abdullah-dev/Comfy/main/<file>`), then ComfyUI
    *Workflows → Open* or drag it onto the canvas. With a terminal:
    `curl -fL -o /workspace/ComfyUI/user/default/workflows/<file> https://raw.githubusercontent.com/K-Abdullah-dev/Comfy/main/<file>`.
11. **Install a pinned pack by hand** (e.g. Easy-Use) without rebooting:
    `cd /workspace/ComfyUI/custom_nodes && git clone <url> && cd <dir> && git checkout <sha> && /venv/main/bin/python -m pip install -r requirements.txt && supervisorctl restart comfyui api-wrapper`.
12. **hades detailer can't load a .pt ("UNSAFE LOAD BLOCKED")** → add the file's basename to
    `user/default/ComfyUI-Impact-Subpack/model-whitelist.txt`, re-queue.
13. **hades detailer errors on the Anima model** → swap that stage's FaceDetailer for
    `ForbiddenVisionFaceProcessorIntegrated` (already installed, known to work on Anima).
14. **`invalid prompt: missing_node_type … Node '<title>' has no class_type`** → a frontend-only
    node (e.g. rgthree Fast Groups Bypasser) got sent to the server. Delete that node and re-queue.
15. **Confirm gate shows nothing / run stuck at the gate** → press ✕ to cancel; bypass the gate node to
    run straight through. The shipped gate is cg-image-filter's popup; if no popup appears, check the
    pack loaded (`grep -i image.filter comfyui_18188.log`).

## Open items

- First real boot of `workflow_english_hades.json` and `workflow_english_xyplot.json`:
  queue each stage, report errors, fix.
- Optional: slim models the template auto-downloads (krea2 ~13.5 GB etc.) to speed boots.
- When a boot is fully clean end-to-end, freeze the remaining unpinned pieces.
