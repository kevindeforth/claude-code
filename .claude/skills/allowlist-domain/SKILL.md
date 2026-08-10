---
name: Firewall Allowlist
description: This skill should be used when the user asks to "allowlist a domain", "whitelist a host", "add a domain to the firewall", "unblock a host in the sandbox", "open egress to X", or reports that a request from the sandbox returns 000 / connection refused / "Could not resolve". Covers .devcontainer/init-firewall.sh in this repo, including the requirement that new hosts sit behind an opt-in flag.
version: 0.1.0
---

# Adding a host to the sandbox egress allowlist

The sandbox denies all outbound traffic except to an allowlist built at container start by
`.devcontainer/init-firewall.sh`. Adding a host means editing that script, rebuilding the
image, and relaunching. Nothing takes effect in a running container.

## The one rule: every added host goes behind a flag

**Never add a host to the base `domains` array.** That array is the default egress surface of
every sandbox for every project, and an entry there is permanently on for work that has no
use for it.

Add hosts to an opt-in group array instead, gated by a flag that defaults to false —
`swiss_domains`, enabled by `--swiss-data`, is the existing example and the model to follow.

Prefer extending an existing group when the new hosts serve the same project as that group.
Create a new flag only for a genuinely different purpose; a second flag for hosts belonging
to one project is friction with no safety gain.

To add a new group, edit both files:

- `.devcontainer/init-firewall.sh` — declare `MYGROUP=false`, parse `--my-group)` in the
  argument loop at the top, declare the array, and append it to `domains` under the flag.
  Parse arguments *before* the `iptables -F` flush: exiting after the flush would leave DROP
  policies with no ACCEPT rules and lock the container out of the network entirely.
- `run-sandbox.sh` — parse the same flag and append it to `FIREWALL_ARGS`, which is passed as
  argv because the firewall script runs under `sudo` (which strips the environment).
  `FIREWALL_ARGS` is a plain string, not an array, because a stock macOS host still ships
  bash 3.2 where `"${arr[*]}"` on an empty array trips `set -u`.

Unknown arguments are a hard error in `init-firewall.sh`, so a flag added to one file and not
the other fails the launch loudly rather than silently doing nothing.

## What this firewall can and cannot express

These properties decide what a request can actually be granted, so establish them before
promising anything:

- **Destination IP only.** The allowlist is an `ipset hash:net` matched by
  `iptables -A OUTPUT -m set --match-set allowed-domains dst`. Hostnames are resolved to
  addresses and only the addresses are enforced. Matching on TLS SNI, HTTP `Host`, URL or
  path is not expressible — that needs an egress CONNECT proxy instead of an ipset.
- **Consequence: shared addresses leak.** Allowing a CDN-fronted host admits every other site
  answering on the same edge. Check for this and say so plainly rather than implying the
  entry is scoped to the name.
- **Consequence: aliases are often free.** Names resolving to the same address as an existing
  entry add nothing. Note when an entry is a no-op today, and weigh that a name pointing
  elsewhere later would widen egress silently.
- **Resolved once, pinned for the container's lifetime.** A host whose addresses rotate can
  break mid-session. The resolution loop already unions the default resolver with `1.1.1.1`
  and `8.8.8.8` to widen the captured set; repeating one resolver does not help, since it
  answers from cache within the TTL.
- **IPv4 only.** The loop takes `A` records (`awk '$4 == "A"'`) and validates a v4 regex;
  there are no `ip6tables` rules. This is not a gap in practice: the container has no global
  IPv6 address and no default v6 route, so AAAA records are unreachable whatever the
  allowlist says. Verify with `ip -6 route show default` before treating v6 as an issue.
- **Nested containers are covered.** The same set is applied to the `DOCKER-USER` chain, so
  docker-in-docker traffic obeys the allowlist too.
- **Never widen with CIDRs** to absorb rotation. A `/16` on a CDN opens a slice of that
  provider's whole estate.

