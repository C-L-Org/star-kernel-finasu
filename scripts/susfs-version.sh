#!/bin/bash
# susfs-version.sh - 让内核 SUSFS 汇报 FinaSU 期望的 wire 协议版本。
#
# FinaSU v1.8.2 的 classify() 审计集合为 v2.3.0 / v2.4.0；SUSFS 2.4 内核树
# 自带 v2.4.0，这里确保版本字符串为 v2.4.0（旧树 v2.1.0/v2.3.0 则改写）。
# 用法：susfs-version.sh <kernel-dir>   幂等，可重复运行。
set -euo pipefail

KDIR="${1:?usage: susfs-version.sh <kernel-dir>}"
H="$KDIR/include/linux/susfs.h"
[ -f "$H" ] || { echo "ERROR: $H not found" >&2; exit 1; }

echo "=== [susfs-version] report v2.4.0 wire protocol (FinaSU v1.8.2) ==="

# 1) 版本字符串：任意 vX.Y.Z -> v2.4.0（已是 v2.4.0 则跳过）
if grep -q '#define SUSFS_VERSION "v2.4.0"' "$H"; then
  echo "  SUSFS_VERSION already v2.4.0 (skip)"
else
  sed -i -E 's|^#define SUSFS_VERSION "v[0-9]+\.[0-9]+\.[0-9]+"$|#define SUSFS_VERSION "v2.4.0"|' "$H"
  if ! grep -q '#define SUSFS_VERSION "v2.4.0"' "$H"; then
    echo "ERROR: SUSFS_VERSION rewrite failed" >&2
    exit 1
  fi
  echo "  SUSFS_VERSION -> v2.4.0"
fi

# 2) KSTAT_SPOOF_CTIME_TV_SEC 笔误修复（(1 < 8) -> (1 << 8)）
if grep -q '#define KSTAT_SPOOF_CTIME_TV_SEC (1 < 8)' "$H"; then
  sed -i 's|^#define KSTAT_SPOOF_CTIME_TV_SEC (1 < 8)$|#define KSTAT_SPOOF_CTIME_TV_SEC (1 << 8)|' "$H"
  if ! grep -q '#define KSTAT_SPOOF_CTIME_TV_SEC (1 << 8)' "$H"; then
    echo "ERROR: KSTAT_SPOOF_CTIME_TV_SEC rewrite failed" >&2
    exit 1
  fi
  echo "  KSTAT_SPOOF_CTIME_TV_SEC (1 < 8) -> (1 << 8)"
else
  echo "  KSTAT_SPOOF_CTIME_TV_SEC already correct (skip)"
fi
