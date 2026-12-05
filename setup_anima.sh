#!/usr/bin/env bash
# ============================================================================
#  Aaalice Anima workflow — FRESH-BOX ONE-SHOT SETUP (no persistent volume)
#  Base models: SilvermoonMix Anima Turbo  +  MiaoMiao Harem (Anima)
#  Features:    SeedVR2 upscale + Face refine + Interrogation.  No Flux inpaint.
#
#  Run this on a brand-new rented instance (via PROVISIONING_SCRIPT, or by hand).
#  When it finishes, every model and custom node is in place and ComfyUI is
#  (re)started with the workflow dropped into the panel. No persistent volume:
#  a fresh box re-downloads everything (within one box, a re-run resumes/skips).
#
#  HARDENED so provisioning can't wedge the UI: every download is time-bounded,
#  and the finalize step ALWAYS clears /.provisioning and restarts ComfyUI +
#  api-wrapper, even if some items failed — so the page can't "load forever".
#
#  SET THESE ON THE BOX (never hard-coded in the file):
#    export COMFY_ROOT=/workspace/ComfyUI       # your ComfyUI dir
#    export CIVITAI_TOKEN=xxxxxxxx              # CivitAI API key (base models + LoRAs)
#    export HF_TOKEN=hf_xxx                     # optional, faster/resumable HF
#
#  USAGE: bash setup_anima.sh [all|nodes|models|workflows]
# ============================================================================
set -uo pipefail

COMFY_ROOT="${COMFY_ROOT:-/workspace/ComfyUI}"
WHAT="${1:-all}"
HF_AUTH=();  [ -n "${HF_TOKEN:-}" ]     && HF_AUTH=(--header "Authorization: Bearer ${HF_TOKEN}")
FAILS=()
say(){ echo -e "\n=== $* ==="; }

# Pip must install into the ComfyUI venv, not whatever python the provisioning
# shell happens to be (the Vast template activates /venv/main only AFTER the
# provisioning script runs, so a bare `pip` lands in the wrong env -> cv2/piexif
# "No module named" at ComfyUI start).
if   [ -x /venv/main/bin/python ];                                  then PY=/venv/main/bin/python
elif [ -n "${VIRTUAL_ENV:-}" ] && [ -x "$VIRTUAL_ENV/bin/python" ]; then PY="$VIRTUAL_ENV/bin/python"
elif [ -x "$COMFY_ROOT/../venv/bin/python" ];                      then PY="$COMFY_ROOT/../venv/bin/python"
else PY="$(command -v python3 || command -v python)"; fi
PIP=("$PY" -m pip)
echo "Python for pip: $PY"

# Download hardening: a stalled transfer must never wedge provisioning forever
# (that leaves /.provisioning set, so ComfyUI stays paused and the UI never opens).
# Big files: abort only if the speed stays under 2 KB/s for 120s, then retry (resumes with -C -).
CURL_OPTS=(--fail -L --connect-timeout 30 --speed-limit 2048 --speed-time 120 --retry 5 --retry-delay 5 --retry-connrefused)
# Small API/metadata calls: short, bounded, a couple of retries.
API_OPTS=(--fail --connect-timeout 15 --max-time 45 --retry 2 --retry-delay 3)

# This one deploy ships the workflow variants into ComfyUI so you pick in the UI with no
# Vast env changes: workflow_english_animatools.json (the main workflow — LoraManager
# swapped for Anima-Tools; prompt tooling replaced by Anima-Tools pickers) and
# workflow_english_xyplot.json (A1111-style XY parameter grid via Easy-Use, on the same
# MiaoMiao/Anima base) and workflow_english_hades.json (HaDeS-Anima-Suite core + confirm gate,
# face/eyes/hands detailers, SeedVR2, inpaint/outpaint, one-panel stage toggles). workflow_english.json (Aaalice + LoraManager + A-panel) is kept in
# the repo but NO LONGER shipped — it's the unstable variant. The old bg-composite +
# pose-selector startup paths were retired. See CLAUDE.md.

