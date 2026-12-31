#!/usr/bin/env bash
# rbackup-ui 安装器 --service-auth 行为自测
# 不联网、不需要 root：用伪安装包 + stub systemctl，在临时 HOME 里安装并检查生成的 unit。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# ---------- 伪安装包 ----------
PKG_ROOT="$WORK/pkg"
SRC="$PKG_ROOT/rbackup-ui-linux-amd64"
mkdir -p "$SRC"
for f in rbackup-tui rbackup-web rbackup-cli; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$SRC/$f"
    chmod +x "$SRC/$f"
done
printf 'x=1\n' > "$SRC/config1.ini.example"
printf 'x=1\n' > "$SRC/config2.ini.example"
printf '# test\n' > "$SRC/README.md"
printf 'test\n' > "$SRC/LICENSE"
TARBALL="$WORK/rbackup-ui-v0.0.0-test-linux-amd64.tar.gz"
tar czf "$TARBALL" -C "$PKG_ROOT" rbackup-ui-linux-amd64

# ---------- stub systemctl ----------
SYSTEMCTL_STUB="$WORK/systemctl"
cat > "$SYSTEMCTL_STUB" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${SYSTEMCTL_LOG:?}"
exit 0
EOS
chmod +x "$SYSTEMCTL_STUB"
SYSTEMCTL_LOG="$WORK/systemctl.log"
: > "$SYSTEMCTL_LOG"

fail() { printf '✗ %s\n' "$*" >&2; exit 1; }
ok() { printf '✓ %s\n' "$*"; }
assert_contains() { grep -q -- "$2" "$1" || fail "$3（缺少: $2）"; }
assert_not_contains() { if grep -q -- "$2" "$1"; then fail "$3（不应出现: $2）"; fi; }

# ---------- 安装辅助 ----------
install_case() {  # install_case <case> [installer args...]
    local case_name="$1"; shift
    local home="$WORK/$case_name/home"
    mkdir -p "$home"
    HOME="$home" \
    XDG_CONFIG_HOME="$home/.config" \
    XDG_DATA_HOME="$home/.local/share" \
    XDG_STATE_HOME="$home/.local/state" \
    XDG_RUNTIME_DIR="$home/run" \
    SYSTEMCTL="$SYSTEMCTL_STUB" \
    SYSTEMCTL_LOG="$SYSTEMCTL_LOG" \
    bash "$ROOT/install.sh" --user --from "$TARBALL" --version v0.0.0-test --no-config "$@"
}
case_home() { printf '%s' "$WORK/$1/home"; }
cfgdir() { printf '%s/.config/rbackup-ui' "$(case_home "$1")"; }
unit_path() { printf '%s/.config/systemd/user/rbackup-web.service' "$(case_home "$1")"; }

# ---------- 1) token 模式：自动生成 token，只带 token 参数 ----------
install_case token --service-auth token >/dev/null 2>&1
assert_contains "$(unit_path token)" "--web-token-file $(cfgdir token)/web.token" "token 模式应写 token 参数"
assert_not_contains "$(unit_path token)" "--web-password-hash-file" "token 模式不应写密码参数"
[ -s "$(cfgdir token)/web.token" ] || fail "token 模式应自动生成 web.token"
[ "$(cat "$(cfgdir token)/service-auth")" = "token" ] || fail "应持久化 service-auth=token"
assert_contains "$SYSTEMCTL_LOG" "--user enable rbackup-web" "应 enable 用户级服务"
ok "token 模式"

# ---------- 2) password 模式：忽略残留的 token/totp 文件 ----------
mkdir -p "$(cfgdir password)"
printf 'hash\n' > "$(cfgdir password)/web.passwd"
printf 'stray-token\n' > "$(cfgdir password)/web.token"
printf 'stray-secret\n' > "$(cfgdir password)/web.totp"
install_case password --service-auth password >/dev/null 2>&1
assert_contains "$(unit_path password)" "--web-password-hash-file $(cfgdir password)/web.passwd" "password 模式应写密码参数"
assert_not_contains "$(unit_path password)" "--web-token-file" "password 模式不应写 token 参数"
assert_not_contains "$(unit_path password)" "--web-2fa" "password 模式不应写 TOTP 参数"
[ "$(cat "$(cfgdir password)/service-auth")" = "password" ] || fail "应持久化 service-auth=password"
ok "password 模式（忽略残留 token/totp）"

# ---------- 3) password+totp：web.totp 不存在也自动带 2FA 策略参数 ----------
mkdir -p "$(cfgdir ptotp)"
printf 'hash\n' > "$(cfgdir ptotp)/web.passwd"
install_case ptotp --service-auth password+totp >/dev/null 2>&1
assert_contains "$(unit_path ptotp)" "--web-password-hash-file $(cfgdir ptotp)/web.passwd" "password+totp 应写密码参数"
assert_contains "$(unit_path ptotp)" "--web-2fa totp" "password+totp 应写 2FA 策略"
assert_contains "$(unit_path ptotp)" "--web-totp-secret-file $(cfgdir ptotp)/web.totp" "应写 TOTP secret 路径"
assert_not_contains "$(unit_path ptotp)" "--web-token-file" "不应带 token 参数"
[ ! -e "$(cfgdir ptotp)/web.token" ] || fail "password+totp 不应生成 token"
ok "password+totp 模式"

