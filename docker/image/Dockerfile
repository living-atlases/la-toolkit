# The frontend and the MCP server are built from this checkout and the backend
# is cloned at BACKEND_REF, so build the image from the commit or tag it is for.
# Jenkinsfile builds it; the *-test targets run the suites in the same toolchains.

# The MCP server (packages/la_toolkit_mcp): an AOT binary with no runtime
# dependencies.
FROM dart:3.11.5 AS mcp
WORKDIR /src
COPY packages/la_toolkit_core packages/la_toolkit_core
COPY packages/la_toolkit_mcp packages/la_toolkit_mcp
WORKDIR /src/packages/la_toolkit_mcp
RUN dart pub get --enforce-lockfile && \
        dart compile exe bin/la_toolkit_mcp.dart -o /la_toolkit_mcp

FROM mcp AS mcp-test
# The core suite reads the sample projects from the app's assets.
COPY assets/la-toolkit-templates.json /src/assets/la-toolkit-templates.json
WORKDIR /src/packages/la_toolkit_core
RUN dart pub get --enforce-lockfile && dart analyze && dart test
WORKDIR /src/packages/la_toolkit_mcp
RUN dart analyze && dart test

# assh, built from the source of its v2.17.4 release with a current Go and newer
# golang.org/x/crypto and x/text: the release binary was built with a Go whose
# standard library, and with versions of those modules, have known
# vulnerabilities. The tag is checked against its commit, the Go image by digest.
FROM golang:1.27.3-bookworm@sha256:dc0963f32053e4bc451d24d87e3892d42d01021b61f093e98eb95c0352bb84b0 AS assh
RUN git clone --depth 1 --branch v2.17.4 https://github.com/moul/assh.git /src && \
        test "$(git -C /src rev-parse HEAD)" = 119d09543ebc2384540da09c4a50027fc1439be1
WORKDIR /src
RUN go get golang.org/x/crypto@v0.55.0 golang.org/x/text@v0.41.0 && go mod tidy && \
        CGO_ENABLED=0 go build -trimpath -ldflags "-s -w \
          -X 'moul.io/assh/v2/pkg/version.Version=v2.17.4' \
          -X 'moul.io/assh/v2/pkg/version.VcsRef=119d095'" -o /assh .

# docker-buildx, for the fast deploy, built from the source of its v0.39.1 release
# with a current Go and github.com/moby/go-archive v0.3.0: the release binary
# (and Docker's docker-buildx-plugin package) carries go-archive v0.2.0, with
# known vulnerabilities, and the fix is only on buildx's master. Drop this stage
# for the package once a buildx release has go-archive >= v0.3.0.
FROM golang:1.27.3-bookworm@sha256:dc0963f32053e4bc451d24d87e3892d42d01021b61f093e98eb95c0352bb84b0 AS buildx
RUN git clone --depth 1 --branch v0.39.1 https://github.com/docker/buildx.git /src && \
        test "$(git -C /src rev-parse HEAD)" = 334b63fe2bb0f0e89a8fd067704a0d113f57ec25
WORKDIR /src
RUN go get github.com/moby/go-archive@v0.3.0 && go mod tidy && go mod vendor && \
        CGO_ENABLED=0 go build -mod=vendor -trimpath -ldflags "-s -w \
          -X github.com/docker/buildx/version.Version=v0.39.1 \
          -X github.com/docker/buildx/version.Revision=334b63fe2bb0f0e89a8fd067704a0d113f57ec25 \
          -X github.com/docker/buildx/version.Package=github.com/docker/buildx" \
          -o /docker-buildx ./cmd/buildx && \
        go version -m /docker-buildx | grep -q 'github.com/moby/go-archive[[:space:]]*v0.3.0'

# The Flutter web frontend, served by the backend from its assets/ directory.
FROM ghcr.io/cirruslabs/flutter:3.41.9 AS web
WORKDIR /src
COPY packages/la_toolkit_core packages/la_toolkit_core
COPY pubspec.yaml pubspec.lock analysis_options.yaml ./
RUN flutter pub get --enforce-lockfile
COPY lib lib
COPY web web
COPY assets assets
COPY fonts fonts
COPY env.development.txt env.production.txt env.production-demo.txt ./
RUN flutter build web --no-tree-shake-icons --release --source-maps

