#!/bin/bash
set -euo pipefail

# PaddleOCR-VL 1.8 一键部署：
# 1. 安装运行依赖并拉取 Ollama GGUF 模型
# 2. 创建独立 Python 3.12 虚拟环境
# 3. 配置 PP-DocLayoutV4 + PaddleOCR-VL-1.8-0.9B
# 4. 启动 PaddleX HTTP 推理服务

MODEL_NAME="AuditAid/PaddleOCR-VL-1.8-GGUF"
PIPELINE_NAME="PaddleOCR-VL-1.8"
OLLAMA_URL="http://localhost:11434/v1"

log_info() {
    echo -e "\033[34m[INFO] $1\033[0m"
}
log_warn() {
    echo -e "\033[33m[WARN] $1\033[0m"
}
log_error() {
    echo -e "\033[31m[ERROR] $1\033[0m"
}
log_success() {
    echo -e "\033[32m[SUCCESS] $1\033[0m"
}

# ====================== 1. 检测 NVIDIA GPU 和 CUDA ======================
log_info "===== 1. 检测 NVIDIA GPU 和 CUDA ====="
HAS_GPU=0
CUDA_VERSION=""
CUDA_SHORT=""

if command -v nvidia-smi >/dev/null 2>&1; then
    CUDA_VERSION=$(nvidia-smi | grep -oP 'CUDA Version: \K[\d.]+' || true)
    if [[ -n "$CUDA_VERSION" ]]; then
        CUDA_MAJOR=$(echo "$CUDA_VERSION" | cut -d'.' -f1)
        CUDA_MINOR=$(echo "$CUDA_VERSION" | cut -d'.' -f2)

        if [[ "$CUDA_MAJOR" -eq 11 && "$CUDA_MINOR" -ge 8 ]]; then
            CUDA_SHORT="118"
        elif [[ "$CUDA_MAJOR" -eq 12 && "$CUDA_MINOR" -ge 6 && "$CUDA_MINOR" -lt 9 ]]; then
            CUDA_SHORT="126"
        elif [[ "$CUDA_MAJOR" -eq 12 && "$CUDA_MINOR" -ge 9 ]]; then
            CUDA_SHORT="129"
        elif [[ "$CUDA_MAJOR" -eq 13 ]]; then
            CUDA_SHORT="130"
        fi

        if [[ -n "$CUDA_SHORT" ]]; then
            HAS_GPU=1
            log_success "检测到 NVIDIA GPU，CUDA $CUDA_VERSION，使用 cu$CUDA_SHORT 源"
        else
            log_warn "CUDA $CUDA_VERSION 没有匹配的 Paddle GPU 软件源"
        fi
    fi
fi

if [[ "$HAS_GPU" -eq 0 ]]; then
    read -r -p "未检测到可用的 NVIDIA GPU，是否使用 CPU 模式？(y/n) " CHOICE
    case "$CHOICE" in
        y|Y) log_info "使用 CPU 模式" ;;
        n|N) exit 0 ;;
        *) log_error "输入无效"; exit 1 ;;
    esac
    DIR_NAME="PaddleOCR-VL-1.8-cpu"
else
    DIR_NAME="PaddleOCR-VL-1.8-gpu"
fi

FULL_PROJECT_PATH=$(realpath "$DIR_NAME")
VENV_ACTIVATE="$FULL_PROJECT_PATH/venv/bin/activate"
YAML_FILE="$FULL_PROJECT_PATH/$PIPELINE_NAME.yaml"

# ====================== 2. 检测并安装 uv ======================
log_info "===== 2. 检测 uv ====="
if ! command -v uv >/dev/null 2>&1; then
    log_warn "未检测到 uv，开始安装"
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
    hash -r
fi

if ! command -v uv >/dev/null 2>&1; then
    log_error "uv 安装后仍不可用，请重新打开终端后再运行本脚本"
    exit 1
fi
log_success "uv 版本：$(uv --version)"

# ====================== 3. 检测并安装 Ollama ======================
log_info "===== 3. 检测 Ollama ====="
if ! command -v ollama >/dev/null 2>&1; then
    log_warn "未检测到 Ollama，开始安装"
    curl -fsSL https://ollama.com/install.sh | sh
    hash -r
fi

if ! command -v ollama >/dev/null 2>&1; then
    log_error "Ollama 安装后仍不可用，请检查安装结果"
    exit 1