# ---- generic HF / direct fetch: skip if present, resume, hard-fail clean ----
fetch () {
  local url="$1" dest="$2"; mkdir -p "$(dirname "$dest")"
  if [ -s "$dest" ]; then echo "  SKIP (exists): ${dest#$COMFY_ROOT/}"; return 0; fi
  echo "  GET: ${dest#$COMFY_ROOT/}"
  if ! curl "${CURL_OPTS[@]}" -C - "${HF_AUTH[@]}" -o "$dest" "$url"; then
    echo "  !! FAILED: ${dest#$COMFY_ROOT/}"; rm -f "$dest"; FAILS+=("$dest")
  fi
}

# ---- CivitAI fetch: requires $CIVITAI_TOKEN, appended as ?token= at runtime --
civitai () {   # $1 = civitai download URL (may already have ?fileId=...)  $2 = dest
  local url="$1" dest="$2"
  if [ -z "${CIVITAI_TOKEN:-}" ]; then
    echo "  !! CIVITAI_TOKEN not set — cannot fetch ${dest#$COMFY_ROOT/}"
    echo "     export CIVITAI_TOKEN=... (CivitAI -> Account -> API Keys) and re-run."
    FAILS+=("$dest (no token)"); return 1
  fi
  mkdir -p "$(dirname "$dest")"
  if [ -s "$dest" ]; then echo "  SKIP (exists): ${dest#$COMFY_ROOT/}"; return 0; fi
  local sep="?"; [[ "$url" == *"?"* ]] && sep="&"
  echo "  GET (civitai): ${dest#$COMFY_ROOT/}"
  if ! curl "${CURL_OPTS[@]}" -C - -o "$dest" "${url}${sep}token=${CIVITAI_TOKEN}"; then
    echo "  !! FAILED: ${dest#$COMFY_ROOT/}"; rm -f "$dest"; FAILS+=("$dest")
  fi
}

