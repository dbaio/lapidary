#!/bin/sh
#
# Creates a local, self-signed code signing identity for building Lapidary.
#
# macOS ties the Accessibility permission to an app's code signing identity.
# An ad-hoc signature changes on every build, so each rebuild would lose the
# permission. A self-signed certificate keeps that identity stable without a
# paid Apple Developer account.
#
# The private key is generated on this Mac and stays in your login keychain.
# Nothing is uploaded, and the app is signed only for use on this machine.
#
# Usage:
#   setup-signing.sh            Create the identity if it is missing.
#   setup-signing.sh --trust    Also trust it for code signing. Needed only if
#                               codesign refuses the identity. Asks for your
#                               password.
#   setup-signing.sh --remove   Delete the identity from the login keychain.
#                               Apps signed with it need the permission again.

set -eu

NAME="${LAPIDARY_SIGNING_IDENTITY:-Lapidary Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl
DAYS=7300

TRUST=0
REMOVE=0
for arg in "$@"; do
	case "$arg" in
	--trust) TRUST=1 ;;
	--remove) REMOVE=1 ;;
	-h | --help)
		sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
		exit 0
		;;
	*)
		echo "unknown option: $arg" >&2
		exit 64
		;;
	esac
done

identity_hash() {
	security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null |
		awk -v name="\"$NAME\"" 'index($0, name) { print $2; exit }'
}

# Prove that codesign can use the identity, instead of trusting the listing.
can_sign() {
	probe_dir=$(mktemp -d)
	cp /usr/bin/true "$probe_dir/probe"
	status=0
	codesign --force --sign "$1" "$probe_dir/probe" >/dev/null 2>&1 || status=$?
	if [ "$status" -eq 0 ]; then
		codesign --verify "$probe_dir/probe" >/dev/null 2>&1 || status=$?
	fi
	rm -rf "$probe_dir"
	return "$status"
}

HASH=$(identity_hash)

if [ "$REMOVE" -eq 1 ]; then
	if [ -z "$HASH" ]; then
		echo "No identity named \"$NAME\" found."
		exit 0
	fi
	security delete-identity -Z "$HASH" "$KEYCHAIN"
	echo "Removed \"$NAME\"."
	exit 0
fi

if [ -z "$HASH" ]; then
	WORK=$(mktemp -d)
	trap 'rm -rf "$WORK"' EXIT INT TERM
	umask 077

	cat >"$WORK/cert.conf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

	"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days "$DAYS" -sha256 \
		-config "$WORK/cert.conf" \
		-keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

	# security(1) cannot read the modern PKCS#12 ciphers from OpenSSL 3.
	LEGACY=""
	if "$OPENSSL" version | grep -q '^OpenSSL 3'; then
		LEGACY="-legacy"
	fi

	# The password only protects the temporary file during the import.
	PASSWORD=$("$OPENSSL" rand -hex 16)
	# shellcheck disable=SC2086
	"$OPENSSL" pkcs12 -export $LEGACY -name "$NAME" \
		-inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
		-out "$WORK/identity.p12" -passout "pass:$PASSWORD"

	security import "$WORK/identity.p12" -k "$KEYCHAIN" \
		-P "$PASSWORD" -T /usr/bin/codesign >/dev/null

	HASH=$(identity_hash)
	if [ -z "$HASH" ]; then
		echo "error: identity was imported but not found in $KEYCHAIN" >&2
		exit 1
	fi
	echo "Created \"$NAME\" ($HASH), valid for $DAYS days."
else
	echo "Found \"$NAME\" ($HASH)."
fi

if [ "$TRUST" -eq 1 ]; then
	PEM=$(mktemp)
	security find-certificate -c "$NAME" -p "$KEYCHAIN" >"$PEM"
	security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$PEM"
	rm -f "$PEM"
	echo "Trusted \"$NAME\" for code signing."
fi

if can_sign "$HASH"; then
	echo "codesign can use this identity."
else
	echo "error: codesign cannot use \"$NAME\"." >&2
	echo "Run it again with --trust, or approve the keychain dialog if one appeared." >&2
	exit 1
fi
