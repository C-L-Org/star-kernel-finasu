#!/bin/bash
# star-tune.sh - star(小米 11 Ultra) 构建时应用到内核树的 SUSFS/exec 修补 + 内核配置调优
# 用法: bash scripts/star-tune.sh <kernel_dir> [verify]
#
# A/B 开关（环境变量，默认都开）：
#   STAR_SUSFS_PATCHES=false  -> 不应用 star-patches（排除 v02/v03/v04 的影响）
#   STAR_MGLRU=false          -> 不改 star_defconfig 的 MGLRU 配置（保持内核树原样，
#                                即 CONFIG_LRU_GEN=y 但不设 LRU_GEN_ENABLED）
#   STAR_LTO=false            -> 关掉 star_defconfig 的 CONFIG_LTO_CLANG / THINLTO，
#                                改用 CONFIG_LTO_NONE（A/B：排除 ThinLTO+clang14 的影响）
#
# 来源: 姊妹仓 venus-kernel-finaisu scripts/venus-tune.sh
#   venus 里的 v01-ucsi-glink(ucsi_glink PMIC GLINK 状态机保护 + 小米私有
#   PR/DR 角色互换) 是 venus 充电/USB-C 路径的移植, 与 star 的充电 IC
#   (BQ2597X / 非 VENUS 的 QTI_BATTERY_CHARGER) 不是同一条路径, 也没有
#   star 实机验证, 因此这里**不应用** v01, 只带设备无关的三条:
#   v02-susfs-proc-ppos : susfs hide_modules proc_read 补 *ppos 推进
#   v03-exec-fd-leak    : SUSFS su 会话下 do_execveat_common 的 fd 泄漏
#   v04-sus-path-no-tif : sus_path 不再依赖 TIF_PROC_UMOUNTED(空 mount 列表
#                         时 sus_path 完全失效)
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$SCRIPT_DIR/star-patches"
KERNEL_DIR="${1:?usage: star-tune.sh <kernel_dir> [verify]}"
MODE="${2:-apply}"
WANT_PATCHES="${STAR_SUSFS_PATCHES:-true}"
WANT_MGLRU="${STAR_MGLRU:-true}"
WANT_LTO="${STAR_LTO:-true}"
PATCHES="v02-susfs-proc-ppos.patch v03-exec-fd-leak.patch v04-sus-path-no-tif.patch"
is_applied() { git -C "$KERNEL_DIR" apply --check --reverse "$PATCH_DIR/$1" >/dev/null 2>&1; }
FAIL=0

if [ "$WANT_PATCHES" = "false" ] || [ "$WANT_PATCHES" = "0" ]; then
    echo "star-tune: STAR_SUSFS_PATCHES=$WANT_PATCHES -> skip star-patches (A/B build)"
    if [ "$MODE" = "verify" ]; then
        for p in $PATCHES; do
            if is_applied "$p"; then echo "::error::$p is applied but star_patches=false (unexpected)"; FAIL=1; fi
        done
    fi
else
for p in $PATCHES; do
    if [ "$MODE" = "verify" ]; then
        if is_applied "$p"; then echo "star gate: $p applied - OK"; else echo "::error::$p NOT applied"; FAIL=1; fi
        continue
    fi
    if is_applied "$p"; then echo "star: $p already applied, skip"
    elif git -C "$KERNEL_DIR" apply --check "$PATCH_DIR/$p" >/dev/null 2>&1; then
        git -C "$KERNEL_DIR" apply "$PATCH_DIR/$p" && echo "star: applied $p" || FAIL=1
    else echo "::error::$p does not apply (kernel tree drift?)"; FAIL=1; fi
done
fi

# ---- 内核配置层调优(B 档, 最保守口径) ----
# 内核树 CONFIG_LRU_GEN=y 但 LRU_GEN_ENABLED 未开 => MGLRU 实际没有生效，
# 仍在用传统两级 LRU。这里在 apply 模式打开 LRU_GEN_ENABLED，改的是
# arch/arm64/configs/star_defconfig，之后 make star_defconfig 会自然带进
# out/.config，不再依赖 workflow 手写 ./scripts/config。
#
# 明确不动 INIT_ON_ALLOC_DEFAULT_ON 与 DEBUG_LIST：
#   前者是"分配即清零"的信息泄漏硬化，后者是链表完整性调试检查；关掉属于性能换安全，
#   且本仓库没有实机对比数据支撑收益，等单独评估后再决定，verify 里只打印当前状态。
DEFCONFIG="$KERNEL_DIR/arch/arm64/configs/star_defconfig"
if [ "$WANT_MGLRU" = "false" ] || [ "$WANT_MGLRU" = "0" ]; then
    echo "star-tune: STAR_MGLRU=$WANT_MGLRU -> 保持内核树原样（MGLRU 不启用，A/B build）"
    if [ "$MODE" = "verify" ]; then
        if grep -qx 'CONFIG_LRU_GEN_ENABLED=y' "$DEFCONFIG"; then
            echo "::error::CONFIG_LRU_GEN_ENABLED=y present but mglru=false (unexpected)"
            FAIL=1
        else
            echo "star-tune config gate: MGLRU disabled as requested - OK"
        fi
    fi
