# Image host untuk H1-H4: ipterm bawaan GNS3 ditambah hping3.
# Build di GNS3 VM:
#   docker build -t ipterm-hping:latest docker/
FROM gns3/ipterm:latest
RUN apt-get update \
 && apt-get install -y --no-install-recommends hping3 \
 && rm -rf /var/lib/apt/lists/*
