# Maintainer: Arafat Zahan <kuasha420>
pkgname=knot-mesh
pkgver=1.0.0.rc6
pkgrel=1
pkgdesc="Arch/Wayland spatial KVM, virtual monitor, and LAN hardware mesh (Agyis ecosystem)"
arch=('any')
url="https://github.com/kuasha420/knot-mesh"
license=('MIT')
depends=(
    'git'
    'python'
    'python-pyqt6'
    'layer-shell-qt'
    'openssh'
    'openssl'
    'iproute2'
    'deskflow'
    'libportal'
    'kde-cli-tools'
    'jq>=1.6'
)
optdepends=(
    'kscreen-doctor: Wayland display auto-discovery on KDE Plasma 6'
    'wlr-randr: Wayland display auto-discovery for wlroots compositors'
    'libnotify: Desktop notification support for KVM cursor locking'
    'kdeconnect: Full-mesh clipboard synchronization and Wayland Virtual Monitor signaling'
    'krdp: Wayland headless virtual display creation and RDP streaming (host)'
    'krdc: Wayland remote desktop client for Virtual Monitor rendering (client)'
    'freerdp: RDP protocol engine for KRDC'
    'ncurses: Terminal terminfo compiler and infocmp database tools'
    'flatpak: Managing Wayland remote desktop portal permissions for Deskflow'
    'socat: Bidirectional socket proxying and sub-second port probing for SSH ProxyCommand'
    'openbsd-netcat: Fast zero-I/O port scanning and SSH proxy command transport'
    'rsync: Incremental delta-transfer synchronizer for desk profile deployment and fleet updates'
    'pipewire: Low-latency multimedia and DMA-BUF screencasting substrate for KRdp'
    'wireplumber: Session management for PipeWire'
)
source=("knot-mesh-${pkgver}.tar.gz::https://github.com/kuasha420/knot-mesh/archive/refs/tags/v1.0.0-rc6.tar.gz")
sha256sums=('SKIP')

package() {
    if [ -d "${srcdir}/${pkgname}-${pkgver}" ]; then
        cd "${srcdir}/${pkgname}-${pkgver}"
    elif [ -d "${srcdir}/${pkgname}-1.0.0-rc6" ]; then
        cd "${srcdir}/${pkgname}-1.0.0-rc6"
    else
        cd "${srcdir}"
    fi

    local destdir="${pkgdir}/usr/lib/knot-mesh"
    mkdir -p "${destdir}" "${pkgdir}/usr/bin"

    # Copy mesh core, bin, templates, runtime skills, and VERSION
    cp -r core bin templates runtime "${destdir}/"
    ln -sfn "runtime/skills" "${destdir}/skills"
    if [ -f "VERSION" ]; then
        install -Dm644 VERSION "${destdir}/VERSION"
    fi

    # Copy systemd units and install the 7 system-wide user units targeting /usr/bin
    if [ -d "systemd" ]; then
        mkdir -p "${destdir}/systemd" "${pkgdir}/usr/lib/systemd/user"
        for unit_name in \
            knot-autologin-reconcile.service \
            knot-autologin-reconcile.timer \
            knot-deskflow.service \
            knot-guard.service \
            knot-kdeconnect-reconcile.service \
            knot-kdeconnect-reconcile.timer \
            knot-stripd.service; do
            local unit="systemd/${unit_name}"
            [ -f "$unit" ] || continue
            install -Dm644 "$unit" "${destdir}/systemd/${unit_name}"
            case "$unit_name" in
                knot-deskflow.service|knot-guard.service)
                    install -Dm644 "$unit" "${pkgdir}/usr/lib/systemd/user/${unit_name}"
                    ;;
                *)
                    sed 's|%h/.local/bin/|/usr/bin/|g' "$unit" > "${pkgdir}/usr/lib/systemd/user/${unit_name}"
                    chmod 644 "${pkgdir}/usr/lib/systemd/user/${unit_name}"
                    ;;
            esac
        done
    fi

    # Symlink all 6 executables to /usr/bin
    for bin_name in knot knot-installer knot-autounlock knot-stripd knot-vmon-keepalive knot-vmon-patch-krdp; do
        ln -sf "/usr/lib/knot-mesh/bin/${bin_name}" "${pkgdir}/usr/bin/${bin_name}"
    done

    # Install license if present
    if [ -f "LICENSE" ]; then
        install -Dm644 LICENSE "${pkgdir}/usr/share/licenses/${pkgname}/LICENSE"
    fi
}