FROM web AS web-test
COPY test test
# demo_mode_test checks that the demo target below swaps in the demo env.
COPY docker/image/Dockerfile docker/image/Dockerfile
RUN flutter analyze && flutter test

# The backend-less demo (toolkit-demo.l-a.site): the same web build with the
# bundled env swapped for the demo one. main.dart loads env.production.txt in
# release builds; the assets/ copy is swapped too so both bundled envs agree.
# Export it with --output type=local (docker/ci/publish-demo.sh publishes it).
FROM web AS demo-build
RUN cp assets/env.production-demo.txt build/web/assets/env.production.txt && \
        cp assets/env.production-demo.txt build/web/assets/assets/env.production.txt && \
        grep -q '^DEMO=true' build/web/assets/env.production.txt && \
        grep -q '^DEMO=true' build/web/assets/assets/env.production.txt

FROM scratch AS demo
COPY --from=demo-build /src/build/web/ /

# The base is the Ubuntu LTS whose Python the Ansible of ala-install supports:
# ansible-core 2.17 supports Python 3.10 to 3.12, and 24.04 has 3.12 (26.04
# has 3.14). The directory is named after what it builds, not after the base.
FROM ubuntu:24.04

# Install some dependencies via APT. ca-certificates is listed so that a rebuild
# after a CA distrust (eMudhra, 2026-10-17) always gets the fixed package, and
# libbrotli1 for Broccoli2Shell (2026-10-28); the checks at the end of this stage
# fail the build otherwise.
RUN DEBIAN_FRONTEND=noninteractive apt-get update && \
        DEBIAN_FRONTEND=noninteractive apt-get -y upgrade && \
        DEBIAN_FRONTEND=noninteractive apt-get install -y \
        ca-certificates libbrotli1 software-properties-common python3-docopt sudo curl byobu jq rsync \
        python3-dev git python3-pip python3-minimal \
        monitoring-plugins iputils-ping zip unzip \
        gnupg2 sshpass openssh-client vim netcat-openbsd expect less \
        bash-completion cron-apt python-is-python3 && \
        rm -rf /var/lib/apt/lists/* && \
        apt-get clean

# Docker CLI + buildx for the fast deploy (la-docker-compose scripts/bundle/render.sh renders
# each docker-compose host in a throwaway container). It talks to the host's daemon through
# /var/run/docker.sock, mounted in docker-compose.yml. No daemon in here. buildx comes from
# its build stage above, not from the docker-buildx-plugin package.
RUN install -m 0755 -d /etc/apt/keyrings && \
        curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc && \
        gpg --show-keys --with-colons /etc/apt/keyrings/docker.asc | \
          grep -q '^fpr:::::::::9DC858229FC7DD38854AE2D88D81803C0EBFCD88:' && \
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
          > /etc/apt/sources.list.d/docker.list && \
        DEBIAN_FRONTEND=noninteractive apt-get update && \
        DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y docker-ce-cli && \
        rm -rf /var/lib/apt/lists/* && \
        apt-get clean

COPY --from=buildx /docker-buildx /usr/libexec/docker/cli-plugins/docker-buildx

# Install ansible via PIP, at the version ala-install supports (its README). The
# image is the environment, so pip installs next to Ubuntu's Python packages
# (PEP 668 refuses that unless told so); pip itself stays Ubuntu's.
ENV PIP_BREAK_SYSTEM_PACKAGES=1
RUN python3 -m pip install cffi setuptools
RUN python3 -m pip install ansible==10.3.0 ansible-core==2.17.3

# Install node via APT: the NodeSource repository, written here and not by their
# setup script piped into a root shell, with the key checked by fingerprint.
RUN curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key -o /etc/apt/keyrings/nodesource.asc && \
        gpg --show-keys --with-colons /etc/apt/keyrings/nodesource.asc | \
          grep -q '^fpr:::::::::6F71F525282841EEDAF851B42F59B5F99B1BE0B4:' && \
        echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/nodesource.asc] https://deb.nodesource.com/node_22.x nodistro main" \
          > /etc/apt/sources.list.d/nodesource.list && \
        printf 'Package: nodejs\nPin: origin deb.nodesource.com\nPin-Priority: 600\n' > /etc/apt/preferences.d/nodejs && \
        DEBIAN_FRONTEND=noninteractive apt-get update && \
        DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y nodejs && \
        rm -rf /var/lib/apt/lists/* && \
        apt-get clean

# The 'ubuntu' user runs everything. The base image brings it since 24.04, with
# the uid the volumes of the earlier images have (1000).
RUN id ubuntu >/dev/null 2>&1 || useradd -ms /bin/bash ubuntu
RUN test "$(id -u ubuntu)" = 1000
# sudo, limited: ubuntu may run only these two commands as root, as written
# here. Ansible runs as ubuntu on this machine (the backend writes
# host_vars/localhost.yml with ansible_become: false next to the inventories)
# and as root on the servers it deploys, through ssh. ubuntu leaves the sudo
# group, where the base image puts it: the terminals of the toolkit have no root.
COPY docker/image/la-toolkit-own-volumes.sh /usr/local/sbin/la-toolkit-own-volumes
RUN chmod 0755 /usr/local/sbin/la-toolkit-own-volumes && \
        gpasswd -d ubuntu sudo && \
        printf '%s\n' \
          'Defaults:ubuntu !requiretty' \
          'ubuntu ALL=(root) NOPASSWD: /usr/local/sbin/la-toolkit-own-volumes, /usr/bin/apt update' \
          > /etc/sudoers.d/la-toolkit && \
        chmod 0440 /etc/sudoers.d/la-toolkit && visudo -c && \
        ! id -nG ubuntu | grep -qw sudo

# NPM global configuration for ubuntu
# https://github.com/sindresorhus/guides/blob/master/npm-global-without-sudo.md
RUN echo 'NPM_PACKAGES="/home/ubuntu/.npm-packages"' >> /home/ubuntu/.bashrc
RUN echo 'NPM_PACKAGES="/home/ubuntu/.npm-packages"' >> /home/ubuntu/.profile
RUN echo 'export PATH="$PATH:$NPM_PACKAGES/bin"' >> /home/ubuntu/.bashrc
RUN echo 'export PATH="$PATH:$NPM_PACKAGES/bin"' >> /home/ubuntu/.profile
# manpath is not installed
# RUN echo 'export MANPATH="${MANPATH-$(manpath)}:$NPM_PACKAGES/share/man"' >> /home/ubuntu/.bashrc

# Assh and .ssh directories for ubuntu user
RUN mkdir -p /home/ubuntu/.ssh/assh.d && \
        chmod 0700 /home/ubuntu/.ssh && \
        chmod 0700 /home/ubuntu/.ssh/assh.d && \
        chown ubuntu:ubuntu -R /home/ubuntu/.ssh

# assh, from its build stage above.
COPY --from=assh /assh /usr/local/bin/assh
RUN echo 'alias ssh="assh wrapper ssh --"' >> /home/ubuntu/.profile
RUN echo 'alias ssh="assh wrapper ssh --"' >> /home/ubuntu/.bashrc

# ttyd. The 1.6.3 release publishes no checksums: this is the sha256 of the binary
# every image has shipped, so a changed download fails the build.
RUN curl -fsSL -o /usr/local/bin/ttyd https://github.com/tsl0922/ttyd/releases/download/1.6.3/ttyd.x86_64 && \
        echo "d69320cc45f51d144242935abe3443ad7d2fd1356a6732879ab175a406eafa85  /usr/local/bin/ttyd" | sha256sum -c -
RUN chmod +x /usr/local/bin/ttyd

# byobu
RUN echo '_byobu_sourced=1 . /usr/bin/byobu-launch 2>/dev/null || true' >> /home/ubuntu/.bashrc
RUN mkdir /home/ubuntu/.byobu
RUN echo 'set -g prefix F12\nunbind-key -n C-a\n' > /home/ubuntu/.byobu/keybindings.tmux
RUN chown ubuntu:ubuntu -R /home/ubuntu/.byobu

# ansible-list-tags (not used by the api right now)
COPY docker/ansible-list-tags /usr/local/bin/ansible-list-tags
RUN chmod +x /usr/local/bin/ansible-list-tags

# Ansible working directory
RUN mkdir /home/ubuntu/ansible
COPY docker/ansible.cfg /home/ubuntu/.ansible.cfg
RUN mkdir /home/ubuntu/ansible/la-inventories && \
        mkdir /home/ubuntu/ansible/ala-install && \
        mkdir /home/ubuntu/ansible-callbacks && \
        mkdir /home/ubuntu/ansible/logs
COPY docker/json-ansible-callback.py /home/ubuntu/ansible-callbacks/json-ansible-callback.py
COPY docker/logs-colorized-ansible-callback.py /home/ubuntu/ansible-callbacks/logs-colorized-ansible-callback.py
RUN chown ubuntu:ubuntu /home/ubuntu/.ansible.cfg
RUN chown -R ubuntu:ubuntu /home/ubuntu/ansible/
RUN chown -R ubuntu:ubuntu /home/ubuntu/ansible-callbacks
RUN chown -R ubuntu:ubuntu /home/ubuntu/ansible/logs
WORKDIR /home/ubuntu/ansible

# base-branding
RUN mkdir -p /home/ubuntu/base-branding
RUN chown -R ubuntu:ubuntu /home/ubuntu/base-branding
RUN echo "2026121101 (change this date to rebuild & repeat this and the following steps)"
RUN su - ubuntu -c 'git clone --depth 1 https://github.com/living-atlases/base-branding.git /home/ubuntu/base-branding'
RUN su - ubuntu -c 'cd /home/ubuntu/base-branding && git submodule update --init --recursive'

# yeoman, for every user and outside /home/ubuntu/.npm-packages:
# docker-compose.yml keeps that directory in a volume, so what is installed there
# stays at the release of the first image an installation ran. The image owns its
# tools; the volume keeps the generator-living-atlas releases the projects select.
# /usr/bin comes before that directory on the PATH, so the copies an older image
# left in the volume are not the ones that run; they stay there because an older
# image, if an installation goes back to it, has no other yo.
# yo is a package of its own (docker/image/yo), with a lockfile: its overrides
# move dependencies with known vulnerabilities, which a global install cannot.
COPY docker/image/yo /opt/yo
RUN cd /opt/yo && npm ci --omit=dev && npm cache clean --force && \
        ln -s /opt/yo/node_modules/.bin/yo /usr/bin/yo

# The generator, in the prefix of the ubuntu user (the volume above).
RUN su - ubuntu -c 'mkdir -p "/home/ubuntu/.npm-packages/lib"'
RUN su - ubuntu -c 'npm config set prefix "/home/ubuntu/.npm-packages"'
# Pinned: Docker caches an unpinned install and the image keeps whatever release
# was the newest when that layer was built (1.9.17 was still there in December
# 2026, four releases later). The backend installs the release each project
# selects; this is the one a new image starts with, and docker/ci/smoke.sh
# checks the image has it. Bump it with each generator release.
RUN su - ubuntu -c 'npm install -g generator-living-atlas@1.10.0'

# base-branding deps
RUN su - ubuntu -c 'cd /home/ubuntu/base-branding && npm install'

# ala-install
RUN su - ubuntu -c 'git clone --branch v2.4.1 https://github.com/AtlasOfLivingAustralia/ala-install.git /home/ubuntu/ansible/ala-install'

# la-docker-compose (checked out/updated at deploy time by docker-compose-select)
RUN su - ubuntu -c 'git clone --recurse-submodules https://github.com/living-atlases/la-docker-compose.git /home/ubuntu/ansible/la-docker-compose'

# apt.gbif.es, where the backend reads the la-pipelines releases (apt-cache
# madison). Its key signs that repository only: apt-key made it trusted for
# every repository, Ubuntu's included.
COPY docker/image/apt-gbif-es.asc /etc/apt/keyrings/apt-gbif-es.asc
RUN gpg --show-keys --with-colons /etc/apt/keyrings/apt-gbif-es.asc | \
          grep -q '^fpr:::::::::A04AE8DD5C8EEB896B0E004AF697D8D2ADB9E24A:' && \
        echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/apt-gbif-es.asc] https://apt.gbif.es/ bionic main" > /etc/apt/sources.list.d/ala.list

# la-pipelines dependencies (commented right now as we only need to check the la-pipelines available)
# yq
# RUN apt-key adv --keyserver keyserver.ubuntu.com --recv-keys CC86BB64 && \
#         add-apt-repository ppa:rmescandon/yq && \
#         apt-get -y update && \
#         apt-get install --no-install-recommends -y -q yq && \
#         rm -rf /var/lib/apt/lists/* && \
#         apt-get clean

# docopts
# RUN curl -o /usr/local/bin/docopts -LJO https://github.com/docopt/docopts/releases/download/v0.6.3-rc2/docopts_linux_amd64
# RUN chmod +x /usr/local/bin/docopts
# RUN mkdir -p /data/pipelines-data
# RUN mkdir -p /data/pipelines-shp
# RUN mkdir -p /data/dwca-imports
# # 2021090901
# RUN apt-get -y update && \
#         apt-get install -y -q --no-install-recommends la-pipelines && \
#         rm -rf /var/lib/apt/lists/* && \
#         apt-get clean

# Enable bash autocompletion by default, useful for la-pipelines cmd autocompletion and others
RUN sed -i '/^#.*\. \/etc\/bash_completion/s/^#//' /etc/bash.bashrc
# This part is disabled for disk usage reasons
# RUN curl -o /data/pipelines-shp/pipelines-shapefiles.zip -O https://pipelines-shp.s3-ap-southeast-2.amazonaws.com/pipelines-shapefiles.zip
# RUN (cd /data/pipelines-shp/ && unzip pipelines-shapefiles.zip)
# RUN chown -R ubuntu:ubuntu /data/la-pipelines
# RUN chown -R ubuntu:ubuntu /data/pipelines*
# RUN chown -R ubuntu:ubuntu /data/dwca-imports

# la-toolkit backend
RUN mkdir -p /home/ubuntu/la-toolkit
RUN chown -R ubuntu:ubuntu /home/ubuntu/la-toolkit
# BACKEND_REF is a branch or tag of la-toolkit-backend; BACKEND_SHA, when given,
# is the commit it must resolve to. A new SHA also invalidates this layer, so an
# image never ships a cached older backend.
ARG BACKEND_REF=master
ARG BACKEND_SHA=
RUN sudo -u ubuntu -H git clone --depth 1 --branch "${BACKEND_REF}" \
          https://github.com/living-atlases/la-toolkit-backend.git /home/ubuntu/la-toolkit && \
        if [ -n "${BACKEND_SHA}" ]; then \
          test "$(sudo -u ubuntu git -C /home/ubuntu/la-toolkit rev-parse HEAD)" = "${BACKEND_SHA}" || \
            { echo "backend ${BACKEND_REF} is not at ${BACKEND_SHA}" >&2; exit 1; }; \
        fi
# What the backend runs with, from its lockfile. Its test and lint tools are not
# part of the image: docker/ci/smoke.sh installs them in the throwaway container
# where it runs the suite.
RUN su - ubuntu -c 'cd /home/ubuntu/la-toolkit && npm ci --omit=dev'

# la-toolkit frontend
COPY --from=web /src/build/web/ /home/ubuntu/la-toolkit/assets/
COPY assets/env.production.txt  /home/ubuntu/la-toolkit/assets/assets/env.production.txt
RUN chown -R ubuntu:ubuntu /home/ubuntu/la-toolkit/assets/

# bash command with echo to show to the users
COPY docker/echo-bash.sh /usr/local/bin/echo-bash
RUN chmod +x /usr/local/bin/echo-bash
# copy nagios check_by_ssh (modified version without local host/IP check relaying on ssh config)
# https://github.com/living-atlases/nagios-plugins
COPY docker/check_by_ssh /usr/local/bin/check_by_ssh
RUN chmod +x /usr/local/bin/check_by_ssh

# server launch script
COPY docker/launch.sh /usr/local/bin/la-toolkit-launch
RUN chmod +x /usr/local/bin/la-toolkit-launch
# Agents reach it with: docker exec -i la-toolkit la_toolkit_mcp
# (stdio; its default backend, localhost:2010, is this container's). Backups of
# the projects it changes go to the logs volume, so they outlive the container.
COPY --from=mcp /la_toolkit_mcp /usr/local/bin/la_toolkit_mcp
ENV LA_TOOLKIT_MCP_BACKUP_DIR=/home/ubuntu/ansible/logs/mcp-backups

# The year of ALA Portal launch ;-)
EXPOSE 2010


# Ubuntu's security updates published since the layers above were built. Docker
# caches those layers for weeks; APT_REFRESH changes in every CI build
# (Jenkinsfile), so this one always runs, and docker/ci/smoke.sh fails the build
# if the image still has a security update pending.
ARG APT_REFRESH=none
RUN echo "apt refresh: ${APT_REFRESH}" && \
        DEBIAN_FRONTEND=noninteractive apt-get update && \
        DEBIAN_FRONTEND=noninteractive apt-get -y upgrade && \
        rm -rf /var/lib/apt/lists/* && \
        apt-get clean

# npm, pinned: the one Node.js brings is the one of the day that Node.js was
# released. After the layer above, which may bring a new nodejs package and its
# npm with it.
# Its tar is swapped for 7.5.24, the newest that npm can load: tar 8 rewrote the
# API (extract() returns a promise, not a stream) and npm 11 and 12 still ask for
# ^7.5.22. docker/ci/smoke.sh checks the version that ships.
RUN npm install -g npm@11.21.3 && \
        cd "$(npm root -g)/npm/node_modules" && \
        npm pack tar@7.5.24 --silent && \
        rm -rf tar && mkdir tar && \
        command tar -xzf tar-7.5.24.tgz -C tar --strip-components=1 && rm tar-7.5.24.tgz && \
        test "$(node -p "require('./tar/package.json').version")" = 7.5.24 && \
        npm cache clean --force && npm -v

# No trust store in the image may keep a distrusted root (system bundle,
# certifi, Node; Java's too if an image ever has one again).
COPY docker/image/ca-distrust-check.sh /usr/local/bin/ca-distrust-check
RUN /usr/local/bin/ca-distrust-check

# libbrotli1 with the Broccoli2Shell fix (CVE-2026-111497, USN-8956-1): 1.8.2
# shipped an unfixed one from the base image. Listed in the apt install above so a
# rebuild always takes the fixed package; this fails the build otherwise. The
# version is the fixed one of Ubuntu 24.04: change it with the base image.
RUN v=$(dpkg-query -W -f='${Version}' libbrotli1) && \
        dpkg --compare-versions "$v" ge 1.1.0-2ubuntu0.1 || \
        { echo "libbrotli1 $v < 1.1.0-2ubuntu0.1 (CVE-2026-111497)" >&2; exit 1; }

USER ubuntu

VOLUME ["/home/ubuntu/.ssh/"]
VOLUME ["/home/ubuntu/ansible/logs/"]
VOLUME ["/home/ubuntu/ansible/la-inventories/"]
VOLUME ["/home/ubuntu/ansible/ala-install/"]
VOLUME ["/home/ubuntu/ansible/la-docker-compose/"]

# launch the backend
CMD /usr/local/bin/la-toolkit-launch
