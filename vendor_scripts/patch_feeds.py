#!/usr/bin/env python3
import os
import re
import sys
import glob
import shutil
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

    # Patch feeds/podkop podkop Makefile (non-selecting sing-box dependency)
    podkop_makefile = os.path.join(repo_root, "feeds/podkop/podkop/Makefile")
    patch_podkop_makefile(podkop_makefile)

    # Patch feeds/podkop luci-app-podkop Makefile (remove duplicate BuildPackage)
    luci_app_podkop_makefile = os.path.join(repo_root, "feeds/podkop/luci-app-podkop/Makefile")
    patch_luci_app_podkop_makefile(luci_app_podkop_makefile)

    # Patch feeds/podkop Makefiles (set release tag version and PKG_PO_VERSION)
    podkop_dir = os.path.join(repo_root, "feeds/podkop")
    patch_podkop_makefiles(repo_root, podkop_dir)

    # Prepare feeds/podkop_engine (generate version.mk and copy v1.14 patches)
    podkop_engine_dir = os.path.join(repo_root, "feeds/podkop_engine")
    prepare_podkop_engine(repo_root, podkop_engine_dir)

    # Patch feeds/forkop apply.uc (remove unsupported interval flags on concatenated sets for Linux 5.4)
    forkop_dir = os.path.join(repo_root, "feeds/forkop")
    forkop_apply_uc = os.path.join(forkop_dir, "forkop/files/usr/lib/nft/apply.uc")
    patch_forkop_apply_uc(forkop_apply_uc)

    # Patch feeds/forkop Makefiles (set release tag version and replace +ip-tiny with +ip-full)
    patch_forkop_makefiles(repo_root, forkop_dir)

    # Patch feeds/luci (backport upstream MLO compatibility PRs: #8893, #9354, #9232)
    luci_dir = os.path.join(repo_root, "feeds/luci")
    luci_patches_dir = os.path.join(repo_root, "vendor_scripts/patches/luci")
    patch_luci_feed(luci_dir, luci_patches_dir)

    print("[patch_feeds] Feed patching complete.")

