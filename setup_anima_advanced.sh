#!/usr/bin/env bash
# ============================================================================
#  AnimaAdvancedV10 workflow — FRESH-BOX ONE-SHOT SETUP (no persistent volume)
#  Base: Anima v1.0 (anima_baseV10) + Qwen encoder/VAE
#  Adds: face/hand/eye detailing (Impact), ControlNet-LLLite, Ultimate SD Upscale,
#        SAM 3.1 + SAM ViT-B, Remacri upscaler.
#
#  Run on a fresh Vast ComfyUI-template instance (via PROVISIONING_SCRIPT, or by hand).
#  Idempotent: present files are skipped; a re-run resumes.
#
#  SET ON THE BOX (never hard-code):
#    export COMFY_ROOT=/workspace/ComfyUI
#    export CIVITAI_TOKEN=xxxx        # for the CivitAI detector pack (see bottom)
#    export HF_TOKEN=hf_xxx           # optional, faster/resumable HF
#
#  USAGE: bash setup_anima_advanced.sh [all|nodes|models]
# ============================================================================
set -uo pipefail
COMFY_ROOT="${COMFY_ROOT:-/workspace/ComfyUI}"
WHAT="${1:-all}"
HF_AUTH=(); [ -n "${HF_TOKEN:-}" ] && HF_AUTH=(--header "Authorization: Bearer ${HF_TOKEN}")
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

