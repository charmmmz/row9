FROM --platform=$BUILDPLATFORM node:22-bookworm-slim AS ui
WORKDIR /frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

FROM alpine:3.25 AS streams
WORKDIR /build
COPY docker/build-mediainfo.sh ./
RUN sh build-mediainfo.sh

# The CI build supplies this stage as a named context from the native binary cache.
# A normal docker build compiles the same target locally.
FROM scratch AS mediainfo
COPY --from=streams /usr/local/bin/mediainfo /usr/local/bin/mediainfo

FROM --platform=$BUILDPLATFORM alpine:3.25 AS subtitle-tools
ARG TARGETARCH
COPY docker/install-lapse.sh /build/
RUN apk add --no-cache curl && sh /build/install-lapse.sh "$TARGETARCH"

FROM python:3.12-alpine3.25

ARG NASTOOL_VERSION=custom
ENV LANG="C.UTF-8" \
    LIBARCHIVE=/usr/lib/libarchive.so.13 \
    TZ="Asia/Shanghai" \
    NASTOOL_CONFIG="/config/config.yaml" \
    NASTOOL_AUTO_UPDATE=false \
    ROW9_DOUBAN_ENABLED=true \
    NASTOOL_CN_UPDATE=true \
    NASTOOL_VERSION=${NASTOOL_VERSION} \
    PS1="\u@\h:\w \$ " \
    REPO_URL="https://github.com/charmmmz/row9.git" \
    PYPI_MIRROR="https://pypi.tuna.tsinghua.edu.cn/simple" \
    ALPINE_MIRROR="mirrors.ustc.edu.cn" \
    PUID=0 \
    PGID=0 \
    UMASK=000 \
    WORKDIR="/nas-tools"

WORKDIR ${WORKDIR}

COPY package_list.txt requirements.txt ./

RUN apk add --no-cache libffi-dev $(grep -Ev '^(python3-dev|py3-pip)$' package_list.txt) \
    && ln -sf /usr/share/zoneinfo/${TZ} /etc/localtime \
    && echo "${TZ}" > /etc/timezone \
    && ln -sf "$(which python3)" /usr/bin/python \
    && curl -fsSL https://rclone.org/install.sh | bash \
    && pip install --no-cache-dir -r requirements.txt \
    && pip check \
    && python3 -c "from libarchive.ffi import get_read_format_function as check; check('rar'); check('rar5')" \
    && npm install pm2 -g \
    && rm -rf /tmp/* /root/.cache /var/cache/apk/*

COPY --from=mediainfo /usr/local/bin/mediainfo /usr/local/bin/mediainfo
RUN mediainfo --Version
COPY --from=subtitle-tools /opt/lapse/ /opt/lapse/
ENV PATH="/opt/lapse:${PATH}"
RUN lapse --version && test "$(lapse --vad)" = silero
COPY . ${WORKDIR}
COPY --from=ui /web/static/ui/ ${WORKDIR}/web/static/ui/

RUN python3 -c "import os, pathlib, site; pathlib.Path(site.getsitepackages()[0], 'nas-tools.pth').write_text(os.environ['WORKDIR'] + '/\n')" \
    && echo 'fs.inotify.max_user_watches=524288' >> /etc/sysctl.conf \
    && echo 'fs.inotify.max_user_instances=524288' >> /etc/sysctl.conf \
    && git config --global pull.ff only \
    && git config --global --add safe.directory ${WORKDIR}

EXPOSE 3000
VOLUME ["/config"]
ENTRYPOINT ["/nas-tools/docker/entrypoint.sh"]
