# Egress allowlist for the sync process

macOS's packet filter (`pf`) lets the sync reach only the providers' hosts on port 443. The rules match outbound sockets by their **effective group**: the installed `kontor` binary is setgid to a dedicated group, also called `kontor`, so a sync started from it carries that group while the rest of your login session does not. This is set up **before the first real credential** goes into the Keychain. Even code that turned malicious could then open connections to nothing but the listed hosts.

Why a group and not a separate user: the sync has to run as you, because the Keychain items and the database are yours and a launch agent runs in your login session. A user-scoped rule would therefore never match the sync process. A group-scoped rule does, as long as the binary carries the setgid bit.

## One-time setup

1. Create the group (any unused ID above 500 works):

   ```sh
   sudo dscl . -create /Groups/kontor PrimaryGroupID 790
   sudo dscl . -create /Groups/kontor RealName "kontor egress group"
   ```
2. Install the binary setgid `kontor`:

   ```sh
   swift build -c release
   sudo install -m 2755 -o root -g kontor .build/release/kontor /usr/local/bin/kontor
   /usr/local/bin/kontor egress
   ```
   Before step 3 the last command prints `unconfined: ...`: it also tests that `pf` blocks a forbidden loopback connection.
   After every rebuild, repeat the `install` line. A build run straight from `.build/` is **not** confined, and `kontor sync` and `kontor fints` refuse to run from it.
3. Install the anchor and the hosts template, then edit the local `/etc/pf.anchors/kontor.hosts` before loading the rules. Add your own providers' API hostnames, one per line, without a URL scheme or path: for a FinTS bank, use its FinTS server from the FinTS bank list; for an exchange's read-only API, use its API host. The shipped template contains comments only, so no provider traffic is allowed until the local file is populated. Keep actual provider hosts out of the repository. The local file is the only copy of your hosts, so the template is copied only when no local file exists yet; re-running this step (for example after a change to `kontor.pf.conf`) keeps your edited list.

   ```sh
   sudo cp scripts/egress/kontor.pf.conf /etc/pf.anchors/kontor
   test -e /etc/pf.anchors/kontor.hosts || sudo cp scripts/egress/kontor.hosts /etc/pf.anchors/kontor.hosts
   sudoedit /etc/pf.anchors/kontor.hosts
   sudo sh -c 'grep -q "anchor \"kontor\"" /etc/pf.conf || printf "\nanchor \"kontor\"\nload anchor \"kontor\" from \"/etc/pf.anchors/kontor\"\n" >> /etc/pf.conf'
   sudo pfctl -f /etc/pf.conf
   sudo install -m 644 -o root -g wheel scripts/egress/com.franzheinfling.kontor.pf.plist /Library/LaunchDaemons/
   sudo launchctl bootout system/com.franzheinfling.kontor.pf 2>/dev/null || true
   sudo launchctl bootstrap system /Library/LaunchDaemons/com.franzheinfling.kontor.pf.plist
   sleep 5
   sudo pfctl -s info | head -1
   sudo pfctl -a kontor -sr
   sudo pfctl -a kontor -t kontor_allow -T show
   ```
   The last three commands show `Status: Enabled`, the anchor's rules and the resolved provider addresses. The launch daemon is needed because macOS loads `/etc/pf.conf` at boot but does not enable `pf`; it enables it and refreshes the table, at boot and every 5 minutes. The loopback rule admits only browser connections in to `127.0.0.1:47193` (the OAuth sign-in redirect) and their replies; it opens no outbound path.
4. Check from the confined binary: `/usr/local/bin/kontor egress` says confined. Then smoke-test the rules with the small TCP connect tester below. A setgid copy of Apple's `/usr/bin/curl` does not work on current macOS: platform binaries may be killed with SIGKILL (`Killed: 9`) when run setgid from another location. That is not evidence of filtering.

   Run from the repository root. Choose a host from your local allowlist; `example.com` must not be allowlisted. The tester resolves the hostname and tries each address on port 443 until one connects, with a five-second timeout per address. It tests TCP only, without TLS or HTTP. Exit codes are **0** connected, **1** blocked/unreachable, **2** usage, **3** DNS failure. The subshell prints each check before running it, stops on an unexpected result and removes the temporary files on exit. The snippets on this page contain no `#` comments, so they paste unchanged into zsh, bash or sh:

   ```sh
   (
     set -eu
     probe_dir=$(mktemp -d)
     trap 'rm -rf "$probe_dir"' EXIT
     clang -O2 -o "$probe_dir/connect-probe" scripts/egress/connect-probe.c
     printf 'Enter a hostname from /etc/pf.anchors/kontor.hosts: '
     read -r allowed_host
     printf 'Unconfined example.com (must exit 0)\n'
     "$probe_dir/connect-probe" example.com
     printf 'Unconfined %s (must exit 0)\n' "$allowed_host"
     "$probe_dir/connect-probe" "$allowed_host"

     sudo install -m 2755 -o root -g kontor "$probe_dir/connect-probe" /usr/local/bin/kontor-connect-probe
     trap 'sudo rm -f /usr/local/bin/kontor-connect-probe; rm -rf "$probe_dir"' EXIT
     blocked_status=0
     /usr/local/bin/kontor-connect-probe example.com || blocked_status=$?
     printf 'Confined example.com exit: %s (must be 1)\n' "$blocked_status"
     test "$blocked_status" -eq 1
     printf 'Confined %s (must exit 0)\n' "$allowed_host"
     /usr/local/bin/kontor-connect-probe "$allowed_host"
     sudo rm /usr/local/bin/kontor-connect-probe
     trap 'rm -rf "$probe_dir"' EXIT
     printf 'TCP allowlist smoke test passed.\n'
   )
   ```
   Only the sequence **0, 0, 1, 0** demonstrates the expected filtering. **An exit status above 128 (killed by a signal) proves nothing about the allowlist**, even for the host that should be blocked. DNS failures or failed unconfined checks also invalidate the test.
   **Complete this step before the first real FinTS probe**, and record its outcome in the Limits section without provider details.
5. Register the schedule from the installed binary, so the launch agent runs the confined one: `/usr/local/bin/kontor schedule`.

## Keeping the table fresh
For `kontor fints probe BLZ URL`, add the host portion of the bank's published FinTS URL to the local `/etc/pf.anchors/kontor.hosts` in step 3. Refresh with the command below after changing that file. The product ID is sent to the supplied URL, so verify its host first.

Providers behind CDNs change addresses, so the launch daemon resolves the hostnames again every 5 minutes. To refresh by hand, for example after editing the list, note that the table lives inside the anchor, which must be named:

```sh
sudo pfctl -a kontor -t kontor_allow -T replace -f /etc/pf.anchors/kontor.hosts
```

## Limits, so nobody over-trusts this
- **Step 4 verified on the target Mac on 2026-11-29 with the connect tester:** `group` matching in `pf`, setgid on APFS and the anchor-scoped table.
- DNS is not covered: lookups go through the system resolver daemon, which the rules don't match. A compromised process could leak a little through DNS names.
- The allowlist only helps if the sync really runs from the setgid binary with `pf` enabled. Before every contact kontor checks its group and tests that a forbidden loopback connection is blocked, and refuses otherwise. That shows the block rule is active, not that the table holds the right hosts.
- The allowlist works by IP address, so another site on the same shared server or CDN address is reachable too.
- A macOS upgrade can replace `/etc/pf.conf` and drop the anchor. kontor then refuses; repeat step 3.
- Little Snitch, if installed, adds hostname-based rules per process and alerts on blocked attempts. Use both.
