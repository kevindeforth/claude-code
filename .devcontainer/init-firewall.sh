#!/bin/bash
set -euo pipefail # Exit on error, undefined vars, and pipeline failures
IFS=$'\n\t'       # Stricter word splitting

# Opt-in host groups, passed through by run-sandbox.sh. Parsed before the flush
# below: exiting after it would leave a previous run's DROP policies in place
# with no ACCEPT rules, which locks the container out of the network entirely.
SWISS_DATA=false
for arg in "$@"; do
    case "$arg" in
        --swiss-data) SWISS_DATA=true ;;
        *) echo "ERROR: unknown argument: $arg" >&2; exit 1 ;;
    esac
done

# 1. Extract Docker DNS info BEFORE any flushing
DOCKER_DNS_RULES=$(iptables-save -t nat | grep "127\.0\.0\.11" || true)

# Flush existing rules and delete existing ipsets
iptables -F
iptables -X
iptables -t nat -F
iptables -t nat -X
iptables -t mangle -F
iptables -t mangle -X
ipset destroy allowed-domains 2>/dev/null || true

# 2. Selectively restore ONLY internal Docker DNS resolution
if [ -n "$DOCKER_DNS_RULES" ]; then
    echo "Restoring Docker DNS rules..."
    iptables -t nat -N DOCKER_OUTPUT 2>/dev/null || true
    iptables -t nat -N DOCKER_POSTROUTING 2>/dev/null || true
    echo "$DOCKER_DNS_RULES" | xargs -L 1 iptables -t nat
else
    echo "No Docker DNS rules to restore"
fi

# First allow DNS and localhost before any restrictions
# Allow outbound DNS
iptables -A OUTPUT -p udp --dport 53 -j ACCEPT
# Allow inbound DNS responses
iptables -A INPUT -p udp --sport 53 -j ACCEPT
# Allow outbound SSH
iptables -A OUTPUT -p tcp --dport 22 -j ACCEPT
# Allow inbound SSH responses
iptables -A INPUT -p tcp --sport 22 -m state --state ESTABLISHED -j ACCEPT
# Allow localhost
iptables -A INPUT -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

# Create ipset with CIDR support
# -exist makes re-runs idempotent: the destroy above fails silently if the
# set is still referenced, leaving stale elements behind
ipset create -exist allowed-domains hash:net

