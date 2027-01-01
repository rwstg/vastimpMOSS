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

    #"text_encoders|https://huggingface.co/PotatoForge/qwen3.5-9b-int8-textonly/resolve/main/qwen3.5_9b_int8_convrot_textonly_latin.safetensors"		# alternative text only see https://www.reddit.com/r/StableDiffusion/comments/1yush9d/moss_image_smaller_qwen359b_text_encoders_down_to/
    "text_encoders|${COMFY_ORG}/text_encoders/qwen3.5_9b_w4a8_gptq.safetensors"
	
    "vae|${COMFY_ORG}/vae/flux2-vae_small.safetensors"
    # Live-preview decoder, used via the KJNodes "Model Preview Override" node
    "vae_approx|https://huggingface.co/AcademiaSD/TAE_Flux2_AcademiaSD/resolve/main/TAE_Flux2_AcademiaSD.safetensors"

    "ultralytics/segm|https://huggingface.co/ashllay/YOLO_Models/resolve/main/segm/person_yolov8m-seg.pt"
    "checkpoints|https://huggingface.co/Comfy-Org/sam3.1/resolve/main/checkpoints/sam3.1_multiplex_fp16.safetensors"

    "loras|https://huggingface.co/rawasch/MossCharLoras/resolve/main/Tifrog-000070.safetensors"
    "loras|https://huggingface.co/rawasch/MossCharLoras/resolve/main/Lilhar-000070.safetensors"
    "loras|https://huggingface.co/rawasch/MossCharLoras/resolve/main/Loyla-000070.safetensors"

    "loras|https://huggingface.co/rawasch/MossCharLoras/resolve/main/DP-multi2-000045-clxrpsdt-muhgzzfr-lifrrodi.safetensors"
    "loras|https://huggingface.co/rawasch/MossCharLoras/resolve/main/DP-classic-000070-cladepetr.safetensors"
	
	# at 8 steps, strength 0.75, cfg 1.4
    "loras|https://huggingface.co/lvladikov/MOSS-SFT-Distill-4step-LoRA/resolve/main/moss_sft_4step_rank_64_lora_comfyui.safetensors"
)

# "name|civitai version ID"
CIVITAI_LORAS=(
    "[Moss] Mystic XXX|3422843"
    "Anus grip|3470241"	
    "Anal Assistant for Moss|3452026"	
    "EK's AIO Pose +NSFW|3429378"	
    "Cumswap for Moss|3452004"	
    "PornMaster Moss Cum Slider|3429108"
    "Detailed Horse Penis|3436102"	
    "Long legs slider|3468156"	
    "Penis size slider|3487329"	
    "Depth Charge Moss|3529141"	
    #"Cum! - (Facials, bodyshots, creampies)|3419412"	- seems not reliable, removes on clothes	
    #"UltraReal - Moss, Krea2, Klein9b|3478360"		- no nsfw support
    #"Moss Image - Better Nudes|3453190"	- seemed to have bad results
	#"[Moss] Realism Enhancer|3433342"		- seemed to have bad results
    #"[Moss] Breast Slider|3463103"		- not needed in MOSS yet
)

# Civitai model FILES that belong in a different folder than LoRAs.
# "name|version ID|target dir below models/|regex that picks the file"
# The version can hold several files (e.g. int8 + bf16); the regex is matched
# against the file names (case-insensitive) and the first match is downloaded.
CIVITAI_MODELS=(
    #"Dirty-MOSS v2 (int8)|3473330|diffusion_models|int8"
)

