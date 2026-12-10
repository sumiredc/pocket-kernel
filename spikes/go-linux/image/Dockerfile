FROM --platform=linux/arm64 alpine:3.22
RUN apk add --no-cache procps psmisc lsof strace util-linux iproute2 curl bind-tools netcat-openbsd iputils \
      nginx python3 bash coreutils grep gawk sed gzip \
 && rm -rf /usr/share/man /usr/share/doc /var/cache/apk/*
