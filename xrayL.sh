#!/bin/bash
DEFAULT_START_PORT=20000                         #默认起始端口
DEFAULT_SOCKS_USERNAME="userb"                   #默认socks账号
DEFAULT_SOCKS_PASSWORD="passwordb"               #默认socks密码
DEFAULT_WS_PATH="/ws"                            #默认ws路径
DEFAULT_UUID=$(cat /proc/sys/kernel/random/uuid) #默认随机UUID

IP_ADDRESSES=($(hostname -I))

# 批量缓冲随机字符，避免大批量端口时频繁创建子进程
RANDOM_BUF=""
RANDOM_POS=0
generate_random_str() {
	local length="${1:-10}"
	local remaining=$((${#RANDOM_BUF} - RANDOM_POS))
	if [ "$remaining" -lt "$length" ]; then
		RANDOM_BUF=$(LC_ALL=C tr -dc 'a-zA-Z0-9' </dev/urandom | head -c 4096)
		RANDOM_POS=0
	fi
	RAND_RESULT="${RANDOM_BUF:RANDOM_POS:length}"
	RANDOM_POS=$((RANDOM_POS + length))
}

install_xray() {
	echo "安装 Xray..."
	apt-get install unzip -y || yum install unzip -y
	wget https://github.com/XTLS/Xray-core/releases/download/v1.8.3/Xray-linux-64.zip
	unzip Xray-linux-64.zip
	mv xray /usr/local/bin/xrayL
	chmod +x /usr/local/bin/xrayL
	cat <<EOF >/etc/systemd/system/xrayL.service
[Unit]
Description=XrayL Service
After=network.target

[Service]
ExecStart=/usr/local/bin/xrayL -c /etc/xrayL/config.toml
Restart=on-failure
User=nobody
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
	systemctl daemon-reload
	systemctl enable xrayL.service
	systemctl start xrayL.service
	echo "Xray 安装完成."
}

config_xray() {
	config_type=$1
	mkdir -p /etc/xrayL
	if [ "$config_type" != "socks" ] && [ "$config_type" != "vmess" ]; then
		echo "类型错误！仅支持socks和vmess."
		exit 1
	fi

	read -p "起始端口 (默认 $DEFAULT_START_PORT): " START_PORT
	START_PORT=${START_PORT:-$DEFAULT_START_PORT}
	if [ "$config_type" == "socks" ]; then
		echo "请选择 SOCKS 账号密码模式:"
		echo "1) 统一填写账号密码 (所有端口共用同一组)"
		echo "2) 每个端口随机生成不同的账密 (仅写入文件，不在终端打印)"
		read -p "请输入选项 (1/2, 默认 1): " SOCKS_AUTH_MODE
		SOCKS_AUTH_MODE=${SOCKS_AUTH_MODE:-1}

		if [ "$SOCKS_AUTH_MODE" == "2" ]; then
			echo "已选择: 每个端口随机生成不同的账密"
		else
			SOCKS_AUTH_MODE="1"
			read -p "SOCKS 账号 (默认 $DEFAULT_SOCKS_USERNAME): " SOCKS_USERNAME
			SOCKS_USERNAME=${SOCKS_USERNAME:-$DEFAULT_SOCKS_USERNAME}

			read -p "SOCKS 密码 (默认 $DEFAULT_SOCKS_PASSWORD): " SOCKS_PASSWORD
			SOCKS_PASSWORD=${SOCKS_PASSWORD:-$DEFAULT_SOCKS_PASSWORD}
		fi
	elif [ "$config_type" == "vmess" ]; then
		read -p "UUID (默认随机): " UUID
		UUID=${UUID:-$DEFAULT_UUID}
		read -p "WebSocket 路径 (默认 $DEFAULT_WS_PATH): " WS_PATH
		WS_PATH=${WS_PATH:-$DEFAULT_WS_PATH}
	fi

	local total_ports=${#IP_ADDRESSES[@]}
	if [ "$total_ports" -eq 0 ]; then
		echo "未检测到可用 IP 地址，退出配置。"
		exit 1
	fi

	# 使用文件描述符直接流式写入，避免大规模端口时内存拼接和重复打开文件
	: >/etc/xrayL/config.toml
	exec 3>/etc/xrayL/config.toml
	if [ "$config_type" == "socks" ] && [ "$SOCKS_AUTH_MODE" == "2" ]; then
		: >/etc/xrayL/accounts.txt
		exec 4>/etc/xrayL/accounts.txt
	fi

	for ((i = 0; i < total_ports; i++)); do
		current_port=$((START_PORT + i))
		current_ip="${IP_ADDRESSES[i]}"
		tag="tag_$((i + 1))"

		printf '[[inbounds]]\nport = %s\nprotocol = "%s"\ntag = "%s"\n[inbounds.settings]\n' \
			"$current_port" "$config_type" "$tag" >&3

		if [ "$config_type" == "socks" ]; then
			if [ "$SOCKS_AUTH_MODE" == "2" ]; then
				generate_random_str 10
				CURRENT_USER="$RAND_RESULT"
				generate_random_str 12
				CURRENT_PASS="$RAND_RESULT"
				printf '%s:%s:%s:%s\n' "$current_ip" "$current_port" "$CURRENT_USER" "$CURRENT_PASS" >&4
			else
				CURRENT_USER="$SOCKS_USERNAME"
				CURRENT_PASS="$SOCKS_PASSWORD"
			fi
			printf 'auth = "password"\nudp = true\nip = "%s"\n[[inbounds.settings.accounts]]\nuser = "%s"\npass = "%s"\n' \
				"$current_ip" "$CURRENT_USER" "$CURRENT_PASS" >&3
		elif [ "$config_type" == "vmess" ]; then
			printf '[[inbounds.settings.clients]]\nid = "%s"\n[inbounds.streamSettings]\nnetwork = "ws"\n[inbounds.streamSettings.wsSettings]\npath = "%s"\n\n' \
				"$UUID" "$WS_PATH" >&3
		fi

		printf '[[outbounds]]\nsendThrough = "%s"\nprotocol = "freedom"\ntag = "%s"\n\n[[routing.rules]]\ntype = "field"\ninboundTag = "%s"\noutboundTag = "%s"\n\n\n' \
			"$current_ip" "$tag" "$tag" "$tag" >&3
	done

	exec 3>&-
	if [ "$config_type" == "socks" ] && [ "$SOCKS_AUTH_MODE" == "2" ]; then
		exec 4>&-
	fi

	systemctl restart xrayL.service
	systemctl --no-pager status xrayL.service
	echo ""
	echo "生成 $config_type 配置完成"
	echo "起始端口:$START_PORT"
	echo "结束端口:$((START_PORT + total_ports - 1))"
	echo "生成端口总数:$total_ports"
	if [ "$config_type" == "socks" ]; then
		if [ "$SOCKS_AUTH_MODE" == "2" ]; then
			echo "账号密码模式: 每个端口随机生成"
			echo "保存目录: /etc/xrayL/"
			echo "账密文件: /etc/xrayL/accounts.txt"
			echo "文件格式: IP:端口:用户名:密码"
		else
			echo "账号密码模式: 统一填写"
			echo "socks账号:$SOCKS_USERNAME"
			echo "socks密码:$SOCKS_PASSWORD"
		fi
	elif [ "$config_type" == "vmess" ]; then
		echo "UUID:$UUID"
		echo "ws路径:$WS_PATH"
	fi
	echo ""
}

main() {
	[ -x "$(command -v xrayL)" ] || install_xray
	if [ $# -eq 1 ]; then
		config_type="$1"
	else
		read -p "选择生成的节点类型 (socks/vmess): " config_type
	fi
	if [ "$config_type" == "vmess" ]; then
		config_xray "vmess"
	elif [ "$config_type" == "socks" ]; then
		config_xray "socks"
	else
		echo "未正确选择类型，使用默认sokcs配置."
		config_xray "socks"
	fi
}
main "$@"