# repo urls
CUSTOM_NODES=(
    "https://github.com/kijai/ComfyUI-KJNodes"
    "https://github.com/rgthree/rgthree-comfy"
    "https://github.com/rwstg/ComfyUI-AI-Prompt-Editor"
    "https://github.com/rwstg/ComfyUI-Stagehand/"  #"https://github.com/Asaghon/ComfyUI-Stagehand"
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

download_civitai_model() {
    local name="$1" version_id="$2" subdir="$3" pattern="$4"
    local dir="$COMFY/models/$subdir"
    local key; key="$(printf '%s' "$pattern" | tr -c 'A-Za-z0-9' '_')"
    local marker="$STATE_DIR/civitai_${version_id}_${subdir}_${key}.done"
    mkdir -p "$dir"

    if [ -f "$marker" ]; then
        echo "[skip] '$name' ($version_id) already downloaded"
        return 0
    fi
    if [ -z "${CIVITAI_TOKEN:-}" ]; then
        echo "[FAIL] '$name': CIVITAI_TOKEN is not set"
        return 1
    fi

    # Ask the API which files the version contains and pick the one we want
    local meta picked file url
    meta="$(curl -fsSL --retry 3 --retry-delay 5 \
        -H "Authorization: Bearer ${CIVITAI_TOKEN}" \
        "https://${CIVITAI_HOST}/api/v1/model-versions/${version_id}")" \
        || { echo "[FAIL] '$name': could not read version $version_id from the Civitai API"; return 1; }

    picked="$(printf '%s' "$meta" | python3 -c '
import sys, json, re
pat = re.compile(sys.argv[1], re.I)
files = json.load(sys.stdin).get("files", [])
def hay(f):
    meta = f.get("metadata") or {}
    return f.get("name", "") + " " + " ".join(str(v) for v in meta.values())
cands = [f for f in files if pat.search(hay(f))]
cands.sort(key=lambda f: not f.get("name", "").lower().endswith(".safetensors"))
if not cands:
    print("available files: " + ", ".join(f.get("name", "?") for f in files), file=sys.stderr)
    sys.exit(1)
f = cands[0]
print(f["name"] + "\t" + f["downloadUrl"])
' "$pattern")" || { echo "[FAIL] '$name': no file matching /$pattern/ in version $version_id"; return 1; }

    local tab=$'\t'
    file="${picked%%"$tab"*}"
    url="${picked#*"$tab"}"
    file="$(basename "$file")"
    # use the configured host, and add the token
    url="https://${CIVITAI_HOST}/${url#*://*/}"
    case "$url" in *\?*) url="${url}&token=${CIVITAI_TOKEN}" ;; *) url="${url}?token=${CIVITAI_TOKEN}" ;; esac

    if [ -s "$dir/$file" ]; then
        touch "$marker"
        echo "[skip] $subdir/$file already exists"
        return 0
    fi

    echo "[civitai] downloading '$name' -> $subdir/$file"
    if curl -fL --retry 3 --retry-delay 5 -o "$dir/$file.part" "$url"; then
        mv "$dir/$file.part" "$dir/$file"
        touch "$marker"
        echo "[ok]   $subdir/$file"
    else
        rm -f "$dir/$file.part"
        echo "[FAIL] '$name' ($subdir/$file)"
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

# For Multi-Lora support
/venv/main/bin/pip install ultralytics

pids=()
for entry in "${HF_FILES[@]}"; do
    download_hf "${entry%%|*}" "${entry#*|}" &
    pids+=($!)
done
for entry in "${CIVITAI_LORAS[@]}"; do
    download_civitai_lora "${entry%%|*}" "${entry#*|}" &
    pids+=($!)
done

for entry in "${CIVITAI_MODELS[@]}"; do
    IFS='|' read -r mname mversion msubdir mpattern <<< "$entry"
    download_civitai_model "$mname" "$mversion" "$msubdir" "$mpattern" &
    pids+=($!)
done

failed=0
for pid in "${pids[@]}"; do
    wait "$pid" || failed=$((failed + 1))
done

### --- Ollama for the Enhanced Prompt Editor ---------------------------------
OLLAMA_MODEL="srchmnmichael/qwen3.5-9B-uncensored:latest" # OLLAMA_MODEL="huihui_ai/qwen3.5-abliterated:9b"
OLLAMA_LOG="/workspace/ollama.log"
export OLLAMA_MODELS="/workspace/ollama/models"   # persistent volume
export OLLAMA_HOST="127.0.0.1:11434"
export OLLAMA_KEEP_ALIVE="30s"                    # free VRAM 10 min after last use
export OLLAMA_CONTEXT_LENGTH=8192

provisioning_ollama() {
    mkdir -p "$OLLAMA_MODELS"

    # point the default model folder at the persistent one, so any Ollama server
    # (including one that EPE starts on its own) sees the same models
    mkdir -p "$HOME/.ollama"
    if [ ! -e "$HOME/.ollama/models" ]; then
        ln -s "$OLLAMA_MODELS" "$HOME/.ollama/models"
    fi

    # 1) install (installer needs zstd; no systemd in vast containers, so it only drops the binary)
    if ! command -v ollama >/dev/null 2>&1; then
        apt-get update -qq && apt-get install -y -qq zstd curl
        curl -fsSL https://ollama.com/install.sh | sh
    fi

    # 2) start the server detached, unless it is already running (>> so the log isn't overwritten)
    if ! curl -fs "http://${OLLAMA_HOST}/api/version" >/dev/null 2>&1; then
        setsid nohup ollama serve >> "$OLLAMA_LOG" 2>&1 &
        for _ in $(seq 1 30); do
            curl -fs "http://${OLLAMA_HOST}/api/version" >/dev/null 2>&1 && break
            sleep 1
        done
    fi

    # 3) pull the model, then load it into VRAM; backgrounded so provisioning isn't held up
    (
        ollama pull "$OLLAMA_MODEL" && \
        curl -s "http://${OLLAMA_HOST}/api/generate" \
             -d "{\"model\":\"${OLLAMA_MODEL}\",\"keep_alive\":\"10m\"}" >/dev/null
    ) >> "$OLLAMA_LOG" 2>&1 &
}
#provisioning_ollama

supervisorctl restart comfyui || true

echo "=== Provisioning (MOSS) finished: $(date) - failed downloads: $failed ==="
exit 0