# ---------- 4) token+password+totp ----------
mkdir -p "$(cfgdir tptotp)"
printf 'hash\n' > "$(cfgdir tptotp)/web.passwd"
install_case tptotp --service-auth token+password+totp >/dev/null 2>&1
u="$(unit_path tptotp)"
assert_contains "$u" "--web-password-hash-file $(cfgdir tptotp)/web.passwd" "应写密码参数"
assert_contains "$u" "--web-2fa totp" "应写 2FA 策略"
assert_contains "$u" "--web-token-file $(cfgdir tptotp)/web.token" "应写 token 参数"
[ -s "$(cfgdir tptotp)/web.token" ] || fail "应生成 token"
[ "$(cat "$(cfgdir tptotp)/service-auth")" = "token+password+totp" ] || fail "应持久化模式"
ok "token+password+totp 模式"

# ---------- 5) auto 默认：按现有文件自动补齐，不写 service-auth ----------
mkdir -p "$(cfgdir auto)"
printf 'hash\n' > "$(cfgdir auto)/web.passwd"
printf 'tok\n' > "$(cfgdir auto)/web.token"
printf 'sec\n' > "$(cfgdir auto)/web.totp"
install_case auto >/dev/null 2>&1
u="$(unit_path auto)"
assert_contains "$u" "--web-password-hash-file" "auto 应识别密码文件"
assert_contains "$u" "--web-2fa totp" "auto 应识别 totp 文件"
assert_contains "$u" "--web-token-file" "auto 应识别 token 文件"
[ ! -e "$(cfgdir auto)/service-auth" ] || fail "纯 auto 不应写 service-auth"
ok "auto 兼容模式"

# ---------- 6) 显式模式持久化；显式 auto 清除 ----------
mkdir -p "$(cfgdir persist)"
printf 'hash\n' > "$(cfgdir persist)/web.passwd"
install_case persist --service-auth password >/dev/null 2>&1
printf 'tok\n' > "$(cfgdir persist)/web.token"
install_case persist >/dev/null 2>&1
assert_not_contains "$(unit_path persist)" "--web-token-file" "重跑未指定时应沿用已保存的 password 模式"
[ "$(cat "$(cfgdir persist)/service-auth")" = "password" ] || fail "已保存模式应保留"
install_case persist --service-auth auto >/dev/null 2>&1
assert_contains "$(unit_path persist)" "--web-token-file" "显式 auto 应恢复自动探测"
[ ! -e "$(cfgdir persist)/service-auth" ] || fail "显式 auto 应清除 service-auth 记录"
ok "模式持久化与 --service-auth auto 复位"

# ---------- 7) 缺密码文件：中止且不写 unit ----------
if install_case missing --service-auth password >"$WORK/missing.log" 2>&1; then
    fail "缺 web.passwd 时 password 模式应失败"
fi
grep -q "web.passwd" "$WORK/missing.log" || fail "错误信息应提示 web.passwd"
[ ! -e "$(unit_path missing)" ] || fail "失败时不应写 unit"
ok "缺密码文件时中止"

# ---------- 8) none：不生成任何凭据、不带认证参数 ----------
install_case none --service-auth none >/dev/null 2>&1
u="$(unit_path none)"
assert_not_contains "$u" "--web-token-file" "none 不应带 token 参数"
assert_not_contains "$u" "--web-password-hash-file" "none 不应带密码参数"
assert_not_contains "$u" "--web-2fa" "none 不应带 2FA 参数"
[ ! -e "$(cfgdir none)/web.token" ] || fail "none 不应生成 token"
[ "$(cat "$(cfgdir none)/service-auth")" = "none" ] || fail "应持久化 none"
ok "none 模式"

# ---------- 9) 非法模式被拒绝 ----------
if install_case bad --service-auth bogus >/dev/null 2>&1; then
    fail "非法 --service-auth 应被拒绝"
fi
ok "非法模式被拒绝"

# ---------- 10) --dry-run：显示认证计划，不写 unit ----------
mkdir -p "$(cfgdir dryrun)"
printf 'hash\n' > "$(cfgdir dryrun)/web.passwd"
dry_out="$(install_case dryrun --dry-run --service-auth password+totp 2>&1)"
printf '%s\n' "$dry_out" | grep -q "认证模式: password+totp" || fail "dry-run 应显示认证模式"
printf '%s\n' "$dry_out" | grep -q -- "--web-2fa totp" || fail "dry-run 应显示认证参数"
[ ! -e "$(unit_path dryrun)" ] || fail "dry-run 不应写 unit"
ok "--dry-run 显示认证计划且不写 unit"

# ---------- 11) 系统级作用域 dry-run（无需 root；SUDO_USER 模拟） ----------
sys_home="$WORK/sys/home"
mkdir -p "$sys_home"
sys_out="$(HOME="$sys_home" \
    XDG_CONFIG_HOME="$sys_home/.config" \
    XDG_DATA_HOME="$sys_home/.local/share" \
    XDG_STATE_HOME="$sys_home/.local/state" \
    SUDO_USER="$(id -un)" \
    RBACKUP_SYSTEMD_DIR="$WORK/systemd-system" \
    SYSTEMCTL="$SYSTEMCTL_STUB" \
    SYSTEMCTL_LOG="$SYSTEMCTL_LOG" \
    bash "$ROOT/install.sh" --system --dry-run --from "$TARBALL" --version v0.0.0-test --no-config --service-auth token 2>&1)"
printf '%s\n' "$sys_out" | grep -q "systemd-system/rbackup-web.service" || fail "system 级 dry-run 应指向系统 unit 目录"
printf '%s\n' "$sys_out" | grep -q "认证模式: token" || fail "system 级 dry-run 应显示认证模式"
[ ! -e "$WORK/systemd-system/rbackup-web.service" ] || fail "dry-run 不应写系统 unit"
ok "系统级作用域 dry-run"

echo "✓ install service-auth 自测全部通过"
