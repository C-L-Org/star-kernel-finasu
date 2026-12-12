# AnyKernel3 附加脚本：刷完内核预置 ksud（准备废弃）
# 作者：cvbyisme   共创：LuNanzhi
# 目录结构参考 LuNanzhi 的成功设备：
#   /data/adb/ksud          实体文件
#   /data/adb/ksu/bin/ksud  软链接 -> /data/adb/ksud

ksud_install() {
  ui_print " ";
  ui_print "- Installer by cvbyisme & LuNanzhi";
  KS="$AKHOME/ksud";
  if [ ! -f "$KS" ]; then
    # ---- 包内不带 ksud：清掉设备上的旧版本，避免管理器(新版)与旧 ksud 版本
    # 不匹配后后台反复重试（实测：旧 v1.4.2 ksud + v1.5.0 管理器 → 空载 2.65W，
    # 删掉/换成匹配版本后 1.32W）。删掉后由管理器首次启动时释放匹配版本，
    # 内核侧 ksu-su-fallback 保证首次启动仍有 root shell。
    ui_print " ";
    ui_print "- No ksud in package: remove stale one on device";
    REMOVED=0;
    if mount 2>/dev/null | grep -qE " on /data type "; then
      if [ -e /data/adb/ksud ] || [ -e /data/adb/ksu/bin/ksud ] || [ -L /data/adb/ksu/bin/ksud ]; then
        rm -f /data/adb/ksud /data/adb/ksu/bin/ksud 2>/dev/null && REMOVED=1;
      fi
      if [ "$REMOVED" = "1" ]; then
        ui_print "  - removed stale /data/adb/ksud";
        ui_print "  - manager will install the matching ksud on first boot";
      else
        ui_print "  - no stale ksud on device";
      fi
    else
      ui_print "! /data not mounted, stale ksud not removed";
    fi
    ui_print " ";
    return 0;
  fi
  chmod 755 "$KS" 2>/dev/null;

  OK=0;
  if mount 2>/dev/null | grep -qE " on /data type "; then
    if mkdir -p /data/adb/ksu/bin 2>/dev/null && echo probe > /data/adb/.ksud_wtest 2>/dev/null; then
      rm -f /data/adb/.ksud_wtest;
      cp -f "$KS" /data/adb/ksud 2>/dev/null && OK=1;
    fi
  fi

  if [ "$OK" = "1" ]; then
    chown 0:0 /data/adb/ksud /data/adb/ksu /data/adb/ksu/bin 2>/dev/null;
    chmod 755 /data/adb/ksud 2>/dev/null;
    chmod 700 /data/adb/ksu /data/adb/ksu/bin 2>/dev/null;
    ln -sf /data/adb/ksud /data/adb/ksu/bin/ksud 2>/dev/null;
    # TWRP 的 busybox 常缺 chcon，缺了也无所谓：ksud 运行时会把上下文
    # 重设成 u:object_r:ksu_file:s0
    if command -v chcon >/dev/null 2>&1; then
      chcon u:object_r:adb_data_file:s0 /data/adb/ksud 2>/dev/null;
      chcon u:object_r:adb_data_file:s0 /data/adb/ksu/bin/ksud 2>/dev/null;
    fi
    if [ -s /data/adb/ksud ]; then
      ui_print "  - /data/adb/ksud installed";
      ui_print "  - reboot, then Welcome to FinaSU! (root ready)";
    else
      OK=0;
      ui_print "! /data/adb/ksud verify failed";
    fi
  else
    ui_print "! /data/adb not writable";
  fi

  # 不再向共享存储复制 ksud 或生成安装脚本；正常安装由 AK3 直接写入 /data/adb。
  ui_print " ";
  return 0;
}

ksud_install;
