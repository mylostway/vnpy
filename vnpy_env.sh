#!/usr/bin/env bash
# VeighNa / vnpy 独立环境引导脚本
#
# 设计目标：
#   1. 使用 uv 管理 Python 解释器和一个位于项目外部的独立 venv；
#   2. 不修改 ~/.bashrc、~/.zshrc、PowerShell Profile，也不激活当前 shell；
#   3. 新机器复制仓库后，直接执行本脚本即可准备环境并启动 VeighNa Trader。
#
# 常用命令：
#   ./vnpy_env.sh              # 首次执行：安装 uv/Python/依赖，然后启动 vnpy
#   ./vnpy_env.sh install      # 只准备环境，不启动
#   ./vnpy_env.sh run          # 启动 examples/veighna_trader/run.py
#   ./vnpy_env.sh python -V    # 在独立环境中执行 Python
#   ./vnpy_env.sh update       # 强制按当前配置重建/更新环境
#   ./vnpy_env.sh info         # 查看环境路径和当前配置
#
# 可用环境变量覆盖默认值：
#   VNPY_PYTHON_VERSION    默认读取 .python-version，不存在则使用 3.13
#   VNPY_UV_ENV_ROOT       默认 "$HOME/.vnpy-envs"
#   VNPY_UV_ENV_NAME       默认 "vnpy-py313"
#   UV_BIN                 指定已有 uv 可执行文件
#   VNPY_EXTRAS            vnpy 可选依赖，如 alpha 或 dev
#   VNPY_EXT_PACKAGES      额外安装的 VeighNa 扩展包，空格分隔；空字符串表示不装
#   VNPY_TA_LIB_INDEX      ta-lib / 扩展包补充索引，默认 https://pypi.vnpy.com
#   VNPY_RUN_SCRIPT        启动脚本，默认 examples/veighna_trader/run.py
#   VNPY_FORCE_INSTALL     非空时强制重建环境

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYTHON_VERSION_FILE="$PROJECT_DIR/.python-version"
ENV_ROOT="${VNPY_UV_ENV_ROOT:-$HOME/.vnpy-envs}"
ENV_NAME="${VNPY_UV_ENV_NAME:-vnpy-$(basename "$PROJECT_DIR")}"
ENV_DIR="$ENV_ROOT/$ENV_NAME"
MARKER_FILE="$ENV_DIR/.vnpy-uv-marker"
TA_LIB_INDEX="${VNPY_TA_LIB_INDEX:-https://pypi.vnpy.com}"
RUN_SCRIPT="${VNPY_RUN_SCRIPT:-$PROJECT_DIR/examples/veighna_trader/run.py}"
UV_INSTALL_URL="https://astral.sh/uv/install.sh"
UV=""

log() {
    printf '[vnpy-env] %s\n' "$*" >&2
}

warn() {
    printf '[vnpy-env] WARN: %s\n' "$*" >&2
}

die() {
    printf '[vnpy-env] ERROR: %s\n' "$*" >&2
    exit 1
}

is_windows() {
    case "$(uname -s 2>/dev/null || true)" in
        MINGW*|MSYS*|CYGWIN*) return 0 ;;
        *) return 1 ;;
    esac
}

native_path() {
    if is_windows && command -v cygpath >/dev/null 2>&1; then
        cygpath -w "$1"
    else
        printf '%s' "$1"
    fi
}

find_uv() {
    if [ -n "${UV_BIN:-}" ]; then
        UV="$UV_BIN"
    elif command -v uv >/dev/null 2>&1; then
        UV="$(command -v uv)"
    elif [ -x "$HOME/.local/bin/uv" ]; then
        UV="$HOME/.local/bin/uv"
    elif [ -x "$HOME/.local/bin/uv.exe" ]; then
        UV="$HOME/.local/bin/uv.exe"
    else
        UV=""
    fi
}