civitai_lora () {  # $1 version_id  $2 file_id  -> models/loras/ with the real filename
  local vid="$1" fid="$2" dir="$COMFY_ROOT/models/loras"
  if [ -z "${CIVITAI_TOKEN:-}" ]; then
    echo "  !! CIVITAI_TOKEN not set — skipping LoRA $vid"; FAILS+=("lora $vid (no token)"); return 1; fi
  mkdir -p "$dir"
  local dl="https://civitai.com/api/download/models/${vid}?fileId=${fid}&token=${CIVITAI_TOKEN}"
  # Resolve the real filename from the version API — with retries, because during
  # early boot this endpoint sometimes returns empty and all LoRAs "fail to resolve".
  local info name tries=0
  while [ $tries -lt 4 ]; do
    info=$(curl -sL --connect-timeout 15 --max-time 45 "https://civitai.com/api/v1/model-versions/${vid}?token=${CIVITAI_TOKEN}")
    name=$(printf '%s' "$info" | "$PY" -c "import sys,json
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
fid='$fid'; n=''
for f in d.get('files',[]):
    if str(f.get('id'))==fid: n=f.get('name','')
if not n and d.get('files'): n=d['files'][0].get('name','')
print(n)" 2>/dev/null)
    [ -n "$name" ] && break
    tries=$((tries+1)); echo "  .. version API empty for $vid, retry $tries/4"; sleep 3
  done
  if [ -n "$name" ]; then
    local dest="$dir/$name"
    if [ -s "$dest" ]; then echo "  SKIP (exists): loras/$name"; return 0; fi
    echo "  GET (civitai lora): loras/$name"
    if curl "${CURL_OPTS[@]}" -C - -o "$dest" "$dl"; then return 0; fi
    echo "  !! direct GET failed for loras/$name — trying server filename"; rm -f "$dest"
  else
    echo "  !! name unresolved (version $vid) after retries — downloading via server filename"
  fi
  # Fallback: let curl name the file from the Content-Disposition header (no version API needed).
  if ( cd "$dir" && curl "${CURL_OPTS[@]}" -OJ --remote-header-name "$dl" ); then
    echo "  OK (server-named): lora version $vid"; return 0; fi
  echo "  !! FAILED: lora version $vid"; FAILS+=("lora $vid"); return 1
}

clone () {
  # clone <url> [ref]   -> ref is an optional tag or commit SHA to PIN to.
  # Pinning matters: this workflow + the Aaalice A-panel were authored against a
  # specific era of these packs (~2026-08-21). Booting the packs' default branch
  # pulls newer versions whose node interfaces have drifted, which crashes the
  # Lora Loader and kills the A-panel icon. Pins freeze the stack so every boot
  # is identical. See CLAUDE.md "Pinned versions" for the why behind each ref.
  local url="$1" ref="${2:-}" name dir; name="$(basename "$url" .git)"; dir="$COMFY_ROOT/custom_nodes/$name"
  local ok=0
  # If a copy already exists (the Vast image ships several custom nodes, incl. LoraManager):
  #   - unpinned pack -> keep it, SKIP.
  #   - PINNED pack   -> force it to the exact ref; do NOT trust the image's version, because
  #     a drifted LoraManager/Aaalice is exactly what breaks the workflow (loras/text, etc.).
  if [ -d "$dir" ]; then
    if [ -z "$ref" ]; then echo "  SKIP (exists): $name"; return 0; fi
    if ( cd "$dir" && git rev-parse --git-dir >/dev/null 2>&1 \
         && GIT_HTTP_LOW_SPEED_LIMIT=2048 GIT_HTTP_LOW_SPEED_TIME=120 timeout 900 git fetch --depth 1 -q origin "$ref" \
         && git checkout -q FETCH_HEAD ); then
      echo "  RE-PINNED (existing): $name @ $ref"; ok=1
    else
      echo "  existing $name can't be pinned to $ref — re-cloning"; rm -rf "$dir"
    fi
  fi
  [ "$ok" = 1 ] && { [ -f "$dir/requirements.txt" ] && { "${PIP[@]}" install -r "$dir/requirements.txt" || { echo "  !! requirements failed: $name"; FAILS+=("deps: $name"); }; }; [ -f "$dir/install.py" ] && ( cd "$dir" && "$PY" install.py ) || true; return 0; }
  echo "  CLONE: $name${ref:+ @ $ref}"
  # Abort a stalled transfer (low-speed guard + 15-min hard cap) so it can't wedge provisioning.
  if [ -n "$ref" ]; then
    # Pinned: shallow-fetch the exact tag/commit (GitHub allows fetch-by-SHA), no full history.
    mkdir -p "$dir"
    if ( cd "$dir" && git init -q && git remote add origin "$url" \
         && GIT_HTTP_LOW_SPEED_LIMIT=2048 GIT_HTTP_LOW_SPEED_TIME=120 timeout 900 git fetch --depth 1 -q origin "$ref" \
         && git checkout -q FETCH_HEAD ); then ok=1; else rm -rf "$dir"; fi
  fi
  if [ "$ok" = 0 ]; then
    if GIT_HTTP_LOW_SPEED_LIMIT=2048 GIT_HTTP_LOW_SPEED_TIME=120 timeout 900 git clone --depth 1 "$url" "$dir"; then
      [ -n "$ref" ] && echo "  !! could not pin $name to $ref — fell back to default branch (may drift!)"
      ok=1
    fi
  fi
  if [ "$ok" = 1 ]; then
    [ -f "$dir/requirements.txt" ] && { "${PIP[@]}" install -r "$dir/requirements.txt" || { echo "  !! requirements failed: $name"; FAILS+=("deps: $name"); }; }
    [ -f "$dir/install.py" ] && ( cd "$dir" && "$PY" install.py ) || true
  else echo "  !! clone failed (or timed out): $url"; FAILS+=("node: $url"); fi
}

install_nodes () {
  say "Custom nodes"
  mkdir -p "$COMFY_ROOT/custom_nodes"
  echo "  Installing shared deps (opencv, piexif, etc.) into: $PY"
  "${PIP[@]}" install opencv-python-headless piexif numpy pillow scipy || echo "  !! shared deps install hiccup"
  # --- exact pack list, derived from the workflow's declared node sources ---
  clone https://github.com/ltdrdata/ComfyUI-Manager            # GUI node/model manager
  clone https://github.com/Aaalice233/ComfyUI-Aaalice-Workflow-Hub 941a9ea08e60e3714f74382c605f5ae8b5b7ca9a  # Workflow Hub (pinned ~2026-08-31)
  clone https://github.com/Aaalice233/ComfyUI-Aaalice-Nodes    24a879a85d4da23a8875429324066129c6cb07df  # PromptSelector/QuickGroupManager/BooruGallery — PINNED to the workflow's newest node stamp (2026-08-21)
  clone https://github.com/Aaalice233/ComfyUI-Aaalice-Image-Picker 42df5d3bedf2155da679f078f31de1e7426a41de  # AaaliceImagePicker — PINNED to the workflow's stamp
  clone https://github.com/yawiii/ComfyUI-Prompt-Assistant     # PromptExpand, ImageCaptionNode
  clone https://github.com/willmiao/ComfyUI-Lora-Manager        v1.2.1  # Lora Loader (LoraManager) — PINNED v1.2.1: the version the workflow + A-panel were built on; main drifts and crashes
  clone https://github.com/LoganBooker/SesquiLSR               # SesquiLatentUpscale (dual-sampler base)
  clone https://github.com/harukimix/KreaSeedVarianceEnhancer  # KreaSeedVarianceEnhancer
  clone https://github.com/luxdelux7/ComfyUI-Forbidden-Vision  # face refine
  clone https://github.com/bedovyy/ComfyUI-WD-Timm-Tagger      # interrogation
  clone https://github.com/scraed/LanPaint                     # LanPaint sampler (multi-sampling inpaint)
  clone https://github.com/lquesada/ComfyUI-Inpaint-CropAndStitch  # InpaintCrop/Stitch
  clone https://github.com/ltdrdata/ComfyUI-Impact-Pack        e41e6cd7c01c078db657957c386a4a85254e01a0  # Impact Pack v9.5 (PINNED 2026-12-05): FaceDetailer + SAMLoader for the hades workflow's face/eyes/hands detailers; ImpactIfNone (needs cv2). Very active repo — pinned so it can't drift.
  clone https://github.com/ltdrdata/ComfyUI-Impact-Subpack     1.3.6     # Impact Subpack (PINNED tag 1.3.6): UltralyticsDetectorProvider — NOT part of Impact Pack itself; loads the yolo bbox/segm detectors
  clone https://github.com/kijai/ComfyUI-KJNodes               # SetNode/GetNode, ColorMatch, ModelPassThrough
  clone https://github.com/rgthree/rgthree-comfy               # Any Switch, Image Comparer
  clone https://github.com/nregret/Comfyui-Anima-Tools.git     0aeab65241893d9783946892c8b215f09f96ab27  # Anima-Tools (PINNED v3.4.2): artist/char/clothing/bg/pose pickers + Danbooru + own Multi LoRA Loader — used by the animatools workflow variant
  clone https://github.com/yolain/ComfyUI-Easy-Use             f141539dfea4e69ac742967d5380cf97d60c007d  # Easy-Use (PINNED 2026-11-20): drives workflow_english_xyplot.json — easy diffusionModelLoader (Anima/Qwen) + XYPlotAdvanced + fullkSampler for A1111-style parameter grids; also easy imageChooser (the hades workflow's "confirm base image" pause gate)
  clone https://github.com/chrisgoringe/cg-image-filter      51d00ab95624c1fcfe772be5920bdd41942c6732  # cg-image-filter 1.9.3 (PINNED 2026-11-03): 'Image Filter' = the hades workflow's confirm gate (DOM popup with Send/Cancel; Easy-Use imageChooser drew nothing on the box)
  clone https://github.com/Devildonia/HaDeS-Anima-Suite        3c0a60363fab44828270128f6180e9066342c904  # HaDeS Anima Suite v0.4.7 (PINNED 2026-11-03): Anima-native loaders, LoRA loader, Prompt Studio, single/dual-pass samplers — the core of workflow_english_hades.json
  # beta57 scheduler (beta, alpha=0.5 beta=0.7) for every KSampler dropdown — the animatools
  # DualSampler's pass 2 uses it. Repo-owned shim (same 3 lines RES4LYF uses), not all of RES4LYF.
  echo "  GET: custom_nodes/comfy_beta57 (repo shim)"
  mkdir -p "$COMFY_ROOT/custom_nodes/comfy_beta57"
  if ! curl -sL "${API_OPTS[@]}" -o "$COMFY_ROOT/custom_nodes/comfy_beta57/__init__.py" \
       "https://raw.githubusercontent.com/K-Abdullah-dev/Comfy/main/nodes/comfy_beta57/__init__.py"; then
    echo "  !! FAILED: beta57 shim"; FAILS+=("beta57 scheduler shim"); fi
  # NOTE: the workflow also references nvidia-rtx-vsr-pro / storyAura/DLSS5-Comfyui
  # (the "NvidiaUpscale" group). Those are Windows + RTX-desktop DLSS nodes and do NOT
  # run on a Linux cloud GPU, so they are intentionally NOT installed. Leave that group
  # muted/bypassed in the workflow; everything else works without it.
  # Self-heal: ensure every cloned node's deps are in the venv even on a re-run
  # (clone() skips already-present dirs, so it wouldn't reinstall their requirements).
  echo "  Ensuring all custom-node requirements are in the venv"
  for r in "$COMFY_ROOT"/custom_nodes/*/requirements.txt; do
    [ -f "$r" ] && "${PIP[@]}" install -r "$r" >/dev/null 2>&1 || true
  done
  # Lora-Manager first-run gate: by default it holds the library scan until you confirm
  # a welcome page, so with no persistent volume the node loads EMPTY every boot and needs
  # repeated refreshes. Pre-seed its settings (portable mode) to skip the gate -> it scans
  # on startup and the node populates on its own.
  local lm="$COMFY_ROOT/custom_nodes/ComfyUI-Lora-Manager"
  if [ -d "$lm" ]; then
    printf '%s\n' '{ "use_portable_settings": true, "initial_scan_completed": true }' > "$lm/settings.json"
    echo "  Lora-Manager first-run gate pre-cleared (scans on boot, no welcome-page wait)"
  fi
  echo "  (Any still-missing node: open ComfyUI-Manager -> Install Missing Custom Nodes.)"
}

install_workflows () {
  say "Workflow — drop into ComfyUI's panel folder (user/default/workflows)"
  local wdir="$COMFY_ROOT/user/default/workflows" base="https://raw.githubusercontent.com/K-Abdullah-dev/Comfy/main"
  mkdir -p "$wdir"
  # workflow_english.json (Aaalice + LoraManager + A-panel) is kept in the repo but NO LONGER
  # SHIPPED — it's the unstable variant. Ship the Anima-Tools main workflow + the XY-plot sweep.
  local wfs=(workflow_english_animatools.json workflow_english_xyplot.json workflow_english_hades.json)
  for wf in "${wfs[@]}"; do
    echo "  GET: workflows/$wf"
    if ! curl -sL "${API_OPTS[@]}" -o "$wdir/$wf" "$base/$wf"; then
      echo "  !! FAILED: workflows/$wf"; FAILS+=("workflow $wf"); fi
  done
}

# -------------------------------------------------------------------- models
install_models () {
  say "Base model — MiaoMiao Harem (Anima) — the workflow's SELECTED base (CivitAI)"
  # The Base Model Loader's top-level selection (node 167) is miaomiaoHaremAnima.safetensors
  # — the loader's internal anima-base-v1.0 is an overridden fallback that's never used.
  # CLIP qwen_3_06b_base + VAE qwen_image_vae (fetched below) are shared across the Anima family.
  # Alternate presets (anima-base-v1.0, Krea2-Turbo, Silvermoon, FLUX.2 Klein) are NOT pulled by
  # default — no persistent volume means that'd be 60GB+ re-downloaded each boot; grab the one
  # you want via ComfyUI-Manager / Workflow Hub if you switch the loader.
  civitai "https://civitai.com/api/download/models/3248362?fileId=3131298" \
          "$COMFY_ROOT/models/diffusion_models/miaomiaoHaremAnima.safetensors"

  say "LoRA (CivitAI — need CIVITAI_TOKEN)"
  civitai_lora 2959007 2838381   # urn:air:anima:lora:civitai:1252497@2959007+2838381
  civitai_lora 3191697 3072447   # urn:air:anima:lora:civitai:2828738@3191697+3072447
  civitai_lora 3062688 2941284   # urn:air:anima:lora:civitai:2724933@3062688+2941284
  civitai_lora 3202009 3083294   # urn:air:anima:lora:civitai:1979448@3202009+3083294
  # "Anima Bold v1" — the workflow's LoRA stack references this EXACT name, so download it
  # under that filename (explicit URL, more reliable than version-API name resolution).
  civitai "https://civitai.com/api/download/models/3184772?fileId=3065310" \
          "$COMFY_ROOT/models/loras/Anima Bold v1.safetensors"
  civitai_lora 3188441 3069074   # urn:air:anima:lora:civitai:2826118@3188441+3069074

  say "Shared text encoder + VAE (HuggingFace)"
  fetch "https://huggingface.co/circlestone-labs/Anima/resolve/main/split_files/text_encoders/qwen_3_06b_base.safetensors" \
        "$COMFY_ROOT/models/text_encoders/qwen_3_06b_base.safetensors"
  fetch "https://huggingface.co/Comfy-Org/Krea-2/resolve/main/vae/qwen_image_vae.safetensors" \
        "$COMFY_ROOT/models/vae/qwen_image_vae.safetensors"
  # Experimental anime-tuned Qwen-Image VAE (Celeste X1-Anima) — selectable in the VAELoader
  # to compare against the stock qwen_image_vae. CivitAI model-version 3491447.
  civitai "https://civitai.com/api/download/models/3491447?fileId=3401845" \
          "$COMFY_ROOT/models/vae/Celeste-X1_Anima-QwenImgVAE-BF16.safetensors"

  say "SeedVR2 upscale — 3B (the workflow's ACTIVE upscaler; 7B path is muted)"
  fetch "https://huggingface.co/Comfy-Org/SeedVR2/resolve/main/diffusion_models/seedvr2_3b_int8_convrot.safetensors" \
        "$COMFY_ROOT/models/diffusion_models/seedvr2_3b_int8_convrot.safetensors"
  fetch "https://huggingface.co/numz/SeedVR2_comfyUI/resolve/main/ema_vae_fp16.safetensors" \
        "$COMFY_ROOT/models/vae/ema_vae_fp16.safetensors"   # SeedVR2 VAE, loader expects this name

  say "Face refine — Forbidden Vision (HuggingFace, exact names)"
  for f in ForbiddenVision_face_detect_v1.pt \
           ForbiddenVision_face_segment_v1.safetensors \
           ForbiddenVision_neural_corrector_v1.safetensors; do
    fetch "https://huggingface.co/luxdelux7/ForbiddenVision_Models/resolve/main/$f" \
          "$COMFY_ROOT/models/forbidden_vision/$f"
  done

  say "Detailers (hades workflow) — yolo detectors + SAM for Impact FaceDetailer"
  # face/hands: Bingsu ADetailer v9c (best of their face/hand lines). eyes: Anzhc anime eyes seg
  # (a segm model also yields a bbox detector, so FaceDetailer can use it directly).
  fetch "https://huggingface.co/Bingsu/adetailer/resolve/main/face_yolov9c.pt" \
        "$COMFY_ROOT/models/ultralytics/bbox/face_yolov9c.pt"
  fetch "https://huggingface.co/Bingsu/adetailer/resolve/main/hand_yolov9c.pt" \
        "$COMFY_ROOT/models/ultralytics/bbox/hand_yolov9c.pt"
  fetch "https://huggingface.co/Anzhc/Anzhcs_YOLOs/resolve/main/Anzhc%20Eyes%20-seg-hd.pt" \
        "$COMFY_ROOT/models/ultralytics/segm/Anzhc Eyes -seg-hd.pt"
  fetch "https://dl.fbaipublicfiles.com/segment_anything/sam_vit_b_01ec64.pth" \
        "$COMFY_ROOT/models/sams/sam_vit_b_01ec64.pth"
  # Impact Subpack loads .pt files with torch weights_only; older yolo pickles fail that check
  # unless their BASENAME is listed in this whitelist. Only the three files fetched above, from
  # their known publishers, are listed — nothing else gets unsafe-loading.
  local wl="$COMFY_ROOT/user/default/ComfyUI-Impact-Subpack/model-whitelist.txt"
  mkdir -p "$(dirname "$wl")"; touch "$wl"
  for m in face_yolov9c.pt hand_yolov9c.pt "Anzhc Eyes -seg-hd.pt"; do
    grep -qxF "$m" "$wl" || echo "$m" >> "$wl"
  done
  echo "  Subpack whitelist: $(wc -l < "$wl") entr(ies) in ${wl#$COMFY_ROOT/}"

  say "Interrogation — WD Timm Tagger (HuggingFace, same subfolder)"
  TAG="$COMFY_ROOT/models/wd_taggers/pixai-tagger-v0.9-timm"
  for f in config.json model.safetensors selected_tags.csv; do
    fetch "https://huggingface.co/Bedovyy/pixai-tagger-v0.9-timm/resolve/main/$f" "$TAG/$f"
  done

  # The workflow's fallback / img2img LoadImage nodes reference an example image
  # (Aaalice_example.jpg) that isn't shipped. Without a file present those nodes
  # fail validation ("required media input has no file selected") and block Run,
  # even for plain txt2img. Drop in a neutral placeholder so they validate; the
  # user replaces it with a real image only when actually doing img2img.
  say "Placeholder input image (Aaalice_example.jpg)"
  mkdir -p "$COMFY_ROOT/input"
  if [ ! -s "$COMFY_ROOT/input/Aaalice_example.jpg" ]; then
    if "$PY" -c "from PIL import Image; Image.new('RGB',(832,1216),(127,127,127)).save('$COMFY_ROOT/input/Aaalice_example.jpg','JPEG')" 2>/dev/null; then
      echo "  placeholder ready"
    else
      echo "  (couldn't make placeholder; create input/Aaalice_example.jpg by hand if a LoadImage node complains)"
    fi
  else
    echo "  SKIP (exists)"
  fi
}

# -------------------------------------------------------------------- run
echo "ComfyUI root : $COMFY_ROOT"
echo "CivitAI token: $([ -n "${CIVITAI_TOKEN:-}" ] && echo set || echo 'NOT set')"
echo "HF token     : $([ -n "${HF_TOKEN:-}" ] && echo set || echo 'NOT set')"
case "$WHAT" in
  nodes)     install_nodes ;;
  models)    install_models ;;
  workflows) install_workflows ;;
  all)       install_nodes; install_models; install_workflows ;;
  *) echo "usage: bash setup_anima.sh [all|nodes|models|workflows]"; exit 2 ;;
esac

# -------------------------------------------------------------------- summary
echo ""
if [ ${#FAILS[@]} -gt 0 ]; then
  say "${#FAILS[@]} item(s) need attention (done items are skipped on a re-run)"
  for f in "${FAILS[@]}"; do echo "  - ${f#$COMFY_ROOT/}"; done
fi

# Finalize: guarantee the UI comes up. The Vast template keeps ComfyUI + api-wrapper
# PAUSED while /.provisioning exists; if any earlier step had wedged, the page would
# "load forever". Clearing the flag and (re)starting the paused services unblocks it,
# even when some downloads are still listed under "need attention". This runs
# unconditionally — it is NOT gated behind success, so a failed item can't leave
# the UI dark.
if [ "$WHAT" != "models" ]; then
  rm -f /.provisioning 2>/dev/null || true
  if command -v supervisorctl >/dev/null 2>&1; then
    say "Starting ComfyUI + api-wrapper"
    supervisorctl update >/dev/null 2>&1 || true
    supervisorctl restart comfyui api-wrapper >/dev/null 2>&1 \
      || supervisorctl start comfyui api-wrapper >/dev/null 2>&1 \
      || supervisorctl restart all >/dev/null 2>&1 \
      || echo "  (start via Instance Portal if needed)"
  else
    echo "Next: restart ComfyUI (Instance Portal -> restart comfyui, or: supervisorctl restart comfyui)"
  fi
fi
say "Done. In ComfyUI's Workflows panel, pick workflow_english_animatools.json (main, Anima-Tools), workflow_english_hades.json (HaDeS: confirm gate + detailers + SeedVR2 + inpaint/outpaint) or workflow_english_xyplot.json (XY parameter grid)."
