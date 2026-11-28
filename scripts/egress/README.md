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
   /usr/local/bin/kontor egress        # prints "confined: effective group 'kontor', ..."
   ```
   After every rebuild, repeat the `install` line. A build run straight from `.build/` is **not** confined; `kontor sync` prints a warning then, and refuses with `KONTOR_REQUIRE_EGRESS=1`.
3. Install the anchor and the hosts template, then edit the local `/etc/pf.anchors/kontor.hosts` before loading the rules. Add your own providers' API hostnames, one per line, without a URL scheme or path: for a FinTS bank, use its FinTS server from the FinTS bank list; for an exchange's read-only API, use its API host. The shipped template contains comments only, so no provider traffic is allowed until the local file is populated. Keep actual provider hosts out of the repository. The local file is the only copy of your hosts, so the template is copied only when no local file exists yet; re-running this step (for example after a change to `kontor.pf.conf`) keeps your edited list.

   ```sh
   sudo cp scripts/egress/kontor.pf.conf /etc/pf.anchors/kontor
   test -e /etc/pf.anchors/kontor.hosts || sudo cp scripts/egress/kontor.hosts /etc/pf.anchors/kontor.hosts
   sudoedit /etc/pf.anchors/kontor.hosts
   sudo sh -c 'grep -q "anchor \"kontor\"" /etc/pf.conf || printf "\nanchor \"kontor\"\nload anchor \"kontor\" from \"/etc/pf.anchors/kontor\"\n" >> /etc/pf.conf'
   sudo pfctl -f /etc/pf.conf
   sudo pfctl -e
   sudo pfctl -a kontor -sr            # shows the two rules
   sudo pfctl -a kontor -t kontor_allow -T show   # shows the resolved provider addresses
   ```
4. Check from the confined binary: `/usr/local/bin/kontor egress` says confined. Then smoke-test the rules themselves with a throwaway setgid copy of `curl`. macOS has no `sg`, and a setgid binary is how the sync gets the group anyway:

   ```sh
   sudo install -m 2755 -o root -g kontor /usr/bin/curl /usr/local/bin/kontor-curl-probe
   printf 'Enter an API hostname from /etc/pf.anchors/kontor.hosts: '
   read -r provider_host
   curl -sI --max-time 5 https://example.com | head -1                          # unconfined: answers
   /usr/local/bin/kontor-curl-probe -sI --max-time 5 https://example.com         # confined: fails, not listed
   /usr/local/bin/kontor-curl-probe -sI --max-time 5 "https://$provider_host" | head -1   # confined: answers, listed
   sudo rm /usr/local/bin/kontor-curl-probe
   ```
   The confined `example.com` call only shows the rule works if the unconfined one answered and the listed host answers through the same probe. A failure on all three is a network problem, not the allowlist.
   **Complete this step before the first real FinTS probe**, and record its outcome in the Limits section without provider details.
5. Register the schedule from the installed binary, so the launch agent runs the confined one, and make it refuse to sync unconfined: `/usr/local/bin/kontor schedule --require-egress`. That writes `KONTOR_REQUIRE_EGRESS=1` into the launch agent's environment. Running `kontor schedule` again later keeps the variable.

## Keeping the table fresh
For `kontor fints probe BLZ URL`, add the host portion of the bank's published FinTS URL to the local `/etc/pf.anchors/kontor.hosts` in step 3. Refresh with the command below after changing that file. Run the probe with `KONTOR_REQUIRE_EGRESS=1`; the product ID is sent to the supplied URL, so verify its host first.

`pf` resolves the hostnames when the table loads. Providers behind CDNs change addresses, so refresh the table regularly. The table lives inside the anchor, so the anchor must be named:

```sh
sudo pfctl -a kontor -t kontor_allow -T replace -f /etc/pf.anchors/kontor.hosts
```

A sudoers entry limited to exactly that command lets the launch agent run it before each sync without a password prompt.

## Limits, so nobody over-trusts this
- **Verified by reading, not yet on a machine.** `group` matching in `pf`, the setgid bit on an APFS data volume and the anchor-scoped table refresh are all documented behaviour, but this repo's author has not run step 4 on the target Mac. Do it once and record the result here.
- DNS is not covered: lookups go through the system resolver daemon, which the rules don't match. A compromised process could leak a little through DNS names.
- The allowlist only helps if the sync really runs from the setgid binary. `kontor egress` and the warning in `kontor sync` exist to catch the case where it doesn't.
- Little Snitch, if installed, adds hostname-based rules per process and alerts on blocked attempts. Use both.
