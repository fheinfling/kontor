# First anonymous FinTS contact

This command fetches public bank parameters and closes the anonymous dialog. It
does not log in, request account data, or save the response. The summary reports
HIBPA fields. TAN methods and transaction capabilities belong to a later change.

The product registration ID comes from the login Keychain, service
`com.franzheinfling.kontor`, account `fints.product-id`. **The supplied URL receives
that ID, including when its host is mistyped.** Verify the bank's published
endpoint, use the installed setgid binary, and require egress confinement.

## Before contact

1. Complete [egress setup steps 1–4](../scripts/egress/README.md). Step 4's
   connect-tester check (confined: an unlisted host blocked, the listed host
   reachable) must pass before sending a registration ID. The group check alone
   does not establish that the packet filter works.
2. Put the bank endpoint's host in `/etc/pf.anchors/kontor.hosts`, then refresh:
   `sudo pfctl -a kontor -t kontor_allow -T replace -f /etc/pf.anchors/kontor.hosts`.
3. Add the registration ID using an interactive prompt, without putting it in
   arguments, environment variables, or shell history:

   ```sh
   security add-generic-password -s com.franzheinfling.kontor -a fints.product-id -w
   security find-generic-password -s com.franzheinfling.kontor -a fints.product-id >/dev/null && echo present
   ```

4. Run the installed binary with `KONTOR_REQUIRE_EGRESS=1`. Replace the synthetic
   arguments below privately with the verified endpoint and bank code:

   ```sh
   KONTOR_REQUIRE_EGRESS=1 /usr/local/bin/kontor fints probe 12345678 https://fints.testbank.example/
   echo "exit $?"
   ```

   macOS may ask for Keychain access, including again after an unsigned binary
   is replaced. Do not pass the registration ID as a command option.

**One attempt per fix.** Stop after a failure, investigate its code, and change
the identified cause before another attempt. Repeated rejected initializations
can cause the registration ID to be throttled or flagged. There is no automatic
retry, alternate encoding, or HKTAN-version fallback.

## What to inspect privately

Exit 0 means both exchanges and the summary parse succeeded. Check the expected
bank and bank code, a nonzero BPD version, `300` among supported versions, and
`0100` in end feedback. A different bank code is displayed without failing,
because BPD can be shared.

| Failure or observation | Follow-up |
|---|---|
| Raw message or invalid base64 | Reassess the body-encoding assumption with the symptom; no automatic fallback. |
| HTTP 400 or 415 | Verify the endpoint and the assumed content type. |
| HTTP 3xx | Obtain the actual endpoint from bank documentation; redirects are refused. |
| URLError -1004 while confined | Check and refresh the local allowlist. |
| URLError -1001 | The request timed out; investigate connectivity before another attempt. |
| URLError -1200 through -1206 | Investigate TLS, certificates, system date, and network; keep trust checks enabled. |
| 9xxx at message scope or against HKIDN | The bank may refuse anonymous access; anonymous access is optional (Formals C.5, p.63; PIN/TAN p.45). This does not by itself identify a kontor defect. |
| 9xxx against HKTAN | Investigate acceptance of version 7; do not automatically downgrade. |
| 3078 or 9078 | Verify registration privately; do not paste the ID into an issue. |
| `invalidCharacter` | Record the byte offset privately; charset policy stays strict pending evidence. |
| Header or reference violation | Record the violation name and investigate framing. |

Any terminal failure after initialization leaves the anonymous dialog to time out
at the bank. No cleanup message is sent after an error. HTTP limits are 30 seconds
idle and 60 seconds total per message. Abort messages using versions other than
300 fail during message parsing before their feedback is available.

Transport assumptions awaiting the live check: A1 is one padded-base64 POST per
message; A2 is `Content-Type: text/plain` and fixed `User-Agent: kontor/0.1`; A3 is
a padded-base64 response with MIME whitespace allowed. TLS uses system trust and
a 1.2 minimum, without proxies or redirects. The fixed User-Agent avoids the
URLSession default's OS and networking-library version disclosure. Fixed
`Accept-Language: en` avoids locale disclosure; `Accept-Encoding: identity` keeps
the response size cap tied to the uncompressed body.

Keep bank names, codes, URLs, output, and registration details outside this public
repository and its PRs. Before starting a later change or the login design, record A1–A3,
HKTAN v7 acceptance, and any charset failure privately. The public record should
state only whether one anonymous bank probe passed and its date. The confinement
check (egress step 4) passed on the target Mac on 2026-11-29. A first anonymous probe
on the same day confirmed the HTTPS transport and base64 framing; it ended with the
bank's refusal of a not-yet-activated product registration, so no complete probe
has passed yet.