## Procedure

### 1. Verify DNS before editing

A hostname that does not resolve costs a rebuild to discover. Run the probe script:

```bash
.claude/skills/allowlist-domain/scripts/probe-hosts.sh www.example.ch api.example.ch
```

It reports, per host: DNS status, `A`/`AAAA`/`CNAME`, the addresses the firewall's own
resolution pipeline would capture, whether they pass its validation regex, reverse DNS for
each address, and current reachability. Treat `NXDOMAIN` as "do not add" — including a name
that only exists as a `CNAME` to a dead target.

### 2. Confirm the host is actually blocked

A `000` in the probe output confirms the firewall is the cause. Any real HTTP status means the
host is already reachable and no change is needed — often because an existing entry resolves
to the same address.

### 3. Judge how broad each entry is

Read the reverse DNS in the probe output. A PTR naming the site's own infrastructure is about
as narrow as an IP entry gets; a shared-hosting or CDN PTR (`*.cloudflare.net` CNAMEs,
Infomaniak `is-*`, hosting pool names) means the entry admits other tenants. Record the
finding — do not silently accept it.

### 4. Add the entries with a comment that explains them

House style is a comment above each cluster of entries covering what the host is for, and any
tradeoff a later reader would otherwise have to rediscover: shared addresses, no-op aliases,
CNAME indirection, AAAA records, why a wildcard is impossible. Match the surrounding density —
these comments are detailed on purpose.

When the target publishes no API and the data comes from what its own front end consumes,
record that next to the entries too, along with the traffic profile it was granted for. That
keeps the decision visible to whoever reads the allowlist next instead of leaving it in a
commit message.

### 5. Verify before rebuilding

```bash
bash -n .devcontainer/init-firewall.sh
```

Then re-run the probe script to confirm the added names still resolve to what the comment
claims. Do not skip this after editing comments — a stale address in a comment is worse than
none.

### 6. Rebuild and relaunch

```bash
./run-sandbox.sh --build --my-group
```

`init-firewall.sh` is `COPY`ed into the image and `sudo` only permits the installed copy at
`/usr/local/bin/init-firewall.sh`, so an edited working-tree copy cannot be applied or tested
live. The rebuild is the only path.

After relaunch the script prints a reachability report for each enabled opt-in group. Read it:
`ok` means bytes came back, `unreachable` means the entry is not working. The report is
deliberately non-fatal, since a third-party outage must not stop the sandbox from starting.

## Interpreting the result

| Symptom after relaunch | Meaning |
|---|---|
| `000` / immediate refusal | Still blocked — address missing from the set, or it rotated since resolution |
| `403`, `401`, challenge page | Allowlist works; the site is refusing the client. A different problem, and not one to solve by tuning the request |
| `200` on `robots.txt` only | Host reachable but gating other paths |
| Worked, then stopped mid-session | Addresses rotated; resolution is pinned at container start |

A site that refuses the client is the answer, not an obstacle. Do not respond by spoofing
user agents, rotating addresses or cookies, adding a headless anti-detect browser, or
retrying into an active block.

## Reference

Key anchors in `.devcontainer/init-firewall.sh` (grep rather than trusting line numbers):

- `for arg in "$@"` — flag parsing, before the flush
- `domains=(` — base allowlist, do not extend
- `swiss_domains=(` — existing opt-in group, the pattern to copy
- `for domain in "${domains[@]}"` — the multi-resolver resolution loop
- `--match-set allowed-domains dst` — where IP-only enforcement happens
- `Checking --swiss-data hosts` — the post-launch reachability report

### Scripts

- **`scripts/probe-hosts.sh`** — DNS, resolution-pipeline, reverse-DNS and reachability report
  for one or more hosts. Run before editing and again before rebuilding.

### Related

- **`update-sandbox-image`** skill — the image side, including the rebuild that applies an
  allowlist edit and what can be verified without one.