elif [ -f "$DEFCONFIG" ]; then
    if [ "$MODE" = "verify" ]; then
        grep -qx 'CONFIG_LRU_GEN_ENABLED=y' "$DEFCONFIG" \
            || { echo "::error::CONFIG_LRU_GEN_ENABLED=y missing in star_defconfig (MGLRU 未生效)"; FAIL=1; }
        echo "star-tune config gate: MGLRU enabled"
        # 下面只是把当前 hardening 状态打出来，不作门禁
        grep -qx 'CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y' "$DEFCONFIG" \
            && echo "::warning::INIT_ON_ALLOC_DEFAULT_ON=y 保持开启(硬化, 本轮不改)"
        grep -qx 'CONFIG_DEBUG_LIST=y' "$DEFCONFIG" \
            && echo "::warning::DEBUG_LIST=y 保持开启(调试检查, 本轮不改)"
    else
        if [ -x "$KERNEL_DIR/scripts/config" ]; then
            # 内核 defconfig 最后一行可能没有结尾换行，scripts/config 追加新符号时会直接
            # 粘在上一行尾部（实测 CONFIG_SOCK_MAP=yCONFIG_LRU_GEN_ENABLED=y），
            # 导致后续 grep '^CONFIG_LRU_GEN_ENABLED=y' 永远匹配不到。先补齐换行。
            if [ -n "$(tail -c 1 "$DEFCONFIG")" ]; then
                printf '\n' >> "$DEFCONFIG"
            fi
            "$KERNEL_DIR/scripts/config" --file "$DEFCONFIG" \
                --enable LRU_GEN \
                --enable LRU_GEN_ENABLED \
                && echo "star-tune: MGLRU enabled (star_defconfig)"
        else
            echo "::warning::$KERNEL_DIR/scripts/config not executable, skip config tweaks"
        fi
    fi
else
    echo "::warning::$DEFCONFIG missing, skip config tweaks"
fi

# ---- LTO 开关（A/B）：参考内核 5.4.268-g284e1a90c6c0 用 CONFIG_LTO_NONE，
# 而本树 star_defconfig 是 CONFIG_LTO_CLANG=y + LTO_CLANG_THIN=y + THINLTO=y，
# 5.4 上的 ThinLTO 支持很早期，配合 clang 14 是"随机卡死/诡异行为"的重点嫌疑。
# 关掉时把 LTO_CLANG* / THINLTO 置为 not set 并显式写 CONFIG_LTO_NONE=y。
LTO_OFF_DONE=0
if [ "$WANT_LTO" = "false" ] || [ "$WANT_LTO" = "0" ]; then
    if [ ! -f "$DEFCONFIG" ]; then
        echo "::warning::$DEFCONFIG missing, skip LTO tweak"
    elif [ "$MODE" = "verify" ]; then
        if grep -qx 'CONFIG_LTO_CLANG=y' "$DEFCONFIG" || grep -qx 'CONFIG_LTO_CLANG_THIN=y' "$DEFCONFIG"; then
            echo "::error::LTO still enabled in star_defconfig but lto=false (unexpected)"
            FAIL=1
        else
            echo "star-tune config gate: LTO disabled as requested - OK"
        fi
    else
        if [ -n "$(tail -c 1 "$DEFCONFIG")" ]; then printf '\n' >> "$DEFCONFIG"; fi
        sed -i -e 's/^CONFIG_LTO_CLANG=y/# CONFIG_LTO_CLANG is not set/' \
               -e 's/^CONFIG_LTO_CLANG_THIN=y/# CONFIG_LTO_CLANG_THIN is not set/' \
               -e 's/^CONFIG_LTO_CLANG_FULL=y/# CONFIG_LTO_CLANG_FULL is not set/' \
               -e 's/^CONFIG_THINLTO=y/# CONFIG_THINLTO is not set/' \
               -e 's/^# CONFIG_LTO_NONE is not set/CONFIG_LTO_NONE=y/' "$DEFCONFIG"
        grep -qx 'CONFIG_LTO_NONE=y' "$DEFCONFIG" || printf 'CONFIG_LTO_NONE=y\n' >> "$DEFCONFIG"
        if grep -qx 'CONFIG_LTO_CLANG=y' "$DEFCONFIG"; then
            echo "::error::failed to disable LTO_CLANG in star_defconfig"
            FAIL=1
        else
            echo "star-tune: LTO disabled (star_defconfig -> CONFIG_LTO_NONE=y)"
            LTO_OFF_DONE=1
        fi
    fi
fi

[ "$FAIL" -eq 0 ] && echo "star-tune $MODE: PASS" || exit 1