# Fetch GitHub meta information and aggregate + add their IP ranges
echo "Fetching GitHub IP ranges..."
gh_ranges=$(curl -s https://api.github.com/meta)
if [ -z "$gh_ranges" ]; then
    echo "ERROR: Failed to fetch GitHub IP ranges"
    exit 1
fi

if ! echo "$gh_ranges" | jq -e '.web and .api and .git' >/dev/null; then
    echo "ERROR: GitHub API response missing required fields"
    exit 1
fi

echo "Processing GitHub IPs..."
while read -r cidr; do
    if [[ ! "$cidr" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/[0-9]{1,2}$ ]]; then
        echo "ERROR: Invalid CIDR range from GitHub meta: $cidr"
        exit 1
    fi
    echo "Adding GitHub range $cidr"
    ipset add -exist allowed-domains "$cidr"
done < <(echo "$gh_ranges" | jq -r '(.web + .api + .git)[]' | aggregate -q)

# Resolve and add other allowed domains
domains=(
    "registry.npmjs.org"
    "api.anthropic.com"
    "downloads.claude.ai"
    "sentry.io"
    "statsig.anthropic.com"
    "statsig.com"
    "pypi.org"
    "files.pythonhosted.org"
    "crates.io"
    "index.crates.io"
    "static.crates.io"
    "static.rust-lang.org"
    "cache.nixos.org"
    "registry-1.docker.io"
    "auth.docker.io"
    "production.cloudflare.docker.com"
    "production.cloudfront.docker.com"
)

# Opt-in group, enabled by run-sandbox.sh --swiss-data. Off by default so the
# standard sandbox keeps the smallest egress surface.
swiss_domains=(
    # resw: Swiss GTFS feed, geocoding, OSM extract
    "data.opentransportdata.swiss"
    "opentransportdata.swiss"
    "api3.geo.admin.ch"
    "planet.osm.ch"
    # The feed permalink 302s to presigned R2 storage, which serves the actual
    # zip. A wildcard is impossible here and also unnecessary: ipset matches on
    # IP, every *.eu.r2 name resolves to one anycast pool and the apex plus all
    # other regions to a second, so these two entries cover any account id.
    "83025b28472d6aa2bf5ae59f3724aa78.eu.r2.cloudflarestorage.com"
    "r2.cloudflarestorage.com"
    # resw tax: ESTV tax calculator API - Steuerfuesse, tarifs and deductions
    # under /delegate/ost-integration/v1/lg-proxy/operation/c3b67379_ESTV/.
    # The first name CNAMEs to the vendor host steuerrechner.ti8m.ch, so both
    # resolve to 62.12.132.13 and the second entry is a no-op unless ESTV
    # re-points the alias.
    "swisstaxcalculator.estv.admin.ch"
    "steuerrechner.ti8m.ch"
    # resw, non-blocking: OJP journey planner, bulk geo, older feeds, spec PDF
    "api.opentransportdata.swiss"
    "data.geo.admin.ch"
    "archive.opentransportdata.swiss"
    "www.oev-info.ch"
    # resw: for-sale property listings, incl. lat/lon, so the commute and tax
    # scoring can run on real properties without geocoding each address. Unlike
    # the open-data hosts above these portals publish no API, so the data comes
    # from the JSON their own front ends consume, which their terms very likely
    # disallow - read-only and rate-limited, but worth knowing it is here.
    #
    # Both immoscout names CNAME to cdn.cloudflare.net and answer on the same
    # pair of shared Cloudflare edges, so api.immoscout24.ch contributes no
    # address that www does not, and either entry admits whatever else lives on
    # those edges. Narrowing to the three names would mean matching on TLS SNI,
    # which an ipset of destination IPs cannot express - that needs an egress
    # CONNECT proxy instead.
    #
    # IPv4 only, as everywhere here: www.newhome.ch also publishes AAAA records,
    # but the container has no global IPv6 address and no default v6 route, so
    # nothing can reach them whatever the allowlist says.
    "www.immoscout24.ch"
    "api.immoscout24.ch"
    "www.newhome.ch"
    # resw, probe: whether a listing source exists that is readable at all. The
    # two portals above answer non-browser requests with a Cloudflare interactive
    # challenge, so only the browser-assisted path still works there, and
    # api.immoscout24.ch turned out to front an S3 bucket rather than an API.
    # Comparis aggregates the major portals; the four agency sites test whether
    # small agencies publish schema.org RealEstateListing data carrying
    # Place.geo coordinates, which one parser could then read across many sites.
    # ~20-40 requests answer that. robots.txt is read first on each host, and a
    # host that disallows the paths gets dropped rather than worked around.
    #
    # No CDN in front of these, so each address belongs to the site rather than
    # to a shared edge - but three are multi-tenant hosting (walde on dnh.net,
    # privera on Infomaniak, wincasa on an ewcs pool) whose addresses still admit
    # whatever else answers there. comparis.ch, api.comparis.ch and en.comparis.ch
    # all resolve to the www address and so need no entry; naming them would only
    # risk widening this quietly if comparis later re-pointed one. www.walde.ch
    # is a CNAME to its apex, and www.comparis.ch publishes an AAAA that is
    # unreachable here for the same reason as newhome's.
    "www.comparis.ch"
    "www.ginesta.ch"
    "www.walde.ch"
    "www.privera.ch"
    "www.wincasa.ch"
)

if [[ "$SWISS_DATA" == true ]]; then
    echo "Enabling --swiss-data hosts (${#swiss_domains[@]} entries)"
    domains+=("${swiss_domains[@]}")
fi

for domain in "${domains[@]}"; do
    echo "Resolving $domain..."
    # CDN aliases (api3.geo.admin.ch is CloudFront, 60s TTL) hand out a rotating
    # subset of edge IPs, and this resolution is pinned for the container's
    # lifetime. Different resolvers sit in different locations and return
    # different edges, so union them; repeating one resolver would not help,
    # since it answers from cache within the TTL. The public ones are
    # best-effort - bounded and allowed to fail, leaving the default resolver's
    # answer on its own, which is the behaviour without them.
    ips=$({ dig +noall +answer A "$domain"
            for resolver in "@1.1.1.1" "@8.8.8.8"; do
                dig +noall +answer +time=2 +tries=1 "$resolver" A "$domain" 2>/dev/null || true
            done
          } | awk '$4 == "A" {print $5}' | sort -u)
    if [ -z "$ips" ]; then
        # A dead domain must not abort the script: exiting here leaves the
        # firewall wide open (DROP policies are set further down).
        echo "WARNING: Failed to resolve $domain, skipping"
        continue
    fi

    while read -r ip; do
        if [[ ! "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
            echo "ERROR: Invalid IP from DNS for $domain: $ip"
            exit 1
        fi
        echo "Adding $ip for $domain"
        ipset add -exist allowed-domains "$ip"
    done < <(echo "$ips")
done

# Get host IP from default route
HOST_IP=$(ip route | grep default | cut -d" " -f3)
if [ -z "$HOST_IP" ]; then
    echo "ERROR: Failed to detect host IP"
    exit 1
fi

HOST_NETWORK=$(echo "$HOST_IP" | sed "s/\.[0-9]*$/.0\/24/")
echo "Host network detected as: $HOST_NETWORK"

# Set up remaining iptables rules
iptables -A INPUT -s "$HOST_NETWORK" -j ACCEPT
iptables -A OUTPUT -d "$HOST_NETWORK" -j ACCEPT

# Set default policies to DROP first
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP

# First allow established connections for already approved traffic
iptables -A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT

# Then allow only specific outbound traffic to allowed domains
iptables -A OUTPUT -m set --match-set allowed-domains dst -j ACCEPT

# Explicitly REJECT all other outbound traffic for immediate feedback
iptables -A OUTPUT -j REJECT --reject-with icmp-admin-prohibited

# Apply the same egress allowlist to nested containers (docker-in-docker).
# dockerd preserves a pre-existing DOCKER-USER chain, so create it before
# dockerd starts; without this, nested containers bypass the allowlist.
iptables -N DOCKER-USER 2>/dev/null || iptables -F DOCKER-USER
iptables -A DOCKER-USER -m state --state ESTABLISHED,RELATED -j ACCEPT
iptables -A DOCKER-USER -p udp --dport 53 -j ACCEPT
# Inter-container traffic on nested bridge networks (Docker defaults to 172.16.0.0/12)
iptables -A DOCKER-USER -d 172.16.0.0/12 -j ACCEPT
iptables -A DOCKER-USER -m set --match-set allowed-domains dst -j ACCEPT
iptables -A DOCKER-USER -j REJECT --reject-with icmp-admin-prohibited

echo "Firewall configuration complete"
echo "Verifying firewall rules..."
if curl --connect-timeout 5 https://example.com >/dev/null 2>&1; then
    echo "ERROR: Firewall verification failed - was able to reach https://example.com"
    exit 1
else
    echo "Firewall verification passed - unable to reach https://example.com as expected"
fi

# Verify GitHub API access
if ! curl --connect-timeout 5 https://api.github.com/zen >/dev/null 2>&1; then
    echo "ERROR: Firewall verification failed - unable to reach https://api.github.com"
    exit 1
else
    echo "Firewall verification passed - able to reach https://api.github.com as expected"
fi

# Report on the opt-in group without failing the launch: these are third-party
# hosts, and an outage at one of them must not stop the sandbox from starting.
# Bare curl (no -f) succeeds on any HTTP response, 403 included, so this asks
# only "did bytes come back" - which is what a missing allowlist entry breaks.
# A 403 from a listing host therefore means the allowlist is doing its job and
# the site is refusing the client, which is a different problem.
if [[ "$SWISS_DATA" == true ]]; then
    echo "Checking --swiss-data hosts (informational, does not fail the launch)..."
    for domain in "${swiss_domains[@]}"; do
        if curl -s -o /dev/null --connect-timeout 5 --max-time 8 "https://$domain/"; then
            echo "  ok          $domain"
        else
            echo "  unreachable $domain"
        fi
    done
fi
