#!/usr/bin/env bash
# Report what the sandbox firewall would make of one or more hostnames.
#
# For each host: DNS status, A/AAAA/CNAME, the addresses init-firewall.sh's own
# resolution pipeline would capture, whether they pass its validation regex,
# reverse DNS per address, and current reachability from this container.
#
# Usage: probe-hosts.sh host [host...]
# Exit:  0 = every host resolved; 1 = at least one did not (do not allowlist it)

set -uo pipefail

if [ "$#" -eq 0 ]; then
    echo "Usage: ${0##*/} host [host...]" >&2
    exit 2
fi

# Mirrors the union in init-firewall.sh: the default resolver plus two public
# ones, since a CDN hands out a rotating subset of edges per resolver and the
# firewall pins whatever it captures for the container's lifetime.
resolve_as_firewall_would() {
    {
        dig +noall +answer A "$1"
        for resolver in "@1.1.1.1" "@8.8.8.8"; do
            dig +noall +answer +time=2 +tries=1 "$resolver" A "$1" 2>/dev/null || true
        done
    } | awk '$4 == "A" {print $5}' | sort -u
}

missing=0

for host in "$@"; do
    status=$(dig "$host" | awk '/^;; ->>HEADER/{print $6}' | tr -d ',')
    cname=$(dig +short CNAME "$host" | paste -sd, -)
    aaaa=$(dig +short AAAA "$host" | grep ':' | paste -sd, -)
    ips=$(resolve_as_firewall_would "$host")

    echo "=== $host"
    echo "  dns status     ${status:-<no answer>}"
    [ -n "$cname" ] && echo "  cname          $cname"

    if [ -z "$ips" ]; then
        echo "  ipset entries  <none - would be SKIPPED with a WARNING>"
    else
        echo "  ipset entries  $(echo "$ips" | paste -sd, -)"
    fi

    if [ -z "$ips" ]; then
        echo "  verdict        DO NOT ADD - resolves to no A record"
        missing=1
        echo
        continue
    fi

    # The firewall rejects anything failing this regex, and exits non-zero when
    # it does, which would abort the launch.
    while read -r ip; do
        if [[ ! "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
            echo "  REGEX FAIL     $ip would abort init-firewall.sh"
            missing=1
        fi
        ptr=$(dig +short -x "$ip" | paste -sd, -)
        echo "  ptr $ip -> ${ptr:-<none>}"
    done <<< "$ips"

    # AAAA is informational only: the container has no default v6 route, so
    # these are unreachable whatever the allowlist says.
    if [ -n "$aaaa" ]; then
        if ip -6 route show default 2>/dev/null | grep -q .; then
            echo "  aaaa           $aaaa  (v6 route present - NOT covered by this v4-only allowlist)"
        else
            echo "  aaaa           $aaaa  (no default v6 route here, so unreachable either way)"
        fi
    fi

    code=$(curl -s -o /dev/null -m 8 -w '%{http_code}' "https://$host/" 2>/dev/null)
    case "$code" in
        000) echo "  reachability   000 - blocked now, so an entry is needed" ;;
        "")  echo "  reachability   no result" ;;
        *)   echo "  reachability   $code - already reachable, an entry may be redundant" ;;
    esac
    echo
done

if [ "$missing" -ne 0 ]; then
    echo "One or more hosts must not be allowlisted (see verdicts above)." >&2
    exit 1
fi
