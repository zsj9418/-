#!/bin/bash
SCRIPT_NAME="全能 NVR 部署与运维平台"
SCRIPT_VERSION="5.1 Pro"
DEFAULT_FRIGATE_DIR="/opt/frigate"
DEFAULT_SHINOBI_DIR="/opt/shinobi"
DEFAULT_GO2RTC_DIR="/opt/go2rtc"
BACKUP_DIR="/opt/nvr_backups"
SERVICES=(frigate shinobi go2rtc)
declare -A PROJECTS=(
    ["frigate"]="Frigate AI智能NVR"
    ["shinobi"]="Shinobi 全功能NVR"
    ["go2rtc"]="go2rtc 流媒体网关"
)
SHINOBI_IMAGES=(
    "registry.gitlab.com/shinobi-systems/shinobi:latest"
    "registry.gitlab.com/shinobi-systems/shinobi:dev"
    "shinobisystems/shinobi:latest"
    "migoller/shinobi:latest"
)
FRIGATE_IMAGES=(
    "ghcr.io/blakeblackshear/frigate:stable"
    "ghcr.nju.edu.cn/blakeblackshear/frigate:stable"
)
GO2RTC_IMAGES=(
    "alexxit/go2rtc:latest"
    "ghcr.io/alexxit/go2rtc:latest"
)
HOST_ARCH=""
HOST_IP=""
DOCKER_PLATFORM=""
DOCKER_COMPOSE_CMD=""
INSTALL_CMD=""
SELECTED_IMAGE=""
ASK_DIR=""
INSTALLED_CONTAINERS=()
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; CYAN='\033[0;36m'; RESET='\033[0m'
banner() {
    clear
    echo -e "$1========================================${RESET}"
    echo -e "$1      $2${RESET}"
    echo -e "$1========================================${RESET}"
}
check_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        echo -e "${RED}[错误] 请使用 sudo 或 root 权限运行此脚本。${RESET}"
        exit 1
    fi
}
get_host_info() {
    HOST_IP=$(ip -4 addr show | grep -oP '(?<=inet\s)\d+(\.\d+){3}' | grep -v '^127\.' | head -n 1)
    [[ -z "$HOST_IP" ]] && HOST_IP="<获取失败>"
}
detect_platform() {
    HOST_ARCH=$(uname -m)
    case "$HOST_ARCH" in
        x86_64|amd64) DOCKER_PLATFORM="linux/amd64" ;;
        aarch64|arm64) DOCKER_PLATFORM="linux/arm64" ;;
        armv7l|armv7|armhf) DOCKER_PLATFORM="linux/arm/v7" ;;
        armv6l) DOCKER_PLATFORM="linux/arm/v6" ;;
        *) echo -e "${RED}[错误] 不支持的 CPU 架构: $HOST_ARCH${RESET}"; exit 1 ;;
    esac
}
press_any_key() {
    echo ""
    read -n1 -s -r -p "按任意键返回菜单..."
    echo ""
}
detect_package_manager() {
    if command -v apt-get &>/dev/null; then
        INSTALL_CMD="apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get install -y"
    elif command -v yum &>/dev/null; then
        INSTALL_CMD="yum install -y"
    else
        echo -e "${RED}[错误] 不支持的系统发行版 (仅支持 Ubuntu/Debian/CentOS/RHEL)。${RESET}"
        exit 1
    fi
}
check_dependency() {
    local cmd=$1 pkg=$2
    if command -v "$cmd" &>/dev/null; then
        return 0
    fi
    echo -e "${YELLOW}[系统] 未检测到 $cmd，正在自动安装...${RESET}"
    eval "$INSTALL_CMD $pkg"
    if ! command -v "$cmd" &>/dev/null; then
        echo -e "${RED}[错误] $cmd 安装失败。${RESET}"
        return 1
    fi
    return 0
}
ensure_docker() {
    if ! command -v docker &>/dev/null; then
        echo -e "${YELLOW}[系统] 未检测到 Docker，正在使用官方脚本安装 (请耐心等待)...${RESET}"
        curl -fsSL https://get.docker.com | sh
        if ! command -v docker &>/dev/null; then
            echo -e "${RED}[错误] Docker 安装失败，请检查网络后重试。${RESET}"
            exit 1
        fi
    fi
    systemctl enable docker >/dev/null 2>&1
    if ! systemctl is-active --quiet docker; then
        systemctl start docker || { echo -e "${RED}[错误] Docker 守护进程启动失败！${RESET}"; exit 1; }
    fi
    if docker compose version &>/dev/null; then
        DOCKER_COMPOSE_CMD="docker compose"
    elif command -v docker-compose &>/dev/null; then
        DOCKER_COMPOSE_CMD="docker-compose"
    else
        echo -e "${YELLOW}[系统] 未检测到 Docker Compose，正在安装插件...${RESET}"
        eval "$INSTALL_CMD docker-compose-plugin"
        if docker compose version &>/dev/null; then
            DOCKER_COMPOSE_CMD="docker compose"
        else
            echo -e "${RED}[错误] Docker Compose 安装失败。${RESET}"
            exit 1
        fi
    fi
}
set_docker_mirror() {
    banner "$CYAN" "配置 Docker 国内加速源"
    mkdir -p /etc/docker
    if [[ -f /etc/docker/daemon.json ]]; then
        cp /etc/docker/daemon.json "/etc/docker/daemon.json.bak.$(date +%s)"
    fi
    cat > /etc/docker/daemon.json <<'EOF'
{
  "registry-mirrors": [
    "https://mirror.ccs.tencentyun.com",
    "https://hub-mirror.c.163.com",
    "https://docker.mirrors.sjtug.sjtu.edu.cn"
  ]
}
EOF
    systemctl daemon-reload
    if systemctl restart docker; then
        echo -e "${GREEN}[成功] Docker 加速源配置完成，已重启 Docker 服务。${RESET}"
        echo -e "${YELLOW}注意: 加速源仅对 docker.io 镜像生效，ghcr.io / registry.gitlab.com 镜像需要使用候选镜像站。${RESET}"
    else
        echo -e "${RED}[错误] Docker 服务重启失败，请检查 /etc/docker/daemon.json。${RESET}"
    fi
    press_any_key
}
check_port() {
    ! ss -tuln | awk '{print $5}' | grep -qE "[:.]$1$"
}
check_ports() {
    local busy=() p
    for p in "$@"; do
        check_port "$p" || busy+=("$p")
    done
    if (( ${#busy[@]} > 0 )); then
        echo -e "${YELLOW}[警告] 以下端口已被占用: ${busy[*]}，部署可能失败。${RESET}"
        read -p "仍要继续部署吗？[y/N]: " c
        [[ "$c" =~ ^[Yy]$ ]] || return 1
    fi
    return 0
}
check_memory() {
    local need=$1 mem
    mem=$(free -m | awk '/^Mem:/{print $2}')
    mem=${mem:-0}
    if (( mem < need )); then
        echo -e "${YELLOW}[警告] 系统内存 ${mem}MB，低于建议值 ${need}MB，容器可能因内存不足被终止。${RESET}"
        read -p "仍要继续吗？[y/N]: " c
        [[ "$c" =~ ^[Yy]$ ]] || return 1
    fi
    return 0
}
check_disk() {
    local path=$1 avail
    avail=$(df -BG --output=avail "$path" 2>/dev/null | tail -n 1 | tr -dc '0-9')
    avail=${avail:-0}
    if (( avail < 10 )); then
        echo -e "${RED}[警告] 目标磁盘剩余空间不足 10GB (${avail}GB)！录像可能很快写满。${RESET}"
        read -p "确定继续吗？[y/N]: " c
        [[ "$c" =~ ^[Yy]$ ]] || return 1
    fi
    return 0
}
ask_dir() {
    local default=$1 input
    read -p "请输入保存目录 (直接回车默认: $default): " input
    input=${input:-$default}
    input=${input%/}
    if [[ "$input" != /* ]]; then
        echo -e "${RED}[错误] 请输入绝对路径（以 / 开头），且不能为根目录。${RESET}"
        return 1
    fi
    ASK_DIR=$input
    return 0
}
check_image_platform() {
    local image=$1 out
    echo -e "${CYAN}--> 检测镜像 $image (平台 $DOCKER_PLATFORM，首次拉取可能需要数分钟)...${RESET}"
    if out=$(docker pull --platform "$DOCKER_PLATFORM" "$image" 2>&1); then
        echo -e "${GREEN}    兼容，可以使用。${RESET}"
        return 0
    fi
    if grep -qi "no matching manifest" <<<"$out"; then
        echo -e "${YELLOW}    不兼容：该镜像没有 $DOCKER_PLATFORM 版本。${RESET}"
    else
        echo -e "${RED}    拉取失败（可能是网络问题）：$(tail -n 1 <<<"$out")${RESET}"
    fi
    return 1
}
select_image() {
    local -n candidates=$1
    local img
    SELECTED_IMAGE=""
    for img in "${candidates[@]}"; do
        if check_image_platform "$img"; then
            SELECTED_IMAGE=$img
            return 0
        fi
    done
    return 1
}
get_installed_containers() {
    INSTALLED_CONTAINERS=()
    local existing name
    existing=$(docker ps -a --format '{{.Names}}')
    for name in "${SERVICES[@]}"; do
        if grep -qx "$name" <<<"$existing"; then
            INSTALLED_CONTAINERS+=("$name")
        fi
    done
}
prepare_container() {
    local name=$1
    if docker ps --format '{{.Names}}' | grep -qx "$name"; then
        echo -e "${RED}[提示] 容器 $name 正在运行，请先在管理菜单中停止或卸载。${RESET}"
        return 1
    fi
    if docker ps -a --format '{{.Names}}' | grep -qx "$name"; then
        echo -e "${YELLOW}[提示] 检测到未正常运行的旧容器 $name（可能是上次失败的部署）。${RESET}"
        read -p "是否删除旧容器并重新部署？[y/N]: " c
        [[ "$c" =~ ^[Yy]$ ]] || return 1
        if ! docker rm -f "$name" >/dev/null 2>&1; then
            echo -e "${RED}[错误] 删除旧容器 $name 失败。${RESET}"
            return 1
        fi
    fi
    return 0
}
compose_up() {
    cd "$1" || return 1
    $DOCKER_COMPOSE_CMD up -d
}
show_logs_on_failure() {
    echo -e "\n${RED}>>> 容器异常，最后 30 行日志：${RESET}"
    echo "---------------------------------------------------"
    docker logs --tail 30 "$1" 2>&1 || echo -e "${YELLOW}无日志可用。${RESET}"
    echo "---------------------------------------------------"
}
verify_container() {
    local name=$1 wait=${2:-15} status restarts
    echo -e "${CYAN}--> 等待容器稳定运行 (${wait} 秒)...${RESET}"
    sleep "$wait"
    status=$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null)
    restarts=$(docker inspect -f '{{.RestartCount}}' "$name" 2>/dev/null)
    if [[ "$status" == "running" && "${restarts:-0}" -eq 0 ]]; then
        echo -e "${GREEN}--> 容器运行正常。${RESET}"
        return 0
    fi
    echo -e "${RED}[失败] 状态=${status:-未知}, 重启次数=${restarts:-未知}${RESET}"
    if docker logs "$name" 2>&1 | grep -qi "exec format error"; then
        echo -e "${YELLOW}原因: 镜像架构与 CPU 不匹配 (exec format error)。${RESET}"
    fi
    show_logs_on_failure "$name"
    return 1
}
get_service_dir() {
    local name=$1 dir
    dir=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$name" 2>/dev/null)
    if [[ -z "$dir" || "$dir" == "<no value>" ]]; then
        case $name in
            frigate) dir=$DEFAULT_FRIGATE_DIR ;;
            shinobi) dir=$DEFAULT_SHINOBI_DIR ;;
            go2rtc) dir=$DEFAULT_GO2RTC_DIR ;;
        esac
    fi
    echo "$dir"
}
remove_service_data() {
    local name=$1 dir=$2
    if [[ -z "$dir" || "$dir" == "/" || ! -d "$dir" ]]; then
        echo -e "${YELLOW}[提示] 未找到数据目录，已跳过。${RESET}"
        return
    fi
    case $name in
        shinobi) rm -rf "$dir/config" "$dir/videos" "$dir/docker-compose.yml" ;;
        frigate) rm -rf "$dir/config" "$dir/media" "$dir/docker-compose.yml" ;;
        go2rtc) rm -rf "$dir/go2rtc.yaml" "$dir/docker-compose.yml" ;;
    esac
    rmdir "$dir" 2>/dev/null
    echo -e "${GREEN}[成功] 相关数据已清理。${RESET}"
}
deploy_shinobi() {
    banner "$GREEN" "部署 Shinobi (全功能监控 NVR)"
    prepare_container shinobi || { press_any_key; return; }
    check_memory 2048 || { press_any_key; return; }
    echo -e "\n${CYAN}[步骤 1/3] 检测架构并匹配镜像${RESET}"
    if ! select_image SHINOBI_IMAGES; then
        echo -e "\n${RED}[错误] 候选列表中没有可用于 ${DOCKER_PLATFORM} 的 Shinobi 镜像。${RESET}"
        echo "建议: 1) 改用 go2rtc 或 Frigate  2) 在 x86_64 机器上运行 Shinobi"
        read -p "如需手动指定镜像请输入（回车取消）: " manual
        [[ -z "$manual" ]] && { press_any_key; return; }
        check_image_platform "$manual" || { press_any_key; return; }
        SELECTED_IMAGE=$manual
    fi
    local image=$SELECTED_IMAGE
    echo -e "${GREEN}--> 已选择镜像: $image${RESET}"
    echo -e "\n${CYAN}[步骤 2/3] 配置 Web 访问端口${RESET}"
    local port=8080 input_port
    while ! check_port "$port"; do
        echo -e "${YELLOW}[警告] 端口 $port 已被占用！${RESET}"
        read -p "请输入新的端口号: " input_port
        if [[ "$input_port" =~ ^[0-9]+$ ]] && (( input_port >= 1 && input_port <= 65535 )); then
            port=$input_port
        fi
    done
    echo -e "${GREEN}--> 端口 $port 可用。${RESET}"
    echo -e "\n${CYAN}[步骤 3/3] 配置录像存储路径${RESET}"
    ask_dir "$DEFAULT_SHINOBI_DIR" || { press_any_key; return; }
    local path=$ASK_DIR
    mkdir -p "$path/videos" "$path/config" || { echo -e "${RED}[错误] 无法创建目录 $path${RESET}"; press_any_key; return; }
    chmod 777 "$path/videos" "$path/config"
    check_disk "$path" || { press_any_key; return; }
    local super_pass
    super_pass=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 12)
    cat > "$path/docker-compose.yml" <<EOF
services:
  shinobi:
    image: $image
    platform: $DOCKER_PLATFORM
    container_name: shinobi
    restart: unless-stopped
    ports:
      - "$port:8080"
    volumes:
      - ./config:/config
      - ./videos:/home/Shinobi/videos
      - /dev/shm:/dev/shm
    environment:
      - ADMIN_USER=admin@shinobi.video
      - ADMIN_PASSWORD=$super_pass
      - TZ=Asia/Shanghai
EOF
    echo -e "\n${BLUE}正在拉取并启动容器...${RESET}"
    if compose_up "$path" && verify_container shinobi 30; then
        echo -e "\n${GREEN}========================================${RESET}"
        echo -e "${GREEN}      Shinobi 部署成功!                 ${RESET}"
        echo -e "${GREEN}========================================${RESET}"
        echo -e "${BLUE}访问地址: ${GREEN}http://$HOST_IP:$port/super${RESET}"
        echo -e "${BLUE}超级账号: ${YELLOW}admin@shinobi.video${RESET}"
        echo -e "${BLUE}初始密码: ${YELLOW}$super_pass${RESET}"
        echo -e "${YELLOW}提示: 若 config 目录原本已有数据，密码以原数据为准。${RESET}"
        echo -e "${RED}安全提示: 请立即登录并修改密码。${RESET}"
    else
        echo -e "${RED}[失败] Shinobi 未能稳定运行，请根据上方日志排查。${RESET}"
    fi
    press_any_key
}
deploy_frigate() {
    banner "$GREEN" "部署 Frigate (AI 智能识别 NVR)"
    prepare_container frigate || { press_any_key; return; }
    if [[ "$DOCKER_PLATFORM" == "linux/arm/v7" || "$DOCKER_PLATFORM" == "linux/arm/v6" ]]; then
        echo -e "${RED}[不支持] Frigate 不提供 32 位 ARM 镜像，请使用 64 位系统，或改用 go2rtc。${RESET}"
        press_any_key
        return
    fi
    check_memory 4096 || { press_any_key; return; }
    echo -e "\n${CYAN}[步骤 1/3] 检测架构并匹配镜像${RESET}"
    select_image FRIGATE_IMAGES || { echo -e "${RED}[错误] 没有可用于 ${DOCKER_PLATFORM} 的 Frigate 镜像，请检查网络。${RESET}"; press_any_key; return; }
    local image=$SELECTED_IMAGE
    echo -e "${GREEN}--> 已选择镜像: $image${RESET}"
    echo -e "\n${CYAN}[步骤 2/3] 检查端口${RESET}"
    check_ports 5000 8554 8555 || { press_any_key; return; }
    echo -e "\n${CYAN}[步骤 3/3] 配置存储路径${RESET}"
    ask_dir "$DEFAULT_FRIGATE_DIR" || { press_any_key; return; }
    local path=$ASK_DIR
    mkdir -p "$path/config" "$path/media" || { echo -e "${RED}[错误] 无法创建目录 $path${RESET}"; press_any_key; return; }
    check_disk "$path" || { press_any_key; return; }
    local use_dri=""
    if [[ -d /dev/dri && "$DOCKER_PLATFORM" == "linux/amd64" ]]; then
        use_dri=1
        echo -e "${GREEN}--> 检测到 /dev/dri，已挂载到容器（如需硬件解码请在 config.yml 中配置 hwaccel_args）。${RESET}"
    else
        echo -e "${YELLOW}--> 未挂载显卡设备，将使用 CPU 处理，多路摄像头时 CPU 占用较高。${RESET}"
    fi
    {
        cat <<EOF
services:
  frigate:
    container_name: frigate
    image: $image
    platform: $DOCKER_PLATFORM
    privileged: true
    restart: unless-stopped
    shm_size: "512mb"
EOF
        if [[ -n "$use_dri" ]]; then
            printf '    devices:\n      - /dev/dri:/dev/dri\n'
        fi
        cat <<'EOF'
    volumes:
      - ./config:/config
      - ./media:/media/frigate
      - /etc/localtime:/etc/localtime:ro
    ports:
      - "5000:5000"
      - "8554:8554"
      - "8555:8555/tcp"
      - "8555:8555/udp"
EOF
    } > "$path/docker-compose.yml"
    if [[ ! -f "$path/config/config.yml" ]]; then
        cat > "$path/config/config.yml" <<'EOF'
mqtt:
  enabled: false
detectors:
  cpu1:
    type: cpu
cameras:
  dummy_camera:
    ffmpeg:
      inputs:
        - path: rtsp://admin:password@192.168.1.100:554/stream1
          roles:
            - detect
            - record
EOF
    fi
    echo -e "\n${BLUE}正在拉取并启动容器...${RESET}"
    if compose_up "$path" && verify_container frigate 20; then
        echo -e "\n${GREEN}[成功] Frigate 部署成功！${RESET}"
        echo -e "访问地址: ${GREEN}http://$HOST_IP:5000${RESET}"
        echo -e "配置文件: ${YELLOW}$path/config/config.yml${RESET}"
        echo -e "请将占位摄像头替换为真实 RTSP 地址，然后执行: ${YELLOW}docker restart frigate${RESET}"
    else
        echo -e "${RED}[失败] Frigate 未能稳定运行，请根据上方日志排查。${RESET}"
    fi
    press_any_key
}
deploy_go2rtc() {
    banner "$GREEN" "部署 go2rtc (低延迟流媒体网关)"
    prepare_container go2rtc || { press_any_key; return; }
    echo -e "\n${CYAN}[步骤 1/3] 检测架构并匹配镜像${RESET}"
    select_image GO2RTC_IMAGES || { echo -e "${RED}[错误] 没有可用于 ${DOCKER_PLATFORM} 的 go2rtc 镜像。${RESET}"; press_any_key; return; }
    local image=$SELECTED_IMAGE
    echo -e "${GREEN}--> 已选择镜像: $image${RESET}"
    echo -e "\n${CYAN}[步骤 2/3] 检查端口${RESET}"
    check_ports 1984 8554 8555 || { press_any_key; return; }
    echo -e "\n${CYAN}[步骤 3/3] 配置存储路径${RESET}"
    ask_dir "$DEFAULT_GO2RTC_DIR" || { press_any_key; return; }
    local path=$ASK_DIR
    mkdir -p "$path" || { echo -e "${RED}[错误] 无法创建目录 $path${RESET}"; press_any_key; return; }
    if [[ ! -f "$path/go2rtc.yaml" ]]; then
        cat > "$path/go2rtc.yaml" <<'EOF'
api:
  listen: ":1984"
streams:
  cam1:
    - rtsp://user:pass@192.168.1.100:554/stream
EOF
    fi
    cat > "$path/docker-compose.yml" <<EOF
services:
  go2rtc:
    image: $image
    platform: $DOCKER_PLATFORM
    container_name: go2rtc
    restart: unless-stopped
    network_mode: host
    volumes:
      - ./go2rtc.yaml:/config/go2rtc.yaml
EOF
    echo -e "\n${BLUE}正在拉取并启动容器...${RESET}"
    if compose_up "$path" && verify_container go2rtc 10; then
        echo -e "\n${GREEN}[成功] go2rtc 部署成功！${RESET}"
        echo -e "访问地址: ${GREEN}http://$HOST_IP:1984${RESET}"
        echo -e "配置文件: ${YELLOW}$path/go2rtc.yaml${RESET}（修改后执行 docker restart go2rtc）"
    else
        echo -e "${RED}[失败] go2rtc 未能稳定运行，请根据上方日志排查。${RESET}"
    fi
    press_any_key
}
scan_network() {
    banner "$BLUE" "局域网摄像头嗅探器 (RTSP)"
    check_dependency nmap nmap || { press_any_key; return; }
    local default_subnet subnet results
    default_subnet=$(ip -4 addr show | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+' | grep -v '^127\.' | head -n 1)
    read -p "请输入要扫描的网段 (直接回车默认: $default_subnet): " subnet
    subnet=${subnet:-$default_subnet}
    if [[ -z "$subnet" ]]; then
        echo -e "${RED}[错误] 未指定网段。${RESET}"
        press_any_key
        return
    fi
    echo -e "\n${CYAN}正在扫描 $subnet，请稍候...${RESET}"
    results=$(nmap -p 80,554,8000,37777,5544,8099 --open "$subnet" -oG - 2>/dev/null | awk '/Ports:/ { ip=$2; for (i=4; i<=NF; i++) if ($i ~ /open/) { split($i, a, "/"); print ip " " a[1] } }' | sort -u)
    if [[ -z "$results" ]]; then
        echo -e "${RED}[结果] 未在该网段发现开放相关端口的设备。${RESET}"
    else
        echo -e "\n${GREEN}扫描完成！发现以下潜在的摄像头/NVR设备：${RESET}"
        echo "------------------------------------------------"
        echo -e "${YELLOW}IP 地址          开放端口及设备推测${RESET}"
        echo "------------------------------------------------"
        while read -r ip port; do
            case "$port" in
                554|5544) printf "%-16s ${GREEN}%s (标准 RTSP 视频流)${RESET}\n" "$ip" "$port" ;;
                37777) printf "%-16s ${CYAN}%s (大华 Dahua 私有端口)${RESET}\n" "$ip" "$port" ;;
                8000) printf "%-16s ${CYAN}%s (海康 Hikvision 私有端口)${RESET}\n" "$ip" "$port" ;;
                *) printf "%-16s ${YELLOW}%s (可能是 Web 面板)${RESET}\n" "$ip" "$port" ;;
            esac
        done <<<"$results"
        echo "------------------------------------------------"
    fi
    press_any_key
}
backup_configs() {
    local ts dir count=0
    ts=$(date +%Y%m%d_%H%M%S)
    mkdir -p "$BACKUP_DIR" || { echo -e "${RED}[错误] 无法创建备份目录 $BACKUP_DIR${RESET}"; return; }
    echo -e "\n${BLUE}正在执行备份...${RESET}"
    dir=$(get_service_dir shinobi)
    if [[ -d "$dir/config" ]] && tar -czf "$BACKUP_DIR/shinobi_cfg_$ts.tar.gz" -C "$dir" config; then
        echo -e "${GREEN}[成功] Shinobi 配置已备份 (来源: $dir)${RESET}"
        count=$((count+1))
    fi
    dir=$(get_service_dir frigate)
    if [[ -d "$dir/config" ]] && tar -czf "$BACKUP_DIR/frigate_cfg_$ts.tar.gz" -C "$dir" config; then
        echo -e "${GREEN}[成功] Frigate 配置已备份 (来源: $dir)${RESET}"
        count=$((count+1))
    fi
    dir=$(get_service_dir go2rtc)
    if [[ -f "$dir/go2rtc.yaml" ]] && cp "$dir/go2rtc.yaml" "$BACKUP_DIR/go2rtc_$ts.yaml"; then
        echo -e "${GREEN}[成功] go2rtc 配置已备份 (来源: $dir)${RESET}"
        count=$((count+1))
    fi
    if (( count == 0 )); then
        echo -e "${YELLOW}未找到可备份的配置文件。${RESET}"
    else
        echo -e "所有备份文件存放在: ${YELLOW}$BACKUP_DIR${RESET}"
    fi
}
manage_and_backup() {
    banner "$CYAN" "服务管理与备份中心"
    get_installed_containers
    if (( ${#INSTALLED_CONTAINERS[@]} == 0 )); then
        echo -e "${YELLOW}当前未检测到任何由本脚本管理的 NVR 服务。${RESET}"
        press_any_key
        return
    fi
    echo -e "${GREEN}当前系统中的服务:${RESET}"
    local name
    for name in "${INSTALLED_CONTAINERS[@]}"; do
        echo " - $name (${PROJECTS[$name]})"
    done
    echo "----------------------------------------"
    echo "1. 启动容器"
    echo "2. 停止容器"
    echo "3. 重启容器"
    echo "4. 实时查看容器日志 (按 Ctrl+C 退出)"
    echo "5. 一键打包备份所有 NVR 配置文件"
    echo "0. 返回主菜单"
    echo "----------------------------------------"
    read -p "请选择操作 [0-5]: " op
    case $op in
        1|2|3|4)
            read -p "请输入要操作的容器名称 (如 shinobi, frigate, go2rtc): " name
            if [[ -z "$name" || -z "${PROJECTS[$name]+x}" ]] || ! docker ps -a --format '{{.Names}}' | grep -qx "$name"; then
                echo -e "${RED}[错误] 找不到容器 $name${RESET}"
            else
                case $op in
                    1) docker start "$name" >/dev/null && echo -e "${GREEN}已启动 $name${RESET}" ;;
                    2) docker stop "$name" >/dev/null && echo -e "${GREEN}已停止 $name${RESET}" ;;
                    3) docker restart "$name" >/dev/null && echo -e "${GREEN}已重启 $name${RESET}" ;;
                    4)
                        echo -e "${BLUE}>> 正在输出日志，按 Ctrl+C 退出...${RESET}"
                        trap 'true' INT
                        docker logs -f --tail 200 "$name"
                        trap - INT
                        ;;
                esac
            fi
            ;;
        5) backup_configs ;;
        0) return ;;
        *) echo -e "${RED}无效选择。${RESET}" ;;
    esac
    press_any_key
}
uninstall_menu() {
    banner "$RED" "服务安全卸载"
    get_installed_containers
    if (( ${#INSTALLED_CONTAINERS[@]} == 0 )); then
        echo -e "${YELLOW}当前未检测到任何服务。${RESET}"
        press_any_key
        return
    fi
    echo "发现以下服务:"
    local i=1 name dir choice c1 c2
    for name in "${INSTALLED_CONTAINERS[@]}"; do
        echo "$i. $name (${PROJECTS[$name]})"
        i=$((i+1))
    done
    echo "$i. 取消并返回"
    read -p "请选择要卸载的服务编号: " choice
    if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#INSTALLED_CONTAINERS[@]} )); then
        name=${INSTALLED_CONTAINERS[$((choice-1))]}
        dir=$(get_service_dir "$name")
        read -p "确定要停止并删除容器 [$name] 吗？[y/N]: " c1
        if [[ "$c1" =~ ^[Yy]$ ]]; then
            if ! docker rm -f "$name" >/dev/null 2>&1; then
                echo -e "${RED}[错误] 删除容器 $name 失败。${RESET}"
                press_any_key
                return
            fi
            echo -e "${GREEN}[成功] 容器 $name 已被删除。${RESET}"
            echo -e "${YELLOW}警告: 接下来可以选择删除配置和录像文件（不可恢复）。${RESET}"
            echo -e "将清理目录: ${YELLOW}$dir${RESET}（仅删除本服务相关文件）"
            read -p "是否删除配置和录像？[y/N]: " c2
            if [[ "$c2" =~ ^[Yy]$ ]]; then
                remove_service_data "$name" "$dir"
            else
                echo -e "${BLUE}[提示] 配置文件和录像已保留在硬盘上。${RESET}"
            fi
        fi
    fi
    press_any_key
}
main_menu() {
    clear
    echo -e "${BLUE}╔══════════════════════════════════════════════╗${RESET}"
    echo -e "  ${GREEN}${SCRIPT_NAME} v${SCRIPT_VERSION}${RESET}"
    echo -e "  ${CYAN}本机 IP: ${HOST_IP} | 架构: ${HOST_ARCH} (${DOCKER_PLATFORM})${RESET}"
    echo -e "${BLUE}╠══════════════════════════════════════════════╣${RESET}"
    echo -e "  1. ${GREEN}🚀 部署监控服务${RESET} (Frigate / Shinobi / go2rtc)"
    echo -e "  2. ${CYAN}📡 扫描局域网摄像头${RESET} (自动寻找 RTSP 端口)"
    echo -e "  3. ${YELLOW}⚙️  服务管理与备份${RESET} (启停、日志、打包配置)"
    echo -e "  4. ${RED}🗑️  卸载服务${RESET} (完全清理)"
    echo -e "  5. ${BLUE}⚡ 修复环境${RESET} (一键配置 Docker 国内加速源)"
    echo -e "  0. ${RED}❌ 退出脚本${RESET}"
    echo -e "${BLUE}╚══════════════════════════════════════════════╝${RESET}"
}
main() {
    check_root
    echo -e "${CYAN}正在初始化环境并检查系统依赖，请稍候...${RESET}"
    get_host_info
    detect_package_manager
    detect_platform
    ensure_docker
    while true; do
        main_menu
        read -p "请输入操作序号 [0-5]: " CHOICE
        case $CHOICE in
            1)
                clear
                echo -e "${CYAN}请选择要部署的服务:${RESET}"
                echo "1) Frigate (AI 识别，需 64 位系统，资源需求较高)"
                echo "2) Shinobi (全功能录像与管理，支持 ARM64 / x86_64)"
                echo "3) go2rtc  (低延迟流媒体转发，资源占用最低)"
                echo "0) 返回主菜单"
                read -p "选择: " sub
                case $sub in
                    1) deploy_frigate ;;
                    2) deploy_shinobi ;;
                    3) deploy_go2rtc ;;
                esac
                ;;
            2) scan_network ;;
            3) manage_and_backup ;;
            4) uninstall_menu ;;
            5) set_docker_mirror ;;
            0) echo -e "${GREEN}感谢使用！再见。${RESET}"; exit 0 ;;
            *) echo -e "${RED}无效选择，请重试。${RESET}"; sleep 1 ;;
        esac
    done
}
main
