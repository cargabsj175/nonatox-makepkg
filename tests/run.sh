#!/usr/bin/env bash
# Pruebas de humo para makepkg: sin red, sin root y sin nhopkg instalado.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAKEPKG="$ROOT/makepkg"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
skip=0

ok()   { printf '  ok   %s\n' "$1"; pass=$((pass + 1)); }
bad()  { printf '  FAIL %s\n' "$1"; fail=$((fail + 1)); }
skip() { printf '  skip %s: %s\n' "$1" "$2"; skip=$((skip + 1)); }

assert_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if [[ "$haystack" == *"$needle"* ]]; then ok "$msg"; else bad "$msg (falta: $needle)"; fi
}

assert_not_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if [[ "$haystack" != *"$needle"* ]]; then ok "$msg"; else bad "$msg (contiene: $needle)"; fi
}

assert_file() {
    if [[ -f "$1" ]]; then ok "existe $(basename "$1")"; else bad "no existe $1"; fi
}

need_tool() {
    if command -v "$1" >/dev/null 2>&1; then return 0; fi
    skip "$2" "falta $1"
    return 1
}

# ---------------------------- fixtures ----------------------------
mkdir -p "$TMP/simple" "$TMP/split"

cat > "$TMP/simple/PKGBUILD" <<'EOF'
pkgname=tsimple
pkgver=1.0
pkgrel=1
pkgdesc='paquete simple de prueba'
arch=('any')
license=('MIT')
depends=('bash')
package() {
    mkdir -p "$pkgdir/usr/share/tsimple"
    echo hola > "$pkgdir/usr/share/tsimple/x.txt"
}
EOF

cat > "$TMP/split/PKGBUILD" <<'EOF'
pkgbase=tsplit
pkgname=('taa' 'tbb')
pkgver=2.0
pkgrel=3
pkgdesc='paquete split de prueba'
arch=('any')
license=('GPL')
package_taa() {
    pkgdesc='parte a'
    depends=('coreutils')
    mkdir -p "$pkgdir/usr/share/taa"
    echo a > "$pkgdir/usr/share/taa/a.txt"
}
package_tbb() {
    optdepends=('curl: extra')
    mkdir -p "$pkgdir/usr/share/tbb"
    echo b > "$pkgdir/usr/share/tbb/b.txt"
}
EOF

# ---------------------------- pruebas ----------------------------

test_syntax() {
    printf '[syntax]\n'
    if bash -n "$MAKEPKG"; then ok 'bash -n'; else bad 'bash -n'; fi
}

test_help() {
    printf '[help]\n'
    local out
    out="$("$MAKEPKG" --help 2>&1)"
    assert_contains "$out" '--nho' '--nho documentado'
    assert_contains "$out" '--nodeps' '--nodeps documentado'
    assert_contains "$out" '--noconfirm' '--noconfirm documentado'
    assert_contains "$out" '--getpkgbuild' '--getpkgbuild documentado'
}

