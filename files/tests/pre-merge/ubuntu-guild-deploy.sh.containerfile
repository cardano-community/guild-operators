FROM --platform=$BUILDPLATFORM ubuntu:22.04
ARG G_ACCOUNT
ARG COMMIT
ARG BRANCH
ARG CNODE_HOME=/opt/cardano/cnode

ENV \
  DEBIAN_FRONTEND=noninteractive \
  LANG=C.UTF-8 \
  USER=root \
  PATH=$CNODE_HOME/bin:$CNODE_HOME/scripts:/root/.local/bin:/root/.ghcup/bin:$PATH \
  G_ACCOUNT=$G_ACCOUNT \
  BRANCH=$BRANCH \
  COMMIT=$COMMIT

WORKDIR /

RUN rm /bin/sh && ln -s /bin/bash /bin/sh

# The optional github_token build secret lifts GitHub's API limit for the
# deploy's release lookups. A secret mount is never stored in the image, and
# tracing stops before the token is read so the build log can't show it.
RUN --mount=type=secret,id=github_token \
    set -x && apt-get -y update && apt-get -y --no-install-recommends install curl git ca-certificates gnupg apt-utils udev &&\
    rm -rf /var/lib/apt/lists/* &&\
    mkdir -pv /root/.{local,ghcup}/bin &&\
    curl -s -f -k -o guild-deploy.sh "https://raw.githubusercontent.com/${G_ACCOUNT}/guild-operators/${BRANCH}/scripts/cnode-helper-scripts/guild-deploy.sh" &&\
    chmod 0755 guild-deploy.sh &&\
    export SUDO='N' &&\
    export G_ACCOUNT="${G_ACCOUNT}" &&\
    set +x &&\
    GUILD_GITHUB_TOKEN="$(cat /run/secrets/github_token 2>/dev/null || true)" &&\
    export GUILD_GITHUB_TOKEN &&\
    ./guild-deploy.sh -b "${BRANCH}" -s pblcowx
