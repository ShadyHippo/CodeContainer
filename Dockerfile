# syntax=docker/dockerfile:1.7
###############################################################################
#  CodeContainer                                                              #
#  Ubuntu 26.04 LTS "resolute"                                                #
#                                                                             #
#  A kitchen-sink, single-container agent factory:                            #
#    * T3 Code   -> control surface / web + mobile UI          (port 3773)    #
#    * OpenCode  -> the agent, driven by T3 Code               (port 4096)    #
#    * plus basically every language runtime and dev tool a                    #
#      coding agent is likely to reach for.                                   #
#                                                                             #
#  Design rules:                                                              #
#    - one apt layer, aggressively cleaned (image size is a feature)          #
#    - caches that matter live in volumes, not in the image                   #
#    - no docker socket, no DinD: agents run processes against 30000-30099    #
# =============================================================================
# Build stage: the Go LSP / debug tools.
#
# Go itself is deliberately NOT in the final image - agents get it from mise
# per project. But gopls/dlv/goimports are useful everywhere, so compile them
# once here and copy the binaries across. They go to /usr/local/bin, NOT
# /root/go/bin, because /root/go is a bind mount at runtime and would hide them.
# =============================================================================
FROM ubuntu:26.04 AS gotools
# builder stages do not inherit the final stage's ENV
ENV DEBIAN_FRONTEND=noninteractive TZ=UTC
ARG GO_VERSION=latest
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in amd64) GARCH=amd64 ;; arm64) GARCH=arm64 ;; *) exit 1 ;; esac; \
    ver="${GO_VERSION}"; \
    if [ "$ver" = "latest" ]; then \
      curl -fsSLo /tmp/gover 'https://go.dev/VERSION?m=text'; \
      ver="$(head -n1 /tmp/gover)"; \
      rm -f /tmp/gover; \
    fi; \
    curl -fsSLo /tmp/go.tgz "https://go.dev/dl/${ver}.linux-${GARCH}.tar.gz"; \
    tar -C /usr/local -xzf /tmp/go.tgz; \
    rm -f /tmp/go.tgz; \
    mkdir -p /out; \
    GOBIN=/out /usr/local/go/bin/go install golang.org/x/tools/gopls@latest; \
    GOBIN=/out /usr/local/go/bin/go install golang.org/x/tools/cmd/goimports@latest; \
    GOBIN=/out /usr/local/go/bin/go install github.com/go-delve/delve/cmd/dlv@latest; \
    ls -l /out

