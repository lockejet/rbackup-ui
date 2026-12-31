#!/usr/bin/env bash
# rbackup-cli BACKUP_MODE=local/remote 行为自测（离线：用 stub ssh，不访问网络）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$ROOT/rbackup-cli"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/src" "$WORK/dst" "$WORK/log-local" "$WORK/log-mount" "$WORK/log-remote"
printf 'hello\n' > "$WORK/src/file.txt"

fail() { printf '✗ %s\n' "$*" >&2; exit 1; }
ok() { printf '✓ %s\n' "$*"; }

# ---------- 1) local 模式 dry-run：无 ssh、无 host 前缀 ----------
cat > "$WORK/local.ini" <<EOF
BACKUP_MODE=local
LOG_DIR=$WORK/log-local
MOUNT_POLICY=skip
[task_a]
src=$WORK/src/
dst=$WORK/dst
delete=no
EOF
out="$(cd "$ROOT" && ./rbackup-cli -C "$WORK/local.ini" --task a --dry-run 2>&1)"
printf '%s\n' "$out" | grep -q "备份模式: local" || fail "应输出备份模式: local"
if printf '%s\n' "$out" | grep -q "ssh "; then fail "local 模式不应出现 ssh"; fi
printf '%s\n' "$out" | grep -q -- "\"$WORK/src/\" \"$WORK/dst\"" || fail "local 命令应为本地 src/dst"
printf '%s\n' "$out" | grep -q "\[DRY-RUN\] 将要执行的命令" || fail "应打印 dry-run 命令"
ok "local 模式 dry-run（无 ssh / 无 host 前缀）"

# ---------- 2) local 模式挂载门禁在本机执行 ----------
cat > "$WORK/local-mount.ini" <<EOF
BACKUP_MODE=local
LOG_DIR=$WORK/log-mount
MOUNT_POLICY=skip
[task_m]
src=$WORK/src/
dst=$WORK/dst
delete=no
require_mount=yes
mount_path=/
EOF
out2="$(cd "$ROOT" && ./rbackup-cli -C "$WORK/local-mount.ini" --task m --dry-run 2>&1)"
printf '%s\n' "$out2" | grep -q "本机挂载: \[OK\]" || fail "local 模式应由本机 findmnt 检查挂载"
if printf '%s\n' "$out2" | grep -q "ssh "; then fail "local 挂载检查不应出现 ssh"; fi
ok "local 模式本机挂载检查"

# ---------- 3) local 模式拒绝远端 dst ----------
cat > "$WORK/bad.ini" <<EOF
BACKUP_MODE=local
[task_b]
src=$WORK/src/
dst=user@host:/tmp/x
EOF
if out3="$(cd "$ROOT" && ./rbackup-cli -C "$WORK/bad.ini" --task b --dry-run 2>&1)"; then
    fail "local 模式 + 远端 dst 应报错"
fi
printf '%s\n' "$out3" | grep -q "BACKUP_MODE=local" || fail "错误信息应说明 local 模式不允许远端 dst"
ok "local 模式拒绝远端 dst"

# ---------- 4) remote 默认：仍走 ssh + user@host:path ----------
STUB="$WORK/stub"
mkdir -p "$STUB"
cat > "$STUB/ssh" <<'EOS'
#!/usr/bin/env bash
# stub: 所有 test -d / mkdir 视为成功
exit 0
EOS
chmod +x "$STUB/ssh"
cat > "$WORK/remote.ini" <<EOF
HOST=example.com
SSH_USER=admin
LOG_DIR=$WORK/log-remote
MOUNT_POLICY=skip
[task_r]
src=$WORK/src/
dst=/data/target
delete=no
EOF
out4="$(cd "$ROOT" && PATH="$STUB:$PATH" ./rbackup-cli -C "$WORK/remote.ini" --task r --dry-run 2>&1)"
printf '%s\n' "$out4" | grep -q "ssh -p 22 -i" || fail "remote 模式应带 ssh 命令"
printf '%s\n' "$out4" | grep -q "admin@example.com:/data/target" || fail "remote 模式应带 user@host:path"
ok "remote 默认模式保持兼容"

# ---------- 5) --list 显示模式 ----------
list_out="$(cd "$ROOT" && ./rbackup-cli -C "$WORK/local.ini" --list 2>&1)"
printf '%s\n' "$list_out" | grep -q "备份模式: BACKUP_MODE=local" || fail "--list 应显示备份模式"
ok "--list 显示备份模式"

echo "✓ local/remote 模式自测全部通过"
