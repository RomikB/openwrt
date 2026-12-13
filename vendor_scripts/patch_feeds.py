#!/usr/bin/env python3
import os
import sys
import glob
import subprocess

def patch_zapret2_makefile(makefile_path):
    if not os.path.isfile(makefile_path):
        print(f"[patch_feeds] Note: {makefile_path} not found, skipping.")
        return False

    with open(makefile_path, 'r', encoding='utf-8') as f:
        content = f.read()

    if "LUA_JIT?=0" in content:
        print(f"[patch_feeds] Already patched: {makefile_path}")
        return True

    if "LUA_JIT?=1" in content:
        content = content.replace("LUA_JIT?=1", "LUA_JIT?=0", 1)
        with open(makefile_path, 'w', encoding='utf-8') as f:
            f.write(content)
        print(f"[patch_feeds] Successfully patched: {makefile_path} (LUA_JIT set to 0 for Lua 5.4)")
        return True
    else:
        print(f"[patch_feeds] Warning: Target 'LUA_JIT?=1' not found in {makefile_path}")
        return False

def patch_ruantiblock_init(init_path):
    if not os.path.isfile(init_path):
        print(f"[patch_feeds] Note: {init_path} not found, skipping.")
        return False

    with open(init_path, 'r', encoding='utf-8') as f:
        content = f.read()

    if 'ls -d /tmp/dnsmasq.*.d' in content:
        print(f"[patch_feeds] Already patched: {init_path}")
        return True

    old = 'if [ -d "${VAR_DIR}/dnsmasq.d" ]; then\n\t\tprintf "${VAR_DIR}/dnsmasq.d"\n\t\treturn 0\n\telse'
    new = 'if [ -d "${VAR_DIR}/dnsmasq.d" ]; then\n\t\tprintf "${VAR_DIR}/dnsmasq.d"\n\t\treturn 0\n\tfi\n\t_first_instance_dir=$(ls -d /tmp/dnsmasq.*.d 2>/dev/null | head -n 1)\n\tif [ -n "$_first_instance_dir" ]; then\n\t\tprintf "$_first_instance_dir"\n\t\treturn 0\n\telse'

    if old in content:
        content = content.replace(old, new, 1)
        with open(init_path, 'w', encoding='utf-8') as f:
            f.write(content)
        print(f"[patch_feeds] Successfully patched: {init_path} (fallback to /tmp/dnsmasq.*.d for OpenWrt 24)")
        return True
    else:
        print(f"[patch_feeds] Warning: Target block not found in {init_path}")
        return False

def patch_ruantiblock_config_script(config_script_path):
    if not os.path.isfile(config_script_path):
        print(f"[patch_feeds] Note: {config_script_path} not found, skipping.")
        return False

    with open(config_script_path, 'r', encoding='utf-8') as f:
        content = f.read()

    if '_auto_dir=$(ls -d /tmp/dnsmasq.*.d' in content:
        print(f"[patch_feeds] Already patched: {config_script_path}")
        return True

    target = 'network_get_subnet subnet_lan "lan"\nif [ -n "$subnet_lan" ]; then\n    FPROXY_PRIVATE_NETS="${subnet_lan} ${FPROXY_PRIVATE_NETS}"\nfi'
    replacement = target + '\n\nif [ -z "$DNSMASQ_CONFDIR" ] || [ ! -d "$DNSMASQ_CONFDIR" ]; then\n    _auto_dir=$(ls -d /tmp/dnsmasq.*.d 2>/dev/null | head -n 1)\n    [ -n "$_auto_dir" ] && DNSMASQ_CONFDIR="$_auto_dir"\nfi\n'

    if target in content:
        content = content.replace(target, replacement, 1)
        with open(config_script_path, 'w', encoding='utf-8') as f:
            f.write(content)
        print(f"[patch_feeds] Successfully patched: {config_script_path} (dynamic dnsmasq confdir fallback)")
        return True
    else:
        print(f"[patch_feeds] Warning: Target block not found in {config_script_path}")
        return False