###############################################################################
# Build stage: libvmaf + a score-only ffmpeg for audit metrics.
#
# The distro ffmpeg is built without --enable-libvmaf, so it cannot score VMAF
# at all - which leaves "is the transcode still as good as the source?" answered
# by weaker proxies. Rebuilding the whole encoder stack to add one filter is slow
# and fragile; instead this builds a second ffmpeg with no network protocols,
# no docs and no hardware paths, used only to decode, score and report,
# installed as /usr/local/bin/ffmpeg-vmaf. Encoding still uses the distro
# ffmpeg, which keeps VAAPI, x265, SVT-AV1 and the rest exactly as packaged.
#
# Cost: a few minutes of build time and ~30MB in the final image.
# The smoke test at the end fails the build if VMAF stops working, so an audit
# can never silently fall back to a weaker metric because of a broken image.
###############################################################################
FROM ubuntu:26.04 AS vmaf
ENV DEBIAN_FRONTEND=noninteractive TZ=UTC
ARG VMAF_VERSION=3.0.0
ARG FFMPEG_VERSION=8.0.1
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils build-essential nasm pkg-config \
      meson ninja-build python3 libdav1d-dev libxxhash-dev; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*; \
    mkdir -p /src; \
    cd /src; \
    curl -fsSLo vmaf.tar.gz \
      "https://github.com/Netflix/vmaf/archive/refs/tags/v${VMAF_VERSION}.tar.gz"; \
    tar -xzf vmaf.tar.gz; \
    cd "vmaf-${VMAF_VERSION}/libvmaf"; \
    meson setup build . --buildtype release --prefix=/usr/local --libdir=lib \
      -Denable_tests=false -Denable_docs=false -Dbuilt_in_models=true; \
    ninja -C build; \
    ninja -C build install; \
    cd /src; \
    curl -fsSLo ffmpeg.tar.xz "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"; \
    tar -xf ffmpeg.tar.xz; \
    cd "ffmpeg-${FFMPEG_VERSION}"; \
    PKG_CONFIG_PATH=/usr/local/lib/pkgconfig ./configure \
      --prefix=/usr/local \
      --disable-doc --disable-debug --disable-network \
      --enable-gpl --enable-libvmaf --enable-libdav1d \
      --disable-shared --enable-static; \
    make -j"$(nproc)"; \
    make install; \
    strip /usr/local/bin/ffmpeg; \
    mkdir -p /out/bin /out/lib /out/share; \
    cp /usr/local/bin/ffmpeg /out/bin/ffmpeg-vmaf; \
    cp -a /usr/local/lib/libvmaf.so* /out/lib/; \
    cp "/src/vmaf-${VMAF_VERSION}/model/vmaf_v0.6.1.json" /out/share/; \
    ldconfig; \
    echo '--- smoke test: the filter must load a model and produce a score ---'; \
    cd /tmp; \
    /usr/local/bin/ffmpeg -v error -f lavfi \
      -i "testsrc2=size=320x240:rate=24000/1001:duration=3" -c:v mpeg4 -q:v 2 ref.mkv; \
    /usr/local/bin/ffmpeg -v error -i ref.mkv -c:v mpeg4 -q:v 24 dist.mkv; \
    /usr/local/bin/ffmpeg -v error -i dist.mkv -i ref.mkv \
      -lavfi "[0:v][1:v]libvmaf=model=path=/out/share/vmaf_v0.6.1.json:log_fmt=json:log_path=/tmp/v.json" \
      -f null -; \
    grep -q pooled_metrics /tmp/v.json; \
    ls -lh /out/bin/ffmpeg-vmaf /out/lib/libvmaf.so.3*

###############################################################################
FROM ubuntu:26.04

LABEL org.opencontainers.image.title="CodeContainer" \
      org.opencontainers.image.description="Ubuntu 26.04 kitchen-sink dev environment for T3 Code + OpenCode" \
      org.opencontainers.image.source="https://github.com/ShadyHippo/CodeContainer" \
      org.opencontainers.image.licenses="MIT"

# --- pinnable versions (override with --build-arg) ---------------------------
ARG NODE_MAJOR=24
ARG T3_VERSION=latest
ARG PLAYWRIGHT_BROWSERS="chromium firefox"

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    TZ=UTC \
    T3_VERSION=${T3_VERSION} \
    HOME=/root \
    TERM=xterm-256color \
    EDITOR=nvim \
    VISUAL=nvim \
    PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    PIPX_HOME=/root/.local/pipx \
    PIPX_BIN_DIR=/root/.local/bin \
    NODE_PATH=/usr/local/lib/node_modules:/root/.local/lib/node_modules \
    PIP_REQUIRE_VIRTUALENV=1 \
    GIT_CONFIG_GLOBAL=/root/.config/git/config \
    GOPATH=/root/go \
    MISE_DATA_DIR=/mise \
    MISE_SHIMS_DIR=/mise/shims \
    MISE_YES=1 \
    MISE_TRUSTED_CONFIG_PATHS=/root/Projects:/root \
    BUILDAH_ISOLATION=chroot \
    REGISTRY_AUTH_FILE=/root/.config/containers/auth.json \
    PATH=/root/.local/bin:/mise/shims:/root/go/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# =============================================================================
