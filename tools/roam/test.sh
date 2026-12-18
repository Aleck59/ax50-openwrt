#!/bin/sh
# Проверка без роутера. Подменяем sysfs и утилиты только во временной копии.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
export TEST_ROOT="$tmp"
export PATH="$tmp:$PATH"
export MAC=02:00:00:00:00:01
mkdir "$tmp/wlan0.0" "$tmp/wlan2.0"
sed 's|^bridge=.*|bridge=$TEST_ROOT|' package/ax50-base-files/files/usr/libexec/ax50-roam > "$tmp/handler"
cd "$tmp"

cat > iw <<'EOF'
#!/bin/sh
[ "$2" != "${FAIL_RADIO:-}" ] || exit 1
[ "$2" = "${RADIO:-wlan2.0}" ] || [ "$2" = "${SECOND:-}" ] || exit 0
printf 'Station %s (on %s)\n\tauthorized:\t%s\n' "$MAC" "$2" "${AUTH:-yes}"
if [ -n "${AGE:-}" ]; then printf '\tconnected time:\t%s seconds\n' "$AGE"; fi
EOF
cat > uci <<'EOF'
#!/bin/sh
echo "${UPLINK:-5}"
EOF
cat > switch_cli <<'EOF'
#!/bin/sh
case "$2" in
	GSW_MAC_TABLE_ENTRY_QUERY)
		printf '  bFound: %s\n  nPortId: %s\n  bStaticEntry: %s\n' "${FOUND:-1}" "${PORT:-0x5}" "${STATIC:-FALSE}"
		exit "${QUERY_RC:-0}" ;;
	*) echo "$*" >> "$TEST_ROOT/actions" ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > ./logger
chmod +x iw uci switch_cli logger

check() {
	expected=$1
	shift
	: > actions
	sh handler "$@"
	if [ "$(cat actions)" != "$expected" ]; then
		echo "Ошибка: $*, ожидалось '$expected', получено '$(cat actions)'" >&2
		exit 1
	fi
}

remove="dev=0 GSW_MAC_TABLE_ENTRY_REMOVE nFId=0 nMAC=$MAC"
connect() { check "$1" wlan2.0 AP-STA-CONNECTED "$MAC"; }
disconnect() { check "$1" wlan0.0 AP-STA-DISCONNECTED "$MAC"; }
connect "$remove"
# ash в BusyBox 1.30 не экспортирует присваивания перед вызовом функции.
(export PORT=0x0; connect '')
(export PORT=0x3; connect '')
(export UPLINK=3 PORT=0x3; connect "$remove")
(export UPLINK=0; connect '')
(export AUTH=no; connect '')
(export STATIC=TRUE; connect '')
(export FOUND=0; connect '')
(export QUERY_RC=1; connect '')
(export PORT=0x0; disconnect '')
(export PORT=0x0 RADIO=none; disconnect "$remove")
(export PORT=0x0 RADIO=none FAIL_RADIO=wlan2.0; disconnect '')
(export RADIO=none; disconnect '')
check '' wlan2.0 AP-STA-CONNECTED 'bad-address'
check '' wlan2.0 AP-ENABLED "$MAC"
check '' wlan2.1 AP-STA-CONNECTED "$MAC"

# Две копии записи при переходе между диапазонами. При ошибке чтения
# сохраняем предыдущий список. Удаление с CPU допускается только при уходе.
cat > poll <<'EOF'
step=0
sleep() {
	step=$((step + 1))
	case "$step" in
		1) export SECOND=none FAIL_RADIO=wlan0.0 PORT=0x0 ;;
		2) export FAIL_RADIO=none AGE=48 PORT=0x5 ;;
		# За один интервал произошли отключение и повторный вход с тем же MAC.
		3) export AGE=1 ;;
		4) export AGE=3 ;;
		5) export RADIO=none PORT=0x0 ;;
		6) exit 0 ;;
	esac
}
EOF
cat handler >> poll
: > actions
SECOND=wlan0.0 AGE=44 sh poll reconcile
[ "$(cat actions)" = "$remove
$remove
$remove" ]
echo 'ax50-roam OK'