install_uv() {
    log "未检测到 uv，开始安装 uv（不会修改 shell 启动文件）"

    if command -v curl >/dev/null 2>&1; then
        curl -LsSf "$UV_INSTALL_URL" | env UV_NO_MODIFY_PATH=1 sh
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- "$UV_INSTALL_URL" | env UV_NO_MODIFY_PATH=1 sh
    else
        die "安装 uv 需要 curl 或 wget，请先安装其中一个工具"
    fi

    find_uv
    [ -n "$UV" ] || die "uv 安装完成但仍找不到可执行文件，请设置 UV_BIN 后重试"
    log "uv 已安装：$UV"
}

ensure_uv() {
    find_uv
    if [ -z "$UV" ]; then
        install_uv
    fi
}

read_python_version() {
    if [ -n "${VNPY_PYTHON_VERSION:-}" ]; then
        printf '%s' "$VNPY_PYTHON_VERSION"
        return
    fi

    if [ -f "$PYTHON_VERSION_FILE" ]; then
        tr -d '[:space:]' < "$PYTHON_VERSION_FILE"
        return
    fi

    printf '3.13\n' > "$PYTHON_VERSION_FILE"
    log "已创建 $PYTHON_VERSION_FILE，默认 Python 版本：3.13"
    printf '3.13'
}

resolve_python_path() {
    if is_windows; then
        printf '%s/Scripts/python.exe' "$ENV_DIR"
    else
        printf '%s/bin/python' "$ENV_DIR"
    fi
}

read_packages() {
    if [ "${VNPY_EXT_PACKAGES+set}" = set ]; then
        read -r -a EXT_PACKAGES <<< "$VNPY_EXT_PACKAGES"
    else
        EXT_PACKAGES=(
            vnpy_sqlite
            vnpy_ctp
            vnpy_ctastrategy
            vnpy_ctabacktester
            vnpy_datamanager
        )
    fi
}

warn_about_talib_if_needed() {
    is_windows && return 0

    if command -v ta-lib-config >/dev/null 2>&1; then
        return 0
    fi

    if command -v pkg-config >/dev/null 2>&1 && pkg-config --exists ta-lib; then
        return 0
    fi

    warn "未检测到 TA-Lib C 库；Linux/macOS 上 ta-lib 可能需要先安装系统库："
    warn "  macOS: brew install ta-lib"
    warn "  Debian/Ubuntu: sudo apt-get install -y libta-lib-dev"
}

ensure_env() {
    ensure_uv

    PYTHON_VERSION="$(read_python_version)"
    [ -n "$PYTHON_VERSION" ] || die "Python 版本为空，请检查 .python-version 或 VNPY_PYTHON_VERSION"

    ENV_PYTHON="$(resolve_python_path)"
    ENV_DIR_NATIVE="$(native_path "$ENV_DIR")"
    PROJECT_DIR_NATIVE="$(native_path "$PROJECT_DIR")"
    read_packages

    PYPROJECT_SHA="$(cksum "$PROJECT_DIR/pyproject.toml")"
    PYPROJECT_SHA="${PYPROJECT_SHA%% *}"
    EXTRAS="${VNPY_EXTRAS:-}"
    PACKAGES_LINE="${EXT_PACKAGES[*]:-}"
    PROJECT_NATIVE="$PROJECT_DIR_NATIVE"
    if [ -n "$EXTRAS" ]; then
        PROJECT_NATIVE="$PROJECT_DIR_NATIVE[$EXTRAS]"
    fi

    EXPECTED_MARKER="python=$PYTHON_VERSION
project=$PROJECT_DIR_NATIVE
pyproject_sha=$PYPROJECT_SHA
extras=$EXTRAS
packages=$PACKAGES_LINE"

    if [ "${VNPY_FORCE_INSTALL:-}" = "" ] \
        && [ -x "$ENV_PYTHON" ] \
        && [ -f "$MARKER_FILE" ] \
        && [ "$(cat "$MARKER_FILE")" = "$EXPECTED_MARKER" ]; then
        log "环境已就绪：$ENV_DIR"
        return
    fi

    log "Python 版本：$PYTHON_VERSION"
    log "环境目录：$ENV_DIR"
    "$UV" python install "$PYTHON_VERSION"

    if [ -d "$ENV_DIR" ]; then
        log "环境配置发生变化，重建虚拟环境"
        "$UV" venv "$ENV_DIR_NATIVE" --python "$PYTHON_VERSION" --clear
    else
        log "创建集中式虚拟环境"
        "$UV" venv "$ENV_DIR_NATIVE" --python "$PYTHON_VERSION"
    fi

    [ -x "$ENV_PYTHON" ] || die "虚拟环境创建失败，找不到 $ENV_PYTHON"

    warn_about_talib_if_needed

    log "安装 VeighNa 核心依赖及本地项目"
    "$UV" pip install \
        --python "$ENV_DIR_NATIVE" \
        --extra-index-url "$TA_LIB_INDEX" \
        -e "$PROJECT_NATIVE"

    if [ "${#EXT_PACKAGES[@]}" -gt 0 ]; then
        log "安装 VeighNa 扩展包：${EXT_PACKAGES[*]}"
        "$UV" pip install \
            --python "$ENV_DIR_NATIVE" \
            --extra-index-url "$TA_LIB_INDEX" \
            "${EXT_PACKAGES[@]}"
    fi

    printf '%s\n' "$EXPECTED_MARKER" > "$MARKER_FILE"
    log "环境初始化完成"
}