fetch () {  # $1 url  $2 dest
  local url="$1" dest="$2"; mkdir -p "$(dirname "$dest")"
  if [ -s "$dest" ]; then echo "  SKIP (exists): ${dest#$COMFY_ROOT/}"; return 0; fi
  echo "  GET: ${dest#$COMFY_ROOT/}"
  if ! curl "${CURL_OPTS[@]}" -C - "${HF_AUTH[@]}" -o "$dest" "$url"; then
    echo "  !! FAILED: ${dest#$COMFY_ROOT/}"; rm -f "$dest"; FAILS+=("$dest"); fi
}
civitai_find () {  # $1 civitai model id  $2 exact filename to match  $3 dest
  # Resolves the file's download URL from the CivitAI API at runtime (no hardcoded
  # version/file ids that go stale), then downloads it with the token.
  local mid="$1" fname="$2" dest="$3"
  if [ -z "${CIVITAI_TOKEN:-}" ]; then
    echo "  !! CIVITAI_TOKEN not set — skipping $fname"; FAILS+=("$dest (no token)"); return 1; fi
  mkdir -p "$(dirname "$dest")"
  if [ -s "$dest" ]; then echo "  SKIP (exists): ${dest#$COMFY_ROOT/}"; return 0; fi
  echo "  RESOLVE (civitai model $mid): $fname"
  local durl
  durl=$(curl -sL "${API_OPTS[@]}" "https://civitai.com/api/v1/models/${mid}?token=${CIVITAI_TOKEN}" \
    | "$PY" -c "import sys,json;
d=json.load(sys.stdin); t='''$fname'''.lower(); u=''
for v in d.get('modelVersions',[]):
    for f in v.get('files',[]):
        if f.get('name','').lower()==t: u=f.get('downloadUrl','')
print(u)" 2>/dev/null)
  if [ -z "$durl" ]; then
    echo "  !! could not find '$fname' in CivitAI model $mid"; FAILS+=("$dest (not found in model $mid)"); return 1; fi
  local sep="?"; [[ "$durl" == *"?"* ]] && sep="&"
  if ! curl "${CURL_OPTS[@]}" -C - -o "$dest" "${durl}${sep}token=${CIVITAI_TOKEN}"; then
    echo "  !! FAILED: ${dest#$COMFY_ROOT/}"; rm -f "$dest"; FAILS+=("$dest"); fi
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

clone () {  # $1 repo url
  local url="$1" name dir; name="$(basename "$url" .git)"; dir="$COMFY_ROOT/custom_nodes/$name"
  if [ -d "$dir" ]; then echo "  SKIP (exists): $name"; return 0; fi
  echo "  CLONE: $name"
  # Abort a stalled clone (low-speed guard + 15-min hard cap) so it can't wedge provisioning.
  if GIT_HTTP_LOW_SPEED_LIMIT=2048 GIT_HTTP_LOW_SPEED_TIME=120 timeout 900 git clone --depth 1 "$url" "$dir"; then
    [ -f "$dir/requirements.txt" ] && { "${PIP[@]}" install -r "$dir/requirements.txt" || { echo "  !! reqs failed: $name"; FAILS+=("deps: $name"); }; }
    [ -f "$dir/install.py" ] && ( cd "$dir" && "$PY" install.py ) || true
  else echo "  !! clone failed: $url"; FAILS+=("node: $url"); fi
}

install_nodes () {
  say "Custom nodes (exact set from the workflow's declared sources)"
  mkdir -p "$COMFY_ROOT/custom_nodes"
  echo "  Installing shared deps (opencv, piexif, etc.) into: $PY"
  "${PIP[@]}" install opencv-python-headless piexif numpy pillow scipy || echo "  !! shared deps hiccup"
  clone https://github.com/ltdrdata/ComfyUI-Manager
  clone https://github.com/pythongosssss/ComfyUI-Custom-Scripts
  clone https://github.com/yolain/ComfyUI-Easy-Use
  clone https://github.com/alexopus/ComfyUI-Image-Saver
  clone https://github.com/ltdrdata/ComfyUI-Impact-Pack
  clone https://github.com/ltdrdata/ComfyUI-Impact-Subpack
  clone https://github.com/kijai/ComfyUI-KJNodes
  clone https://github.com/willmiao/ComfyUI-Lora-Manager
  clone https://github.com/pamparamm/ComfyUI-ppm
  clone https://github.com/Fannovel16/comfyui_controlnet_aux
  clone https://github.com/rgthree/rgthree-comfy
  clone https://github.com/ssitu/ComfyUI_UltimateSDUpscale
  # Pose/tag picker (AnimaAdvancedV10_PosePicker.json alternate): PromptSwitch + WAS Text List nodes
  clone https://github.com/Boba-svg/ComfyUI-PromptSwitch
  clone https://github.com/WASasquatch/was-node-suite-comfyui
  # NOTE: the workflow also references RTXVideoSuperResolution (NVIDIA RTX-desktop /
  # Windows DLSS). It does NOT run on a Linux cloud GPU, so it's intentionally skipped.
  # Self-heal: ensure every cloned node's deps are in the venv even on a re-run
  # (clone() skips already-present dirs, so it wouldn't reinstall their requirements).
  echo "  Ensuring all custom-node requirements are in the venv"
  for r in "$COMFY_ROOT"/custom_nodes/*/requirements.txt; do
    [ -f "$r" ] && "${PIP[@]}" install -r "$r" >/dev/null 2>&1 || true
  done
  echo "  (Anything still missing: ComfyUI-Manager -> Install Missing Custom Nodes.)"
}

install_workflows () {
  say "Workflows — drop into ComfyUI's panel folder (user/default/workflows)"
  # The workflow sidebar reads this folder; PROVISIONING_COMFYUI_WORKFLOWS is meant to
  # fill it, but if that env var isn't set the panel is empty. Do it here so it always works.
  local wdir="$COMFY_ROOT/user/default/workflows" base="https://raw.githubusercontent.com/K-Abdullah-dev/Comfy/main"
  mkdir -p "$wdir"
  for wf in AnimaAdvancedV10.json AnimaAdvancedV10_PosePicker.json; do
    echo "  GET: workflows/$wf"
    if ! curl -sL "${API_OPTS[@]}" -o "$wdir/$wf" "$base/$wf"; then
      echo "  !! FAILED: workflows/$wf"; FAILS+=("workflow $wf"); fi
  done
}

install_models () {
  say "Base model — Anima v1.0 + Qwen encoder/VAE (HuggingFace)"
  # workflow loads it as anima_baseV10.safetensors; HF ships it as anima-preview.safetensors -> rename
  fetch "https://huggingface.co/circlestone-labs/Anima/resolve/main/split_files/diffusion_models/anima-preview.safetensors" \
        "$COMFY_ROOT/models/diffusion_models/anima_baseV10.safetensors"
  fetch "https://huggingface.co/circlestone-labs/Anima/resolve/main/split_files/text_encoders/qwen_3_06b_base.safetensors" \
        "$COMFY_ROOT/models/text_encoders/qwen_3_06b_base.safetensors"
  fetch "https://huggingface.co/circlestone-labs/Anima/resolve/main/split_files/vae/qwen_image_vae.safetensors" \
        "$COMFY_ROOT/models/vae/qwen_image_vae.safetensors"

  say "LoRA (CivitAI — need CIVITAI_TOKEN)"
  civitai_lora 2959007 2838381   # urn:air:anima:lora:civitai:1252497@2959007+2838381
  civitai_lora 3191697 3072447   # urn:air:anima:lora:civitai:2828738@3191697+3072447
  civitai_lora 3062688 2941284   # urn:air:anima:lora:civitai:2724933@3062688+2941284
  civitai_lora 3202009 3083294   # urn:air:anima:lora:civitai:1979448@3202009+3083294
  civitai_lora 3184772 3065310   # bold enhancer | urn:air:anima:lora:civitai:2823195@3184772+3065310
  civitai_lora 3188441 3069074   # urn:air:anima:lora:civitai:2826118@3188441+3069074

  say "SAM models"
  fetch "https://huggingface.co/Comfy-Org/sam3.1/resolve/main/checkpoints/sam3.1_multiplex_fp16.safetensors" \
        "$COMFY_ROOT/models/checkpoints/sam3.1_multiplex_fp16.safetensors"
  fetch "https://dl.fbaipublicfiles.com/segment_anything/sam_vit_b_01ec64.pth" \
        "$COMFY_ROOT/models/sams/sam_vit_b_01ec64.pth"

  say "Upscaler — Remacri"
  fetch "https://huggingface.co/FacehugmanIII/4x_foolhardy_Remacri/resolve/main/4x_foolhardy_Remacri.pth" \
        "$COMFY_ROOT/models/upscale_models/4x_foolhardy_Remacri.pth"

  say "Detectors — face/hand (Bingsu adetailer)"
  fetch "https://huggingface.co/Bingsu/adetailer/resolve/main/face_yolov9c.pt" \
        "$COMFY_ROOT/models/ultralytics/bbox/face_yolov9c.pt"
  fetch "https://huggingface.co/Bingsu/adetailer/resolve/main/hand_yolov9c.pt" \
        "$COMFY_ROOT/models/ultralytics/bbox/hand_yolov9c.pt"

  say "ControlNet-LLLite (HuggingFace, Comfy-Org)"
  fetch "https://huggingface.co/Comfy-Org/Anima-LLLite/resolve/main/model_patches/anima-lllite-any-test-like-v2.safetensors" \
        "$COMFY_ROOT/models/model_patches/anima-lllite-any-test-like-v2.safetensors"

  say "Eye detector — Eyeful v2 Individual (HuggingFace mirror, no token)"
  # CivitAI 178518 now ships this as a .zip (so the old civitai_find by .pt name failed).
  # MidnightRunner mirrors the raw .pt under the original name — token-free and reliable.
  fetch "https://huggingface.co/MidnightRunner/Ultralytics/resolve/main/bbox/Eyeful_v2-Individual.pt" \
        "$COMFY_ROOT/models/ultralytics/bbox/Eyeful_v2-Individual.pt"

  say "Anime segmentation (CivitAI — need CIVITAI_TOKEN)"
  # anime nsfw detection / adetailer all-in-one — CivitAI model 1313556
  civitai_find 1313556 "ntd11_anime_nsfw_segm_v5-variant1.pt" \
        "$COMFY_ROOT/models/ultralytics/segm/ntd11_anime_nsfw_segm_v5-variant1.pt"
}

echo "ComfyUI root : $COMFY_ROOT"
echo "CivitAI token: $([ -n "${CIVITAI_TOKEN:-}" ] && echo set || echo 'NOT set')"
echo "HF token     : $([ -n "${HF_TOKEN:-}" ] && echo set || echo 'NOT set')"
case "$WHAT" in
  nodes)     install_nodes ;;
  models)    install_models ;;
  workflows) install_workflows ;;
  all)       install_nodes; install_models; install_workflows ;;
  *) echo "usage: bash setup_anima_advanced.sh [all|nodes|models|workflows]"; exit 2 ;;
esac

# Finalize: guarantee the UI comes up. The Vast template keeps ComfyUI + api-wrapper
# PAUSED while /.provisioning exists; if any earlier step had wedged, the page would
# "load forever". Clearing the flag and (re)starting the paused services unblocks it,
# even when some downloads are still listed under "need attention".
if [ "$WHAT" != "models" ]; then
  rm -f /.provisioning 2>/dev/null || true
  if command -v supervisorctl >/dev/null 2>&1; then
    say "Starting ComfyUI + api-wrapper"
    supervisorctl update >/dev/null 2>&1 || true
    supervisorctl restart comfyui api-wrapper >/dev/null 2>&1 \
      || supervisorctl start comfyui api-wrapper >/dev/null 2>&1 \
      || supervisorctl restart all >/dev/null 2>&1 \
      || echo "  (start via Instance Portal if needed)"
  fi
fi
echo ""
if [ ${#FAILS[@]} -gt 0 ]; then
  say "${#FAILS[@]} item(s) need attention"; for f in "${FAILS[@]}"; do echo "  - ${f#$COMFY_ROOT/}"; done
fi
say "Done. Load AnimaAdvancedV10.json in ComfyUI."
