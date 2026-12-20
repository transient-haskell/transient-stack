# syntax=docker/dockerfile:1
# Transient stack (transient, transient-universe, transient-universe-tls) built with plain GHC + cabal.
# The image is also the CI check: it fails if the stack does not compile.
FROM haskell:9.6.6

RUN apt-get update && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /transient-stack

# TCache (file-backed STM cache) is a sibling package of the stack.
ARG TCACHE_REF=master
RUN git clone --depth 1 --branch ${TCACHE_REF} https://github.com/agocorona/TCache.git TCache

# Dependencies first: this layer is cached while the .cabal files do not change.
COPY cabal.project ./
COPY transient/transient.cabal transient/
COPY transient-universe/transient-universe.cabal transient-universe/
COPY transient-universe-tls/transient-universe-tls.cabal transient-universe-tls/
RUN echo "packages: TCache/TCache.cabal" >> cabal.project \
    && cabal update && cabal build --only-dependencies all

COPY . .
RUN cabal build all

CMD ["bash"]
