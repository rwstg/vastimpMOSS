#!/bin/bash
# =============================================================================
# ComfyUI provisioning script for Vast.ai (vastai/comfy template)
# Workflow: MOSS-Image SFT / Kromoss (int8 ConvRot) + Moss LoRAs
#
# Template environment variables:
#   CIVITAI_TOKEN  - required for the Civitai LoRAs
#   HF_TOKEN       - optional (only needed for gated/private HF repos)
#   CIVITAI_HOST   - optional, defaults to civitai.red (use civitai.com if needed)
#
# Re-runs are cheap: existing files are skipped.
# Log: /workspace/provision.log
# =============================================================================
set -uo pipefail

mkdir -p /workspace
exec > >(tee -a /workspace/provision.log) 2>&1
echo "=== Provisioning (MOSS) started: $(date) ==="

COMFY="/workspace/ComfyUI"
CIVITAI_HOST="${CIVITAI_HOST:-civitai.red}"
STATE_DIR="/workspace/.provision"
mkdir -p "$STATE_DIR"

# Use the ComfyUI venv if the template provides one
if [ -f /venv/main/bin/activate ]; then
    # shellcheck disable=SC1091
    source /venv/main/bin/activate
fi

# ---------------------------------------------------------------------------
# Resources
# ---------------------------------------------------------------------------

COMFY_ORG="https://huggingface.co/Comfy-Org/MOSS-Image/resolve/main"

# "target_dir|url"
HF_FILES=(
    "diffusion_models|${COMFY_ORG}/diffusion_models/moss_image_sft_int8_convrot.safetensors"
    "text_encoders|${COMFY_ORG}/text_encoders/qwen3.5_9b_w4a8_gptq.safetensors"
    "vae|${COMFY_ORG}/vae/flux2-vae_small.safetensors"
	# Live-preview decoder, used via the KJNodes "Model Preview Override" node
    "vae_approx|https://huggingface.co/AcademiaSD/TAE_Flux2_AcademiaSD/resolve/main/TAE_Flux2_AcademiaSD.safetensors"
)

# "name|civitai version ID"
CIVITAI_LORAS=(
    "[Moss] Amateur Slider|3454778"
    "[Moss] Mystic XXX|3422843"
    "Z-Cast: Glara H.|3415342"
    "Anus grip|3470241"	
    "Anal Assistant for Moss|3452026"	
    "EK's AIO Pose +NSFW|3429378"	
    "Cum! - (Facials, bodyshots, creampies)|3419412"	
    "Cumswap for Moss|3452004"	
    "PornMaster Moss Cum Slider|3429108"
    "Detailed Horse Penis|3436102"	
    "UltraReal - Moss, Krea2, Klein9b|3478360"	
    "Long legs slider|3468156"	
    "Penis size slider|3487329"	
    #"Moss Image - Better Nudes|3453190"	- seemed to have bad results
	#"[Moss] Realism Enhancer|3433342"		- seemed to have bad results
    #"[Moss] Breast Slider|3463103"		- not needed in MOSS yet
)

# repo urls
CUSTOM_NODES=(
	"https://github.com/kijai/ComfyUI-KJNodes"
    "https://github.com/rgthree/rgthree-comfy"
)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

download_hf() {
    local subdir="$1" url="$2"
    local dir="$COMFY/models/$subdir"
    local file="${url##*/}"; file="${file%%\?*}"
    mkdir -p "$dir"

    if [ -s "$dir/$file" ]; then
        echo "[skip] $subdir/$file already exists"
        return 0
    fi

    echo "[hf] downloading $subdir/$file"
    local auth=()
    [ -n "${HF_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $HF_TOKEN")

    if curl -fL --retry 3 --retry-delay 5 "${auth[@]}" -o "$dir/$file.part" "$url"; then
        mv "$dir/$file.part" "$dir/$file"
        echo "[ok]   $subdir/$file"
    else
        rm -f "$dir/$file.part"
        echo "[FAIL] $subdir/$file"
        return 1
    fi
}

download_civitai_lora() {
    local name="$1" version_id="$2"
    local dir="$COMFY/models/loras"
    local marker="$STATE_DIR/civitai_${version_id}.done"
    mkdir -p "$dir"

    if [ -f "$marker" ]; then
        echo "[skip] LoRA '$name' ($version_id) already downloaded"
        return 0
    fi
    if [ -z "${CIVITAI_TOKEN:-}" ]; then
        echo "[FAIL] LoRA '$name': CIVITAI_TOKEN is not set"
        return 1
    fi

    echo "[civitai] downloading '$name' (version $version_id)"
    local tmp
    tmp="$(mktemp -d "$STATE_DIR/dl.XXXXXX")"

    # The real filename comes from the Content-Disposition header (-J)
    if (cd "$tmp" && curl -fL -J -O --retry 3 --retry-delay 5 \
            "https://${CIVITAI_HOST}/api/download/models/${version_id}?token=${CIVITAI_TOKEN}") \
        && [ -n "$(ls -A "$tmp")" ]; then
        mv "$tmp"/* "$dir"/
        touch "$marker"
        echo "[ok]   LoRA '$name'"
        rmdir "$tmp" 2>/dev/null || true
    else
        echo "[FAIL] LoRA '$name' (version $version_id)"
        rm -rf "$tmp"
        return 1
    fi
}

install_node() {
    local repo="$1"
    local name; name="$(basename "$repo" .git)"
    local dir="$COMFY/custom_nodes/$name"

    if [ -d "$dir/.git" ]; then
        echo "[skip] node $name already installed"
    else
        echo "[git] cloning $name"
        git clone --depth 1 "$repo" "$dir" || { echo "[FAIL] node $name"; return 1; }
    fi

    if [ -f "$dir/requirements.txt" ]; then
        pip install -q -r "$dir/requirements.txt" || echo "[warn] pip requirements for $name failed"
    fi
    echo "[ok]   node $name"
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------

if [ ! -d "$COMFY" ]; then
    echo "ERROR: $COMFY not found - check the ComfyUI path of this template"
    exit 1
fi

# Custom nodes first (quick), then downloads in parallel
for repo in "${CUSTOM_NODES[@]}"; do
    install_node "$repo"
done

pids=()
for entry in "${HF_FILES[@]}"; do
    download_hf "${entry%%|*}" "${entry#*|}" &
    pids+=($!)
done
for entry in "${CIVITAI_LORAS[@]}"; do
    download_civitai_lora "${entry%%|*}" "${entry#*|}" &
    pids+=($!)
done

failed=0
for pid in "${pids[@]}"; do
    wait "$pid" || failed=$((failed + 1))
done

echo "=== Provisioning (MOSS) finished: $(date) - failed downloads: $failed ==="
exit 0
