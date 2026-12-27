#!/bin/bash
DEFAULT_START_PORT=20000                         #默认起始端口
DEFAULT_SOCKS_USERNAME="userb"                   #默认socks账号
DEFAULT_SOCKS_PASSWORD="passwordb"               #默认socks密码
DEFAULT_WS_PATH="/ws"                            #默认ws路径
DEFAULT_UUID=$(cat /proc/sys/kernel/random/uuid) #默认随机UUID

IP_ADDRESSES=($(hostname -I))

generate_random_str() {
	local length="${1:-10}"
	LC_ALL=C tr -dc 'a-zA-Z0-9' </dev/urandom | head -c "$length"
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
		echo "2) 每个端口随机生成不同的账密"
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

	config_content=""
	SOCKS_ACCOUNTS_SUMMARY=()

	for ((i = 0; i < ${#IP_ADDRESSES[@]}; i++)); do
		current_port=$((START_PORT + i))
		current_ip="${IP_ADDRESSES[i]}"
		config_content+="[[inbounds]]\n"
		config_content+="port = $current_port\n"
		config_content+="protocol = \"$config_type\"\n"
		config_content+="tag = \"tag_$((i + 1))\"\n"
		config_content+="[inbounds.settings]\n"
		if [ "$config_type" == "socks" ]; then
			if [ "$SOCKS_AUTH_MODE" == "2" ]; then
				port_user=$(generate_random_str 10)
				port_pass=$(generate_random_str 12)
			else
				port_user="$SOCKS_USERNAME"
				port_pass="$SOCKS_PASSWORD"
			fi
			SOCKS_ACCOUNTS_SUMMARY+=("${current_ip}:${current_port} | ${port_user} | ${port_pass}")
			config_content+="auth = \"password\"\n"
			config_content+="udp = true\n"
			config_content+="ip = \"$current_ip\"\n"
			config_content+="[[inbounds.settings.accounts]]\n"
			config_content+="user = \"$port_user\"\n"
			config_content+="pass = \"$port_pass\"\n"
		elif [ "$config_type" == "vmess" ]; then
			config_content+="[[inbounds.settings.clients]]\n"
			config_content+="id = \"$UUID\"\n"
			config_content+="[inbounds.streamSettings]\n"
			config_content+="network = \"ws\"\n"
			config_content+="[inbounds.streamSettings.wsSettings]\n"
			config_content+="path = \"$WS_PATH\"\n\n"
		fi
		config_content+="[[outbounds]]\n"
		config_content+="sendThrough = \"$current_ip\"\n"
		config_content+="protocol = \"freedom\"\n"
		config_content+="tag = \"tag_$((i + 1))\"\n\n"
		config_content+="[[routing.rules]]\n"
		config_content+="type = \"field\"\n"
		config_content+="inboundTag = \"tag_$((i + 1))\"\n"
		config_content+="outboundTag = \"tag_$((i + 1))\"\n\n\n"
	done
	echo -e "$config_content" >/etc/xrayL/config.toml
	systemctl restart xrayL.service
	systemctl --no-pager status xrayL.service
	echo ""
	echo "生成 $config_type 配置完成"
	echo "起始端口:$START_PORT"
	echo "结束端口:$(($START_PORT + $i - 1))"
	if [ "$config_type" == "socks" ]; then
		if [ "$SOCKS_AUTH_MODE" == "2" ]; then
			echo "账号密码模式: 每个端口随机生成"
			echo "IP:端口 | 账号 | 密码"
			: >/etc/xrayL/accounts.txt
			for entry in "${SOCKS_ACCOUNTS_SUMMARY[@]}"; do
				echo "$entry"
				echo "$entry" >>/etc/xrayL/accounts.txt
			done
			echo "账号列表已保存至: /etc/xrayL/accounts.txt"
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