fi
log_success "Ollama 版本：$(ollama --version)"

# ====================== 4. 拉取 1.8 GGUF 模型 ======================
log_info "===== 4. 拉取 $MODEL_NAME ====="
if ! ollama pull "$MODEL_NAME"; then
    log_error "模型拉取失败，请确认 Ollama 服务已经启动"
    exit 1
fi
log_success "模型准备完成"

# ====================== 5. 创建独立项目目录 ======================
log_info "===== 5. 创建项目目录 $FULL_PROJECT_PATH ====="
if [[ -d "$DIR_NAME" ]]; then
    log_error "目录已存在：$FULL_PROJECT_PATH"
    log_error "为避免覆盖已有环境，脚本停止；请更换目录或移走旧目录后重试"
    exit 1
fi
mkdir -p "$DIR_NAME"
cd "$DIR_NAME"

# ====================== 6. 创建 Python 3.12 虚拟环境 ======================
log_info "===== 6. 创建 Python 3.12 虚拟环境 ====="
uv venv --python 3.12 venv
# shellcheck disable=SC1091
source venv/bin/activate
log_success "虚拟环境已创建：$VENV_ACTIVATE"

# ====================== 7. 安装 PaddlePaddle ======================
log_info "===== 7. 安装 PaddlePaddle ====="
if [[ "$HAS_GPU" -eq 1 ]]; then
    PADDLE_INDEX="https://www.paddlepaddle.org.cn/packages/stable/cu$CUDA_SHORT/"
    uv pip install paddlepaddle-gpu==3.3.1 -i "$PADDLE_INDEX"
else
    PADDLE_INDEX="https://www.paddlepaddle.org.cn/packages/stable/cpu/"
    uv pip install paddlepaddle==3.3.0 -i "$PADDLE_INDEX"
fi

# ====================== 8. 安装 PaddleOCR 和 Serving 依赖 ======================
log_info "===== 8. 安装 PaddleOCR 3.8 和 PaddleX Serving 依赖 ====="
uv pip install 'paddleocr[all]==3.8.0'
uv pip install pip
paddlex --install serving

# ====================== 9. 生成并修改 1.8 流水线配置 ======================
log_info "===== 9. 生成 $PIPELINE_NAME.yaml ====="
paddlex --get_pipeline_config "$PIPELINE_NAME" --save_path ./

if [[ ! -f "$PIPELINE_NAME.yaml" ]]; then
    log_error "未生成配置文件：$YAML_FILE"
    exit 1
fi

# 使用 Ollama 的 OpenAI 兼容接口作为 VL 文字识别后端。
sed -i '/    genai_config:/,/      backend: native/c\    genai_config:\n      backend: llama-cpp-server\n      server_url: http://localhost:11434/v1\n      client_kwargs:\n        model_name: "AuditAid/PaddleOCR-VL-1.8-GGUF"' "$PIPELINE_NAME.yaml"

# 启用 PP-DocLayoutV4 的版面形变矫正；不需要时可改回 False。
sed -i 's/^use_layout_deform: False$/use_layout_deform: True/' "$PIPELINE_NAME.yaml"
log_success "已配置 PP-DocLayoutV4、版面矫正和 Ollama 1.8 GGUF 后端"

# ====================== 10. 选择 PaddleX 服务端口 ======================
TARGET_PORT=8080
check_port() {
    ss -ltnH "sport = :$1" | grep -q .
}

while check_port "$TARGET_PORT"; do
    log_warn "端口 $TARGET_PORT 已被占用，尝试下一个端口"
    TARGET_PORT=$((TARGET_PORT + 1))
done

# ====================== 11. 启动 PaddleX HTTP 服务 ======================
log_info "===== 11. 启动 PaddleX 服务 ====="
log_info "项目目录：$FULL_PROJECT_PATH"
log_info "流水线配置：$YAML_FILE"
log_info "Ollama 后端：$OLLAMA_URL"
log_info "模型名称：$MODEL_NAME"
log_success "服务地址：http://127.0.0.1:$TARGET_PORT"
log_warn "服务在前台运行，按 Ctrl+C 停止"

log_info "下次手动启动："
echo "source \"$VENV_ACTIVATE\""
echo "paddlex --serve --pipeline \"$YAML_FILE\" --port $TARGET_PORT"

exec paddlex --serve --pipeline "$YAML_FILE" --port "$TARGET_PORT"
