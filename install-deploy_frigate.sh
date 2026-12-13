#!/bin/bash
SCRIPT_NAME="全能 NVR 部署与运维平台"
SCRIPT_VERSION="5.2 Pro"
DEFAULT_FRIGATE_DIR="/opt/frigate"
DEFAULT_SHINOBI_DIR="/opt/shinobi"
DEFAULT_GO2RTC_DIR="/opt/go2rtc"
BACKUP_DIR="/opt/nvr_backups"
CAMERA_DIR="/opt/nvr"
CAMERA_DB="$CAMERA_DIR/cameras.conf"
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
RTSP_PATHS_HIK=("/Streaming/Channels/101" "/h264/ch1/main/av_stream")
RTSP_PATHS_DAHUA=("/cam/realmonitor?channel=1&subtype=0")
RTSP_PATHS_GENERIC=("/stream1" "/live/ch00_0" "/unicast/c1/s0/live" "/h264Preview_01_main" "/live" "/stream" "/1")
HOST_ARCH=""
HOST_IP=""
DOCKER_PLATFORM=""
DOCKER_COMPOSE_CMD=""
INSTALL_CMD=""
SELECTED_IMAGE=""
ASK_DIR=""
INSTALLED_CONTAINERS=()
SCAN_IPS=()
SCAN_HINTS=()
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
installed_targets() {
    local svc
    for svc in go2rtc frigate; do
        if docker ps -a --format '{{.Names}}' | grep -qx "$svc"; then
            echo "$svc"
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
wait_http() {
    local url=$1 max=$2 i
    for (( i=0; i<max; i+=3 )); do
        if curl -fs --max-time 3 -o /dev/null "$url"; then
            return 0
        fi
        sleep 3
    done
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
        go2rtc) rm -f "$dir"/go2rtc.yaml* "$dir/docker-compose.yml" ;;
    esac
    rmdir "$dir" 2>/dev/null
    echo -e "${GREEN}[成功] 相关数据已清理（摄像头库 $CAMERA_DB 已保留）。${RESET}"
}
url_encode() {
    local s=$1 out="" i c
    for (( i=0; i<${#s}; i++ )); do
        c=${s:i:1}
        case $c in
            [a-zA-Z0-9.~_-]) out+=$c ;;
            *) out+=$(printf '%%%02X' "'$c") ;;
        esac
    done
    printf '%s' "$out"
}
backup_file() {
    if [[ -f "$1" ]]; then
        cp -f "$1" "$1.bak.$(date +%Y%m%d_%H%M%S)"
    fi
    return 0
}
init_camera_db() {
    mkdir -p "$CAMERA_DIR" && touch "$CAMERA_DB" && chmod 600 "$CAMERA_DB"
}
camera_count() {
    local n
    n=$(grep -c . "$CAMERA_DB" 2>/dev/null)
    echo "${n:-0}"
}
probe_rtsp() {
    timeout 12 ffprobe -nostdin -v error -rtsp_transport tcp -select_streams v:0 -show_entries stream=codec_name,width,height -of csv=p=0 "$1" 2>/dev/null | head -n 1
}
identify_device() {
    local ip=$1 user=$2 pass=$3 model
    model=$(curl -s --digest -u "$user:$pass" --max-time 5 "http://$ip/ISAPI/System/deviceInfo" 2>/dev/null | sed -n 's:.*<model>\(.*\)</model>.*:\1:p' | head -n 1)
    if [[ -z "$model" ]]; then
        model=$(curl -s --digest -u "$user:$pass" --max-time 5 "http://$ip/cgi-bin/magicBox.cgi?action=getDeviceType" 2>/dev/null | sed -n 's/^type=//p' | tr -d '\r' | head -n 1)
    fi
    echo "$model"
}
write_go2rtc_config() {
    local dir=$1 f name url
    f="$dir/go2rtc.yaml"
    mkdir -p "$dir" || return 1
    backup_file "$f"
    {
        printf 'api:\n  listen: ":1984"\n'
        if [[ -s $CAMERA_DB ]]; then
            printf 'streams:\n'
            while IFS='|' read -r name url; do
                [[ -z "$name" ]] && continue
                printf '  %s:\n    - "%s"\n' "$name" "$url"
            done < "$CAMERA_DB"
        else
            printf 'streams: {}\n'
        fi
    } > "$f"
    echo -e "${GREEN}--> go2rtc 配置已写入: $f${RESET}"
}
write_frigate_config() {
    local dir=$1 f name url
    f="$dir/config/config.yml"
    mkdir -p "$dir/config" || return 1
    backup_file "$f"
    {
        printf 'mqtt:\n  enabled: false\n'
        printf 'detectors:\n  cpu1:\n    type: cpu\n'
        printf 'record:\n  enabled: true\n  retain:\n    days: 7\n    mode: motion\n'
        printf 'cameras:\n'
        if [[ -s $CAMERA_DB ]]; then
            while IFS='|' read -r name url; do
                [[ -z "$name" ]] && continue
                printf '  %s:\n    ffmpeg:\n      inputs:\n        - path: "%s"\n          roles:\n            - detect\n            - record\n' "$name" "$url"
            done < "$CAMERA_DB"
        else
            printf '  dummy_camera:\n    ffmpeg:\n      inputs:\n        - path: "rtsp://admin:password@192.168.1.100:554/stream1"\n          roles:\n            - detect\n            - record\n'
        fi
    } > "$f"
    echo -e "${GREEN}--> Frigate 配置已写入: $f${RESET}"
}
frigate_fps() {
    curl -fs --max-time 5 http://127.0.0.1:5000/api/stats 2>/dev/null | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("cameras",{}).get(sys.argv[1],{}).get("camera_fps",0))' "$1" 2>/dev/null
}
health_check() {
    local name=$1 state restarts cam url fps err
    echo -e "\n${CYAN}========== 健康检查: $name ==========${RESET}"
    state=$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null)
    restarts=$(docker inspect -f '{{.RestartCount}}' "$name" 2>/dev/null)
    if [[ "$state" != "running" || "${restarts:-0}" -gt 0 ]]; then
        echo -e "  ${RED}✘ 容器异常: 状态=${state:-未知}, 重启次数=${restarts:-未知}${RESET}"
        show_logs_on_failure "$name"
        return 1
    fi
    echo -e "  ${GREEN}✔ 容器运行中，无重启${RESET}"
    case $name in
        go2rtc)
            if wait_http "http://127.0.0.1:1984/api/streams" 30; then
                echo -e "  ${GREEN}✔ go2rtc API 正常 (端口 1984)${RESET}"
            else
                echo -e "  ${RED}✘ go2rtc API 无响应${RESET}"
            fi
            if [[ -s $CAMERA_DB ]]; then
                while IFS='|' read -r cam url; do
                    [[ -z "$cam" ]] && continue
                    if [[ -n "$(probe_rtsp "$url")" ]]; then
                        echo -e "  ${GREEN}✔ 摄像头 $cam: 视频流在线${RESET}"
                    else
                        echo -e "  ${RED}✘ 摄像头 $cam: 视频流不可达（检查 IP、账号密码、RTSP 是否开启）${RESET}"
                    fi
                done < "$CAMERA_DB"
            else
                echo -e "  ${YELLOW}- 尚未接入任何摄像头${RESET}"
            fi
            ;;
        frigate)
            if wait_http "http://127.0.0.1:5000/api/version" 90; then
                echo -e "  ${GREEN}✔ Frigate API 正常 (端口 5000)${RESET}"
                sleep 20
                if [[ -s $CAMERA_DB ]]; then
                    while IFS='|' read -r cam url; do
                        [[ -z "$cam" ]] && continue
                        fps=$(frigate_fps "$cam")
                        if [[ ! "$fps" =~ ^[0-9.]+$ ]]; then
                            echo -e "  ${YELLOW}- 摄像头 $cam: 无法获取运行状态（需要 python3）${RESET}"
                        elif awk -v f="$fps" 'BEGIN{exit !(f>0)}'; then
                            echo -e "  ${GREEN}✔ 摄像头 $cam: 正在处理画面 (${fps} fps)${RESET}"
                        else
                            echo -e "  ${RED}✘ 摄像头 $cam: 暂无画面，请检查地址或网络${RESET}"
                        fi
                    done < "$CAMERA_DB"
                fi
            else
                echo -e "  ${RED}✘ Frigate API 无响应（可能仍在初始化）${RESET}"
            fi
            err=$(docker logs --tail 200 frigate 2>&1 | grep -iE 'error|unable|failed' | tail -n 1)
            if [[ -n "$err" ]]; then
                echo -e "  ${YELLOW}最近错误: ${err:0:160}${RESET}"
            fi
            ;;
    esac
    return 0
}
apply_service_config() {
    local svc=$1 dir
    dir=$(get_service_dir "$svc")
    echo -e "\n${BLUE}>>> 更新 $svc 配置并重启服务...${RESET}"
    case $svc in
        go2rtc) write_go2rtc_config "$dir" || return 1 ;;
        frigate) write_frigate_config "$dir" || return 1 ;;
        *) return 0 ;;
    esac
    if ! docker restart "$svc" >/dev/null 2>&1; then
        echo -e "${RED}[失败] 重启 $svc 失败。${RESET}"
        show_logs_on_failure "$svc"
        return 1
    fi
    if verify_container "$svc" 15; then
        health_check "$svc"
    fi
}
list_cameras() {
    init_camera_db
    if [[ ! -s $CAMERA_DB ]]; then
        echo -e "${YELLOW}暂未接入任何摄像头。${RESET}"
        return 1
    fi
    local i=1 cam url
    printf "%-4s %-12s %s\n" "No." "名称" "地址（密码已隐藏）"
    while IFS='|' read -r cam url; do
        printf "%-4s %-12s %s\n" "$i" "$cam" "$(sed -E 's#(rtsp://[^:]+:)[^@]*@#\1****@#' <<<"$url")"
        i=$((i+1))
    done < "$CAMERA_DB"
    return 0
}
manage_cameras() {
    banner "$CYAN" "已接入摄像头管理"
    list_cameras || { press_any_key; return; }
    local sel total cam svc
    read -p "请输入要删除的编号（回车取消）: " sel
    [[ "$sel" =~ ^[0-9]+$ ]] || { press_any_key; return; }
    total=$(camera_count)
    if (( sel < 1 || sel > total )); then
        echo -e "${RED}[错误] 编号无效。${RESET}"
        press_any_key
        return
    fi
    cam=$(sed -n "${sel}p" "$CAMERA_DB" | cut -d'|' -f1)
    read -p "确定删除摄像头 [$cam] 并更新服务配置？[y/N]: " c
    if [[ ! "$c" =~ ^[Yy]$ ]]; then
        press_any_key
        return
    fi
    sed -i "${sel}d" "$CAMERA_DB"
    echo -e "${GREEN}[成功] 已从摄像头库移除 $cam。${RESET}"
    while read -r svc; do
        apply_service_config "$svc"
    done < <(installed_targets)
    press_any_key
}
add_camera_flow() {
    local prefill_ip=$1 hint=$2
    local -a targets paths
    local ip port user pass name default_name model eu ep path url info found_url="" found_path="" c svc
    mapfile -t targets < <(installed_targets)
    if (( ${#targets[@]} == 0 )); then
        echo -e "${RED}[提示] 尚未部署 go2rtc 或 Frigate，无法自动接入摄像头。请先完成部署。${RESET}"
        press_any_key
        return
    fi
    check_dependency ffprobe ffmpeg || { press_any_key; return; }
    init_camera_db
    read -p "摄像头 IP ${prefill_ip:+[默认 $prefill_ip]}: " ip
    ip=${ip:-$prefill_ip}
    if ! [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        echo -e "${RED}[错误] IP 格式不正确。${RESET}"
        press_any_key
        return
    fi
    read -p "RTSP 端口 [默认 554]: " port
    port=${port:-554}
    if ! [[ "$port" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
        echo -e "${RED}[错误] 端口无效。${RESET}"
        press_any_key
        return
    fi
    read -p "摄像头用户名 [默认 admin]: " user
    user=${user:-admin}
    read -r -s -p "摄像头密码: " pass
    echo ""
    echo -e "${CYAN}--> 尝试识别设备型号...${RESET}"
    model=$(identify_device "$ip" "$user" "$pass")
    if [[ -n "$model" ]]; then
        echo -e "${GREEN}--> 设备型号: $model${RESET}"
        if [[ "$model" == DS-* ]]; then
            hint=hik
        fi
    else
        echo -e "${YELLOW}--> 未能通过 HTTP 识别型号，将直接探测视频流。${RESET}"
    fi
    default_name="cam$(( $(camera_count) + 1 ))"
    read -p "摄像头名称（字母/数字/下划线）[默认 $default_name]: " name
    name=${name:-$default_name}
    if ! [[ "$name" =~ ^[A-Za-z0-9_]+$ ]]; then
        echo -e "${RED}[错误] 名称只能包含字母、数字和下划线。${RESET}"
        press_any_key
        return
    fi
    if grep -q "^$name|" "$CAMERA_DB"; then
        echo -e "${RED}[错误] 名称 $name 已存在，请先删除旧摄像头或更换名称。${RESET}"
        press_any_key
        return
    fi
    case $hint in
        hik) paths=("${RTSP_PATHS_HIK[@]}" "${RTSP_PATHS_DAHUA[@]}" "${RTSP_PATHS_GENERIC[@]}") ;;
        dahua) paths=("${RTSP_PATHS_DAHUA[@]}" "${RTSP_PATHS_HIK[@]}" "${RTSP_PATHS_GENERIC[@]}") ;;
        *) paths=("${RTSP_PATHS_GENERIC[@]}" "${RTSP_PATHS_HIK[@]}" "${RTSP_PATHS_DAHUA[@]}") ;;
    esac
    eu=$(url_encode "$user")
    ep=$(url_encode "$pass")
    echo -e "\n${CYAN}--> 开始自动探测视频流地址（每个路径最多等待 12 秒）...${RESET}"
    for path in "${paths[@]}"; do
        url="rtsp://$eu:$ep@$ip:$port$path"
        printf "    %-38s " "$path"
        info=$(probe_rtsp "$url")
        if [[ -n "$info" ]]; then
            echo -e "${GREEN}可用 ($info)${RESET}"
            found_url=$url
            found_path=$path
            break
        fi
        echo -e "${YELLOW}无响应${RESET}"
    done
    if [[ -z "$found_url" ]]; then
        echo -e "\n${RED}[失败] 所有常见地址均无法取得视频流，请检查:${RESET}"
        echo "  1. 用户名、密码是否正确（海康新设备需先激活并设置密码）"
        echo "  2. 摄像头是否已开启 RTSP（海康: 配置 > 网络 > 高级配置 > 集成协议）"
        echo "  3. RTSP 端口是否为 554，IP 是否正确"
        echo "  4. 码流路径不在常见列表中，可用 VLC 确认后再手动写入 $CAMERA_DB"
        press_any_key
        return
    fi
    echo -e "${GREEN}--> 找到可用码流: $found_path${RESET}"
    read -p "确认将 [$name] 接入 ${targets[*]} 并自动重启服务？[Y/n]: " c
    if [[ "$c" =~ ^[Nn]$ ]]; then
        echo -e "${BLUE}[已取消]${RESET}"
        press_any_key
        return
    fi
    printf '%s|%s\n' "$name" "$found_url" >> "$CAMERA_DB"
    chmod 600 "$CAMERA_DB"
    echo -e "${GREEN}--> 已写入摄像头库。${RESET}"
    for svc in "${targets[@]}"; do
        apply_service_config "$svc"
    done
    press_any_key
}
scan_network() {
    banner "$BLUE" "局域网摄像头扫描"
    check_dependency nmap nmap || { press_any_key; return; }
    local default_subnet subnet raw groups ip ports hint tag rtsp idx=1 sel
    default_subnet=$(ip -4 addr show | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+' | grep -v '^127\.' | head -n 1)
    read -p "请输入要扫描的网段 (直接回车默认: $default_subnet): " subnet
    subnet=${subnet:-$default_subnet}
    if [[ -z "$subnet" ]]; then
        echo -e "${RED}[错误] 未指定网段。${RESET}"
        press_any_key
        return
    fi
    echo -e "\n${CYAN}正在扫描 $subnet，请稍候...${RESET}"
    raw=$(nmap -p 80,554,5544,8000,8080,8099,37777 --open "$subnet" -oG - 2>/dev/null | awk '/Ports:/{ip=$2; sub(/.*Ports: /,""); n=split($0,a,", "); for(i=1;i<=n;i++) if(a[i] ~ /\/open\//){split(a[i],p,"/"); print ip, p[1]}}' | sort -u)
    if [[ -z "$raw" ]]; then
        echo -e "${RED}[结果] 未在该网段发现开放相关端口的设备。${RESET}"
        press_any_key
        return
    fi
    groups=$(awk '{a[$1]=a[$1]" "$2} END{for(i in a) print i, a[i]}' <<<"$raw" | sort -V)
    SCAN_IPS=()
    SCAN_HINTS=()
    echo -e "\n${GREEN}扫描完成，发现以下设备（输入编号即可接入）：${RESET}"
    echo "------------------------------------------------------------------------"
    printf "%-4s %-16s %-18s %s\n" "No." "IP 地址" "开放端口" "设备推测"
    echo "------------------------------------------------------------------------"
    while read -r ip ports; do
        hint=""
        tag="Web 设备（可能是 NVR/摄像头管理页）"
        if [[ " $ports " == *" 37777 "* ]]; then
            hint=dahua
            tag="大华 Dahua 私有端口"
        elif [[ " $ports " == *" 8000 "* ]]; then
            hint=hik
            tag="海康 Hikvision 私有端口"
        fi
        rtsp="${YELLOW}无 RTSP${RESET}"
        if [[ " $ports " == *" 554 "* || " $ports " == *" 5544 "* ]]; then
            rtsp="${GREEN}RTSP 可用${RESET}"
        fi
        printf "%-4s %-16s %-18s %b %b\n" "$idx)" "$ip" "$ports" "$tag" "$rtsp"
        SCAN_IPS+=("$ip")
        SCAN_HINTS+=("$hint")
        idx=$((idx+1))
    done <<<"$groups"
    echo "------------------------------------------------------------------------"
    read -p "输入编号接入该摄像头（回车返回）: " sel
    if [[ "$sel" =~ ^[0-9]+$ ]] && (( sel >= 1 && sel <= ${#SCAN_IPS[@]} )); then
        add_camera_flow "${SCAN_IPS[$((sel-1))]}" "${SCAN_HINTS[$((sel-1))]}"
    else
        press_any_key
    fi
}
health_all() {
    banner "$CYAN" "全部服务健康检查"
    get_installed_containers
    if (( ${#INSTALLED_CONTAINERS[@]} == 0 )); then
        echo -e "${YELLOW}当前未检测到任何服务。${RESET}"
        press_any_key
        return
    fi
    local svc
    for svc in "${INSTALLED_CONTAINERS[@]}"; do
        health_check "$svc"
    done
    press_any_key
}
camera_menu() {
    banner "$CYAN" "摄像头中心"
    echo "1. 扫描局域网并接入摄像头"
    echo "2. 手动添加摄像头"
    echo "3. 查看 / 删除已接入摄像头"
    echo "4. 全部服务健康检查"
    echo "0. 返回主菜单"
    echo "----------------------------------------"
    read -p "请选择 [0-4]: " op
    case $op in
        1) scan_network ;;
        2) add_camera_flow "" "" ;;
        3) manage_cameras ;;
        4) health_all ;;
    esac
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
        if wait_http "http://127.0.0.1:$port/" 60; then
            echo -e "${GREEN}--> Web 服务响应正常。${RESET}"
        else
            echo -e "${YELLOW}--> Web 服务暂未响应，首次初始化可能较慢，请稍后访问。${RESET}"
        fi
        echo -e "\n${GREEN}========================================${RESET}"
        echo -e "${GREEN}      Shinobi 部署成功!                 ${RESET}"
        echo -e "${GREEN}========================================${RESET}"
        echo -e "${BLUE}访问地址: ${GREEN}http://$HOST_IP:$port/super${RESET}"
        echo -e "${BLUE}超级账号: ${YELLOW}admin@shinobi.video${RESET}"
        echo -e "${BLUE}初始密码: ${YELLOW}$super_pass${RESET}"
        echo -e "${YELLOW}提示: 若 config 目录原本已有数据，密码以原数据为准。${RESET}"
        echo -e "${YELLOW}提示: Shinobi 需在 Web 界面手动添加摄像头，可使用“摄像头中心”扫描结果中的 IP 和 RTSP 地址。${RESET}"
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
    local image=$SELECTED_IMAGE use_dri=""
    echo -e "${GREEN}--> 已选择镜像: $image${RESET}"
    echo -e "\n${CYAN}[步骤 2/3] 检查端口${RESET}"
    check_ports 5000 8554 8555 || { press_any_key; return; }
    echo -e "\n${CYAN}[步骤 3/3] 配置存储路径${RESET}"
    ask_dir "$DEFAULT_FRIGATE_DIR" || { press_any_key; return; }
    local path=$ASK_DIR
    mkdir -p "$path/config" "$path/media" || { echo -e "${RED}[错误] 无法创建目录 $path${RESET}"; press_any_key; return; }
    check_disk "$path" || { press_any_key; return; }
    if [[ -d /dev/dri && "$DOCKER_PLATFORM" == "linux/amd64" ]]; then
        use_dri=1
        echo -e "${GREEN}--> 检测到 /dev/dri，已挂载到容器（如需硬件解码请在 config.yml 中配置 hwaccel_args）。${RESET}"
    else
        echo -e "${YELLOW}--> 未挂载显卡设备，将使用 CPU 处理，多路摄像头时 CPU 占用较高。${RESET}"
    fi
    {
        printf 'services:\n  frigate:\n    container_name: frigate\n    image: %s\n    platform: %s\n    privileged: true\n    restart: unless-stopped\n    shm_size: "512mb"\n' "$image" "$DOCKER_PLATFORM"
        if [[ -n "$use_dri" ]]; then
            printf '    devices:\n      - /dev/dri:/dev/dri\n'
        fi
        printf '    volumes:\n      - ./config:/config\n      - ./media:/media/frigate\n      - /etc/localtime:/etc/localtime:ro\n    ports:\n      - "5000:5000"\n      - "8554:8554"\n      - "8555:8555/tcp"\n      - "8555:8555/udp"\n'
    } > "$path/docker-compose.yml"
    [[ -f "$path/config/config.yml" ]] || write_frigate_config "$path"
    echo -e "\n${BLUE}正在拉取并启动容器...${RESET}"
    if compose_up "$path" && verify_container frigate 20; then
        echo -e "\n${GREEN}[成功] Frigate 容器已稳定运行！${RESET}"
        echo -e "访问地址: ${GREEN}http://$HOST_IP:5000${RESET}"
        read -p "是否现在接入摄像头（自动探测地址、写入配置并重启）？[Y/n]: " c
        if [[ ! "$c" =~ ^[Nn]$ ]]; then
            add_camera_flow "" ""
            return
        fi
        health_check frigate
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
    init_camera_db
    [[ -f "$path/go2rtc.yaml" ]] || write_go2rtc_config "$path"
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
        echo -e "\n${GREEN}[成功] go2rtc 容器已稳定运行！${RESET}"
        echo -e "访问地址: ${GREEN}http://$HOST_IP:1984${RESET}"
        read -p "是否现在接入摄像头（自动探测地址、写入配置并重启）？[Y/n]: " c
        if [[ ! "$c" =~ ^[Nn]$ ]]; then
            add_camera_flow "" ""
            return
        fi
        health_check go2rtc
    else
        echo -e "${RED}[失败] go2rtc 未能稳定运行，请根据上方日志排查。${RESET}"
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
    if [[ -s $CAMERA_DB ]] && cp "$CAMERA_DB" "$BACKUP_DIR/cameras_$ts.conf"; then
        echo -e "${GREEN}[成功] 摄像头库已备份${RESET}"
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
    echo -e "  2. ${CYAN}📡 摄像头中心${RESET} (扫描 / 一键接入 / 管理 / 健康检查)"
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
    init_camera_db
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
            2) camera_menu ;;
            3) manage_and_backup ;;
            4) uninstall_menu ;;
            5) set_docker_mirror ;;
            0) echo -e "${GREEN}感谢使用！再见。${RESET}"; exit 0 ;;
            *) echo -e "${RED}无效选择，请重试。${RESET}"; sleep 1 ;;
        esac
    done
}
main