test_relative_dir() {
    printf '[salida con -D relativo]\n'
    local out nho nhoid sha_line
    need_tool zstd 'salida con -D relativo' || return 0
    if ! out="$(cd "$TMP" && "$MAKEPKG" -D simple --nodeps --noconfirm --nho 2>&1)"; then
        bad "build con -D relativo falló: $out"
        return 0
    fi
    ok 'build con -D relativo'
    assert_file "$TMP/simple/tsimple-1.0-1-x86_64.pkg.tar.zst"
    nho="$TMP/simple/tsimple-1.0-1.linux-any.nho"
    assert_file "$nho"
    if [[ -f "$nho" ]]; then
        nhoid="$(tar -xOf "$nho" nhoid 2>/dev/null)"
        assert_contains "$nhoid" '# SHA256:' 'nhoid tiene SHA256'
        assert_contains "$nhoid" '# Repository:' 'nhoid tiene Repository'
        sha_line="$(grep '^# SHA256:' <<< "$nhoid")"
        if [[ "$sha_line" =~ ^#\ SHA256:[[:space:]]+[0-9a-f]{64}$ ]]; then
            ok 'SHA256 contiene solo el hash'
        else
            bad "SHA256 inesperado: $sha_line"
        fi
    fi
    if compgen -G "$TMP/simple/simple/*" >/dev/null; then
        bad 'artefactos duplicados en simple/simple/'
    else
        ok 'sin artefactos anidados en simple/simple/'
    fi
}

test_split() {
    printf '[split packages]\n'
    local out
    out="$("$MAKEPKG" -D "$TMP/split" --printsrcinfo 2>&1)" || { bad "--printsrcinfo falló: $out"; return 0; }
    assert_contains "$out" 'pkgname = taa' '.SRCINFO incluye taa'
    assert_contains "$out" 'pkgname = tbb' '.SRCINFO incluye tbb'
    assert_contains "$out" 'depends = coreutils' '.SRCINFO respeta depends de taa'
    assert_contains "$out" 'optdepends = curl: extra' '.SRCINFO respeta optdepends de tbb'

    need_tool zstd 'build de split' || return 0
    if ! out="$("$MAKEPKG" -D "$TMP/split" --nodeps --noconfirm 2>&1)"; then
        bad "build de split falló: $out"
        return 0
    fi
    ok 'build de split'
    assert_file "$TMP/split/taa-2.0-3-x86_64.pkg.tar.zst"
    assert_file "$TMP/split/tbb-2.0-3-x86_64.pkg.tar.zst"
}

test_getpkgbuild() {
    printf '[--getpkgbuild git+]\n'
    local out rc
    need_tool git '--getpkgbuild git+' || return 0
    mkdir -p "$TMP/repo" "$TMP/fetched"
    printf 'pkgname=tgit\npkgver=0.1\npkgrel=1\narch=(any)\npackage(){ :; }\n' > "$TMP/repo/PKGBUILD"
    git -C "$TMP/repo" init -q
    git -C "$TMP/repo" add PKGBUILD
    git -C "$TMP/repo" -c user.email=t@t -c user.name=t commit -qm init
    git -C "$TMP/repo" tag v0.1

    if out="$("$MAKEPKG" --getpkgbuild "git+file://$TMP/repo#tag=v0.1" \
        -D "$TMP/fetched" --nodeps --noarchive 2>&1)"; then
        ok 'clonó tag por file://'
    else
        bad "git+ falló: $out"
        return 0
    fi
    assert_file "$TMP/fetched/PKGBUILD"

    out="$("$MAKEPKG" --getpkgbuild "git+file://$TMP/repo#tag=v0.1" \
        -D "$TMP/fetched" --nodeps --noarchive 2>&1)"
    rc=$?
    if (( rc != 0 )); then
        assert_contains "$out" 'no está vacío' 'rechaza destino no vacío'
    else
        bad 'aceptó destino no vacío sin --noconfirm'
    fi
}

test_dep_error() {
    printf '[error de dependencias]\n'
    local out rc
    mkdir -p "$TMP/stub"
    cat > "$TMP/stub/libnhopkg" <<'EOF'
dep_resolve_from_nhoid() {
    echo '*** dependencia no encontrada (stub)' >&2
    exit 1
}
EOF
    out="$(cd "$TMP" && NHOPKG_LIB="$TMP/stub/libnhopkg" \
        "$MAKEPKG" -D simple --noconfirm 2>&1)"
    rc=$?
    if (( rc != 0 )); then
        assert_contains "$out" 'no encontrada en NHOPKG_ACTIVE_REPOS' 'mensaje de dep no encontrada'
    else
        bad 'el build terminó bien aunque la dependencia no se resolvió'
    fi
}

test_syntax
test_help
test_relative_dir
test_split
test_getpkgbuild
test_dep_error

printf '\nResumen: %d ok, %d fail, %d skip\n' "$pass" "$fail" "$skip"
if (( fail > 0 )); then
    printf 'Algunas pruebas fallaron.\n' >&2
    exit 1
fi
printf 'Todas las pruebas aplicables pasaron.\n'
