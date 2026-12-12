#!/usr/bin/env python3
"""Patch FinaSU v1.8.2 Inline sucompat so a plain `su` exec works from
non-privileged SELinux domains (e.g. adb shell / Termux) AND carries the
v1.8.2 "su session" protocol so ksud can grant root.

Background
----------
FinaSU v1.8.2 has two sucompat flavours:

* syscall-hook (kernel/feature/sucompat.c, Tracepoint backend):
  override_creds -> filp_open(KSUD_PATH) -> fd_install -> re-enter
  execveat(fd, "", AT_EMPTY_PATH); after a successful exec it calls
  ksu_install_su_fd() to install the scoped [ksu_driver_su] fd that
  ksud's grant_root path requires.

* Inline (kernel/extension/susfs.c, used by CONFIG_KSU_HOOK_SUSFS_INLINE):
  after escape_with_root_profile() it only memcpy()s KSUD_PATH over
  filename->name and lets __do_execve_file() do a path-based
  do_open_execat(). For untrusted_app/app_data_file that lookup is denied
  by SELinux (EACCES), and non-absolute paths ("su", "/product/bin/su")
  are never matched because it compares against the literal
  "/system/bin/su".

  The vendored 5.4 exec.c already calls ksu_handle_post_execveat_sucompat()
  after a successful exec when the pre-hook returned 0 (is_su_session), so
  as long as this patch makes the Inline pre-hook return 0 on success, the
  su-session fd is installed exactly like the Tracepoint flavour.

What this patch does
--------------------
1. Match on basename == "su" instead of the hardcoded "/system/bin/su",
   and bail out early for empty names (fd-exec re-entry safety).
2. Execute via a kernel-opened fd: get_unused_fd_flags + override_creds +
   filp_open(KSUD_PATH, O_PATH) + fd_install, then rewrite
   *fd = tmp_fd, *flags |= AT_EMPTY_PATH, filename->name[0] = '\0'.
3. Guard against re-entry: if *fd is already a real fd or AT_EMPTY_PATH is
   already set we are inside the fd-exec we just created -- pass through.
4. Keep the existing escape_with_root_profile() ordering (before exec),
   matching the Tracepoint implementation, and return 0 so exec.c sets
   is_su_session and calls ksu_handle_post_execveat_sucompat() afterwards.

If something goes wrong we goto out and the original exec runs unchanged
(the caller still sees a plain native `su` failure, never a kernel oops).
"""

import sys

path = sys.argv[1] if len(sys.argv) > 1 else 'kernel/KernelSU/kernel/extension/susfs.c'
with open(path, encoding='utf-8') as f:
    s = f.read()

if 'inline_is_su_path' in s:
    print('already patched, skip')
    sys.exit(0)

# 1) includes needed for get_unused_fd_flags / filp_open / fd_install / AT_EMPTY_PATH
old_inc = """#include <linux/cred.h>
#include <linux/err.h>
#include <linux/fs.h>"""
new_inc = """#include <linux/cred.h>
#include <linux/err.h>
#include <linux/fcntl.h>
#include <linux/file.h>
#include <linux/fs.h>"""
assert s.count(old_inc) == 1, 'include anchor not found'
s = s.replace(old_inc, new_inc)

# 2) helper: basename match (+ empty-name guard for fd-exec re-entry)
anchor = """static bool inline_sucompat_allowed(void)
{"""
helper = """static bool inline_is_su_path(const char *path)
{
    const char *base;

    if (!path || !path[0])
        return false;

    base = strrchr(path, '/');
    base = base ? base + 1 : path;

    return !strcmp(base, "su");
}

static bool inline_sucompat_allowed(void)
{"""
assert s.count(anchor) == 1, 'helper anchor not found'
s = s.replace(anchor, helper)

# 3) replace the exec body with fd-exec + re-entry guard
old_body = """    if (!inline_sucompat_allowed() || strcmp(path, SU_PATH) || !inline_ksud_exists())
        goto out;

    pending_sucompat = ksu_sulog_capture_sucompat_kernel(path, argv_user, GFP_KERNEL);
    pr_info("sucompat: direct exec su -> ksud\\n");
    ret = escape_with_root_profile();
    ksu_sulog_emit_pending(pending_sucompat, ret, GFP_KERNEL);
    pending_sucompat = NULL;
    if (ret)
        goto out;

    memcpy((void *)(*filename_ptr)->name, KSUD_PATH, sizeof(KSUD_PATH));
    return 0;
"""
new_body = """    /*
     * fd-exec re-entry guard: when the caller is already an
     * execveat(fd, "", AT_EMPTY_PATH) that we rewrote below, there is
     * nothing more to do -- let the kernel run it as-is.
     */
    if ((fd && *fd >= 0) || (flags && (*flags & AT_EMPTY_PATH)))
        goto out;

    if (!inline_sucompat_allowed() || !inline_is_su_path(path) || !inline_ksud_exists())
        goto out;

    pending_sucompat = ksu_sulog_capture_sucompat_kernel(path, argv_user, GFP_KERNEL);
    pr_info("sucompat: inline su -> ksud (fd)\\n");
    ret = escape_with_root_profile();
    ksu_sulog_emit_pending(pending_sucompat, ret, GFP_KERNEL);
    pending_sucompat = NULL;
    if (ret)
        goto out;

    /*
     * Renaming filename to /data/adb/ksud alone still runs a path-based
     * do_open_execat() with the caller's creds, which SELinux denies for
     * untrusted_app/app_data_file. Open ksud here with ksu creds and hand
     * the kernel an fd + AT_EMPTY_PATH instead (same as the syscall-hook
     * sucompat implementation). Returning 0 makes exec.c mark
     * is_su_session and call ksu_handle_post_execveat_sucompat() after a
     * successful exec, which installs the [ksu_driver_su] session fd.
     */
    {
        struct file *ksud_file;
        const struct cred *old_cred;
        int tmp_fd = get_unused_fd_flags(O_CLOEXEC);

        if (tmp_fd < 0) {
            pr_warn("sucompat: alloc fd failed: %d\\n", tmp_fd);
            goto out;
        }

        if (!ksu_cred) {
            /* prepare_creds() failed at init; never override with NULL. */
            pr_warn("sucompat: ksu_cred is NULL, skip fd-exec\\n");
            put_unused_fd(tmp_fd);
            goto out;
        }

        old_cred = override_creds(ksu_cred);
        ksud_file = filp_open(KSUD_PATH, O_PATH, 0);
        revert_creds(old_cred);
        if (IS_ERR(ksud_file)) {
            pr_warn("sucompat: open ksud failed: %ld\\n", PTR_ERR(ksud_file));
            put_unused_fd(tmp_fd);
            goto out;
        }

        fd_install(tmp_fd, ksud_file);
        *fd = tmp_fd;
        *flags |= AT_EMPTY_PATH;
        pr_info("sucompat: inline exec ksud fd=%d\\n", tmp_fd);
        /* filename->name is const char * in struct filename; memcpy via
         * (void *) like upstream to clear it for the fd-based exec. */
        memcpy((void *)(*filename_ptr)->name, "", 1);
    }

    return 0;
"""
assert s.count(old_body) == 1, 'body anchor not found'
s = s.replace(old_body, new_body)

with open(path, 'w', encoding='utf-8') as f:
    f.write(s)
print('patched FinaSU inline sucompat (fd-exec + session protocol): %s' % path)