print_info() {
    ensure_uv
    PYTHON_VERSION="$(read_python_version)"
    ENV_PYTHON="$(resolve_python_path)"

    cat <<EOF
[vnpy-env] 项目目录: $PROJECT_DIR
[vnpy-env] Python 版本: $PYTHON_VERSION
[vnpy-env] uv 可执行文件: $UV
[vnpy-env] 环境目录: $ENV_DIR
[vnpy-env] 环境 Python: $ENV_PYTHON
[vnpy-env] 启动脚本: $RUN_SCRIPT
[vnpy-env] 已初始化: $([ -f "$MARKER_FILE" ] && echo yes || echo no)
EOF
}

print_help() {
    cat <<'EOF'
用法: ./vnpy_env.sh [命令] [参数...]

命令:
  run        初始化环境并启动 VeighNa Trader（默认命令）
  install    只初始化/更新环境，不启动程序
  update     强制重建并安装依赖
  python     在独立环境中执行 Python，例如: ./vnpy_env.sh python -V
  info       显示当前环境和路径信息
  help       显示本帮助

说明:
  - 环境默认位于 ~/.vnpy-envs，不在项目目录内。
  - 脚本不会修改 ~/.bashrc、~/.zshrc，也不会激活当前 shell。
  - 新机器复制项目后执行 ./vnpy_env.sh 即可完成初始化并启动。
EOF
}

main() {
    local cmd="${1:-run}"
    if [ "$#" -gt 0 ]; then
        shift
    fi

    case "$cmd" in
        run|start)
            ensure_env
            RUN_SCRIPT_NATIVE="$(native_path "$RUN_SCRIPT")"
            [ -f "$RUN_SCRIPT" ] || die "找不到启动脚本：$RUN_SCRIPT"
            log "启动 VeighNa Trader"
            exec "$ENV_PYTHON" "$RUN_SCRIPT_NATIVE" "$@"
            ;;
        install|bootstrap)
            ensure_env
            ;;
        update|rebuild)
            VNPY_FORCE_INSTALL=1
            export VNPY_FORCE_INSTALL
            ensure_env
            ;;
        python|py)
            ensure_env
            exec "$ENV_PYTHON" "$@"
            ;;
        info|status)
            print_info
            ;;
        help|-h|--help)
            print_help
            ;;
        *)
            die "未知命令：$cmd（使用 ./vnpy_env.sh help 查看帮助）"
            ;;
    esac
}

main "$@"
