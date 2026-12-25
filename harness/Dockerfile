FROM ubuntu:24.04 AS reader
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3-minimal && rm -rf /var/lib/apt/lists/*

FROM ubuntu:24.04 AS server
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nfs-ganesha nfs-ganesha-vfs rpcbind && mkdir -p /run/ganesha && rm -rf /var/lib/apt/lists/*