def patch_podkop_makefile(makefile_path):
    if not os.path.isfile(makefile_path):
        print(f"[patch_feeds] Note: {makefile_path} not found, skipping.")
        return False

    with open(makefile_path, 'r', encoding='utf-8') as f:
        content = f.read()

    if "DEPENDS:=sing-box " in content:
        print(f"[patch_feeds] Already patched: {makefile_path}")
        return True

    old = "DEPENDS:=+sing-box "
    new = "DEPENDS:=sing-box "
    if old in content:
        content = content.replace(old, new, 1)
        with open(makefile_path, 'w', encoding='utf-8') as f:
            f.write(content)
        print(f"[patch_feeds] Successfully patched: {makefile_path} (use non-selecting dependency for sing-box)")
        return True
    else:
        print(f"[patch_feeds] Warning: Target block not found in {makefile_path}")
        return False

def patch_luci_app_podkop_makefile(makefile_path):
    if not os.path.isfile(makefile_path):
        print(f"[patch_feeds] Note: {makefile_path} not found, skipping.")
        return False

    with open(makefile_path, 'r', encoding='utf-8') as f:
        content = f.read()

    if "# $(eval $(call BuildPackage,$(PKG_NAME)))" in content:
        print(f"[patch_feeds] Already patched: {makefile_path}")
        return True

    old = "$(eval $(call BuildPackage,$(PKG_NAME)))"
    new = "# BuildPackage is invoked automatically by luci.mk\n# $(eval $(call BuildPackage,$(PKG_NAME)))"
    if old in content:
        content = content.replace(old, new, 1)
        with open(makefile_path, 'w', encoding='utf-8') as f:
            f.write(content)
        print(f"[patch_feeds] Successfully patched: {makefile_path} (remove duplicate BuildPackage)")
        return True
    else:
        print(f"[patch_feeds] Warning: Target block not found in {makefile_path}")
        return False


def main():
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    print(f"[patch_feeds] Applying patches to external feeds in {repo_root}...")

    # Patch feeds/zapret2 zapret2 Makefile (use Lua 5.4 instead of LuaJIT)
    zapret2_makefile = os.path.join(repo_root, "feeds/zapret2/zapret2/Makefile")
    patch_zapret2_makefile(zapret2_makefile)

    # Patch feeds/ruantiblock init script (OpenWrt 24 procd dnsmasq dir fallback)
    ruantiblock_init = os.path.join(repo_root, "feeds/ruantiblock/ruantiblock/files/etc/init.d/ruantiblock")
    patch_ruantiblock_init(ruantiblock_init)

    # Patch feeds/ruantiblock config_script (dynamic dnsmasq confdir fallback)
    ruantiblock_config_script = os.path.join(repo_root, "feeds/ruantiblock/ruantiblock/files/usr/share/ruantiblock/config_script")
    patch_ruantiblock_config_script(ruantiblock_config_script)

    # Patch feeds/podkop podkop Makefile (non-selecting sing-box dependency)
    podkop_makefile = os.path.join(repo_root, "feeds/podkop/podkop/Makefile")
    patch_podkop_makefile(podkop_makefile)

    # Patch feeds/podkop luci-app-podkop Makefile (remove duplicate BuildPackage)
    luci_app_podkop_makefile = os.path.join(repo_root, "feeds/podkop/luci-app-podkop/Makefile")
    patch_luci_app_podkop_makefile(luci_app_podkop_makefile)

    # Patch feeds/forkop apply.uc (remove unsupported interval flags on concatenated sets for Linux 5.4)
    forkop_apply_uc = os.path.join(repo_root, "feeds/forkop/forkop/files/usr/lib/nft/apply.uc")
    patch_forkop_apply_uc(forkop_apply_uc)

    # Patch feeds/luci (backport upstream MLO compatibility PRs: #8893, #9354, #9232)
    luci_dir = os.path.join(repo_root, "feeds/luci")
    luci_patches_dir = os.path.join(repo_root, "vendor_scripts/patches/luci")
    patch_luci_feed(luci_dir, luci_patches_dir)

    print("[patch_feeds] Feed patching complete.")