def get_latest_semver_tag(feed_dir, repo_url):
    semver_re = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")

    def pick_latest(lines):
        versions = []
        for line in lines:
            tag = line.strip()
            m = semver_re.match(tag)
            if m:
                nums = tuple(int(x) for x in m.groups())
                versions.append((nums, ".".join(str(x) for x in nums)))
        if not versions:
            return None
        versions.sort()
        return versions[-1][1]

    res = subprocess.run(
        ["git", "-C", feed_dir, "tag", "--list"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if res.returncode == 0:
        ver = pick_latest(res.stdout.splitlines())
        if ver:
            return ver

    res = subprocess.run(
        ["git", "ls-remote", "--tags", "--refs", repo_url],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=15,
    )
    if res.returncode == 0:
        tags = [line.rsplit("refs/tags/", 1)[-1] for line in res.stdout.splitlines() if "refs/tags/" in line]
        ver = pick_latest(tags)
        if ver:
            return ver

    return None

def get_latest_forkop_version(feed_dir):
    return get_latest_semver_tag(feed_dir, "https://github.com/ushan0v/forkop.git")

def patch_podkop_makefiles(repo_root, feed_dir):
    makefiles = [
        os.path.join(feed_dir, "podkop/Makefile"),
        os.path.join(feed_dir, "luci-app-podkop/Makefile"),
    ]
    if not all(os.path.isfile(p) for p in makefiles):
        print(f"[patch_feeds] Note: podkop Makefiles not found in {feed_dir}, skipping.")
        return False

    version = get_latest_semver_tag(feed_dir, "https://github.com/itdoginfo/podkop.git")
    if not version:
        print("[patch_feeds] Warning: Could not determine latest podkop release tag (offline or no tags).")

    changed = False
    anchor = "PKG_VERSION := $(if $(PODKOP_VERSION),$(PODKOP_VERSION),0.$(shell date +%d%m%Y))"
    ver_line_re = re.compile(r"^PODKOP_VERSION\?=.*$", re.MULTILINE)

    for path in makefiles:
        with open(path, "r", encoding="utf-8") as f:
            content = f.read()
        orig = content

        if version:
            ver_line = f"PODKOP_VERSION?={version}"
            if ver_line_re.search(content):
                content = ver_line_re.sub(ver_line, content, count=1)
            elif anchor in content:
                content = content.replace(anchor, f"{ver_line}\n{anchor}", 1)
            else:
                print(f"[patch_feeds] Warning: Version anchor not found in {path}")

        if path.endswith("luci-app-podkop/Makefile") and "PKG_PO_VERSION:=" not in content:
            if "PKG_RELEASE:=1\n" in content:
                content = content.replace(
                    "PKG_RELEASE:=1\n",
                    "PKG_RELEASE:=1\nPKG_PO_VERSION:=$(PKG_VERSION)\n",
                    1,
                )

        if content != orig:
            with open(path, "w", encoding="utf-8") as f:
                f.write(content)
            changed = True

    index_path = os.path.join(repo_root, "feeds", "podkop.index")
    index_needs_update = changed
    if not index_needs_update and version and os.path.isfile(index_path):
        with open(index_path, "r", encoding="utf-8", errors="replace") as f:
            index_needs_update = f"Version: {version}-r1" not in f.read()

    if index_needs_update:
        scripts_feeds = os.path.join(repo_root, "scripts", "feeds")
        res = subprocess.run(
            [scripts_feeds, "update", "-i", "podkop"],
            cwd=repo_root,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if res.returncode != 0:
            print(f"[patch_feeds] Warning: Failed to re-index podkop: {res.stderr.strip()}")
            return False
        print(f"[patch_feeds] Patched podkop Makefiles (version={version or 'unchanged'}, PKG_PO_VERSION) and updated feed index")
    else:
        print(f"[patch_feeds] Already patched: podkop Makefiles (version={version or 'unchanged'}, PKG_PO_VERSION)")
    return True

def patch_forkop_makefiles(repo_root, feed_dir):
    makefiles = [
        os.path.join(feed_dir, "forkop/Makefile"),
        os.path.join(feed_dir, "luci-app-forkop/Makefile"),
    ]
    if not all(os.path.isfile(p) for p in makefiles):
        print(f"[patch_feeds] Note: forkop Makefiles not found in {feed_dir}, skipping.")
        return False

    version = get_latest_forkop_version(feed_dir)
    if not version:
        print("[patch_feeds] Warning: Could not determine latest forkop release tag (offline or no tags).")

    changed = False
    anchor = "FORKOP_SOURCE_VERSION:=$(or $(FORKOP_PACKAGE_VERSION),$(FORKOP_VERSION))"
    ver_line_re = re.compile(r"^FORKOP_VERSION\?=.*$", re.MULTILINE)

    for path in makefiles:
        with open(path, "r", encoding="utf-8") as f:
            content = f.read()
        orig = content

        if version:
            ver_line = f"FORKOP_VERSION?={version}"
            if ver_line_re.search(content):
                content = ver_line_re.sub(ver_line, content, count=1)
            elif anchor in content:
                content = content.replace(anchor, f"{ver_line}\n{anchor}", 1)
            else:
                print(f"[patch_feeds] Warning: Version anchor not found in {path}")

        if path.endswith("forkop/Makefile"):
            if "+ip-tiny " in content:
                content = content.replace("+ip-tiny ", "+ip-full ", 1)
            elif " ip " in content:
                content = content.replace(" ip ", " +ip-full ", 1)

        if content != orig:
            with open(path, "w", encoding="utf-8") as f:
                f.write(content)
            changed = True

    index_path = os.path.join(repo_root, "feeds", "forkop.index")
    index_needs_update = changed
    if not index_needs_update and version and os.path.isfile(index_path):
        with open(index_path, "r", encoding="utf-8", errors="replace") as f:
            index_needs_update = f"Version: {version}" not in f.read()

    if index_needs_update:
        scripts_feeds = os.path.join(repo_root, "scripts", "feeds")
        res = subprocess.run(
            [scripts_feeds, "update", "-i", "forkop"],
            cwd=repo_root,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if res.returncode != 0:
            print(f"[patch_feeds] Warning: Failed to re-index forkop: {res.stderr.strip()}")
            return False
        print(f"[patch_feeds] Patched forkop Makefiles (version={version or 'unchanged'}, dep=ip-full) and updated feed index")
    else:
        print(f"[patch_feeds] Already patched: forkop Makefiles (version={version or 'unchanged'}, dep=ip-full)")
    return True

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

def prepare_podkop_engine(repo_root, feed_dir, line="1.14"):
    """Generate version.mk and copy sing-box patches for podkop-engine feed."""
    if not os.path.isdir(feed_dir):
        print(f"[patch_feeds] Note: {feed_dir} not found, skipping.")
        return False

    versions_env = os.path.join(feed_dir, "versions.env")
    pkg_dir = os.path.join(feed_dir, "openwrt", "podkop-engine")
    src_patches_dir = os.path.join(feed_dir, "patches", f"v{line}")
    if not os.path.isfile(versions_env) or not os.path.isdir(pkg_dir) or not os.path.isdir(src_patches_dir):
        print(f"[patch_feeds] Warning: Missing podkop-engine files for v{line} in {feed_dir}")
        return False

    env_vars = {}
    with open(versions_env, "r", encoding="utf-8") as f:
        for raw_line in f:
            s = raw_line.split("#", 1)[0].strip()
            if "=" in s:
                k, v = s.split("=", 1)
                env_vars[k.strip()] = v.strip().strip('"').strip("'")

    key = line.replace(".", "_")
    sb_version = env_vars.get(f"SB_{key}_VERSION", "")
    sb_hash = env_vars.get(f"SB_{key}_HASH", "")
    sb_release = env_vars.get(f"SB_{key}_RELEASE", "")
    if not (sb_version and sb_hash and sb_release):
        print(f"[patch_feeds] Warning: Missing SB_{key}_* metadata in {versions_env}")
        return False

    changed = False
    version_mk_path = os.path.join(pkg_dir, "version.mk")
    version_mk_content = (
        f"SB_VERSION:={sb_version}\n"
        f"SB_HASH:={sb_hash}\n"
        f"SB_RELEASE:={sb_release}\n"
    )
    old_version_mk = ""
    if os.path.isfile(version_mk_path):
        with open(version_mk_path, "r", encoding="utf-8") as f:
            old_version_mk = f.read()
    if old_version_mk != version_mk_content:
        with open(version_mk_path, "w", encoding="utf-8") as f:
            f.write(version_mk_content)
        changed = True

    dst_patches_dir = os.path.join(pkg_dir, "patches")
    os.makedirs(dst_patches_dir, exist_ok=True)
    src_patches = {
        os.path.basename(p): p
        for p in sorted(glob.glob(os.path.join(src_patches_dir, "*.patch")))
    }
    for existing in glob.glob(os.path.join(dst_patches_dir, "*.patch")):
        if os.path.basename(existing) not in src_patches:
            os.remove(existing)
            changed = True
    for name, src_path in src_patches.items():
        dst_path = os.path.join(dst_patches_dir, name)
        with open(src_path, "rb") as sf:
            src_bytes = sf.read()
        dst_bytes = b""
        if os.path.isfile(dst_path):
            with open(dst_path, "rb") as df:
                dst_bytes = df.read()
        if dst_bytes != src_bytes:
            shutil.copy2(src_path, dst_path)
            changed = True

    index_path = os.path.join(repo_root, "feeds", "podkop_engine.index")
    index_valid = False
    if os.path.isfile(index_path):
        with open(index_path, "r", encoding="utf-8", errors="replace") as f:
            index_valid = "Source-Makefile: feeds/podkop_engine/openwrt/podkop-engine/Makefile" in f.read()

    if changed or not index_valid:
        scripts_feeds = os.path.join(repo_root, "scripts", "feeds")
        res = subprocess.run(
            [scripts_feeds, "update", "-i", "podkop_engine"],
            cwd=repo_root,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if res.returncode != 0:
            print(f"[patch_feeds] Warning: Failed to re-index podkop_engine: {res.stderr.strip()}")
            return False
        print(f"[patch_feeds] Prepared podkop-engine {sb_version}-r{sb_release} ({len(src_patches)} patches) and updated feed index")
    else:
        print(f"[patch_feeds] Already prepared: podkop-engine {sb_version}-r{sb_release}")
    return True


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
