#!/bin/sh
# KlyxSign's read-only terminal helper for local tunnel diagnostics and app handoffs.
# It never downloads or executes code, installs an app, or asks for Apple credentials.
set -eu

KLYX_DEFAULT_TUNNEL_HOST=10.7.0.1
KLYX_DEFAULT_TUNNEL_PORT=49152
KLYX_TUNNEL_HOST=${KLYX_TUNNEL_HOST:-$KLYX_DEFAULT_TUNNEL_HOST}
KLYX_TUNNEL_PORT=${KLYX_TUNNEL_PORT:-$KLYX_DEFAULT_TUNNEL_PORT}

usage() {
    cat <<'USAGE'
KlyxSign shell bootstrap (read-only)

Usage:
  klyx-shell-bootstrap.sh --doctor
  klyx-shell-bootstrap.sh --ipa HTTPS_IPA_URL
  klyx-shell-bootstrap.sh --source HTTPS_FEED_URL
  klyx-shell-bootstrap.sh --help

--doctor       Check the LocalDevVPN TCP endpoint (default 10.7.0.1:49152).
--ipa URL      Print a klyxsign://install handoff for an HTTPS IPA URL.
--source URL   Print a klyxsign://source handoff for an HTTPS feed URL.

The script is a helper, not an installer. It does not download or execute code,
use sudo, change system settings, access pairing records, or send credentials.
URL handoffs use the standard od and awk utilities. Complete pairing in KlyxSign.
USAGE
}

fail() {
    printf 'KlyxSign: %s\n' "$1" >&2
    exit 2
}

valid_ipv4() {
    printf '%s\n' "$1" | awk -F. '
        NF != 4 { bad = 1 }
        NF == 4 {
            for (i = 1; i <= 4; i++) {
                if ($i !~ /^[0-9]+$/ || $i < 0 || $i > 255) bad = 1
            }
        }
        END { exit bad }
    '
}

valid_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

valid_https_url() {
    url=$1
    case "$url" in
        https://*) ;;
        *) return 1 ;;
    esac
    case "$url" in
        *[[:space:]]*|*\#*|*@*) return 1 ;;
    esac

    authority=${url#https://}
    authority=${authority%%[/?#]*}
    [ -n "$authority" ] || return 1

    case "$authority" in
        *:*)
            host=${authority%%:*}
            port=${authority#*:}
            case "$port" in *:*) return 1 ;; esac
            valid_port "$port" || return 1
            ;;
        *) host=$authority ;;
    esac
    case "$host" in
        ''|.*|*.|*..*|*[!A-Za-z0-9.-]*) return 1 ;;
    esac
    return 0
}

url_encode() {
    # Percent-encode every non-unreserved byte, including '%' itself, so nested URLs
    # are decoded exactly once by KlyxSign's URLComponents-based router.
    printf '%s' "$1" | LC_ALL=C od -An -v -tu1 | awk '
        {
            for (i = 1; i <= NF; i++) {
                byte = $i + 0
                if ((byte >= 48 && byte <= 57) ||
                    (byte >= 65 && byte <= 90) ||
                    (byte >= 97 && byte <= 122) ||
                    byte == 45 || byte == 46 || byte == 95 || byte == 126) {
                    printf "%c", byte
                } else {
                    printf "%%%02X", byte
                }
            }
        }
    '
}

check_tunnel() {
    if ! valid_ipv4 "$KLYX_TUNNEL_HOST"; then
        fail "KLYX_TUNNEL_HOST must be an IPv4 address (default: 10.7.0.1)."
    fi
    if ! valid_port "$KLYX_TUNNEL_PORT"; then
        fail "KLYX_TUNNEL_PORT must be between 1 and 65535 (default: 49152)."
    fi

    endpoint="$KLYX_TUNNEL_HOST:$KLYX_TUNNEL_PORT"
    printf 'KlyxSign LocalDevVPN readiness check: %s\n' "$endpoint"
    if command -v nc >/dev/null 2>&1; then
        if nc -z -w 3 "$KLYX_TUNNEL_HOST" "$KLYX_TUNNEL_PORT" >/dev/null 2>&1; then
            printf 'Reachable: TCP connection accepted at %s.\n' "$endpoint"
            printf 'This confirms tunnel reachability only; it does not confirm pairing or installation.\n'
            return 0
        fi
    elif command -v curl >/dev/null 2>&1; then
        # telnet:// performs a TCP connect without sending an HTTP request or payload.
        probe_output=$(curl --verbose --connect-timeout 2 --max-time 3 \
            "telnet://$KLYX_TUNNEL_HOST:$KLYX_TUNNEL_PORT" </dev/null 2>&1 || true)
        case "$probe_output" in
            *"Connected to "*)
                printf 'Reachable: TCP connection accepted at %s.\n' "$endpoint"
                printf 'This confirms tunnel reachability only; it does not confirm pairing or installation.\n'
                return 0
                ;;
        esac
    else
        printf 'Cannot probe: this terminal has neither nc nor curl.\n' >&2
        printf 'Use KlyxSign → Settings → Device Setup → Check tunnel readiness.\n' >&2
        return 3
    fi

    printf 'Not reachable: %s. Connect LocalDevVPN, enable Wi-Fi/Local Network access, and retry.\n' "$endpoint" >&2
    printf 'KlyxSign → Settings → Device Setup performs the app-level readiness probe.\n' >&2
    return 1
}

print_handoff() {
    route=$1
    target=$2
    if ! valid_https_url "$target"; then
        fail 'Use an absolute HTTPS URL with a hostname; credentials, whitespace, fragments and non-HTTPS URLs are rejected.'
    fi
    command -v od >/dev/null 2>&1 || fail 'URL encoding requires the standard od utility.'
    command -v awk >/dev/null 2>&1 || fail 'URL encoding requires the standard awk utility.'
    encoded=$(url_encode "$target")
    uri="klyxsign://$route?url=$encoded"
    printf 'KlyxSign terminal handoff\n'
    printf '%s\n' "$uri"
    printf '\nOpen this KlyxSign link on the same iPhone. KlyxSign will show the matching foreground flow.\n'
    printf 'The script does not fetch the URL or claim that an install completed.\n'
}

case "${1:---help}" in
    --help|-h)
        usage
        ;;
    --doctor)
        [ "$#" -eq 1 ] || fail '--doctor takes no additional arguments.'
        check_tunnel
        ;;
    --ipa)
        [ "$#" -eq 2 ] || fail 'Usage: klyx-shell-bootstrap.sh --ipa HTTPS_IPA_URL'
        print_handoff install "$2"
        ;;
    --source)
        [ "$#" -eq 2 ] || fail 'Usage: klyx-shell-bootstrap.sh --source HTTPS_FEED_URL'
        print_handoff source "$2"
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