def patch_forkop_apply_uc(apply_uc_path):
    if not os.path.isfile(apply_uc_path):
        print(f"[patch_feeds] Note: {apply_uc_path} not found, skipping.")
        return False

    with open(apply_uc_path, 'r', encoding='utf-8') as f:
        content = f.read()

    replacements = [
        (
            "IPV4_PORT_SET",
            'const IPV4_PORT_SET = "{ type ipv4_addr . inet_service; flags interval; auto-merge; }";',
            'const IPV4_PORT_SET = "{ type ipv4_addr . inet_service; }";',
        ),
        (
            "IPV6_PORT_SET",
            'const IPV6_PORT_SET = "{ type ipv6_addr . inet_service; flags interval; auto-merge; }";',
            'const IPV6_PORT_SET = "{ type ipv6_addr . inet_service; }";',
        ),
        (
            "IPV4_PROTO_PORT_SET",
            'const IPV4_PROTO_PORT_SET = "{ type ipv4_addr . inet_proto . inet_service; flags interval; auto-merge; }";',
            'const IPV4_PROTO_PORT_SET = "{ type ipv4_addr . inet_proto . inet_service; }";',
        ),
        (
            "IPV6_PROTO_PORT_SET",
            'const IPV6_PROTO_PORT_SET = "{ type ipv6_addr . inet_proto . inet_service; flags interval; auto-merge; }";',
            'const IPV6_PROTO_PORT_SET = "{ type ipv6_addr . inet_proto . inet_service; }";',
        ),
        (
            "ensure_bridge_netfilter_disabled",
            'function ensure_bridge_netfilter_disabled() {\n'
            '    if (index(exec.output([ "lsmod" ]) ?? "", "br_netfilter") < 0 ||\n'
            '        trim(exec.output([ "sysctl", "-n", "net.bridge.bridge-nf-call-iptables" ]) ?? "") != "1")',
            'function ensure_bridge_netfilter_disabled() {\n'
            '    if (trim(exec.output([ "sysctl", "-n", "net.bridge.bridge-nf-call-iptables" ]) ?? "") != "1")',
        ),
    ]

    changed = False
    missing = []
    for label, old, new in replacements:
        if old in content:
            content = content.replace(old, new, 1)
            changed = True
        elif new not in content:
            missing.append(label)

    if changed:
        with open(apply_uc_path, 'w', encoding='utf-8') as f:
            f.write(content)

    if missing:
        print(f"[patch_feeds] Warning: Target blocks not found in {apply_uc_path}: {', '.join(missing)}")
        return False

    if changed:
        print(f"[patch_feeds] Successfully patched: {apply_uc_path} (Linux 5.4 concatenated sets and bridge-nf compatibility)")
    else:
        print(f"[patch_feeds] Already patched: {apply_uc_path}")
    return True

def apply_patch_file(target_dir, patch_path):
    patch_name = os.path.basename(patch_path)
    rev = subprocess.run(
        ["patch", "-d", target_dir, "-p1", "-R", "-f", "-s", "--dry-run", "-i", patch_path],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    if rev.returncode == 0:
        print(f"[patch_feeds] Already patched: {patch_name}")
        return True

    dry = subprocess.run(
        ["patch", "-d", target_dir, "-p1", "-N", "-f", "-s", "--dry-run", "-i", patch_path],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    if dry.returncode != 0:
        print(f"[patch_feeds] Warning: Patch {patch_name} does not apply cleanly in {target_dir}:")
        if dry.stdout:
            print(dry.stdout.strip())
        if dry.stderr:
            print(dry.stderr.strip())
        return False

    res = subprocess.run(
        ["patch", "-d", target_dir, "-p1", "-N", "-f", "-s", "-i", patch_path],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    )
    if res.returncode == 0:
        print(f"[patch_feeds] Successfully patched {target_dir} with {patch_name}")
        return True

    print(f"[patch_feeds] Error: Failed to apply {patch_name} to {target_dir}: {res.stderr.strip()}")
    return False

def patch_luci_feed(luci_dir, patches_dir):
    if not os.path.isdir(luci_dir):
        print(f"[patch_feeds] Note: {luci_dir} not found, skipping.")
        return False

    patch_files = sorted(glob.glob(os.path.join(patches_dir, "*.patch")))
    if not patch_files:
        print(f"[patch_feeds] Note: No LuCI patches found in {patches_dir}, skipping.")
        return False

    ok = True
    for patch_path in patch_files:
        if not apply_patch_file(luci_dir, patch_path):
            ok = False
    return ok

if __name__ == "__main__":
    main()