# 1. System packages  (ONE layer - cleaned in place)
# =============================================================================
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
    # --- core + build ---------------------------------------------------------
        ca-certificates curl wget gnupg gpg apt-transport-https \
        locales tzdata tini file less rsync unzip zip xz-utils bzip2 zstd p7zip-full \
        build-essential gcc g++ make cmake ninja-build meson pkg-config \
        autoconf automake libtool m4 gettext \
        clang lld lldb llvm libc++-dev libc++abi-dev \
        gdb valgrind strace ltrace patchelf \
        protobuf-compiler shellcheck shfmt \
    # --- shared libs / headers ------------------------------------------------
        libssl-dev libffi-dev zlib1g-dev libbz2-dev libreadline-dev \
        libsqlite3-dev libncurses-dev liblzma-dev uuid-dev libicu-dev \
    # --- vcs + cli ------------------------------------------------------------
        git git-lfs git-delta gh direnv just \
        jq yq ripgrep fd-find fzf bat tree htop btop ncdu fdupes qrencode \
        tmux screen vim neovim nano zsh starship \
        httpie netcat-openbsd socat dnsutils iputils-ping net-tools \
        iproute2 lsof procps psmisc pv \
    # --- code metrics -----------------------------------------------------------
        cloc hyperfine lazygit tokei \
    # --- language runtimes (apt-provided) -------------------------------------
        python3 python3-pip python3-venv python3-dev pipx \
        ruby-full \
        php-cli php-mbstring php-xml php-curl php-zip composer \
        lua5.4 luarocks perl \
        erlang elixir \
    # --- databases (agents spin these up as processes, no sidecars) -----------
        postgresql postgresql-client mariadb-server mariadb-client \
        redis-server redis-tools sqlite3 \
    # --- media + docs ---------------------------------------------------------
        imagemagick ffmpeg graphviz pandoc qpdf poppler-utils ghostscript \
        texlive-latex-base texlive-latex-recommended texlive-fonts-recommended \
    # --- GPU access: video transcode AND compute. /dev/dri is passed in at
    #     runtime. VA-API covers encode/decode; the Vulkan ICD is what GPU
    #     inference (llama.cpp, Blender) actually needs, and without it the
    #     failure mode is a confusing "no GPU backend" rather than a driver
    #     error. vulkan-tools supplies vulkaninfo for diagnosis.
        vainfo libva-drm2 intel-media-va-driver-non-free i965-va-driver \
        mesa-libgallium mesa-vulkan-drivers vulkan-tools \
        mediainfo mkvtoolnix \
    # --- daemonless image building. No docker socket, ever. Requires the
    #     container to run with security_opt: seccomp=unconfined. -------------
    #     netavark/aardvark-dns are Recommends we would otherwise skip, and
    #     buildah needs them to set up the build container's network.
        buildah netavark aardvark-dns \
    # --- headless browser deps (Playwright) -----------------------------------
        libnss3 libnspr4 libatk1.0-0 libatk-bridge2.0-0 libcups2 libdrm2 \
        libxkbcommon0 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libgbm1 \
        libpango-1.0-0 libcairo2 libasound2t64 libatspi2.0-0 \
        libx11-xcb1 libxcb-dri3-0 libxtst6 libxss1 libgtk-3-0 \
        fonts-dejavu-core fonts-liberation fonts-noto-color-emoji fonts-noto-cjk \
    # --- throwaway virtual desktop: Xvfb + openbox + x11vnc -> noVNC -----------
    #     System-level plumbing only. GUI apps (Blender, CAD, slicers) are NOT
    #     baked in - they install and update in ~/.local via install-3d.
        xvfb openbox x11vnc websockify novnc xdotool xclip x11-utils \
        mesa-utils libgl1-mesa-dri \
    # --- desktop polish: X utilities, terminal and fonts ------------------------
    #     x11-xserver-utils adds xmodmap/xrdb (x11-utils already supplies
    #     xdpyinfo); xauth provides per-screen Xauth cookies; xterm consumes the
    #     Xresources copied below; fonts-ibm-plex backs the GTK/openbox fonts.
        fonts-ibm-plex x11-xserver-utils xauth xterm \
    # --- inbound SSH, for VS Code Remote-SSH and T3's SSH environments --------
    #     Key-only and opt-in; the entrypoint starts sshd only when a public key
    #     is supplied. Brings openssh-client along as a dependency. Outbound SSH
    #     is still blocked at the host firewall - this is not a way out.
        openssh-server; \
    # --- locale ---------------------------------------------------------------
    sed -i 's/^# *\(en_US.UTF-8\)/\1/' /etc/locale.gen; \
    locale-gen; \
    update-locale LANG=en_US.UTF-8; \
    # --- normalise a few binary names ----------------------------------------
    ln -sf /usr/bin/fdfind /usr/local/bin/fd; \
    ln -sf /usr/bin/batcat /usr/local/bin/bat; \
    # --- apt non-interactive defaults (agents run apt-get unattended) ---------
    printf 'APT::Get::Assume-Yes "true";\nDpkg::Options { "--force-confdef"; "--force-confold"; };\n' > /etc/apt/apt.conf.d/99-codecontainer; \
    # --- dropbear stays unavailable; openssh is allowed (installed above) ------
    printf 'Package: dropbear dropbear-bin\nPin: release *\nPin-Priority: -1\n' > /etc/apt/preferences.d/99-no-ssh; \
    # --- cleanup ---------------------------------------------------------------
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /var/cache/apt/*

# =============================================================================
# 1b. Intel GPU compute: Level Zero + oneAPI
# =============================================================================
# Vulkan (above, from Ubuntu) is what GPU inference uses by default. This layer
# adds Intel's own compute stack, which is what SYCL engines need.
# Provenance matters here: the Level Zero loader/driver, the OpenCL ICD and the
# ocloc AOT compiler come from Ubuntu universe (26.05, Battlemage-capable) --
# the Intel repo below carries only the intel-oneapi-* compiler/MKL stack.
#   * libze1 / libze-intel-gpu1 - the Level Zero loader and Intel GPU driver
#   * intel-opencl-icd          - OpenCL, for tools that predate Level Zero
#   * intel-ocloc               - AOT compiler; required to build SYCL kernels
#                                 ahead of time for Battlemage (bmg-g21/g31)
#   * runtime-*                 - what a PREBUILT SYCL binary needs to run
#   * compiler-dpcpp-cpp + mkl-devel - what a SYCL engine needs to be BUILT
#                                 (Strata's Intel engine for the B580 is a
#                                 source build; no Docker here, so build natively)
# About 6 GB. Sources oneAPI with: . /opt/intel/oneapi/setvars.sh
RUN set -eux; \
    wget -qO- https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
        | gpg --dearmor -o /usr/share/keyrings/oneapi-archive-keyring.gpg; \
    echo "deb [signed-by=/usr/share/keyrings/oneapi-archive-keyring.gpg] https://apt.repos.intel.com/oneapi all main" \
        > /etc/apt/sources.list.d/oneAPI.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        libze1 libze-intel-gpu1 intel-opencl-icd intel-ocloc \
        intel-oneapi-runtime-dpcpp-cpp intel-oneapi-runtime-dnnl intel-oneapi-runtime-mkl \
        intel-oneapi-compiler-dpcpp-cpp intel-oneapi-mkl-devel; \
    # --- smoke: the loader must resolve and the compiler must exist ------------
    ldconfig -p | grep -q libze_loader; \
    ls /opt/intel/oneapi/compiler/*/bin/icpx >/dev/null; \
    command -v ocloc; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /var/cache/apt/*

# =============================================================================
# 2. Node.js + global JS tooling / LSPs
# =============================================================================
ARG NODE_MAJOR
ARG T3_VERSION
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in \
      amd64) NARCH=x64 ;; \
      arm64) NARCH=arm64 ;; \
      *) echo "unsupported arch: $ARCH" >&2; exit 1 ;; \
    esac; \
    DIST="https://nodejs.org/dist/latest-v${NODE_MAJOR}.x"; \
    curl -fsSLo /tmp/nodelist "$DIST/"; \
    FILE="$(grep -oE "node-v[0-9]+\.[0-9]+\.[0-9]+-linux-${NARCH}\.tar\.xz" /tmp/nodelist | sed -n '1p')"; \
    rm -f /tmp/nodelist; \
    curl -fsSLo /tmp/node.tar.xz "$DIST/$FILE"; \
    tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
        --exclude=CHANGELOG.md --exclude=LICENSE --exclude=README.md; \
    rm -f /tmp/node.tar.xz; \
    node --version; npm --version; \
    npm install -g --no-fund --no-audit \
        "t3@${T3_VERSION}" \
        pnpm@latest yarn@latest \
        typescript@latest tsx@latest \
        eslint@latest prettier@latest \
        typescript-language-server@latest \
        pyright@latest \
        bash-language-server@latest \
        yaml-language-server@latest \
        vscode-langservers-extracted@latest \
        dockerfile-language-server-nodejs@latest \
        @tailwindcss/language-server@latest \
        playwright@latest; \
    npm cache clean --force; \
    rm -rf /root/.npm /tmp/*

# =============================================================================
# 3. Go LSP / debug tools  (compiled in the gotools stage above)
#    Go itself comes from mise, per project.
# =============================================================================
COPY --from=gotools /out/gopls /out/goimports /out/dlv /usr/local/bin/
COPY --from=vmaf /out/bin/ffmpeg-vmaf /usr/local/bin/ffmpeg-vmaf
COPY --from=vmaf /out/lib/ /usr/local/lib/
COPY --from=vmaf /out/share/vmaf_v0.6.1.json /usr/local/share/vmaf/vmaf_v0.6.1.json

# =============================================================================
# 4. Rust -> mise. Only rust-analyzer is kept here, so Rust LSP support does not
#    depend on a project having a mise config.
# =============================================================================
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in \
      amd64) RA=x86_64-unknown-linux-gnu ;; \
      arm64) RA=aarch64-unknown-linux-gnu ;; \
      *) echo "unsupported arch: $ARCH" >&2; exit 1 ;; \
    esac; \
    curl -fsSLo /tmp/ra.gz \
      "https://github.com/rust-lang/rust-analyzer/releases/latest/download/rust-analyzer-${RA}.gz"; \
    gunzip -c /tmp/ra.gz > /usr/local/bin/rust-analyzer; \
    chmod 0755 /usr/local/bin/rust-analyzer; \
    rm -f /tmp/ra.gz; \
    rust-analyzer --version

# =============================================================================
# 5. mise  (owns rust / go / dotnet per project; MISE_DATA_DIR is a bind mount)
# =============================================================================
RUN set -eux; \
    curl -fsSL https://mise.run | sh; \
    install -m 0755 "${HOME}/.local/bin/mise" /usr/local/bin/mise; \
    rm -rf "${HOME}/.local/bin/mise" "${HOME}/.local/share/mise" "${HOME}/.config/mise"; \
    mise --version

# System-wide defaults: what `mise install` populates on first boot. The data dir
# is a bind mount, so this is a TEMPLATE, not the installed toolchain.
COPY config/storage.conf /etc/containers/storage.conf
COPY config/mise.toml /etc/mise/config.toml

# =============================================================================
# 6. Python extras (uv) + Bun + Deno
# =============================================================================
RUN set -eux; \
    curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh; \
    uv --version; \
    rm -rf /root/.cache/uv

RUN set -eux; \
    export BUN_INSTALL=/usr/local; \
    curl -fsSL https://bun.sh/install | bash; \
    bun --version; \
    rm -rf /root/.bun/install/cache

RUN set -eux; \
    export DENO_INSTALL=/usr/local; \
    curl -fsSL https://deno.land/install.sh | sh -s -- -y; \
    deno --version

# =============================================================================
# 7. Playwright browsers (chromium + firefox) into the image
# =============================================================================
ARG PLAYWRIGHT_BROWSERS
RUN set -eux; \
    mkdir -p "${PLAYWRIGHT_BROWSERS_PATH}"; \
    playwright install ${PLAYWRIGHT_BROWSERS}; \
    chmod -R a+rX "${PLAYWRIGHT_BROWSERS_PATH}"; \
    rm -rf /tmp/*

# =============================================================================
# 8. Typst (prebuilt, for markdown -> pdf without a 4GB TeX install)
# =============================================================================
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in \
      amd64) TARCH=x86_64-unknown-linux-musl ;; \
      arm64) TARCH=aarch64-unknown-linux-musl ;; \
      *) exit 1 ;; \
    esac; \
    curl -fsSLo /tmp/typst.tar.xz \
        "https://github.com/typst/typst/releases/latest/download/typst-${TARCH}.tar.xz"; \
    tar -xJf /tmp/typst.tar.xz -C /tmp; \
    install -m 0755 /tmp/typst-${TARCH}/typst /usr/local/bin/typst; \
    rm -rf /tmp/typst*; \
    typst --version

# =============================================================================
# 9. OpenCode is deliberately NOT installed here.
#
# T3 Code drives provider CLIs and can only one-click update installs it
# recognises. A mise-managed copy looks "manual" to it - it reports the update
# but cannot perform it - so OpenCode is installed the way T3 expects a provider
# CLI to be: npm-global into ~/.local (a bind mount, and first on PATH above).
#
# The entrypoint fills that install on first boot; after that "Update now" in
# Settings > Providers is the update path, and it survives rebuilds.
#
# Channel is OPENCODE_CHANNEL (default: latest).
# =============================================================================

# =============================================================================
# 10. Shell / git defaults + helper scripts
# =============================================================================
COPY config/gitconfig /etc/gitconfig
COPY config/bashrc /etc/bash.bashrc.d-codecontainer
COPY config/zshrc /etc/zsh/zshrc.d-codecontainer
COPY config/AGENTS.md /etc/codecontainer/AGENTS.md
COPY config/skills /etc/codecontainer/skills
# Desktop polish: system-wide GTK/X11/openbox defaults and the IBM Plex fonts
# installed from fonts-ibm-plex above.
COPY config/desktop/gtk-3.0/settings.ini /etc/gtk-3.0/settings.ini
COPY config/desktop/gtk-4.0/settings.ini /etc/gtk-4.0/settings.ini
COPY config/desktop/Xresources /etc/X11/Xresources/90-codecontainer
COPY config/desktop/openbox-theme/ /usr/share/themes/codecontainer/openbox-3/
COPY config/desktop/openbox-rc.xml /etc/xdg/openbox/rc.xml
COPY config/screen-viewer/ /usr/local/share/codecontainer/screen-viewer/
COPY bin/preview /usr/local/bin/preview
COPY bin/agent-notes /usr/local/bin/agent-notes
COPY bin/tooling /usr/local/bin/tooling
COPY bin/pair /usr/local/bin/pair
COPY bin/chromium /usr/local/bin/chromium
COPY bin/ship /usr/local/bin/ship
COPY bin/council /usr/local/bin/council
COPY bin/pr-wait /usr/local/bin/pr-wait
COPY bin/discforge /usr/local/bin/discforge
COPY bin/desktop /usr/local/bin/desktop
COPY bin/install-3d /usr/local/bin/install-3d
COPY bin/screens /usr/local/bin/screens
COPY bin/desktop-mcp /usr/local/bin/desktop-mcp
COPY bin/screens-view /usr/local/bin/screens-view
COPY bin/doctor /usr/local/bin/doctor
COPY bin/agent-shell.sh /etc/codecontainer/agent-shell.sh

RUN set -eux; \
    chmod 0755 /usr/local/bin/preview /usr/local/bin/agent-notes /usr/local/bin/tooling /usr/local/bin/pair /usr/local/bin/chromium /usr/local/bin/ship /usr/local/bin/council /usr/local/bin/pr-wait /usr/local/bin/discforge /usr/local/bin/desktop /usr/local/bin/install-3d /usr/local/bin/ffmpeg-vmaf \
      /usr/local/bin/screens /usr/local/bin/desktop-mcp /usr/local/bin/screens-view /usr/local/bin/doctor; \
    chmod 0644 /etc/codecontainer/agent-shell.sh; \
    desktop --help >/dev/null && \
    install-3d --help >/dev/null && \
    screens --help >/dev/null && \
    desktop-mcp --help >/dev/null && \
    screens-view --help >/dev/null && \
    doctor --help >/dev/null && \
    bash -n /etc/codecontainer/agent-shell.sh && \
    python3 -c "import ast,sys; [ast.parse(open(p).read(), p) for p in sys.argv[1:]]" \
      /usr/local/bin/pr-wait /usr/local/bin/discforge \
      /usr/local/bin/screens /usr/local/bin/desktop-mcp \
      /usr/local/bin/screens-view /usr/local/bin/doctor; \
    ldconfig; \
    ffmpeg-vmaf -hide_banner -filters > /tmp/vmaf-filters.txt; \
    grep -q libvmaf /tmp/vmaf-filters.txt; \
    rm -f /tmp/vmaf-filters.txt; \
    echo '--- final layout: rpath, soname and model path as discforge probes them ---'; \
    ffmpeg-vmaf -v error -f lavfi -i "testsrc2=size=160x120:rate=5:duration=1" \
      -c:v mpeg4 -q:v 2 /tmp/fv-ref.mkv; \
    ffmpeg-vmaf -v error -i /tmp/fv-ref.mkv -c:v mpeg4 -q:v 22 /tmp/fv-dist.mkv; \
    ffmpeg-vmaf -v error -i /tmp/fv-dist.mkv -i /tmp/fv-ref.mkv \
      -lavfi "[0:v][1:v]libvmaf=model=path=/usr/local/share/vmaf/vmaf_v0.6.1.json:log_fmt=json:log_path=/tmp/fv.json" \
      -f null -; \
    grep -q pooled_metrics /tmp/fv.json; \
    rm -f /tmp/fv-ref.mkv /tmp/fv-dist.mkv /tmp/fv.json; \
    printf '\n[ -f /etc/bash.bashrc.d-codecontainer ] && . /etc/bash.bashrc.d-codecontainer\n' >> /etc/bash.bashrc; \
    printf '\n[ -f /etc/zsh/zshrc.d-codecontainer ] && . /etc/zsh/zshrc.d-codecontainer\n' >> /etc/zsh/zshrc; \
    mkdir -p /root/Projects; \
    git --version

# =============================================================================
# 10b. Unprivileged browser user
#
# The container runs as root, and root cannot use Chromium's sandbox at all:
# Chromium refuses to start sandboxed as root, which is why the usual wrapper
# passes --no-sandbox and every renderer bug becomes root. A dedicated uid gets
# the namespace sandbox back and keeps a compromise away from GH_TOKEN,
# ~/Projects and ~/.t3code.
# =============================================================================
ARG BROWSER_UID=1001
RUN set -eux; \
    getent group browser >/dev/null || groupadd --system browser; \
    getent passwd browser >/dev/null || useradd --system --uid "${BROWSER_UID}" \
      --gid browser --home-dir /home/browser --create-home \
      --shell /usr/sbin/nologin browser; \
    install -d -m 0700 -o browser -g browser \
      /home/browser/.cache /home/browser/.config; \
    id browser; \
    setpriv --version

# Entrypoint gets its own late COPY + small smoke RUN so editing it does not
# invalidate the helper-script smoke layer above. The embedded-Python check
# finds every python3 -c (single/double quoted) and python3 <<TAG heredoc block
# and AST-parses each one; zero blocks is a warning, not a failure, while a
# malformed block fails. It does not assume a fixed block count.
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN set -eux; \
    chmod 0755 /usr/local/bin/entrypoint.sh; \
    bash -n /usr/local/bin/entrypoint.sh; \
    python3 -c 'import ast, pathlib, re, sys; q=chr(39); q2=chr(34); path=sys.argv[1]; s=pathlib.Path(path).read_text(); inline=r"python3\s+-c\s+(?:" + q + r"([^" + q + r"]*)" + q + r"|" + q2 + r"((?:\\.|[^" + q2 + r"\\])*)" + q2 + r")"; heredoc=r"python3[^\n]*<<-?\s*(?:" + q + r"|" + q2 + r")?([A-Za-z_][A-Za-z0-9_]*)(?:" + q + r"|" + q2 + r")?[^\n]*\n(.*?)\n\1(?=\s|$)"; unesc=chr(92)+chr(92)+"([" + chr(92)+chr(92)+q2+chr(36)+chr(96)+chr(92)+"n])"; blocks=[]; [blocks.append(m.group(1) if m.group(1) is not None else re.sub(unesc, chr(92)+"1", m.group(2))) for m in re.finditer(inline, s, re.S)]; [blocks.append(m.group(2)) for m in re.finditer(heredoc, s, re.S)]; [ast.parse(b, path) for b in blocks]; print("entrypoint embedded python:", len(blocks), ("block(s) OK" if blocks else "warning: none found (skipped)"))' /usr/local/bin/entrypoint.sh

# =============================================================================
# 11. Language servers, in their own layers
#
# Deliberately LAST: adding one of these does not invalidate the big apt layer
# or anything after it, so a rebuild only fetches these few MB.
# =============================================================================

# clangd is the one LSP the VS Code extension does not bundle - it looks for the
# binary on PATH. Matches the clang 21 already installed above.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends clangd; \
    clangd --version; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /var/cache/apt/*

# Lua has no apt package. Official release tarball; the archive has no
# top-level directory, so it unpacks straight into /opt.
ARG LUA_LS_VERSION=3.19.2
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in \
      amd64) LLS=x64 ;; \
      arm64) LLS=arm64 ;; \
      *) echo "unsupported arch: $ARCH" >&2; exit 1 ;; \
    esac; \
    mkdir -p /opt/lua-language-server; \
    curl -fsSL "https://github.com/LuaLS/lua-language-server/releases/download/${LUA_LS_VERSION}/lua-language-server-${LUA_LS_VERSION}-linux-${LLS}.tar.gz" \
      | tar -xz -C /opt/lua-language-server; \
    ln -sf /opt/lua-language-server/bin/lua-language-server /usr/local/bin/lua-language-server; \
    lua-language-server --version

# Runtime-only: agent-installed npm globals land in the persisted ~/.local
# instead of the container's writable layer (image-owned tools stay in /usr/local).
ENV NPM_CONFIG_PREFIX=/root/.local

# --- release identity --------------------------------------------------------
# `bin/ship` passes the commit it built from, and the entrypoint compares it
# with the marker a deploy leaves behind. Without this a release that never
# landed looks exactly like one that did. Deliberately last: changing it
# invalidates one tiny layer and nothing above.
ARG GIT_SHA=unknown
RUN install -d /etc/codecontainer \
 && printf '%s\n' "${GIT_SHA}" > /etc/codecontainer/commit

# Interactive shell hook, sourced via BASH_ENV. Deliberately after every build
# RUN layer so the hook runs for agents' bash shells but never during the image
# build itself.
ENV BASH_ENV=/etc/codecontainer/agent-shell.sh

WORKDIR /root/Projects
# Docker 29 rejects port ranges in the image's ExposedPorts (EXPOSE), even
# though docker run / compose still support publishing them. The preview range
# is published by compose.yaml, so only the fixed service ports belong here.
EXPOSE 3773 4096
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD []
